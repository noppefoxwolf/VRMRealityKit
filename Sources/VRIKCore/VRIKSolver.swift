import Foundation

/// Full-body VR Inverse Kinematics solver operating purely on `VRIKSkeletonPose`.
///
/// Evaluation order per frame:
/// 1. Reset skeleton to rest pose (preventing cross-frame drift).
/// 2. Solve pelvis/hips position and smoothed body yaw from `pelvis` or `head` target.
/// 3. Distribute head orientation across the spine chain (`spine` -> `chest` -> `upperChest` -> `neck` -> `head`).
/// 4. Solve shoulder follow + analytic two-bone IK for left and right arms (+ optional wrist orientation).
/// 5. Solve analytic two-bone IK for left and right legs (using explicit foot targets or procedural locomotion).
public struct VRIKSolver: Sendable, Equatable {
    public var configuration: VRIKConfiguration
    public var locomotionState: VRIKLocomotionState

    /// Smoothed body yaw (radians around +Y in model space).
    public private(set) var bodyYaw: Float = 0
    private var hasInitializedBodyYaw = false

    public init(configuration: VRIKConfiguration = VRIKConfiguration()) {
        self.configuration = configuration
        self.locomotionState = VRIKLocomotionState()
    }

    public mutating func reset() {
        bodyYaw = 0
        hasInitializedBodyYaw = false
        locomotionState.isInitialized = false
    }

    /// Evaluates one frame of full-body VRIK in place on `pose`.
    public mutating func solve(
        pose: inout VRIKSkeletonPose,
        targets: VRIKTargets,
        deltaTime: Float,
        floorY: Float = 0
    ) {
        // 1. Start cleanly from rest pose so iterative delta rotations never accumulate drift.
        pose.resetToRestPose()

        // Initialize locomotion foot spacing from the avatar's actual rest foot positions once.
        if !locomotionState.isInitialized,
           let hipsRest = pose.restModelPosition(of: .hips) {
            if let leftFootRest = pose.restModelPosition(of: .leftFoot) {
                locomotionState.leftFootSpacing = leftFootRest.x - hipsRest.x
            }
            if let rightFootRest = pose.restModelPosition(of: .rightFoot) {
                locomotionState.rightFootSpacing = rightFootRest.x - hipsRest.x
            }
        }

        // 2. Pelvis / Body tracking
        solveBodyAndPelvis(pose: &pose, targets: targets, floorY: floorY)
        pose.updateForwardKinematics()

        // 3. Spine & Head orientation
        solveSpineAndHead(pose: &pose, targets: targets)
        pose.updateForwardKinematics()

        // 4. Arms (shoulder follow + 2-bone IK + hand orientation)
        let bodyRot = VRIKQuaternion(angle: bodyYaw, axis: SIMD3<Float>(0, 1, 0))
        if let leftHand = targets.leftHand, leftHand.positionWeight > 1e-4 {
            solveArm(
                pose: &pose,
                shoulder: .leftShoulder,
                upperArm: .leftUpperArm,
                lowerArm: .leftLowerArm,
                hand: .leftHand,
                target: leftHand,
                defaultPoleOffset: bodyRot.act(configuration.leftElbowPoleOffset)
            )
        }
        if let rightHand = targets.rightHand, rightHand.positionWeight > 1e-4 {
            solveArm(
                pose: &pose,
                shoulder: .rightShoulder,
                upperArm: .rightUpperArm,
                lowerArm: .rightLowerArm,
                hand: .rightHand,
                target: rightHand,
                defaultPoleOffset: bodyRot.act(configuration.rightElbowPoleOffset)
            )
        }

        // 5. Legs (explicit foot targets or procedural stepping)
        solveLegs(pose: &pose, targets: targets, bodyRot: bodyRot, deltaTime: deltaTime, floorY: floorY)
        pose.updateForwardKinematics()
    }

    // MARK: - Body & Pelvis

    private mutating func solveBodyAndPelvis(
        pose: inout VRIKSkeletonPose,
        targets: VRIKTargets,
        floorY: Float
    ) {
        guard let hipsRestPos = pose.restModelPosition(of: .hips) else { return }

        if let pelvis = targets.pelvis, pelvis.positionWeight > 1e-4 {
            let targetPos = pelvis.resolvedPosition
            let blendedPos = vrikLerp(hipsRestPos, targetPos, t: vrikClamp(pelvis.positionWeight, min: 0, max: 1))
            pose.setModelPosition(
                SIMD3<Float>(blendedPos.x, max(blendedPos.y, floorY + configuration.minHipsHeight), blendedPos.z),
                for: .hips
            )
            if let pelvisRot = pelvis.resolvedRotation, pelvis.rotationWeight > 1e-4 {
                let yaw = pelvisRot.yaw
                updateBodyYaw(targetYaw: yaw)
                let delta = VRIKQuaternion.slerp(.identity, pelvisRot, t: pelvis.rotationWeight)
                pose.applyModelDeltaRotation(delta, to: .hips)
            }
            return
        }

        guard let head = targets.head, head.positionWeight > 1e-4,
              let headRestPos = pose.restModelPosition(of: .head) else {
            return
        }

        // Derive head-to-hips offset from rest pose unless explicitly overridden.
        let offset = configuration.headBodyPositionOffset ?? (hipsRestPos - headRestPos)

        // Smooth body yaw toward head yaw when head rotation is provided.
        if let headRot = head.resolvedRotation {
            updateBodyYaw(targetYaw: headRot.yaw)
        } else if !hasInitializedBodyYaw {
            bodyYaw = 0
            hasInitializedBodyYaw = true
        }

        let yawQuat = VRIKQuaternion(angle: bodyYaw, axis: SIMD3<Float>(0, 1, 0))
        let rotatedOffset = yawQuat.act(offset)
        let desiredHipsPos = head.resolvedPosition + rotatedOffset
        let blendedHips = vrikLerp(hipsRestPos, desiredHipsPos, t: vrikClamp(head.positionWeight, min: 0, max: 1))
        let clampedHips = SIMD3<Float>(
            blendedHips.x,
            max(blendedHips.y, floorY + configuration.minHipsHeight),
            blendedHips.z
        )
        pose.setModelPosition(clampedHips, for: .hips)
        pose.applyModelDeltaRotation(yawQuat, to: .hips)
    }

    private mutating func updateBodyYaw(targetYaw: Float) {
        if !hasInitializedBodyYaw {
            bodyYaw = targetYaw
            hasInitializedBodyYaw = true
            return
        }
        let smoothness = vrikClamp(configuration.turnSmoothness, min: 0.01, max: 1.0)
        // Shortest-angle wrap in [-pi, pi]
        var diff = targetYaw - bodyYaw
        while diff > .pi { diff -= 2 * .pi }
        while diff < -.pi { diff += 2 * .pi }
        bodyYaw += diff * smoothness
    }

    // MARK: - Spine & Head

    private func solveSpineAndHead(pose: inout VRIKSkeletonPose, targets: VRIKTargets) {
        guard let headTarget = targets.head,
              let headTargetRot = headTarget.resolvedRotation,
              headTarget.rotationWeight > 1e-4,
              let headRestRot = pose.restModelRotation(of: .head)
        else { return }

        let targetHeadModelRot = (headTargetRot * headRestRot).normalized
        guard let currentHeadModelRot = pose.modelRotation(of: .head) else { return }

        // Residual rotation needed on top of the current body yaw to match head orientation.
        let fullDelta = (targetHeadModelRot * currentHeadModelRot.inverse).normalized
        let weightedDelta = VRIKQuaternion.slerp(.identity, fullDelta, t: vrikClamp(headTarget.rotationWeight, min: 0, max: 1))

        let spineWeight = vrikClamp(configuration.spineRotationWeight, min: 0, max: 0.9)
        let spineChain: [VRIKJoint] = [.spine, .chest, .upperChest, .neck].filter { pose.nodeIndex(for: $0) != nil }

        if !spineChain.isEmpty && spineWeight > 1e-4 {
            let perJointFraction = spineWeight / Float(spineChain.count)
            for joint in spineChain {
                let partial = VRIKQuaternion.slerp(.identity, weightedDelta, t: perJointFraction)
                pose.applyModelDeltaRotation(partial, to: joint)
                pose.updateForwardKinematics()
            }
        }

        // Apply the remaining rotation directly to the head so it reaches the exact target orientation.
        if let updatedHeadRot = pose.modelRotation(of: .head) {
            let remaining = (targetHeadModelRot * updatedHeadRot.inverse).normalized
            let blended = VRIKQuaternion.slerp(.identity, remaining, t: vrikClamp(headTarget.rotationWeight, min: 0, max: 1))
            pose.applyModelDeltaRotation(blended, to: .head)
        }
    }

    // MARK: - Arms

    private func solveArm(
        pose: inout VRIKSkeletonPose,
        shoulder: VRIKJoint,
        upperArm: VRIKJoint,
        lowerArm: VRIKJoint,
        hand: VRIKJoint,
        target: VRIKTarget,
        defaultPoleOffset: SIMD3<Float>
    ) {
        let targetPos = target.resolvedPosition

        // Optional subtle shoulder lean toward the hand target for natural VR reach.
        if configuration.shoulderFollowWeight > 1e-4,
           let shoulderPos = pose.modelPosition(of: shoulder),
           let upperPos = pose.modelPosition(of: upperArm) {
            let restDir = vrikNormalize(upperPos - shoulderPos)
            let toTarget = vrikNormalize(targetPos - shoulderPos, fallback: restDir)
            let fullShoulderDelta = VRIKQuaternion(from: restDir, to: toTarget)
            let lean = VRIKQuaternion.slerp(
                .identity,
                fullShoulderDelta,
                t: vrikClamp(configuration.shoulderFollowWeight * target.positionWeight, min: 0, max: 0.6)
            )
            pose.applyModelDeltaRotation(lean, to: shoulder)
            pose.updateForwardKinematics()
        }

        guard let a = pose.modelPosition(of: upperArm),
              let b = pose.modelPosition(of: lowerArm),
              let c = pose.modelPosition(of: hand)
        else { return }

        let pole = target.polePosition ?? (a + defaultPoleOffset)
        let result = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: targetPos,
            polePosition: pole,
            weight: target.positionWeight
        )

        pose.applyModelDeltaRotation(result.rootDeltaRotation, to: upperArm)
        pose.updateForwardKinematics()
        pose.applyModelDeltaRotation(result.midDeltaRotation, to: lowerArm)
        pose.updateForwardKinematics()

        if let handRot = target.resolvedRotation,
           target.rotationWeight > 1e-4,
           let handRestRot = pose.restModelRotation(of: hand),
           let currentHandRot = pose.modelRotation(of: hand) {
            let desiredModelRot = (handRot * handRestRot).normalized
            let delta = (desiredModelRot * currentHandRot.inverse).normalized
            let blended = VRIKQuaternion.slerp(.identity, delta, t: vrikClamp(target.rotationWeight, min: 0, max: 1))
            pose.applyModelDeltaRotation(blended, to: hand)
            pose.updateForwardKinematics()
        }
    }

    // MARK: - Legs

    private mutating func solveLegs(
        pose: inout VRIKSkeletonPose,
        targets: VRIKTargets,
        bodyRot: VRIKQuaternion,
        deltaTime: Float,
        floorY: Float
    ) {
        var leftTarget = targets.leftFoot
        var rightTarget = targets.rightFoot

        // Fall back to procedural stepping when foot trackers are absent.
        if (leftTarget == nil || rightTarget == nil),
           configuration.locomotion.isEnabled,
           let hipsPos = pose.modelPosition(of: .hips) {
            let forward = bodyRot.act(SIMD3<Float>(0, 0, 1))
            let right = bodyRot.act(SIMD3<Float>(1, 0, 0))
            let stepped = locomotionState.update(
                bodyPosition: hipsPos,
                bodyForward: forward,
                bodyRight: right,
                floorY: floorY,
                deltaTime: deltaTime,
                configuration: configuration.locomotion
            )
            if leftTarget == nil {
                leftTarget = VRIKTarget(position: stepped.left)
            }
            if rightTarget == nil {
                rightTarget = VRIKTarget(position: stepped.right)
            }
        }

        if let leftFoot = leftTarget, leftFoot.positionWeight > 1e-4 {
            solveLeg(
                pose: &pose,
                upperLeg: .leftUpperLeg,
                lowerLeg: .leftLowerLeg,
                foot: .leftFoot,
                target: leftFoot,
                defaultPoleOffset: bodyRot.act(configuration.leftKneePoleOffset)
            )
        }
        if let rightFoot = rightTarget, rightFoot.positionWeight > 1e-4 {
            solveLeg(
                pose: &pose,
                upperLeg: .rightUpperLeg,
                lowerLeg: .rightLowerLeg,
                foot: .rightFoot,
                target: rightFoot,
                defaultPoleOffset: bodyRot.act(configuration.rightKneePoleOffset)
            )
        }
    }

    private func solveLeg(
        pose: inout VRIKSkeletonPose,
        upperLeg: VRIKJoint,
        lowerLeg: VRIKJoint,
        foot: VRIKJoint,
        target: VRIKTarget,
        defaultPoleOffset: SIMD3<Float>
    ) {
        guard let a = pose.modelPosition(of: upperLeg),
              let b = pose.modelPosition(of: lowerLeg),
              let c = pose.modelPosition(of: foot)
        else { return }

        let pole = target.polePosition ?? (a + defaultPoleOffset)
        let result = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: target.resolvedPosition,
            polePosition: pole,
            weight: target.positionWeight
        )

        pose.applyModelDeltaRotation(result.rootDeltaRotation, to: upperLeg)
        pose.updateForwardKinematics()
        pose.applyModelDeltaRotation(result.midDeltaRotation, to: lowerLeg)
        pose.updateForwardKinematics()

        if let footRot = target.resolvedRotation,
           target.rotationWeight > 1e-4,
           let footRestRot = pose.restModelRotation(of: foot),
           let currentFootRot = pose.modelRotation(of: foot) {
            let desiredModelRot = (footRot * footRestRot).normalized
            let delta = (desiredModelRot * currentFootRot.inverse).normalized
            let blended = VRIKQuaternion.slerp(.identity, delta, t: vrikClamp(target.rotationWeight, min: 0, max: 1))
            pose.applyModelDeltaRotation(blended, to: foot)
            pose.updateForwardKinematics()
        }
    }
}

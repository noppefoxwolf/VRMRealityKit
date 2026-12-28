import Foundation

/// Full-body VR Inverse Kinematics solver operating purely on `VRIKSkeletonPose`.
///
/// Evaluation order per frame:
/// 1. Reset skeleton to rest pose (preventing cross-frame drift).
/// 2. Solve initial pelvis/hips position and head-deadzone-gated body yaw.
/// 3. Distribute head orientation across the spine/neck chain using cervical-dominant weights
///    and physiological per-segment limits, then compensate hips translation for head position lock.
/// 4. Solve scapulohumeral-rhythm shoulder follow (30° setting phase + 2:1 ratio) + pole-aligned
///    two-bone arm IK + radioulnar forearm twist distribution.
/// 5. Solve pole-aligned two-bone leg IK (using explicit foot targets or gait-calibrated procedural stepping).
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

        // Derive avatar-specific locomotion spacing and ankle height from rest pose once.
        if !locomotionState.isInitialized,
           let hipsRest = pose.restModelPosition(of: .hips) {
            if let leftFootRest = pose.restModelPosition(of: .leftFoot) {
                locomotionState.leftFootSpacing = leftFootRest.x - hipsRest.x
            }
            if let rightFootRest = pose.restModelPosition(of: .rightFoot) {
                locomotionState.rightFootSpacing = rightFootRest.x - hipsRest.x
            }
            let leftY = pose.restModelPosition(of: .leftFoot)?.y
            let rightY = pose.restModelPosition(of: .rightFoot)?.y
            if let ly = leftY, let ry = rightY {
                locomotionState.restFootYOffset = max(0.0, (ly + ry) * 0.5)
            } else if let y = leftY ?? rightY {
                locomotionState.restFootYOffset = max(0.0, y)
            }
        }

        // Detect handedness of avatar rest pose (+1 when avatar's left is +X as in VRM 1.0, -1 if mirrored).
        let lateralSign = detectLeftLateralSign(in: pose)

        // 2. Pelvis / Body tracking
        solveBodyAndPelvis(pose: &pose, targets: targets, deltaTime: deltaTime, floorY: floorY)
        pose.updateForwardKinematics()

        // 3. Spine & Head orientation + head position compensation
        solveSpineAndHead(pose: &pose, targets: targets, floorY: floorY)
        pose.updateForwardKinematics()

        // 4. Arms (scapulohumeral shoulder follow + pole-aligned 2-bone IK + forearm twist distribution)
        let bodyRot = VRIKQuaternion(angle: bodyYaw, axis: SIMD3<Float>(0, 1, 0))
        let elbowRestBend = bodyRot.act(SIMD3<Float>(0, 0, -1))
        if let leftHand = targets.leftHand,
           leftHand.positionWeight > 1e-4 || leftHand.rotationWeight > 1e-4 {
            let defaultPole = adjustedLateral(configuration.leftElbowPoleOffset, sign: lateralSign)
            solveArm(
                pose: &pose,
                shoulder: .leftShoulder,
                upperArm: .leftUpperArm,
                lowerArm: .leftLowerArm,
                hand: .leftHand,
                target: leftHand,
                defaultPoleOffset: bodyRot.act(defaultPole),
                restBendDirection: elbowRestBend
            )
        }
        if let rightHand = targets.rightHand,
           rightHand.positionWeight > 1e-4 || rightHand.rotationWeight > 1e-4 {
            let defaultPole = adjustedLateral(configuration.rightElbowPoleOffset, sign: lateralSign)
            solveArm(
                pose: &pose,
                shoulder: .rightShoulder,
                upperArm: .rightUpperArm,
                lowerArm: .rightLowerArm,
                hand: .rightHand,
                target: rightHand,
                defaultPoleOffset: bodyRot.act(defaultPole),
                restBendDirection: elbowRestBend
            )
        }

        // 5. Legs (explicit foot targets or procedural stepping)
        solveLegs(
            pose: &pose,
            targets: targets,
            bodyRot: bodyRot,
            lateralSign: lateralSign,
            deltaTime: deltaTime,
            floorY: floorY
        )
        pose.updateForwardKinematics()
    }

    private func detectLeftLateralSign(in pose: VRIKSkeletonPose) -> Float {
        if let leftArm = pose.restModelPosition(of: .leftUpperArm),
           let rightArm = pose.restModelPosition(of: .rightUpperArm) {
            return leftArm.x >= rightArm.x ? 1.0 : -1.0
        }
        if let leftLeg = pose.restModelPosition(of: .leftUpperLeg),
           let rightLeg = pose.restModelPosition(of: .rightUpperLeg) {
            return leftLeg.x >= rightLeg.x ? 1.0 : -1.0
        }
        return 1.0
    }

    private func adjustedLateral(_ offset: SIMD3<Float>, sign: Float) -> SIMD3<Float> {
        SIMD3<Float>(offset.x * sign, offset.y, offset.z)
    }

    // MARK: - Body & Pelvis

    private mutating func solveBodyAndPelvis(
        pose: inout VRIKSkeletonPose,
        targets: VRIKTargets,
        deltaTime: Float,
        floorY: Float
    ) {
        guard let hipsRestPos = pose.restModelPosition(of: .hips) else { return }

        let hasPelvisRotationTarget = targets.pelvis?.resolvedRotation != nil
            && (targets.pelvis?.rotationWeight ?? 0) > 1e-4

        if let pelvis = targets.pelvis {
            if pelvis.positionWeight > 1e-4 {
                let targetPos = pelvis.resolvedPosition
                let blendedPos = vrikLerp(hipsRestPos, targetPos, t: vrikClamp(pelvis.positionWeight, min: 0, max: 1))
                pose.setModelPosition(
                    SIMD3<Float>(blendedPos.x, max(blendedPos.y, floorY + configuration.minHipsHeight), blendedPos.z),
                    for: .hips
                )
            }
            if let pelvisRot = pelvis.resolvedRotation, pelvis.rotationWeight > 1e-4 {
                let delta = VRIKQuaternion.slerp(.identity, pelvisRot, t: pelvis.rotationWeight)
                updateBodyYaw(targetYaw: delta.yaw, deadzone: 0, deltaTime: deltaTime)
                pose.applyModelDeltaRotation(delta, to: .hips)
            }
            if pelvis.positionWeight > 1e-4 {
                return
            }
        }

        guard let head = targets.head, head.positionWeight > 1e-4,
              let headRestPos = pose.restModelPosition(of: .head) else {
            return
        }

        let offset = configuration.headBodyPositionOffset ?? (hipsRestPos - headRestPos)

        if !hasPelvisRotationTarget,
           let headRot = head.resolvedRotation,
           head.rotationWeight > 1e-4 {
            let weightedHeadRot = VRIKQuaternion.slerp(
                .identity,
                headRot,
                t: vrikClamp(head.rotationWeight, min: 0, max: 1)
            )
            updateBodyYaw(
                targetYaw: weightedHeadRot.yaw,
                deadzone: max(configuration.headYawDeadzone, 0),
                deltaTime: deltaTime
            )
        } else if !hasPelvisRotationTarget, !hasInitializedBodyYaw {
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
        if !hasPelvisRotationTarget {
            pose.applyModelDeltaRotation(yawQuat, to: .hips)
        }
    }

    private mutating func updateBodyYaw(targetYaw: Float, deadzone: Float, deltaTime: Float) {
        if !hasInitializedBodyYaw {
            // Start aligned to neutral (or within deadzone of initial head yaw) so small head glances stay natural.
            if abs(targetYaw) <= deadzone {
                bodyYaw = 0
            } else {
                bodyYaw = targetYaw > 0 ? (targetYaw - deadzone) : (targetYaw + deadzone)
            }
            hasInitializedBodyYaw = true
            return
        }
        let smoothness = vrikClamp(configuration.turnSmoothness, min: 0, max: 1.0)
        let dt = max(deltaTime, 0)
        guard smoothness > 0, dt > 0 else { return }
        var diff = targetYaw - bodyYaw
        while diff > .pi { diff -= 2 * .pi }
        while diff < -.pi { diff += 2 * .pi }

        // Head-trunk deadzone: keep torso still for comfortable cervical glances within ±deadzone.
        guard abs(diff) > deadzone else { return }
        let excess = diff > 0 ? (diff - deadzone) : (diff + deadzone)
        // Preserve the existing 60 Hz tuning while making the response time-based.
        let response = 1.0 - pow(1.0 - smoothness, dt * 60.0)
        bodyYaw += excess * response
    }

    // MARK: - Spine & Head

    private func solveSpineAndHead(
        pose: inout VRIKSkeletonPose,
        targets: VRIKTargets,
        floorY: Float
    ) {
        guard let headTarget = targets.head else { return }

        if let headTargetRot = headTarget.resolvedRotation,
           headTarget.rotationWeight > 1e-4,
           let headRestRot = pose.restModelRotation(of: .head),
           let currentHeadModelRot = pose.modelRotation(of: .head) {
            let targetHeadModelRot = (headTargetRot * headRestRot).normalized
            let fullDelta = (targetHeadModelRot * currentHeadModelRot.inverse).normalized
            let weightedDelta = VRIKQuaternion.slerp(.identity, fullDelta, t: vrikClamp(headTarget.rotationWeight, min: 0, max: 1))

            // Cervical-dominant biomechanical weights (AAOS ROM): neck carries ~50% of chain share,
            // while rib-cage-constrained thoracic/lumbar segments carry progressively less.
            let weightedSpineSpecs: [(VRIKJoint, Float)] = [
                (.spine, 0.12),
                (.chest, 0.18),
                (.upperChest, 0.20),
                (.neck, 0.50),
            ].filter { pose.nodeIndex(for: $0.0) != nil }

            let spineWeight = vrikClamp(configuration.spineRotationWeight, min: 0, max: 0.85)
            let totalSpecWeight = weightedSpineSpecs.reduce(Float(0)) { $0 + $1.1 }
            let maxSegAngle = max(configuration.maxSpineSegmentAngle, 0.05)

            if totalSpecWeight > 1e-4 && spineWeight > 1e-4 {
                for (joint, specWeight) in weightedSpineSpecs {
                    let fraction = spineWeight * (specWeight / totalSpecWeight)
                    var partial = VRIKQuaternion.slerp(.identity, weightedDelta, t: fraction)
                    if joint != .neck {
                        partial = partial.clamped(maxAngle: maxSegAngle)
                    }
                    pose.applyModelDeltaRotation(partial, to: joint)
                    pose.updateForwardKinematics()
                }
            }

            if let updatedHeadRot = pose.modelRotation(of: .head) {
                let remaining = (targetHeadModelRot * updatedHeadRot.inverse).normalized
                let blended = VRIKQuaternion.slerp(.identity, remaining, t: vrikClamp(headTarget.rotationWeight, min: 0, max: 1))
                pose.applyModelDeltaRotation(blended, to: .head)
                pose.updateForwardKinematics()
            }
        }

        // Two-pass head position lock: compensate hips translation for any head drift
        // introduced by spine pitch/roll (only when pelvis is not explicitly pinned).
        if (targets.pelvis?.positionWeight ?? 0) <= 1e-4,
           headTarget.positionWeight > 1e-4,
           let currentHeadPos = pose.modelPosition(of: .head),
           let currentHipsPos = pose.modelPosition(of: .hips) {
            let headError = (headTarget.resolvedPosition - currentHeadPos) * vrikClamp(headTarget.positionWeight, min: 0, max: 1)
            let compensatedHips = SIMD3<Float>(
                currentHipsPos.x + headError.x,
                max(currentHipsPos.y + headError.y, floorY + configuration.minHipsHeight),
                currentHipsPos.z + headError.z
            )
            pose.setModelPosition(compensatedHips, for: .hips)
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
        defaultPoleOffset: SIMD3<Float>,
        restBendDirection: SIMD3<Float>
    ) {
        let targetPos = target.resolvedPosition

        // Scapulohumeral rhythm (Inman et al.):
        // First ~30° (setting phase) is glenohumeral only; beyond that, shoulder contributes ~1/3 (2:1 ratio)
        // clamped to physiological clavicle elevation/protraction (`maxShoulderAngle`).
        // Clavicle depresses much less than it elevates/protracts, so attenuate downward-only depression
        // when the arm is simply hanging at the avatar's side. Also weight follow by arm reach ratio
        // and overhead elevation so close-range elbow bends don't over-drive the clavicle forward.
        if configuration.shoulderFollowWeight > 1e-4,
           let shoulderPos = pose.modelPosition(of: shoulder),
           let upperPos = pose.modelPosition(of: upperArm),
           let lowerPos = pose.modelPosition(of: lowerArm),
           let handPos = pose.modelPosition(of: hand) {
            let restDir = vrikNormalize(upperPos - shoulderPos)
            let rawToTarget = vrikNormalize(targetPos - shoulderPos, fallback: restDir)
            let dampedY = rawToTarget.y < 0 ? rawToTarget.y * 0.25 : rawToTarget.y
            let forwardAxis = -restBendDirection
            let forwardComp = vrikDot(rawToTarget, forwardAxis)
            let dampedRaw: SIMD3<Float>
            if forwardComp > 0 {
                // Attenuate forward protraction from T-pose so bringing hands in front of the chest
                // prefers elbow flexion over pushing the clavicle forward.
                let adjusted = rawToTarget - forwardAxis * (forwardComp * 0.45)
                dampedRaw = SIMD3<Float>(adjusted.x, dampedY, adjusted.z)
            } else {
                dampedRaw = SIMD3<Float>(rawToTarget.x, dampedY, rawToTarget.z)
            }
            let toTarget = vrikNormalize(dampedRaw, fallback: restDir)
            let fullShoulderDelta = VRIKQuaternion(from: restDir, to: toTarget)
            let totalAngle = fullShoulderDelta.angle
            let settingPhase = max(configuration.shoulderSettingPhaseAngle, 0)
            if totalAngle > settingPhase {
                let armLength = max(vrikLength(lowerPos - upperPos) + vrikLength(handPos - lowerPos), 1e-4)
                let reachRatio = vrikLength(targetPos - upperPos) / armLength
                let reachFactor = vrikClamp((reachRatio - 0.60) / 0.38, min: 0, max: 1)
                let elevationFactor = vrikClamp((rawToTarget.y - 0.25) / 0.55, min: 0, max: 1)
                let engagement = max(reachFactor, elevationFactor)
                if engagement > 1e-4 {
                    let excessAngle = totalAngle - settingPhase
                    let desiredShoulderAngle = min(
                        excessAngle * vrikClamp(configuration.shoulderFollowWeight * target.positionWeight, min: 0, max: 0.5) * engagement,
                        max(configuration.maxShoulderAngle, 0)
                    )
                    let t = vrikClamp(desiredShoulderAngle / totalAngle, min: 0, max: 1)
                    let shoulderDelta = VRIKQuaternion.slerp(.identity, fullShoulderDelta, t: t)
                    pose.applyModelDeltaRotation(shoulderDelta, to: shoulder)
                    pose.updateForwardKinematics()
                }
            }
        }

        guard let a = pose.modelPosition(of: upperArm),
              let b = pose.modelPosition(of: lowerArm),
              let c = pose.modelPosition(of: hand)
        else { return }

        let pole: SIMD3<Float>
        if let explicitPole = target.polePosition {
            pole = explicitPole
        } else {
            // Dynamically adapt elbow pole: when the hand is raised in front of the chest/face
            // (e.g., holding a phone / selfie), drop the elbow slightly lower so the forearm angles
            // up naturally toward the hand rather than flaring straight behind the torso.
            var offset = defaultPoleOffset
            let shoulderToHand = targetPos - a
            let forwardness = vrikDot(shoulderToHand, -restBendDirection) // +Z in body space
            if forwardness > 0.08 {
                let forwardFactor = vrikClamp((forwardness - 0.08) / 0.35, min: 0, max: 1)
                offset.y -= 0.28 * forwardFactor
                if shoulderToHand.y > -0.10 {
                    let liftFactor = vrikClamp((shoulderToHand.y + 0.10) / 0.35, min: 0, max: 1)
                    offset.y -= 0.18 * liftFactor * forwardFactor
                }
            }
            pole = a + offset
        }
        let result = TwoBoneIKSolver.solve(
            rootPosition: a,
            midPosition: b,
            endPosition: c,
            targetPosition: targetPos,
            polePosition: pole,
            restBendDirection: restBendDirection,
            softReachMargin: configuration.softReachMargin,
            weight: target.positionWeight
        )

        pose.applyModelDeltaRotation(result.rootDeltaRotation, to: upperArm)
        pose.updateForwardKinematics()
        pose.applyModelDeltaRotation(result.midDeltaRotation, to: lowerArm)
        pose.updateForwardKinematics()

        // Apply hand orientation with radioulnar forearm twist distribution (Kapandji 2-DOF wrist model).
        if let handRot = target.resolvedRotation,
           target.rotationWeight > 1e-4,
           let handRestRot = pose.restModelRotation(of: hand),
           let currentHandRot = pose.modelRotation(of: hand) {
            let desiredModelRot = (handRot * handRestRot).normalized
            let delta = (desiredModelRot * currentHandRot.inverse).normalized
            let blended = VRIKQuaternion.slerp(.identity, delta, t: vrikClamp(target.rotationWeight, min: 0, max: 1))
            let weightedDesiredModelRot = (blended * currentHandRot).normalized

            let twistRatio = vrikClamp(configuration.forearmTwistWeight, min: 0, max: 0.85)
            let maxWristSwing = max(configuration.maxWristSwingAngle, 0.05)
            if let lowerPos = pose.modelPosition(of: lowerArm),
               let handPos = pose.modelPosition(of: hand),
               vrikLengthSquared(handPos - lowerPos) > 1e-8 {
                let forearmAxis = vrikNormalize(handPos - lowerPos)
                if twistRatio > 1e-4 {
                    let (_, twist) = blended.swingTwist(around: forearmAxis)
                    let forearmTwist = VRIKQuaternion.slerp(.identity, twist, t: twistRatio)
                    pose.applyModelDeltaRotation(forearmTwist, to: lowerArm)
                    pose.updateForwardKinematics()
                }
                if let updatedHandRot = pose.modelRotation(of: hand) {
                    let remainingHandDelta = (weightedDesiredModelRot * updatedHandRot.inverse).normalized
                    let (wristSwing, wristTwist) = remainingHandDelta.swingTwist(around: forearmAxis)
                    let clampedSwing = wristSwing.clamped(maxAngle: maxWristSwing)
                    pose.applyModelDeltaRotation((clampedSwing * wristTwist).normalized, to: hand)
                    pose.updateForwardKinematics()
                }
            } else {
                pose.applyModelDeltaRotation(blended, to: hand)
                pose.updateForwardKinematics()
            }
        }
    }

    // MARK: - Legs

    private mutating func solveLegs(
        pose: inout VRIKSkeletonPose,
        targets: VRIKTargets,
        bodyRot: VRIKQuaternion,
        lateralSign: Float,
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
            let rightAxis = bodyRot.act(SIMD3<Float>(1, 0, 0))
            let stepped = locomotionState.update(
                bodyPosition: hipsPos,
                bodyForward: forward,
                bodyRight: rightAxis,
                floorY: floorY,
                deltaTime: deltaTime,
                configuration: configuration.locomotion
            )
            if leftTarget == nil {
                leftTarget = VRIKTarget(position: stepped.left, rotation: bodyRot)
            }
            if rightTarget == nil {
                rightTarget = VRIKTarget(position: stepped.right, rotation: bodyRot)
            }
        }

        let kneeRestBend = bodyRot.act(SIMD3<Float>(0, 0, 1))

        if let leftFoot = leftTarget,
           leftFoot.positionWeight > 1e-4 || leftFoot.rotationWeight > 1e-4 {
            let defaultPole = adjustedLateral(configuration.leftKneePoleOffset, sign: lateralSign)
            solveLeg(
                pose: &pose,
                upperLeg: .leftUpperLeg,
                lowerLeg: .leftLowerLeg,
                foot: .leftFoot,
                target: leftFoot,
                defaultPoleOffset: bodyRot.act(defaultPole),
                restBendDirection: kneeRestBend
            )
        }
        if let rightFoot = rightTarget,
           rightFoot.positionWeight > 1e-4 || rightFoot.rotationWeight > 1e-4 {
            let defaultPole = adjustedLateral(configuration.rightKneePoleOffset, sign: lateralSign)
            solveLeg(
                pose: &pose,
                upperLeg: .rightUpperLeg,
                lowerLeg: .rightLowerLeg,
                foot: .rightFoot,
                target: rightFoot,
                defaultPoleOffset: bodyRot.act(defaultPole),
                restBendDirection: kneeRestBend
            )
        }
    }

    private func solveLeg(
        pose: inout VRIKSkeletonPose,
        upperLeg: VRIKJoint,
        lowerLeg: VRIKJoint,
        foot: VRIKJoint,
        target: VRIKTarget,
        defaultPoleOffset: SIMD3<Float>,
        restBendDirection: SIMD3<Float>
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
            restBendDirection: restBendDirection,
            softReachMargin: configuration.softReachMargin,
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

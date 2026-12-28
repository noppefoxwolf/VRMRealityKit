import Foundation
import Testing
import VRIKCore

@Suite("VRIKSolver, Locomotion & JointMatcher Tests")
struct VRIKSolverTests {
    /// Builds a clean VRM 1.0 T-pose humanoid skeleton (~1.6m tall, right-handed +Y up, +Z forward, +X left, -X right).
    private func makeHumanoidPose() -> VRIKSkeletonPose {
        // Indices:
        // 0: hips, 1: spine, 2: chest, 3: neck, 4: head
        // 5: leftShoulder, 6: leftUpperArm, 7: leftLowerArm, 8: leftHand (+X side)
        // 9: rightShoulder, 10: rightUpperArm, 11: rightLowerArm, 12: rightHand (-X side)
        // 13: leftUpperLeg, 14: leftLowerLeg, 15: leftFoot (+X side)
        // 16: rightUpperLeg, 17: rightLowerLeg, 18: rightFoot (-X side)
        let rest: [VRIKTransform] = [
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.90, 0.00)),  // 0 hips
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.15, 0.00)),  // 1 spine
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.25, 0.00)),  // 2 chest
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.15, 0.00)),  // 3 neck
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.10, 0.00)),  // 4 head (y = 1.55)
            VRIKTransform(translation: SIMD3<Float>(0.08, 0.12, 0.00)),  // 5 leftShoulder
            VRIKTransform(translation: SIMD3<Float>(0.10, 0.00, 0.00)),  // 6 leftUpperArm
            VRIKTransform(translation: SIMD3<Float>(0.28, 0.00, 0.00)),  // 7 leftLowerArm
            VRIKTransform(translation: SIMD3<Float>(0.26, 0.00, 0.00)),  // 8 leftHand
            VRIKTransform(translation: SIMD3<Float>(-0.08, 0.12, 0.00)), // 9 rightShoulder
            VRIKTransform(translation: SIMD3<Float>(-0.10, 0.00, 0.00)), // 10 rightUpperArm
            VRIKTransform(translation: SIMD3<Float>(-0.28, 0.00, 0.00)), // 11 rightLowerArm
            VRIKTransform(translation: SIMD3<Float>(-0.26, 0.00, 0.00)), // 12 rightHand
            VRIKTransform(translation: SIMD3<Float>(0.10, -0.05, 0.00)), // 13 leftUpperLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)), // 14 leftLowerLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)), // 15 leftFoot (y = 0.05)
            VRIKTransform(translation: SIMD3<Float>(-0.10, -0.05, 0.00)),// 16 rightUpperLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)), // 17 rightLowerLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)), // 18 rightFoot (y = 0.05)
        ]
        let parents: [Int?] = [
            nil, 0, 1, 2, 3,
            2, 5, 6, 7,
            2, 9, 10, 11,
            0, 13, 14,
            0, 16, 17,
        ]
        let joints: [VRIKJoint: Int] = [
            .hips: 0, .spine: 1, .chest: 2, .neck: 3, .head: 4,
            .leftShoulder: 5, .leftUpperArm: 6, .leftLowerArm: 7, .leftHand: 8,
            .rightShoulder: 9, .rightUpperArm: 10, .rightLowerArm: 11, .rightHand: 12,
            .leftUpperLeg: 13, .leftLowerLeg: 14, .leftFoot: 15,
            .rightUpperLeg: 16, .rightLowerLeg: 17, .rightFoot: 18,
        ]
        return VRIKSkeletonPose(restTransforms: rest, parents: parents, jointIndices: joints)
    }

    @Test func fullBodyThreePointTrackingReachesHandAndHeadTargetsWithoutDrift() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        let headTargetPos = SIMD3<Float>(0.0, 1.52, 0.05)
        let leftTargetPos = SIMD3<Float>(0.28, 1.25, 0.30)   // +X = avatar's left
        let rightTargetPos = SIMD3<Float>(-0.28, 1.32, 0.28) // -X = avatar's right
        let targets = VRIKTargets(
            head: VRIKTarget(position: headTargetPos, rotation: VRIKQuaternion(eulerYXZ: 0.15, pitch: 0.2, roll: 0)),
            leftHand: VRIKTarget(position: leftTargetPos),
            rightHand: VRIKTarget(position: rightTargetPos)
        )

        for _ in 0..<10 {
            solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)
        }

        // Two-pass spine compensation locks head tightly onto HMD target position
        let solvedHead = pose.modelPosition(of: .head)!
        #expect(vrikLength(solvedHead - headTargetPos) < 0.005)

        // Hands reach targets accurately without crossing arms
        let solvedLeft = pose.modelPosition(of: .leftHand)!
        let solvedRight = pose.modelPosition(of: .rightHand)!
        #expect(vrikLength(solvedLeft - leftTargetPos) < 0.015)
        #expect(vrikLength(solvedRight - rightTargetPos) < 0.015)

        // Elbows bend naturally behind the hands (-Z) and outward
        let leftElbow = pose.modelPosition(of: .leftLowerArm)!
        let rightElbow = pose.modelPosition(of: .rightLowerArm)!
        #expect(leftElbow.z < leftTargetPos.z)
        #expect(rightElbow.z < rightTargetPos.z)
        #expect(leftElbow.x > 0)
        #expect(rightElbow.x < 0)
    }

    @Test func headOrientationDistributesAcrossSpineAndLocksPosition() {
        var pose = makeHumanoidPose()
        var config = VRIKConfiguration()
        config.turnSmoothness = 0.25
        config.spineRotationWeight = 0.5
        var solver = VRIKSolver(configuration: config)

        let headPos = SIMD3<Float>(0, 1.55, 0)
        let headRot = VRIKQuaternion(eulerYXZ: 0.6, pitch: 0.35, roll: 0.0)
        let targets = VRIKTargets(
            head: VRIKTarget(position: headPos, rotation: headRot)
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        let spineLocal = pose.localTransforms[pose.nodeIndex(for: .spine)!].rotation
        #expect(spineLocal.angle > 0.01)

        // Head position stays locked despite spine pitch
        #expect(vrikLength(pose.modelPosition(of: .head)! - headPos) < 0.005)

        // Final head model rotation matches headRot * restHeadRot
        let solvedHeadRot = pose.modelRotation(of: .head)!
        let forward = solvedHeadRot.act(SIMD3<Float>(0, 0, 1))
        let expectedForward = headRot.act(SIMD3<Float>(0, 0, 1))
        #expect(vrikDot(forward, expectedForward) > 0.99)
    }

    @Test func forearmTwistDistributionSharesWristRoll() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        let wristRoll = VRIKQuaternion(angle: 1.2, axis: SIMD3<Float>(1, 0, 0))
        let targets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(position: SIMD3<Float>(0.55, 1.42, 0.05), rotation: wristRoll)
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        // Hand reaches desired orientation while sharing roll with forearm
        let handRot = pose.modelRotation(of: .leftHand)!
        let restHandRot = pose.restModelRotation(of: .leftHand)!
        let expected = (wristRoll * restHandRot).normalized
        let upActual = handRot.act(SIMD3<Float>(0, 1, 0))
        let upExpected = expected.act(SIMD3<Float>(0, 1, 0))
        #expect(vrikDot(upActual, upExpected) > 0.98)
    }

    @Test func handAndFootRotationTargetsWorkWithZeroPositionWeight() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        solver.configuration.locomotion.isEnabled = false

        let handPosition = pose.modelPosition(of: .leftHand)!
        let footPosition = pose.modelPosition(of: .leftFoot)!
        let handRotation = VRIKQuaternion(angle: 0.6, axis: SIMD3<Float>(0, 1, 0))
        let footRotation = VRIKQuaternion(angle: 0.4, axis: SIMD3<Float>(0, 0, 1))
        let targets = VRIKTargets(
            leftHand: VRIKTarget(
                position: handPosition,
                rotation: handRotation,
                positionWeight: 0,
                rotationWeight: 1
            ),
            leftFoot: VRIKTarget(
                position: footPosition,
                rotation: footRotation,
                positionWeight: 0,
                rotationWeight: 1
            )
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        let solvedHand = pose.modelRotation(of: .leftHand)!
        let solvedFoot = pose.modelRotation(of: .leftFoot)!
        #expect(solvedHand.angle > 0.5)
        #expect(solvedFoot.angle > 0.3)
    }

    @Test func pelvisRotationTargetWorksWithZeroPositionWeight() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        solver.configuration.locomotion.isEnabled = false
        let pelvisRotation = VRIKQuaternion(angle: 0.5, axis: SIMD3<Float>(0, 1, 0))
        let targets = VRIKTargets(
            pelvis: VRIKTarget(
                position: pose.modelPosition(of: .hips)!,
                rotation: pelvisRotation,
                positionWeight: 0,
                rotationWeight: 1
            )
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        #expect((pose.modelRotation(of: .hips)!.inverse * pelvisRotation).angle < 1e-3)
    }

    @Test func rotationOnlyPelvisTargetDoesNotSuppressHeadPositionTracking() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        solver.configuration.locomotion.isEnabled = false
        let headPosition = SIMD3<Float>(0.18, 1.55, 0.08)
        let pelvisRotation = VRIKQuaternion(angle: 0.35, axis: SIMD3<Float>(0, 1, 0))
        let targets = VRIKTargets(
            head: VRIKTarget(position: headPosition),
            pelvis: VRIKTarget(
                position: pose.modelPosition(of: .hips)!,
                rotation: pelvisRotation,
                positionWeight: 0,
                rotationWeight: 1
            )
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        #expect(vrikLength(pose.modelPosition(of: .head)! - headPosition) < 0.005)
        #expect((pose.modelRotation(of: .hips)!.inverse * pelvisRotation).angle < 1e-3)
    }

    @Test func partialForearmTwistRespectsHandRotationWeight() {
        var baselinePose = makeHumanoidPose()
        var baselineSolver = VRIKSolver()
        baselineSolver.configuration.locomotion.isEnabled = false
        baselineSolver.configuration.forearmTwistWeight = 0.65

        let lowerArmPosition = baselinePose.modelPosition(of: .leftLowerArm)!
        let handPosition = baselinePose.modelPosition(of: .leftHand)!
        let forearmAxis = vrikNormalize(handPosition - lowerArmPosition)
        let targetRotation = VRIKQuaternion(angle: 1.2, axis: forearmAxis)
        let positionOnlyTargets = VRIKTargets(
            leftHand: VRIKTarget(position: handPosition, positionWeight: 1, rotationWeight: 0)
        )
        baselineSolver.solve(pose: &baselinePose, targets: positionOnlyTargets, deltaTime: 1.0 / 60.0)

        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        solver.configuration.locomotion.isEnabled = false
        solver.configuration.forearmTwistWeight = 0.65
        let targets = VRIKTargets(
            leftHand: VRIKTarget(
                position: handPosition,
                rotation: targetRotation,
                positionWeight: 1,
                rotationWeight: 0.5
            )
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        let baselineRotation = baselinePose.modelRotation(of: .leftHand)!
        let desiredDelta = (targetRotation * baselineRotation.inverse).normalized
        let expectedRotation = (
            VRIKQuaternion.slerp(.identity, desiredDelta, t: 0.5) * baselineRotation
        ).normalized
        let solvedRotation = pose.modelRotation(of: .leftHand)!
        #expect((expectedRotation.inverse * solvedRotation).angle < 0.01)
    }

    @Test func bodyYawSmoothingIsIndependentOfFrameRate() {
        var pose60 = makeHumanoidPose()
        var pose120 = makeHumanoidPose()
        var solver60 = VRIKSolver()
        var solver120 = VRIKSolver()
        solver60.configuration.locomotion.isEnabled = false
        solver120.configuration.locomotion.isEnabled = false

        let neutralTarget = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0), rotation: .identity)
        )
        let turnedTarget = VRIKTargets(
            head: VRIKTarget(
                position: SIMD3<Float>(0, 1.55, 0),
                rotation: VRIKQuaternion(eulerYXZ: 1.2, pitch: 0)
            )
        )
        solver60.solve(pose: &pose60, targets: neutralTarget, deltaTime: 1.0 / 60.0)
        solver120.solve(pose: &pose120, targets: neutralTarget, deltaTime: 1.0 / 120.0)

        for _ in 0..<60 {
            solver60.solve(pose: &pose60, targets: turnedTarget, deltaTime: 1.0 / 60.0)
        }
        for _ in 0..<120 {
            solver120.solve(pose: &pose120, targets: turnedTarget, deltaTime: 1.0 / 120.0)
        }

        #expect(abs(solver60.bodyYaw - solver120.bodyYaw) < 1e-4)
    }

    @Test func zeroHeadRotationWeightDoesNotRotateTorso() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        solver.configuration.locomotion.isEnabled = false
        let targets = VRIKTargets(
            head: VRIKTarget(
                position: SIMD3<Float>(0, 1.55, 0),
                rotation: VRIKQuaternion(eulerYXZ: 1.0, pitch: 0),
                rotationWeight: 0
            )
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        #expect(abs(solver.bodyYaw) < 1e-4)
        #expect(pose.modelRotation(of: .hips)!.angle < 1e-4)
    }

    @Test func hipsHeightClampsAboveFloor() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        let lowHead = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 0.5, 0))
        )

        solver.solve(pose: &pose, targets: lowHead, deltaTime: 1.0 / 60.0, floorY: 0.0)
        let hipsPos = pose.modelPosition(of: .hips)!
        #expect(hipsPos.y >= solver.configuration.minHipsHeight - 1e-4)
    }

    @Test func proceduralLocomotionAlternatesFeetWithVerticalArc() {
        var loco = VRIKLocomotionState(leftFootSpacing: 0.1, rightFootSpacing: -0.1, restFootYOffset: 0.05)
        let config = VRIKLocomotionConfiguration(
            isEnabled: true,
            stepDistance: 0.20,
            stepLength: 0.15,
            sideStepLength: 0.10,
            stepHeight: 0.12,
            stepSpeed: 5.0,
            footYOffset: nil
        )
        let forward = SIMD3<Float>(0, 0, 1)
        let right = SIMD3<Float>(1, 0, 0)

        _ = loco.update(bodyPosition: SIMD3<Float>(0, 0.9, 0), bodyForward: forward, bodyRight: right, floorY: 0, deltaTime: 0.016, configuration: config)
        #expect(!loco.leftFoot.isMoving)
        #expect(!loco.rightFoot.isMoving)

        let movedBody = SIMD3<Float>(0, 0.9, 0.35)
        let midStep = loco.update(bodyPosition: movedBody, bodyForward: forward, bodyRight: right, floorY: 0, deltaTime: 0.10, configuration: config)
        #expect(loco.leftFoot.isMoving != loco.rightFoot.isMoving)
        let liftedY = loco.leftFoot.isMoving ? midStep.left.y : midStep.right.y
        #expect(liftedY > loco.restFootYOffset + 0.04)

        for _ in 0..<40 {
            _ = loco.update(bodyPosition: movedBody, bodyForward: forward, bodyRight: right, floorY: 0, deltaTime: 0.05, configuration: config)
        }
        #expect(!loco.leftFoot.isMoving)
        #expect(!loco.rightFoot.isMoving)
        #expect(loco.leftFoot.currentPosition.z > 0.30)
        #expect(loco.rightFoot.currentPosition.z > 0.30)
    }

    @Test func targetAppliesTrackingOffsetsInOrientationFrame() {
        let rot90Y = VRIKQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        let target = VRIKTarget(
            position: SIMD3<Float>(1, 2, 3),
            rotation: rot90Y,
            trackingPositionOffset: SIMD3<Float>(0, 0, 0.1)
        )
        let resolved = target.resolvedPosition
        #expect(abs(resolved.x - 1.1) < 1e-4)
        #expect(abs(resolved.y - 2.0) < 1e-4)
        #expect(abs(resolved.z - 3.0) < 1e-4)
    }

    @Test func jointMatcherRecognizesVRMAndMixamoConventions() {
        let vrmNames = [
            "J_Bip_C_Hips", "J_Bip_C_Spine", "J_Bip_C_Chest", "J_Bip_C_Neck", "J_Bip_C_Head",
            "J_Bip_L_Shoulder", "J_Bip_L_UpperArm", "J_Bip_L_LowerArm", "J_Bip_L_Hand",
            "J_Bip_R_Shoulder", "J_Bip_R_UpperArm", "J_Bip_R_LowerArm", "J_Bip_R_Hand",
            "J_Bip_L_UpperLeg", "J_Bip_L_LowerLeg", "J_Bip_L_Foot",
            "J_Bip_R_UpperLeg", "J_Bip_R_LowerLeg", "J_Bip_R_Foot",
            "J_Adj_L_FaceEye", "J_Sec_Hair1_01", "J_Bip_L_Index1",
        ]
        let vrmMatch = VRIKJointMatcher.match(jointNames: vrmNames)
        #expect(vrmMatch[.hips] == 0)
        #expect(vrmMatch[.head] == 4)
        #expect(vrmMatch[.leftHand] == 8)
        #expect(vrmMatch[.rightFoot] == 18)
        #expect(vrmMatch.values.contains(19) == false)
        #expect(vrmMatch.values.contains(20) == false)
        #expect(vrmMatch.values.contains(21) == false)

        let mixamoNames = [
            "mixamorig:Hips", "mixamorig:Spine", "mixamorig:Spine1", "mixamorig:Spine2",
            "mixamorig:Neck", "mixamorig:Head",
            "mixamorig:LeftArm", "mixamorig:LeftForeArm", "mixamorig:LeftHand",
            "mixamorig:RightUpLeg", "mixamorig:RightLeg", "mixamorig:RightFoot",
        ]
        let mixamoMatch = VRIKJointMatcher.match(jointNames: mixamoNames)
        #expect(mixamoMatch[.hips] == 0)
        #expect(mixamoMatch[.chest] == 2)
        #expect(mixamoMatch[.upperChest] == 3)
        #expect(mixamoMatch[.leftUpperArm] == 6)
        #expect(mixamoMatch[.leftLowerArm] == 7)
        #expect(mixamoMatch[.rightUpperLeg] == 9)
        #expect(mixamoMatch[.rightLowerLeg] == 10)
        #expect(mixamoMatch[.rightFoot] == 11)
    }

    @Test func headYawDeadzoneKeepsTorsoStillForSmallGlances() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        // 15 deg glance (within default 25 deg cervical deadzone) -> bodyYaw stays 0
        let smallGlance = VRIKTargets(
            head: VRIKTarget(
                position: SIMD3<Float>(0, 1.55, 0),
                rotation: VRIKQuaternion(eulerYXZ: 0.26, pitch: 0, roll: 0)
            )
        )
        solver.solve(pose: &pose, targets: smallGlance, deltaTime: 1.0 / 60.0)
        #expect(abs(solver.bodyYaw) < 1e-4)

        // 60 deg turn (exceeds 25 deg deadzone) -> torso begins turning toward target
        let largeTurn = VRIKTargets(
            head: VRIKTarget(
                position: SIMD3<Float>(0, 1.55, 0),
                rotation: VRIKQuaternion(eulerYXZ: 1.05, pitch: 0, roll: 0)
            )
        )
        for _ in 0..<10 {
            solver.solve(pose: &pose, targets: largeTurn, deltaTime: 1.0 / 60.0)
        }
        #expect(solver.bodyYaw > 0.25)
    }

    @Test func scapulohumeralSettingPhaseKeepsShoulderNeutralBelow30Degrees() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        // Hand target ~12 deg from rest arm line (inside 30 deg setting phase) -> shoulder remains neutral
        let mildTarget = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(position: SIMD3<Float>(0.65, 1.48, 0.08))
        )
        solver.solve(pose: &pose, targets: mildTarget, deltaTime: 1.0 / 60.0)
        let shoulderMild = pose.localTransforms[pose.nodeIndex(for: .leftShoulder)!].rotation
        #expect(shoulderMild.angle < 1e-4)

        // Overhead reach (>60 deg from rest arm line) -> shoulder elevates within physiological clamp
        let overheadTarget = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(position: SIMD3<Float>(0.20, 1.95, 0.15))
        )
        solver.solve(pose: &pose, targets: overheadTarget, deltaTime: 1.0 / 60.0)
        let shoulderOverhead = pose.localTransforms[pose.nodeIndex(for: .leftShoulder)!].rotation
        #expect(shoulderOverhead.angle > 0.05)
        #expect(shoulderOverhead.angle <= solver.configuration.maxShoulderAngle + 1e-3)
    }

    @Test func proceduralFootTargetsKeepFeetLevelDuringCrouch() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        let crouchTargets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.15, 0.05))
        )
        for _ in 0..<10 {
            solver.solve(pose: &pose, targets: crouchTargets, deltaTime: 1.0 / 60.0)
        }

        // Feet should remain level with the floor (aligned to bodyYaw = 0) instead of inheriting lower-leg pitch.
        let leftFootRot = pose.modelRotation(of: .leftFoot)!
        let rightFootRot = pose.modelRotation(of: .rightFoot)!
        let leftUp = leftFootRot.act(SIMD3<Float>(0, 1, 0))
        let rightUp = rightFootRot.act(SIMD3<Float>(0, 1, 0))
        #expect(leftUp.y > 0.99)
        #expect(rightUp.y > 0.99)
    }

    @Test func shoulderAttenuatesDownwardPullWhenArmHangsAtSide() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        let relaxedTargets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(position: SIMD3<Float>(0.22, 0.80, 0.04))
        )
        solver.solve(pose: &pose, targets: relaxedTargets, deltaTime: 1.0 / 60.0)
        let relaxedAngle = pose.localTransforms[pose.nodeIndex(for: .leftShoulder)!].rotation.angle

        let overheadTargets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(position: SIMD3<Float>(0.22, 1.95, 0.12))
        )
        solver.solve(pose: &pose, targets: overheadTargets, deltaTime: 1.0 / 60.0)
        let overheadAngle = pose.localTransforms[pose.nodeIndex(for: .leftShoulder)!].rotation.angle

        #expect(relaxedAngle < overheadAngle)
    }

    @Test func closeRangeForwardHandPrefersElbowFlexionOverShoulderProtraction() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        // Hand brought close in front of the chest: well within elbow reach,
        // so the clavicle should barely protract compared to an extended overhead reach.
        let closeForwardTargets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(position: SIMD3<Float>(0.16, 1.26, 0.28))
        )
        solver.solve(pose: &pose, targets: closeForwardTargets, deltaTime: 1.0 / 60.0)
        let closeShoulderAngle = pose.localTransforms[pose.nodeIndex(for: .leftShoulder)!].rotation.angle
        let solvedHand = pose.modelPosition(of: .leftHand)!
        #expect(vrikLength(solvedHand - SIMD3<Float>(0.16, 1.26, 0.28)) < 0.015)
        #expect(closeShoulderAngle < 0.05)
    }

    @Test func elbowDropsNaturallyForForwardSelfiePose() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        let selfieTargets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            rightHand: VRIKTarget(position: SIMD3<Float>(-0.26, 1.58, 0.42))
        )
        solver.solve(pose: &pose, targets: selfieTargets, deltaTime: 1.0 / 60.0)

        let elbow = pose.modelPosition(of: .rightLowerArm)!
        let hand = pose.modelPosition(of: .rightHand)!
        // Forearm angles upward toward the phone; elbow stays naturally below the hand.
        #expect(elbow.y < hand.y - 0.08)
    }

    @Test func wristSwingClampsExtremeHandRotation() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()
        solver.configuration.maxWristSwingAngle = 1.0 // ~57 deg

        // Arm extended straight along +X; request a 135-deg wrist bend around +Z.
        let extremeRot = VRIKQuaternion(angle: 2.35, axis: SIMD3<Float>(0, 0, 1))
        let targets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0)),
            leftHand: VRIKTarget(
                position: pose.restModelPosition(of: .leftHand)!,
                rotation: extremeRot
            )
        )
        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        let lowerRot = pose.modelRotation(of: .leftLowerArm)!
        let handRot = pose.modelRotation(of: .leftHand)!
        let relative = (handRot * lowerRot.inverse).normalized
        let forearmAxis = vrikNormalize(pose.modelPosition(of: .leftHand)! - pose.modelPosition(of: .leftLowerArm)!)
        let (swing, _) = relative.swingTwist(around: forearmAxis)
        #expect(swing.angle <= solver.configuration.maxWristSwingAngle + 0.05)
    }
}

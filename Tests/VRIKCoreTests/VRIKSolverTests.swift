import Foundation
import Testing
import VRIKCore

@Suite("VRIKSolver, Locomotion & JointMatcher Tests")
struct VRIKSolverTests {
    /// Builds a clean T-pose humanoid skeleton (~1.6m tall, right-handed +Y up, +Z forward).
    private func makeHumanoidPose() -> VRIKSkeletonPose {
        // Indices:
        // 0: hips, 1: spine, 2: chest, 3: neck, 4: head
        // 5: leftShoulder, 6: leftUpperArm, 7: leftLowerArm, 8: leftHand
        // 9: rightShoulder, 10: rightUpperArm, 11: rightLowerArm, 12: rightHand
        // 13: leftUpperLeg, 14: leftLowerLeg, 15: leftFoot
        // 16: rightUpperLeg, 17: rightLowerLeg, 18: rightFoot
        let rest: [VRIKTransform] = [
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.90, 0.00)),  // 0 hips
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.15, 0.00)),  // 1 spine
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.25, 0.00)),  // 2 chest
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.15, 0.00)),  // 3 neck
            VRIKTransform(translation: SIMD3<Float>(0.00, 0.10, 0.00)),  // 4 head (y = 1.55)
            VRIKTransform(translation: SIMD3<Float>(-0.08, 0.12, 0.00)), // 5 leftShoulder
            VRIKTransform(translation: SIMD3<Float>(-0.10, 0.00, 0.00)), // 6 leftUpperArm
            VRIKTransform(translation: SIMD3<Float>(-0.28, 0.00, 0.00)), // 7 leftLowerArm
            VRIKTransform(translation: SIMD3<Float>(-0.26, 0.00, 0.00)), // 8 leftHand
            VRIKTransform(translation: SIMD3<Float>(0.08, 0.12, 0.00)),  // 9 rightShoulder
            VRIKTransform(translation: SIMD3<Float>(0.10, 0.00, 0.00)),  // 10 rightUpperArm
            VRIKTransform(translation: SIMD3<Float>(0.28, 0.00, 0.00)),  // 11 rightLowerArm
            VRIKTransform(translation: SIMD3<Float>(0.26, 0.00, 0.00)),  // 12 rightHand
            VRIKTransform(translation: SIMD3<Float>(-0.10, -0.05, 0.00)), // 13 leftUpperLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)),  // 14 leftLowerLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)),  // 15 leftFoot (y = 0.05)
            VRIKTransform(translation: SIMD3<Float>(0.10, -0.05, 0.00)),  // 16 rightUpperLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)),  // 17 rightLowerLeg
            VRIKTransform(translation: SIMD3<Float>(0.00, -0.40, 0.00)),  // 18 rightFoot (y = 0.05)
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

    @Test func fullBodyThreePointTrackingReachesHandTargetsWithoutDrift() {
        var pose = makeHumanoidPose()
        var solver = VRIKSolver()

        let leftTargetPos = SIMD3<Float>(-0.28, 1.25, 0.30)
        let rightTargetPos = SIMD3<Float>(0.28, 1.32, 0.28)
        let targets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0.0, 1.55, 0.0), rotation: .identity),
            leftHand: VRIKTarget(position: leftTargetPos),
            rightHand: VRIKTarget(position: rightTargetPos)
        )

        // Run multiple frames to verify determinism and zero cross-frame drift
        for _ in 0..<10 {
            solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)
        }

        let solvedLeft = pose.modelPosition(of: .leftHand)!
        let solvedRight = pose.modelPosition(of: .rightHand)!
        #expect(vrikLength(solvedLeft - leftTargetPos) < 0.01)
        #expect(vrikLength(solvedRight - rightTargetPos) < 0.01)
    }

    @Test func headOrientationDistributesAcrossSpineAndSmoothsBodyYaw() {
        var pose = makeHumanoidPose()
        var config = VRIKConfiguration()
        config.turnSmoothness = 0.25
        config.spineRotationWeight = 0.5
        var solver = VRIKSolver(configuration: config)

        let headRot = VRIKQuaternion(eulerYXZ: 0.6, pitch: 0.25, roll: 0.0)
        let targets = VRIKTargets(
            head: VRIKTarget(position: SIMD3<Float>(0, 1.55, 0), rotation: headRot)
        )

        solver.solve(pose: &pose, targets: targets, deltaTime: 1.0 / 60.0)

        // Spine should have picked up part of the pitch rotation
        let spineLocal = pose.localTransforms[pose.nodeIndex(for: .spine)!].rotation
        #expect(abs(spineLocal.x) > 0.01 || abs(spineLocal.y) > 0.01)

        // Final head model rotation should closely match headRot * restHeadRot
        let solvedHeadRot = pose.modelRotation(of: .head)!
        let forward = solvedHeadRot.act(SIMD3<Float>(0, 0, 1))
        let expectedForward = headRot.act(SIMD3<Float>(0, 0, 1))
        #expect(vrikDot(forward, expectedForward) > 0.99)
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
        var loco = VRIKLocomotionState(leftFootSpacing: -0.1, rightFootSpacing: 0.1)
        let config = VRIKLocomotionConfiguration(
            isEnabled: true,
            stepDistance: 0.20,
            stepLength: 0.15,
            sideStepLength: 0.10,
            stepHeight: 0.12,
            stepSpeed: 5.0,
            footYOffset: 0.05
        )
        let forward = SIMD3<Float>(0, 0, 1)
        let right = SIMD3<Float>(1, 0, 0)

        // Initialize planted at origin
        _ = loco.update(bodyPosition: SIMD3<Float>(0, 0.9, 0), bodyForward: forward, bodyRight: right, floorY: 0, deltaTime: 0.016, configuration: config)
        #expect(!loco.leftFoot.isMoving)
        #expect(!loco.rightFoot.isMoving)

        // Move body forward past stepDistance -> only ONE foot should start moving
        let movedBody = SIMD3<Float>(0, 0.9, 0.35)
        let midStep = loco.update(bodyPosition: movedBody, bodyForward: forward, bodyRight: right, floorY: 0, deltaTime: 0.10, configuration: config)
        #expect(loco.leftFoot.isMoving != loco.rightFoot.isMoving)
        // Moving foot should be lifted above footYOffset
        let liftedY = loco.leftFoot.isMoving ? midStep.left.y : midStep.right.y
        #expect(liftedY > config.footYOffset + 0.04)

        // Step forward until both feet finish catching up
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
        // +Z offset rotated +90 deg around +Y becomes +X offset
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
        // Auxiliary bones must not pollute humanoid mappings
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
}

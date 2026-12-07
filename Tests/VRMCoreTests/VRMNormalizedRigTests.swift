import Foundation
import Testing
@testable import VRMCore

@Suite("VRMNormalizedRig Retargeting Tests")
struct VRMNormalizedRigTests {
    @Test func normalizedRigRetargetsWorldAxisRotationRegardlessOfBindPoseBoneRoll() {
        // Model where Hips is at (0, 1.0, 0) with identity rot,
        // and LeftUpperArm has a bizarre 90-deg Z bind-pose roll (common in Blender/Maya exports!)
        let weirdBindRoll = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1.0, 0), rotation: .identity),
                VRMTransform(translation: SIMD3<Float>(0.2, 0.4, 0), rotation: weirdBindRoll),
                VRMTransform(translation: SIMD3<Float>(0, -0.3, 0), rotation: .identity), // child along bone's local -Y (which is +X in world!)
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let humanoid = VRMHumanoid(humanBones: [
            .hips: 0,
            .leftUpperArm: 1,
            .leftLowerArm: 2,
        ])

        var rig = VRMNormalizedRig(humanoid: humanoid, restGraph: graph)

        // Rest check: identity normalized rotation preserves exact rest pose
        rig.apply(to: &graph)
        #expect(abs(graph.worldPosition(of: 2).x - 0.5) < 1e-4)
        #expect(abs(graph.worldPosition(of: 2).y - 1.4) < 1e-4)

        // Now apply a Normalized +90 deg rotation around Model-Space +Z to leftUpperArm
        // In Model Space, arm pointing along +X rotated +90 deg around +Z must point straight UP (+Y)!
        rig.setNormalizedRotation(VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1)), for: .leftUpperArm)
        rig.apply(to: &graph)

        let elbowPos = graph.worldPosition(of: 2)
        // Shoulder at (0.2, 1.4, 0), arm length 0.3 pointing +Y -> elbow at (0.2, 1.7, 0)
        #expect(abs(elbowPos.x - 0.2) < 1e-4)
        #expect(abs(elbowPos.y - 1.7) < 1e-4)
        #expect(abs(elbowPos.z - 0.0) < 1e-4)
    }

    @Test func normalizedRigScalesHipsTranslationByModelHeightRatio() {
        // Model with hips at y = 0.5 (half-height chibi avatar)
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 0.5, 0)),
            ],
            parents: [nil],
            children: [[]]
        )
        let humanoid = VRMHumanoid(humanBones: [.hips: 0])
        var rig = VRMNormalizedRig(humanoid: humanoid, restGraph: graph)

        // Source animation has hipsHeight = 1.0 and jumps up by +0.4m
        rig.setNormalizedHipsTranslationDelta(SIMD3<Float>(0, 0.4, 0), sourceHipsHeight: 1.0)
        rig.apply(to: &graph)

        // Chibi avatar (height 0.5) jumps by +0.2m -> y = 0.7
        #expect(abs(graph.worldPosition(of: 0).y - 0.7) < 1e-4)
    }
}

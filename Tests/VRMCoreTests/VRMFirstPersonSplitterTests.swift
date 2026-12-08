import Foundation
import Testing
@testable import VRMCore

@Suite("VRMFirstPersonSplitter Tests")
struct VRMFirstPersonSplitterTests {
    @Test func splitsTrianglesIntoHeadAndBodyBasedOnHeadDescendantSkinWeights() {
        // Hierarchy: 0 (Hips) -> 1 (Spine) -> 2 (Head) -> 3 (HairBone)
        let graph = VRMNodeGraph(
            restTransforms: Array(repeating: .identity, count: 4),
            parents: [nil, 0, 1, 2],
            children: [[1], [2], [3], []]
        )
        let headNodes = VRMFirstPersonSplitter.collectHeadDescendantNodes(headNode: 2, graph: graph)
        #expect(headNodes == Set([2, 3]))

        // Skin joints: [0: Hips, 1: Spine, 2: Head, 3: HairBone]
        let skinJoints = [0, 1, 2, 3]
        // 6 vertices forming 2 triangles:
        // Triangle 0 (v0, v1, v2): weighted to Spine (joint 1) -> body
        // Triangle 1 (v3, v4, v5): v4 weighted 0.2 to HairBone (joint 3, descendant of Head) -> head
        let joints: [SIMD4<UInt16>] = [
            SIMD4(1, 0, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(1, 0, 0, 0),
            SIMD4(1, 0, 0, 0), SIMD4(1, 3, 0, 0), SIMD4(1, 0, 0, 0),
        ]
        let weights: [SIMD4<Float>] = [
            SIMD4(1, 0, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(1, 0, 0, 0),
            SIMD4(1, 0, 0, 0), SIMD4(0.8, 0.2, 0, 0), SIMD4(1, 0, 0, 0),
        ]
        let indices: [UInt32] = [0, 1, 2, 3, 4, 5]

        let split = VRMFirstPersonSplitter.splitTriangles(
            indices: indices,
            jointIndices: joints,
            jointWeights: weights,
            skinJoints: skinJoints,
            headDescendantNodes: headNodes
        )

        #expect(split.bodyIndices == [0, 1, 2])
        #expect(split.headIndices == [3, 4, 5])
        #expect(split.needsSplit == true)
    }

    @Test func splitsTrianglesUsingSecondary8BoneInfluences() {
        let skinJoints = [0, 1, 2] // node 2 is head
        let headNodes: Set<Int> = [2]
        let j0: [SIMD4<UInt16>] = [SIMD4(0, 0, 0, 0), SIMD4(0, 0, 0, 0), SIMD4(0, 0, 0, 0)]
        let w0: [SIMD4<Float>] = [SIMD4(0.8, 0, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(1, 0, 0, 0)]
        let j1: [SIMD4<UInt16>] = [SIMD4(2, 0, 0, 0), SIMD4(0, 0, 0, 0), SIMD4(0, 0, 0, 0)]
        let w1: [SIMD4<Float>] = [SIMD4(0.2, 0, 0, 0), SIMD4(0, 0, 0, 0), SIMD4(0, 0, 0, 0)]

        let split = VRMFirstPersonSplitter.splitTriangles(
            indices: [0, 1, 2],
            jointIndices: j0,
            jointWeights: w0,
            secondaryJointIndices: j1,
            secondaryJointWeights: w1,
            skinJoints: skinJoints,
            headDescendantNodes: headNodes
        )
        #expect(split.bodyIndices.isEmpty)
        #expect(split.headIndices == [0, 1, 2])
    }

    @Test func effectiveFirstPersonTypeDefaultsUnannotatedMeshesToAuto() {
        let fp = VRMFirstPerson(meshAnnotations: [
            VRMFirstPersonAnnotation(node: 1, type: .both),
            VRMFirstPersonAnnotation(node: 2, type: .firstPersonOnly),
            VRMFirstPersonAnnotation(node: 3, type: .thirdPersonOnly),
        ])

        #expect(fp.effectiveType(for: 1) == .both)
        #expect(fp.effectiveType(for: 2) == .firstPersonOnly)
        #expect(fp.effectiveType(for: 3) == .thirdPersonOnly)
        #expect(fp.effectiveType(for: 99) == .auto)
        #expect(VRMFirstPerson.empty.effectiveType(for: 0) == .auto)
    }
}

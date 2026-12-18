import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Skinning Relative Transform & External Bone Edits Tests")
struct VRMSkinningAndExternalPoseTests {

    @Test("VRMNodeGraph.relativeTransform handles direct parents, roots, and skipped non-joint intermediate nodes")
    func testRelativeTransformAcrossIntermediateNode() {
        // Hierarchy: 0 (root joint) -> 1 (non-joint intermediate) -> 2 (child joint)
        let rot90Y = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        let rest: [VRMTransform] = [
            VRMTransform(translation: SIMD3<Float>(1, 0, 0), rotation: .identity, scale: SIMD3<Float>(1, 1, 1)),
            VRMTransform(translation: SIMD3<Float>(0, 2, 0), rotation: rot90Y, scale: SIMD3<Float>(1, 1, 1)),
            VRMTransform(translation: SIMD3<Float>(0, 0, 3), rotation: .identity, scale: SIMD3<Float>(1, 1, 1)),
        ]
        let graph = VRMNodeGraph(
            restTransforms: rest,
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )

        // Root joint (relativeTo: nil) -> model space
        let rootRel = graph.relativeTransform(of: 0, relativeTo: nil)
        #expect(abs(rootRel.translation.x - 1) < 1e-4)

        // Direct child (1 relative to 0) -> local transform of 1
        let directRel = graph.relativeTransform(of: 1, relativeTo: 0)
        #expect(abs(directRel.translation.y - 2) < 1e-4)

        // Skipped intermediate node (2 relative to 0):
        // Node 1 rotates +Z (0, 0, 3) by +90 deg around Y -> (+3, 0, 0), plus (0, 2, 0) = (3, 2, 0)
        let skippedRel = graph.relativeTransform(of: 2, relativeTo: 0)
        #expect(abs(skippedRel.translation.x - 3) < 1e-4)
        #expect(abs(skippedRel.translation.y - 2) < 1e-4)
        #expect(abs(skippedRel.translation.z - 0) < 1e-4)
        let dot = abs(
            skippedRel.rotation.x * rot90Y.x +
            skippedRel.rotation.y * rot90Y.y +
            skippedRel.rotation.z * rot90Y.z +
            skippedRel.rotation.w * rot90Y.w
        )
        #expect(dot > 0.999)
    }

    @Test("VRMUpdatePipeline preserves external bone edits and propagates them to constraints without accumulating on protected nodes")
    func testExternalBoneTransformsAndProtection() throws {
        // Nodes: 0 (hips) -> 1 (source arm) -> 2 (constraint destination twist)
        let gltfJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "nodes": [
                ["name": "hips", "children": [1]],
                ["name": "upperArm", "translation": [0, 1, 0], "children": [2]],
                ["name": "twistBone", "translation": [0, 0.5, 0]],
            ],
        ]
        let gltf = try GLTFDocument.decode(from: try JSONSerialization.data(withJSONObject: gltfJSON))
        let doc = VRMDocument(
            version: .vrm1(specVersion: "1.0"),
            gltf: gltf,
            binaryChunk: nil,
            requiresVRM0CoordinateConversion: false,
            meta: VRMMeta(name: "ExternalEditTest"),
            humanoid: VRMHumanoid(humanBones: [.hips: 0, .leftUpperArm: 1]),
            expressions: [:],
            lookAt: .default,
            firstPerson: .empty,
            springBone: .empty,
            materials: [],
            nodeConstraints: [
                VRMNodeConstraint(destinationNode: 2, kind: .rotation(source: 1, weight: 0.5)),
            ]
        )

        var pipeline = try VRMUpdatePipeline(document: doc)

        let extRot = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        let expectedHalf = VRMQuaternion(angle: .pi / 4, axis: SIMD3<Float>(0, 0, 1))

        // Simulate 3 frames where caller feeds back current localTransforms (including constraint destination node 2)
        var feedback: [Int: VRMTransform] = [
            1: VRMTransform(translation: SIMD3<Float>(0, 1, 0), rotation: extRot, scale: SIMD3<Float>(1, 1, 1)),
        ]
        for _ in 0..<3 {
            pipeline.update(deltaTime: 1.0 / 60.0, externalLocalTransforms: feedback)
            // Feed back all current local transforms, simulating reading RealityKit Entity.transform each frame
            for idx in 0..<pipeline.nodeGraph.nodeCount {
                feedback[idx] = pipeline.nodeGraph.localTransforms[idx]
            }
        }

        // Source bone (1) retains external rotation
        let srcRot = pipeline.nodeGraph.localTransforms[1].rotation
        let srcDot = abs(srcRot.x * extRot.x + srcRot.y * extRot.y + srcRot.z * extRot.z + srcRot.w * extRot.w)
        #expect(srcDot > 0.999)

        // Constraint destination (2) stays at 0.5x rotation (pi/4) rather than accumulating across frames!
        let dstRot = pipeline.nodeGraph.localTransforms[2].rotation
        let dstDot = abs(dstRot.x * expectedHalf.x + dstRot.y * expectedHalf.y + dstRot.z * expectedHalf.z + dstRot.w * expectedHalf.w)
        #expect(dstDot > 0.999)
    }

    @Test("VRMUpdatePipeline preserves externally tracked hips translation without normalized hips motion")
    func testExternalHipsTranslationSurvivesEmptyNormalizedPose() throws {
        let gltfJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "nodes": [
                ["name": "hips", "translation": [0, 0.9, 0], "children": [1]],
                ["name": "head", "translation": [0, 1.0, 0]],
            ],
        ]
        let gltf = try GLTFDocument.decode(from: try JSONSerialization.data(withJSONObject: gltfJSON))
        let doc = VRMDocument(
            version: .vrm1(specVersion: "1.0"),
            gltf: gltf,
            binaryChunk: nil,
            requiresVRM0CoordinateConversion: false,
            meta: VRMMeta(name: "ExternalHipsTranslationTest"),
            humanoid: VRMHumanoid(humanBones: [.hips: 0, .head: 1]),
            expressions: [:],
            lookAt: .default,
            firstPerson: .empty,
            springBone: .empty,
            materials: [],
            nodeConstraints: []
        )

        var pipeline = try VRMUpdatePipeline(document: doc)
        let externallyTrackedHips = SIMD3<Float>(0.25, 1.05, -0.12)
        let externalTransforms: [(nodeIndex: Int, transform: VRMTransform)] = [
            (0, VRMTransform(translation: externallyTrackedHips)),
        ]

        pipeline.update(deltaTime: 0, externalLocalTransforms: externalTransforms)

        let resultingHips = pipeline.nodeGraph.localTransforms[0].translation
        #expect(vrmLength(resultingHips - externallyTrackedHips) < 1e-5)
        let resultingHead = pipeline.nodeGraph.modelMatrices[1].transformPoint(.zero)
        #expect(vrmLength(resultingHead - (externallyTrackedHips + SIMD3<Float>(0, 1, 0))) < 1e-5)
    }

    @Test("VRMUpdatePipeline array-based externalLocalTransforms overload matches dictionary behavior and protects constraint nodes")
    func testArrayBufferExternalBoneTransforms() throws {
        let gltfJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "nodes": [
                ["name": "hips", "children": [1]],
                ["name": "upperArm", "translation": [0, 1, 0], "children": [2]],
                ["name": "twistBone", "translation": [0, 0.5, 0]],
            ],
        ]
        let gltf = try GLTFDocument.decode(from: try JSONSerialization.data(withJSONObject: gltfJSON))
        let doc = VRMDocument(
            version: .vrm1(specVersion: "1.0"),
            gltf: gltf,
            binaryChunk: nil,
            requiresVRM0CoordinateConversion: false,
            meta: VRMMeta(name: "ExternalBufferTest"),
            humanoid: VRMHumanoid(humanBones: [.hips: 0, .leftUpperArm: 1]),
            expressions: [:],
            lookAt: .default,
            firstPerson: .empty,
            springBone: .empty,
            materials: [],
            nodeConstraints: [
                VRMNodeConstraint(destinationNode: 2, kind: .rotation(source: 1, weight: 0.5)),
            ]
        )

        var pipeline = try VRMUpdatePipeline(document: doc)
        #expect(pipeline.protectedRuntimeNodes.contains(2))
        #expect(!pipeline.protectedRuntimeNodes.contains(1))

        let extRot = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        let expectedHalf = VRMQuaternion(angle: .pi / 4, axis: SIMD3<Float>(0, 0, 1))
        var buffer: [(nodeIndex: Int, transform: VRMTransform)] = []
        buffer.reserveCapacity(pipeline.nodeGraph.nodeCount)

        for frameIdx in 0..<3 {
            buffer.removeAll(keepingCapacity: true)
            if frameIdx == 0 {
                buffer.append((1, VRMTransform(translation: SIMD3<Float>(0, 1, 0), rotation: extRot, scale: SIMD3<Float>(1, 1, 1))))
            } else {
                for idx in 0..<pipeline.nodeGraph.nodeCount {
                    buffer.append((idx, pipeline.nodeGraph.localTransforms[idx]))
                }
            }
            pipeline.update(deltaTime: 1.0 / 60.0, externalLocalTransforms: buffer)
        }

        let srcRot = pipeline.nodeGraph.localTransforms[1].rotation
        let srcDot = abs(srcRot.x * extRot.x + srcRot.y * extRot.y + srcRot.z * extRot.z + srcRot.w * extRot.w)
        #expect(srcDot > 0.999)

        let dstRot = pipeline.nodeGraph.localTransforms[2].rotation
        let dstDot = abs(dstRot.x * expectedHalf.x + dstRot.y * expectedHalf.y + dstRot.z * expectedHalf.z + dstRot.w * expectedHalf.w)
        #expect(dstDot > 0.999)
    }
}

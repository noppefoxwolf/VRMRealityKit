#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import Testing
@testable import VRMCore
@testable import VRMGLTF
@testable import VRMRealityKit

@Suite("VRMMeshBuilder Primitive Merging & Vertex Compaction")
struct VRMMeshBuilderOptimizationTests {
    private static func makeSharedBufferVRMDocument() throws -> VRMDocument {
        // 6 vertices in a shared POSITION buffer, plus a morph target delta buffer of 6 vec3s.
        let positions: [SIMD3<Float>] = [
            SIMD3<Float>(0, 0, 0), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), // tri 0 (mat 0)
            SIMD3<Float>(2, 0, 0), SIMD3<Float>(3, 0, 0), SIMD3<Float>(2, 1, 0), // tri 1 (mat 0) & tri 2 (mat 1)
        ]
        let morphDeltas: [SIMD3<Float>] = [
            SIMD3<Float>(0, 0.1, 0), SIMD3<Float>(0, 0.2, 0), SIMD3<Float>(0, 0.3, 0),
            SIMD3<Float>(0, 0.4, 0), SIMD3<Float>(0, 0.5, 0), SIMD3<Float>(0, 0.6, 0),
        ]
        let idxPrim0: [UInt16] = [0, 1, 2]
        let idxPrim1: [UInt16] = [0, 2, 1] // same material 0, same shared vertex buffer
        let idxPrim2: [UInt16] = [3, 4, 5] // different material 1, same shared vertex buffer

        var bin = Data()
        func appendFloats(_ vecs: [SIMD3<Float>]) -> (offset: Int, length: Int) {
            let offset = bin.count
            for v in vecs {
                var x = v.x.bitPattern.littleEndian
                var y = v.y.bitPattern.littleEndian
                var z = v.z.bitPattern.littleEndian
                bin.append(Data(bytes: &x, count: 4))
                bin.append(Data(bytes: &y, count: 4))
                bin.append(Data(bytes: &z, count: 4))
            }
            return (offset, bin.count - offset)
        }
        func appendUInt16s(_ vals: [UInt16]) -> (offset: Int, length: Int) {
            while bin.count % 4 != 0 { bin.append(0) }
            let offset = bin.count
            for v in vals {
                var le = v.littleEndian
                bin.append(Data(bytes: &le, count: 2))
            }
            return (offset, bin.count - offset)
        }

        let posRange = appendFloats(positions)
        let morphRange = appendFloats(morphDeltas)
        let idx0Range = appendUInt16s(idxPrim0)
        let idx1Range = appendUInt16s(idxPrim1)
        let idx2Range = appendUInt16s(idxPrim2)
        while bin.count % 4 != 0 { bin.append(0) }

        let gltfJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "buffers": [["byteLength": bin.count]],
            "bufferViews": [
                ["buffer": 0, "byteOffset": posRange.offset, "byteLength": posRange.length],
                ["buffer": 0, "byteOffset": morphRange.offset, "byteLength": morphRange.length],
                ["buffer": 0, "byteOffset": idx0Range.offset, "byteLength": idx0Range.length],
                ["buffer": 0, "byteOffset": idx1Range.offset, "byteLength": idx1Range.length],
                ["buffer": 0, "byteOffset": idx2Range.offset, "byteLength": idx2Range.length],
            ],
            "accessors": [
                ["bufferView": 0, "componentType": 5126, "count": 6, "type": "VEC3"],
                ["bufferView": 1, "componentType": 5126, "count": 6, "type": "VEC3"],
                ["bufferView": 2, "componentType": 5123, "count": 3, "type": "SCALAR"],
                ["bufferView": 3, "componentType": 5123, "count": 3, "type": "SCALAR"],
                ["bufferView": 4, "componentType": 5123, "count": 3, "type": "SCALAR"],
            ],
            "materials": [
                ["name": "Mat0"],
                ["name": "Mat1"],
            ],
            "meshes": [[
                "name": "SharedMesh",
                "primitives": [
                    ["attributes": ["POSITION": 0], "indices": 2, "material": 0, "targets": [["POSITION": 1]]],
                    ["attributes": ["POSITION": 0], "indices": 3, "material": 0, "targets": [["POSITION": 1]]],
                    ["attributes": ["POSITION": 0], "indices": 4, "material": 1, "targets": [["POSITION": 1]]],
                ],
            ]],
            "nodes": [["name": "MeshNode", "mesh": 0]],
            "scenes": [["nodes": [0]]],
            "scene": 0,
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: gltfJSON)
        let gltfDoc = try JSONDecoder().decode(GLTFDocument.self, from: jsonData)
        return VRMDocument(
            version: .vrm1(specVersion: "1.0"),
            gltf: gltfDoc,
            binaryChunk: bin,
            requiresVRM0CoordinateConversion: false,
            meta: VRMMeta(name: "Test"),
            humanoid: VRMHumanoid(humanBones: [:]),
            expressions: [:],
            lookAt: VRMLookAt(),
            firstPerson: VRMFirstPerson(meshAnnotations: []),
            springBone: VRMSpringBone(colliders: [], colliderGroups: [], springs: []),
            materials: [
                .pbr(VRMStandardMaterial(name: "Mat0")),
                .pbr(VRMStandardMaterial(name: "Mat1")),
            ],
            nodeConstraints: []
        )
    }

    @Test("Merges compatible primitives and compacts shared vertex buffers")
    func mergesCompatiblePrimitivesAndCompactsVertices() throws {
        let document = try Self.makeSharedBufferVRMDocument()
        let meta = [
            VRMMaterialMeshMeta(renderOrderOffset: 0, hasOutline: false),
            VRMMaterialMeshMeta(renderOrderOffset: 0, hasOutline: false),
        ]

        let prepared = try VRMMeshBuilder.prepareMesh(
            meshIndex: 0,
            skinIndex: nil,
            document: document,
            materialMeta: meta
        )

        #expect(prepared.bodyBuckets.count == 1)
        let bucket = try #require(prepared.bodyBuckets.first)
        // 3 glTF primitives (mat 0, mat 0, mat 1) -> merged into 2 parts (mat 0, mat 1)
        #expect(bucket.materialIndices == [0, 1])

        let model = try #require(bucket.surfaceContents.models.first)
        let parts = Array(model.parts)
        #expect(parts.count == 2)

        // Part 0 (merged mat 0): uses only vertices 0, 1, 2 (3 vertices, 6 indices = 2 triangles)
        #expect(parts[0].positions.count == 3)
        #expect(parts[0].triangleIndices?.count == 6)

        // Part 1 (mat 1): uses only vertices 3, 4, 5 (3 vertices, 3 indices = 1 triangle)
        #expect(parts[1].positions.count == 3)
        #expect(parts[1].triangleIndices?.count == 3)

        // Ensure all remapped triangle indices are within each compacted part's vertex range
        for part in parts {
            let maxIdx = part.triangleIndices?.elements.max() ?? 0
            #expect(Int(maxIdx) < part.positions.count)
        }
    }
}
#endif

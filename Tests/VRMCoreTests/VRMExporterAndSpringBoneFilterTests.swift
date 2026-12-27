import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRM 0.x Re-Baking, Legacy Unlit Migration & SpringBone Filtering Tests")
struct VRMExporterAndSpringBoneFilterTests {

    @Test("VRMExporter.exportVRM1 re-bakes VRM 0.x node transforms, vertices, normals, and IBMs to VRM 1.0 (+Z)")
    func testVRM0BinaryRebakeOnExport() async throws {
        // Build a minimal VRM 0.x GLB with 1 triangle (POS + NORM), 1 IBM, and 1 node translation (1, 2, 3)
        var bin = Data()
        func appendFloats(_ values: [Float]) {
            for v in values {
                var bits = v.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { bin.append(contentsOf: $0) }
            }
        }
        // Positions (3 * vec3 = 36 bytes, offset 0)
        appendFloats([1, 2, 3, -4, 5, 6, 0, 1, -2])
        // Normals (3 * vec3 = 36 bytes, offset 36)
        appendFloats([1, 0, 0, 0, 1, 0, 0, 0, 1])
        // IBM (1 * mat4 = 64 bytes, offset 72): translation (2, 3, 4)
        appendFloats([
            1, 0, 0, 0,
            0, 1, 0, 0,
            0, 0, 1, 0,
            2, 3, 4, 1,
        ])

        let json: [String: Any] = [
            "asset": ["version": "2.0"],
            "buffers": [["byteLength": bin.count]],
            "bufferViews": [
                ["buffer": 0, "byteOffset": 0, "byteLength": 36],
                ["buffer": 0, "byteOffset": 36, "byteLength": 36],
                ["buffer": 0, "byteOffset": 72, "byteLength": 64],
            ],
            "accessors": [
                ["bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-4, 1, -2], "max": [1, 5, 6]],
                ["bufferView": 1, "componentType": 5126, "count": 3, "type": "VEC3"],
                ["bufferView": 2, "componentType": 5126, "count": 1, "type": "MAT4"],
            ],
            "meshes": [
                [
                    "primitives": [
                        ["attributes": ["POSITION": 0, "NORMAL": 1]],
                    ],
                ],
            ],
            "skins": [
                ["joints": [0], "inverseBindMatrices": 2],
            ],
            "nodes": [
                ["name": "root", "mesh": 0, "skin": 0, "translation": [1.0, 2.0, 3.0]],
            ],
            "materials": [
                ["name": "unlit_zwrite"],
            ],
            "extensionsUsed": ["VRM"],
            "extensions": [
                "VRM": [
                    "specVersion": "0.0",
                    "meta": ["title": "Legacy0x", "author": "Tester"],
                    "humanoid": ["humanBones": [["bone": "hips", "node": 0]]],
                    "materialProperties": [
                        [
                            "name": "unlit_zwrite",
                            "shader": "VRM/UnlitTransparentZWrite",
                            "floatProperties": ["_Cutoff": 0.4, "_CullMode": 0],
                            "vectorProperties": ["_Color": [1, 0.5, 0.25, 0.8]],
                            "textureProperties": [:],
                            "keywordMap": [:],
                            "tagMap": [:],
                        ],
                    ],
                ],
            ],
        ]

        let glb0 = GLBWriter.write(json: try JSONSerialization.data(withJSONObject: json), binary: bin)
        let doc0 = try await VRMLoaderCore.load(data: glb0)
        #expect(doc0.requiresVRM0CoordinateConversion == true)

        // Verify VRM/UnlitTransparentZWrite migrated to .mtoon with transparentWithZWrite == true (per UniVRM)
        if case .mtoon(let mtoon) = doc0.materials.first {
            #expect(mtoon.alphaMode == .blend)
            #expect(mtoon.transparentWithZWrite == true)
            #expect(mtoon.doubleSided == true)
            #expect(abs(mtoon.baseColorFactor.w - 0.8) < 1e-4)
            #expect(abs(mtoon.emissiveFactor.y - VRMLoaderCore.sRGBToLinear(0.5)) < 1e-4)
        } else {
            Issue.record("Expected .mtoon material for VRM/UnlitTransparentZWrite")
        }

        // Export to VRM 1.0 and reload
        let glb1 = try VRMExporter.exportVRM1(document: doc0)
        let doc1 = try await VRMLoaderCore.load(data: glb1)
        #expect(doc1.requiresVRM0CoordinateConversion == false)

        // Node translation re-baked: (1, 2, 3) -> (-1, 2, -3)
        let t1 = doc1.gltf.nodes[0].translation ?? []
        #expect(t1.count == 3)
        #expect(abs(t1[0] - (-1)) < 1e-4)
        #expect(abs(t1[1] - 2) < 1e-4)
        #expect(abs(t1[2] - (-3)) < 1e-4)

        // Vertex positions re-baked: (1, 2, 3) -> (-1, 2, -3)
        let positions1 = try doc1.bufferReader.readVec3(accessorIndex: 0)
        #expect(abs(positions1[0].x - (-1)) < 1e-4)
        #expect(abs(positions1[0].y - 2) < 1e-4)
        #expect(abs(positions1[0].z - (-3)) < 1e-4)

        // Normals re-baked: (1, 0, 0) -> (-1, 0, 0), (0, 0, 1) -> (0, 0, -1)
        let normals1 = try doc1.bufferReader.readVec3(accessorIndex: 1)
        #expect(abs(normals1[0].x - (-1)) < 1e-4)
        #expect(abs(normals1[2].z - (-1)) < 1e-4)

        // IBM translation re-baked: (2, 3, 4) -> (-2, 3, -4)
        let ibms1 = try doc1.bufferReader.readMat4(accessorIndex: 2)
        #expect(abs(ibms1[0][12] - (-2)) < 1e-4)
        #expect(abs(ibms1[0][13] - 3) < 1e-4)
        #expect(abs(ibms1[0][14] - (-4)) < 1e-4)
    }

    @Test("External SpringBone colliders filter by spring name/index and reconstruct updates chains at runtime")
    func testSpringBoneExternalColliderFilteringAndReconstruct() {
        let allCollider = VRMExternalSpringBoneCollider(id: "all", shape: .sphere(offset: .zero, radius: 0.1))
        #expect(allCollider.applies(toSpringIndex: 0, name: "hair"))
        #expect(allCollider.applies(toSpringIndex: 5, name: nil))

        let hairOnly = VRMExternalSpringBoneCollider(
            id: "hairOnly",
            shape: .sphere(offset: .zero, radius: 0.1),
            targetSpringNames: ["hair"]
        )
        #expect(hairOnly.applies(toSpringIndex: 0, name: "hair"))
        #expect(!hairOnly.applies(toSpringIndex: 1, name: "skirt"))
        #expect(!hairOnly.applies(toSpringIndex: 2, name: nil))

        let indexOnly = VRMExternalSpringBoneCollider(
            id: "idx1",
            shape: .sphere(offset: .zero, radius: 0.1),
            targetSpringIndices: [1]
        )
        #expect(!indexOnly.applies(toSpringIndex: 0, name: "hair"))
        #expect(indexOnly.applies(toSpringIndex: 1, name: "skirt"))

        // Runtime reconstruct test
        let rest: [VRMTransform] = [
            .identity,
            VRMTransform(translation: SIMD3<Float>(0, -0.2, 0), rotation: .identity, scale: SIMD3<Float>(1, 1, 1)),
            VRMTransform(translation: SIMD3<Float>(0, -0.2, 0), rotation: .identity, scale: SIMD3<Float>(1, 1, 1)),
        ]
        var graph = VRMNodeGraph(restTransforms: rest, parents: [nil, 0, 1], children: [[1], [2], []])
        var runtime = VRMSpringBoneRuntime(springBone: .empty, graph: graph)
        #expect(runtime.springBone.springs.isEmpty)

        let updatedSB = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    name: "hair",
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 0.5, gravityPower: 1.0),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 0.5, gravityPower: 1.0),
                    ],
                    colliderGroups: []
                ),
            ]
        )
        runtime.reconstruct(springBone: updatedSB, graph: graph)
        #expect(runtime.springBone.springs.count == 1)
        runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
    }
}

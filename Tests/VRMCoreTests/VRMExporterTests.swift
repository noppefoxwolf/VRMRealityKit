import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRMExporter Round-Trip Tests")
struct VRMExporterTests {
    @Test func exportsVRMDocumentToValidVRM1GLBAndRoundTrips() async throws {
        // Start with a VRM 0.x document, migrate to VRMDocument, export as VRM 1.0, and reload!
        let vrm0JSON = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "Hips", "children": [1] },
            { "name": "Head", "children": [2] },
            { "name": "HairRoot", "children": [3] },
            { "name": "HairTip" }
          ],
          "materials": [
            { "name": "FaceMat", "pbrMetallicRoughness": { "baseColorFactor": [1, 0.9, 0.8, 1] } }
          ],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": {
                "title": "ExportedFox",
                "version": "2.0",
                "author": "Noppe",
                "allowedUserName": "Everyone"
              },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0 },
                  { "bone": "head", "node": 1 }
                ]
              },
              "secondaryAnimation": {
                "boneGroups": [
                  { "comment": "Hair", "stiffiness": 1.1, "dragForce": 0.4, "bones": [2] }
                ],
                "colliderGroups": []
              },
              "materialProperties": [
                {
                  "name": "FaceMat",
                  "shader": "VRM/MToon",
                  "floatProperties": { "_ShadeToony": 0.9, "_ShadeShift": -0.1 },
                  "vectorProperties": { "_ShadeColor": [0.7, 0.6, 0.6, 1.0] }
                }
              ]
            }
          }
        }
        """

        let loadedVRM0 = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(vrm0JSON.utf8)))
        #expect(loadedVRM0.version.isVRM0 == true)

        let exportedBytes = try VRMExporter.exportVRM1(document: loadedVRM0)
        let reloaded = try await VRMLoaderCore.load(data: exportedBytes)

        #expect(reloaded.version == .vrm1(specVersion: "1.0"))
        #expect(reloaded.requiresVRM0CoordinateConversion == false)
        #expect(reloaded.meta.name == "ExportedFox")
        #expect(reloaded.meta.authors == ["Noppe"])
        #expect(reloaded.humanoid.nodeIndex(for: .hips) == 0)
        #expect(reloaded.humanoid.nodeIndex(for: .head) == 1)
        #expect(reloaded.springBone.springs.count == 1)
        #expect(reloaded.springBone.springs[0].joints.map(\.node) == [2, 3])
        if case .mtoon(let mtoon) = reloaded.materials.first {
            #expect(abs(mtoon.shadeColorFactor.x - VRMColorSpace.sRGBToLinear(0.7)) < 1e-4)
        } else {
            Issue.record("Expected exported VRMC_materials_mtoon")
        }
    }

    @Test("VRMExporter.exportVRM1 does not double-flip shared sparse, tangent, or IBM buffer regions")
    func testSharedBufferDoubleFlipPrevention() async throws {
        var bin = Data()
        func appendFloats(_ values: [Float]) {
            for v in values {
                var bits = v.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { bin.append(contentsOf: $0) }
            }
        }
        func appendUInt16(_ values: [UInt16]) {
            for v in values {
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { bin.append(contentsOf: $0) }
            }
        }

        // bv 0 (offset 0, 36 bytes): 3x VEC3 base positions
        appendFloats([1, 2, 3, 4, 5, 6, 7, 8, 9])
        // bv 1 (offset 36, 4 bytes): 1x UInt16 sparse index (+ 2 bytes padding for 4-byte alignment)
        appendUInt16([1, 0])
        // bv 2 (offset 40, 12 bytes): 1x VEC3 sparse delta (0.5, 1.0, -2.5)
        appendFloats([0.5, 1.0, -2.5])
        // bv 3 (offset 52, 48 bytes): 3x VEC4 tangents (1, 0, 2, -1), (3, 1, -4, 1), (-2, 0, 5, 1)
        appendFloats([1, 0, 2, -1, 3, 1, -4, 1, -2, 0, 5, 1])
        // bv 4 (offset 100, 64 bytes): 1x MAT4 IBM with translation (2, 3, 4)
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
                ["buffer": 0, "byteOffset": 36, "byteLength": 2],
                ["buffer": 0, "byteOffset": 40, "byteLength": 12],
                ["buffer": 0, "byteOffset": 52, "byteLength": 48],
                ["buffer": 0, "byteOffset": 100, "byteLength": 64],
            ],
            "accessors": [
                // 0 & 1: shared base positions + shared sparse values
                [
                    "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3",
                    "sparse": [
                        "count": 1,
                        "indices": ["bufferView": 1, "componentType": 5123],
                        "values": ["bufferView": 2],
                    ],
                ],
                [
                    "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3",
                    "sparse": [
                        "count": 1,
                        "indices": ["bufferView": 1, "componentType": 5123],
                        "values": ["bufferView": 2],
                    ],
                ],
                // 2 & 3: shared VEC4 TANGENT accessors
                ["bufferView": 3, "componentType": 5126, "count": 3, "type": "VEC4"],
                ["bufferView": 3, "componentType": 5126, "count": 3, "type": "VEC4"],
                // 4 & 5: shared MAT4 IBM accessors
                ["bufferView": 4, "componentType": 5126, "count": 1, "type": "MAT4"],
                ["bufferView": 4, "componentType": 5126, "count": 1, "type": "MAT4"],
            ],
            "meshes": [
                [
                    "primitives": [
                        ["attributes": ["POSITION": 0, "TANGENT": 2]],
                        ["attributes": ["POSITION": 1, "TANGENT": 3]],
                    ],
                ],
            ],
            "skins": [
                ["joints": [0], "inverseBindMatrices": 4],
                ["joints": [0], "inverseBindMatrices": 5],
            ],
            "nodes": [
                ["name": "root", "mesh": 0, "skin": 0],
            ],
            "extensionsUsed": ["VRM"],
            "extensions": [
                "VRM": [
                    "specVersion": "0.0",
                    "meta": ["title": "SharedBuffer0x", "author": "Tester"],
                    "humanoid": ["humanBones": [["bone": "hips", "node": 0]]],
                ],
            ],
        ]

        let glb0 = GLBWriter.write(json: try JSONSerialization.data(withJSONObject: json), binary: bin)
        let doc0 = try await VRMLoaderCore.load(data: glb0)
        let glb1 = try VRMExporter.exportVRM1(document: doc0)
        let doc1 = try await VRMLoaderCore.load(data: glb1)

        // Base position[0] flipped once: (1, 2, 3) -> (-1, 2, -3);
        // glTF 2.0 sparse accessor replaces index 1 with sparse value (0.5, 1.0, -2.5) flipped once -> (-0.5, 1.0, 2.5)
        let positions = try doc1.bufferReader.readVec3(accessorIndex: 0)
        #expect(abs(positions[0].x - (-1.0)) < 1e-4)
        #expect(abs(positions[0].y - 2.0) < 1e-4)
        #expect(abs(positions[0].z - (-3.0)) < 1e-4)
        #expect(abs(positions[1].x - (-0.5)) < 1e-4)
        #expect(abs(positions[1].y - 1.0) < 1e-4)
        #expect(abs(positions[1].z - 2.5) < 1e-4)

        // Tangent[0] flipped once: (1, 0, 2, -1) -> (-1, 0, -2, -1)
        let tangents = try doc1.bufferReader.readVec4(accessorIndex: 2)
        #expect(abs(tangents[0].x - (-1.0)) < 1e-4)
        #expect(abs(tangents[0].y - 0.0) < 1e-4)
        #expect(abs(tangents[0].z - (-2.0)) < 1e-4)
        #expect(abs(tangents[0].w - (-1.0)) < 1e-4)

        // IBM translation flipped once: (2, 3, 4) -> (-2, 3, -4)
        let ibms = try doc1.bufferReader.readMat4(accessorIndex: 4)
        #expect(abs(ibms[0][12] - (-2.0)) < 1e-4)
        #expect(abs(ibms[0][13] - 3.0) < 1e-4)
        #expect(abs(ibms[0][14] - (-4.0)) < 1e-4)
    }
}

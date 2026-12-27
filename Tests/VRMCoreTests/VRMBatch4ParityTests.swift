import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Batch 4 glTF Extensions, Sparse Int, COLOR_0 & PBR/UV (#19-#21) Parity Tests")
struct VRMBatch4ParityTests {
    @Test func rejectsUnsupportedExtensionsRequiredPerGLTF2Spec() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "extensionsRequired": ["KHR_draco_mesh_compression"],
          "nodes": [{ "name": "hips" }],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": { "name": "DracoModel", "authors": ["Test"], "licenseUrl": "https://vrm.dev/licenses/1.0/" },
              "humanoid": { "humanBones": { "hips": { "node": 0 } } }
            }
          }
        }
        """
        let glb = GLBWriter.write(json: Data(json.utf8))
        await #expect(throws: VRMError.unsupportedRequiredExtensions(["KHR_draco_mesh_compression"])) {
            _ = try await VRMLoaderCore.load(data: glb)
        }
    }

    @Test func readsIntegerSparseAccessorAndColor0Vec3() throws {
        // Binary layout:
        // [0..8): 2x uint16 sparse indices: [1, 3]
        // [8..16): 2x uint32 sparse values: [42, 99]
        // [16..40): 2x VEC3 float COLOR_0: (1, 0.5, 0), (0, 0.25, 1)
        var bin = Data()
        func appendU16(_ v: UInt16) { var le = v.littleEndian; bin.append(Data(bytes: &le, count: 2)) }
        func appendU32(_ v: UInt32) { var le = v.littleEndian; bin.append(Data(bytes: &le, count: 4)) }
        func appendF32(_ v: Float) { var bits = v.bitPattern.littleEndian; bin.append(Data(bytes: &bits, count: 4)) }

        appendU16(1); appendU16(3); appendU16(0); appendU16(0) // 8 bytes (padded)
        appendU32(42); appendU32(99) // 8 bytes -> offset 8..16
        appendF32(1.0); appendF32(0.5); appendF32(0.0)
        appendF32(0.0); appendF32(0.25); appendF32(1.0) // 24 bytes -> offset 16..40

        let json = """
        {
          "asset": { "version": "2.0" },
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 4 },
            { "buffer": 0, "byteOffset": 8, "byteLength": 8 },
            { "buffer": 0, "byteOffset": 16, "byteLength": 24 }
          ],
          "accessors": [
            {
              "componentType": 5125,
              "count": 4,
              "type": "SCALAR",
              "sparse": {
                "count": 2,
                "indices": { "bufferView": 0, "componentType": 5123 },
                "values": { "bufferView": 1 }
              }
            },
            {
              "bufferView": 2,
              "componentType": 5126,
              "count": 2,
              "type": "VEC3"
            }
          ]
        }
        """
        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let reader = GLTFBufferReader(document: doc, binaryChunk: bin)

        let indices = try reader.readIndices(accessorIndex: 0)
        #expect(indices == [0, 42, 0, 99])

        let colors = try reader.readColor0(accessorIndex: 1)
        #expect(colors.count == 2)
        #expect(colors[0] == SIMD4<Float>(1.0, 0.5, 0.0, 1.0))
        #expect(colors[1] == SIMD4<Float>(0.0, 0.25, 1.0, 1.0))
    }

    @Test func decodesStandardMaterialOcclusionTextureTransformAndVRM0UVFlip() async throws {
        let vrm1JSON = """
        {
          "asset": { "version": "2.0" },
          "nodes": [{ "name": "hips" }],
          "materials": [
            {
              "name": "PBRMat",
              "pbrMetallicRoughness": {
                "baseColorTexture": {
                  "index": 0,
                  "extensions": {
                    "KHR_texture_transform": { "offset": [0.1, 0.2], "scale": [2.0, 0.5], "rotation": 0.75 }
                  }
                }
              },
              "occlusionTexture": { "index": 1, "strength": 0.65 }
            }
          ],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": { "name": "MatTest", "authors": ["Test"], "licenseUrl": "https://vrm.dev/licenses/1.0/" },
              "humanoid": { "humanBones": { "hips": { "node": 0 } } }
            }
          }
        }
        """
        let doc1 = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(vrm1JSON.utf8)))
        if case .pbr(let std) = doc1.materials[0] {
            #expect(std.occlusionTextureIndex == 1)
            #expect(abs(std.occlusionStrength - 0.65) < 1e-5)
            #expect(std.textureScale == SIMD2<Float>(2.0, 0.5))
            #expect(std.textureOffset == SIMD2<Float>(0.1, 0.2))
            #expect(abs(std.textureRotation - 0.75) < 1e-5)
        } else {
            Issue.record("Expected .pbr material")
        }

        // VRM 0.x _MainTex_ST UV Y-origin flip: scale=(1, 0.5), offset0=(0.1, 0.2) -> offset1.y = 1 - 0.2 - 0.5 = 0.3
        let vrm0JSON = """
        {
          "asset": { "version": "2.0" },
          "nodes": [{ "name": "hips" }],
          "materials": [{ "name": "FaceMat" }],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": { "title": "UVFlip" },
              "humanoid": { "humanBones": [{ "bone": "hips", "node": 0 }] },
              "blendShapeMaster": {
                "blendShapeGroups": [
                  {
                    "name": "EyeShift",
                    "presetName": "joy",
                    "binds": [],
                    "materialValues": [
                      { "materialName": "FaceMat", "propertyName": "_MainTex_ST", "targetValue": [1.0, 0.5, 0.1, 0.2] }
                    ]
                  }
                ]
              }
            }
          }
        }
        """
        let doc0 = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(vrm0JSON.utf8)))
        let bind = doc0.expressions[.preset(.happy)]?.textureTransformBinds.first
        #expect(bind != nil)
        #expect(abs((bind?.offset.x ?? 0) - 0.1) < 1e-5)
        #expect(abs((bind?.offset.y ?? 0) - 0.3) < 1e-5)
    }
}

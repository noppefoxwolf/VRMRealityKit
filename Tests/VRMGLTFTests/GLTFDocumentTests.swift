import Foundation
import Testing
@testable import VRMGLTF

@Suite("GLTFDocument Decoding Tests")
struct GLTFDocumentTests {
    @Test func decodesMinimalGLTFDocument() throws {
        let json = """
        {
          "asset": { "version": "2.0", "generator": "UniVRM" },
          "scene": 0,
          "scenes": [{ "name": "Scene", "nodes": [0] }],
          "nodes": [
            {
              "name": "Root",
              "translation": [0, 1.5, 0],
              "rotation": [0, 0, 0, 1],
              "scale": [1, 1, 1],
              "children": [1]
            },
            {
              "name": "Body",
              "mesh": 0,
              "skin": 0
            }
          ],
          "meshes": [
            {
              "name": "BodyMesh",
              "primitives": [
                {
                  "attributes": { "POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2, "JOINTS_0": 3, "WEIGHTS_0": 4 },
                  "indices": 5,
                  "material": 0,
                  "mode": 4,
                  "targets": [
                    { "POSITION": 6, "NORMAL": 7 }
                  ]
                }
              ],
              "weights": [0.0],
              "extras": { "targetNames": ["Blink"] }
            }
          ],
          "skins": [
            {
              "name": "Armature",
              "inverseBindMatrices": 8,
              "skeleton": 0,
              "joints": [0, 1]
            }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        #expect(doc.asset.version == "2.0")
        #expect(doc.asset.generator == "UniVRM")
        #expect(doc.scene == 0)
        #expect(doc.nodes.count == 2)
        #expect(doc.nodes[0].translation == [0, 1.5, 0])
        #expect(doc.nodes[1].mesh == 0)
        #expect(doc.nodes[1].skin == 0)
        #expect(doc.meshes[0].targetNames == ["Blink"])
        #expect(doc.meshes[0].primitives[0].targets.count == 1)
        #expect(doc.skins[0].joints == [0, 1])
    }

    @Test func decodesMaterialExtensionsAndPreservesCustomExtensions() throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "extensionsUsed": ["KHR_materials_unlit", "KHR_texture_transform", "VRMC_materials_mtoon", "VRMC_vrm"],
          "materials": [
            {
              "name": "FaceMat",
              "alphaMode": "MASK",
              "alphaCutoff": 0.4,
              "doubleSided": true,
              "emissiveFactor": [0.1, 0.2, 0.3],
              "pbrMetallicRoughness": {
                "baseColorFactor": [1.0, 0.9, 0.8, 1.0],
                "baseColorTexture": {
                  "index": 0,
                  "texCoord": 0,
                  "extensions": {
                    "KHR_texture_transform": {
                      "offset": [0.25, 0.5],
                      "rotation": 0.0,
                      "scale": [0.5, 0.5]
                    }
                  }
                },
                "metallicFactor": 0.0,
                "roughnessFactor": 0.9
              },
              "extensions": {
                "KHR_materials_unlit": {},
                "KHR_materials_emissive_strength": { "emissiveStrength": 2.5 },
                "VRMC_materials_mtoon": {
                  "specVersion": "1.0",
                  "shadeColorFactor": [0.6, 0.5, 0.5]
                }
              }
            }
          ],
          "extensions": {
            "VRMC_vrm": { "specVersion": "1.0" }
          }
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let mat = try #require(doc.materials.first)
        #expect(mat.name == "FaceMat")
        #expect(mat.alphaMode == .mask)
        #expect(mat.alphaCutoff == 0.4)
        #expect(mat.doubleSided == true)
        #expect(mat.isUnlit == true)
        #expect(mat.emissiveStrength == 2.5)
        let transform = try #require(mat.pbrMetallicRoughness?.baseColorTexture?.textureTransform)
        #expect(transform.offset == [0.25, 0.5])
        #expect(transform.scale == [0.5, 0.5])

        // Raw VRM extensions are preserved for VRMCore decoding
        #expect(doc.extensions?["VRMC_vrm"] != nil)
        #expect(mat.extensions?["VRMC_materials_mtoon"] != nil)
    }

    @Test func decodesAccessorsIncludingSparse() throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "accessors": [
            {
              "bufferView": 0,
              "byteOffset": 12,
              "componentType": 5126,
              "count": 100,
              "type": "VEC3",
              "normalized": false,
              "min": [-1.0, -2.0, -3.0],
              "max": [1.0, 2.0, 3.0],
              "sparse": {
                "count": 2,
                "indices": { "bufferView": 1, "byteOffset": 0, "componentType": 5123 },
                "values": { "bufferView": 2, "byteOffset": 4 }
              }
            }
          ]
        }
        """

        let doc = try GLTFDocument.decode(from: Data(json.utf8))
        let acc = try #require(doc.accessors.first)
        #expect(acc.componentType == .float)
        #expect(acc.type == .vec3)
        #expect(acc.count == 100)
        #expect(acc.sparse?.count == 2)
        #expect(acc.sparse?.indices.componentType == .unsignedShort)
        #expect(acc.sparse?.values.byteOffset == 4)
    }
}

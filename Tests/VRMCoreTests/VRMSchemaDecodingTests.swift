import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRM 1.0 & VRM 0.x Schema Decoding Tests")
struct VRMSchemaDecodingTests {
    @Test func decodesVRM1ExtensionsFromGLTF() throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "extensionsUsed": ["VRMC_vrm", "VRMC_springBone", "VRMC_materials_mtoon", "VRMC_node_constraint"],
          "nodes": [
            { "name": "Hips" },
            {
              "name": "TwistBone",
              "extensions": {
                "VRMC_node_constraint": {
                  "specVersion": "1.0",
                  "constraint": {
                    "roll": { "source": 0, "rollAxis": "Y", "weight": 0.5 }
                  }
                }
              }
            }
          ],
          "materials": [
            {
              "name": "HairMToon",
              "extensions": {
                "VRMC_materials_mtoon": {
                  "specVersion": "1.0",
                  "transparentWithZWrite": false,
                  "renderQueueOffsetNumber": 1,
                  "shadeColorFactor": [0.7, 0.5, 0.5],
                  "shadingShiftFactor": -0.1,
                  "shadingToonyFactor": 0.9,
                  "giEqualizationFactor": 0.85,
                  "parametricRimColorFactor": [0.2, 0.3, 0.4],
                  "parametricRimFresnelPowerFactor": 4.0,
                  "parametricRimLiftFactor": 0.1,
                  "outlineWidthMode": "worldCoordinates",
                  "outlineWidthFactor": 0.002,
                  "outlineColorFactor": [0.1, 0.1, 0.1],
                  "uvAnimationScrollXSpeedFactor": 0.5
                }
              }
            }
          ],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": {
                "name": "Alicia",
                "version": "1.0.0",
                "authors": ["AuthorA"],
                "licenseUrl": "https://vrm.dev/licenses/1.0/",
                "avatarPermission": "everyone",
                "commercialUsage": "personalNonProfit",
                "allowRedistribution": true
              },
              "humanoid": {
                "humanBones": {
                  "hips": { "node": 0 }
                }
              },
              "lookAt": {
                "offsetFromHeadBone": [0.0, 0.06, 0.0],
                "type": "bone",
                "rangeMapHorizontalInner": { "inputMaxValue": 90, "outputScale": 10 }
              },
              "expressions": {
                "preset": {
                  "happy": {
                    "morphTargetBinds": [{ "node": 0, "index": 1, "weight": 1.0 }],
                    "isBinary": false,
                    "overrideBlink": "block"
                  }
                }
              }
            },
            "VRMC_springBone": {
              "specVersion": "1.0",
              "colliders": [
                { "node": 0, "shape": { "sphere": { "offset": [0, 0.1, 0], "radius": 0.08 } } }
              ],
              "colliderGroups": [
                { "name": "HeadCol", "colliders": [0] }
              ],
              "springs": [
                {
                  "name": "Hair",
                  "joints": [
                    { "node": 0, "hitRadius": 0.02, "stiffness": 1.2, "gravityPower": 0.5, "gravityDir": [0, -1, 0], "dragForce": 0.4 }
                  ],
                  "colliderGroups": [0]
                }
              ]
            }
          }
        }
        """

        let gltf = try GLTFDocument.decode(from: Data(json.utf8))
        let vrm1 = try #require(try gltf.extensions?["VRMC_vrm"]?.decode(VRM1Extension.self))
        #expect(vrm1.specVersion == "1.0")
        #expect(vrm1.meta.name == "Alicia")
        #expect(vrm1.humanoid.humanBones["hips"]?.node == 0)
        #expect(vrm1.expressions?.preset?["happy"]?.overrideBlink == "block")
        #expect(vrm1.lookAt?.type == "bone")

        let spring = try #require(try gltf.extensions?["VRMC_springBone"]?.decode(VRM1SpringBoneExtension.self))
        #expect(spring.colliders.count == 1)
        #expect(spring.springs.first?.joints.first?.stiffness == 1.2)

        let mtoon = try #require(try gltf.materials[0].extensions?["VRMC_materials_mtoon"]?.decode(VRM1MToonExtension.self))
        #expect(mtoon.shadingToonyFactor == 0.9)
        #expect(mtoon.outlineWidthMode == "worldCoordinates")
        #expect(mtoon.uvAnimationScrollXSpeedFactor == 0.5)

        let constraint = try #require(try gltf.nodes[1].extensions?["VRMC_node_constraint"]?.decode(VRM1NodeConstraintExtension.self))
        #expect(constraint.constraint.roll?.source == 0)
        #expect(constraint.constraint.roll?.rollAxis == "Y")
        #expect(constraint.constraint.roll?.weight == 0.5)
    }

    @Test func decodesVRM0ExtensionFromGLTF() throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "extensions": {
            "VRM": {
              "exporterVersion": "UniVRM-0.99.0",
              "specVersion": "0.0",
              "meta": {
                "title": "LegacyAvatar",
                "version": "0.1",
                "author": "Creator",
                "allowedUserName": "Everyone",
                "violentUssageName": "Disallow",
                "sexualUssageName": "Disallow",
                "commercialUssageName": "Allow",
                "licenseName": "Redistribution_Prohibited"
              },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0, "useDefaultValues": true },
                  { "bone": "head", "node": 1, "useDefaultValues": true }
                ]
              },
              "firstPerson": {
                "firstPersonBone": 1,
                "firstPersonBoneOffset": { "x": 0.0, "y": 0.06, "z": 0.0 },
                "meshAnnotations": [{ "mesh": 0, "firstPersonFlag": "ThirdPersonOnly" }],
                "lookAtTypeName": "Bone",
                "lookAtHorizontalInner": { "xRange": 90.0, "yRange": 10.0 }
              },
              "blendShapeMaster": {
                "blendShapeGroups": [
                  {
                    "name": "Joy",
                    "presetName": "joy",
                    "isBinary": false,
                    "binds": [{ "mesh": 0, "index": 2, "weight": 100.0 }],
                    "materialValues": [{ "materialName": "Face", "propertyName": "_Color", "targetValue": [1, 0.8, 0.8, 1] }]
                  }
                ]
              },
              "secondaryAnimation": {
                "boneGroups": [
                  {
                    "comment": "Ponytail",
                    "stiffiness": 1.5,
                    "gravityPower": 0.3,
                    "gravityDir": { "x": 0.0, "y": -1.0, "z": 0.0 },
                    "dragForce": 0.4,
                    "center": -1,
                    "hitRadius": 0.03,
                    "bones": [2],
                    "colliderGroups": [0]
                  }
                ],
                "colliderGroups": [
                  {
                    "node": 1,
                    "colliders": [
                      { "offset": { "x": 0.0, "y": 0.05, "z": 0.0 }, "radius": 0.1 }
                    ]
                  }
                ]
              },
              "materialProperties": [
                {
                  "name": "Face",
                  "shader": "VRM/MToon",
                  "renderQueue": 2000,
                  "floatProperties": {
                    "_ShadeToony": 0.9,
                    "_ShadeShift": 0.0,
                    "_OutlineWidthMode": 1.0,
                    "_OutlineWidth": 0.2
                  },
                  "vectorProperties": {
                    "_Color": [1.0, 0.95, 0.9, 1.0],
                    "_ShadeColor": [0.8, 0.7, 0.7, 1.0]
                  },
                  "textureProperties": {
                    "_MainTex": 0,
                    "_ShadeTexture": 1
                  },
                  "keywordMap": { "_ALPHATEST_ON": false },
                  "tagMap": { "RenderType": "Opaque" }
                }
              ]
            }
          }
        }
        """

        let gltf = try GLTFDocument.decode(from: Data(json.utf8))
        let vrm0 = try #require(try gltf.extensions?["VRM"]?.decode(VRM0Extension.self))
        #expect(vrm0.meta?.title == "LegacyAvatar")
        #expect(vrm0.humanoid?.humanBones.count == 2)
        #expect(vrm0.blendShapeMaster?.blendShapeGroups.first?.presetName == "joy")
        // Note the famous VRM 0.x typo "stiffiness"!
        #expect(vrm0.secondaryAnimation?.boneGroups.first?.stiffiness == 1.5)
        #expect(vrm0.materialProperties.first?.shader == "VRM/MToon")
        #expect(vrm0.materialProperties.first?.floatProperties["_ShadeToony"] == 0.9)
    }
}

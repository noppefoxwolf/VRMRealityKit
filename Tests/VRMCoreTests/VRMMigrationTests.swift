import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRMDocument & VRM 0.x -> 1.0 Migration Tests")
struct VRMMigrationTests {
    private func makeGLB(json: String) -> Data {
        var jsonData = Data(json.utf8)
        while jsonData.count % 4 != 0 { jsonData.append(0x20) }
        var out = Data()
        func le(_ v: UInt32) {
            var x = v.littleEndian
            Swift.withUnsafeBytes(of: &x) { out.append(contentsOf: $0) }
        }
        le(0x46546C67)
        le(2)
        le(UInt32(12 + 8 + jsonData.count))
        le(UInt32(jsonData.count))
        le(0x4E4F534A)
        out.append(jsonData)
        return out
    }

    @Test func migratesVRM0DocumentToUnifiedVRM1Semantics() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "Hips", "children": [1] },
            { "name": "Head", "children": [2] },
            { "name": "HairRoot", "children": [3] },
            { "name": "HairTip" },
            { "name": "FaceMeshNode", "mesh": 0 }
          ],
          "meshes": [
            { "name": "FaceMesh", "primitives": [{ "attributes": { "POSITION": 0 }, "material": 0 }] }
          ],
          "materials": [
            { "name": "FaceMat", "pbrMetallicRoughness": { "baseColorFactor": [1, 1, 1, 1] } }
          ],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": {
                "title": "FoxAvatar",
                "version": "1.2",
                "author": "Noppe",
                "allowedUserName": "Everyone",
                "commercialUssageName": "Allow",
                "violentUssageName": "Disallow",
                "sexualUssageName": "Disallow"
              },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0 },
                  { "bone": "head", "node": 1 }
                ]
              },
              "firstPerson": {
                "firstPersonBone": 1,
                "firstPersonBoneOffset": { "x": 0.0, "y": 0.06, "z": 0.05 },
                "meshAnnotations": [{ "mesh": 0, "firstPersonFlag": "ThirdPersonOnly" }],
                "lookAtTypeName": "Bone",
                "lookAtHorizontalInner": { "xRange": 90.0, "yRange": 12.0 }
              },
              "blendShapeMaster": {
                "blendShapeGroups": [
                  {
                    "name": "Joy",
                    "presetName": "joy",
                    "isBinary": false,
                    "binds": [{ "mesh": 0, "index": 3, "weight": 80.0 }],
                    "materialValues": [
                      { "materialName": "FaceMat", "propertyName": "_Color", "targetValue": [1.0, 0.5, 0.5, 1.0] }
                    ]
                  },
                  {
                    "name": "A",
                    "presetName": "a",
                    "binds": [{ "mesh": 0, "index": 0, "weight": 100.0 }]
                  },
                  {
                    "name": "BlinkL",
                    "presetName": "blink_l",
                    "isBinary": true,
                    "binds": [{ "mesh": 0, "index": 1, "weight": 100.0 }]
                  }
                ]
              },
              "secondaryAnimation": {
                "boneGroups": [
                  {
                    "comment": "FrontHair",
                    "stiffiness": 1.2,
                    "gravityPower": 0.4,
                    "gravityDir": { "x": 0.1, "y": -1.0, "z": 0.2 },
                    "dragForce": 0.5,
                    "hitRadius": 0.02,
                    "bones": [2],
                    "colliderGroups": [0]
                  }
                ],
                "colliderGroups": [
                  {
                    "node": 1,
                    "colliders": [
                      { "offset": { "x": 0.0, "y": 0.05, "z": 0.03 }, "radius": 0.09 }
                    ]
                  }
                ]
              },
              "materialProperties": [
                {
                  "name": "FaceMat",
                  "shader": "VRM/MToon",
                  "renderQueue": 2000,
                  "floatProperties": {
                    "_ShadeToony": 0.9,
                    "_ShadeShift": 0.0,
                    "_OutlineWidthMode": 1.0,
                    "_OutlineWidth": 0.5,
                    "_RimFresnelPower": 3.0,
                    "_RimLift": 0.1
                  },
                  "vectorProperties": {
                    "_Color": [1.0, 0.9, 0.8, 1.0],
                    "_ShadeColor": [0.7, 0.6, 0.6, 1.0],
                    "_RimColor": [0.2, 0.2, 0.3, 1.0],
                    "_OutlineColor": [0.1, 0.05, 0.05, 1.0]
                  },
                  "textureProperties": {
                    "_MainTex": 0,
                    "_ShadeTexture": 1,
                    "_SphereAdd": 2
                  },
                  "tagMap": { "RenderType": "Opaque" }
                }
              ]
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: makeGLB(json: json))
        #expect(doc.version == .vrm0(specVersion: "0.0"))
        #expect(doc.requiresVRM0CoordinateConversion == true)
        #expect(doc.meta.name == "FoxAvatar")
        #expect(doc.meta.authors == ["Noppe"])
        #expect(doc.humanoid.nodeIndex(for: .hips) == 0)
        #expect(doc.humanoid.nodeIndex(for: .head) == 1)

        // Expressions: joy -> happy, a -> aa, blink_l -> blinkLeft, weight 80 -> 0.8, mesh 0 -> node 4
        let happy = try #require(doc.expressions[.preset(.happy)])
        #expect(happy.morphTargetBinds.count == 1)
        #expect(happy.morphTargetBinds[0].node == 4)
        #expect(happy.morphTargetBinds[0].index == 3)
        #expect(abs(happy.morphTargetBinds[0].weight - 0.8) < 1e-5)
        #expect(happy.materialColorBinds.count == 1)
        #expect(happy.materialColorBinds[0].type == .color)

        #expect(doc.expressions[.preset(.aa)] != nil)
        #expect(doc.expressions[.preset(.blinkLeft)]?.isBinary == true)

        // FirstPerson & LookAt: Unity Vector3 JSON converts via (-x, y, +z) per UniVRM MigrationVector3
        #expect(abs(doc.lookAt.offsetFromHeadBone.z - 0.05) < 1e-5)
        #expect(doc.firstPerson.meshAnnotations.first?.node == 4)
        #expect(doc.firstPerson.meshAnnotations.first?.type == .thirdPersonOnly)

        // SpringBone: bone 2 expanded to chain [2, 3], gravityDir & collider offset rotated 180 deg around Y
        #expect(doc.springBone.springs.count == 1)
        #expect(doc.springBone.springs[0].joints.map(\.node) == [2, 3])
        #expect(abs(doc.springBone.springs[0].joints[0].gravityDir.x - (-0.1)) < 1e-5)
        #expect(abs(doc.springBone.springs[0].joints[0].gravityDir.z - 0.2) < 1e-5)
        #expect(doc.springBone.springs[0].hasVirtualTail == true)
        if case .sphere(let offset, let radius) = doc.springBone.colliders.first?.shape {
            #expect(abs(offset.z - 0.03) < 1e-5)
            #expect(abs(radius - 0.09) < 1e-5)
        } else {
            Issue.record("Expected sphere collider")
        }

        // MToon material migration
        if case .mtoon(let mtoon) = doc.materials.first {
            #expect(mtoon.outlineWidthMode == .worldCoordinates)
            #expect(abs(mtoon.outlineWidthFactor - 0.005) < 1e-5) // 0.5 * 0.01
            #expect(mtoon.matcapTextureIndex == 2)
            #expect(mtoon.shadeMultiplyTextureIndex == 1)
            #expect(mtoon.baseColorTextureIndex == 0)
        } else {
            Issue.record("Expected migrated MToon material")
        }
    }

    @Test func loadsVRM1DocumentDirectlyWithoutCoordinateFlip() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "Hips" },
            { "name": "Head" },
            {
              "name": "AimNode",
              "extensions": {
                "VRMC_node_constraint": {
                  "specVersion": "1.0",
                  "constraint": {
                    "aim": { "source": 1, "aimAxis": "PositiveZ", "weight": 0.75 }
                  }
                }
              }
            }
          ],
          "materials": [
            {
              "name": "MToon1",
              "pbrMetallicRoughness": { "baseColorFactor": [0.9, 0.8, 0.7, 1.0] },
              "extensions": {
                "VRMC_materials_mtoon": {
                  "specVersion": "1.0",
                  "shadeColorFactor": [0.5, 0.4, 0.4],
                  "shadingToonyFactor": 0.95,
                  "shadingShiftFactor": -0.05
                }
              }
            }
          ],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": {
                "name": "ModernAvatar",
                "authors": ["Alice"],
                "licenseUrl": "https://vrm.dev/licenses/1.0/"
              },
              "humanoid": {
                "humanBones": {
                  "hips": { "node": 0 },
                  "head": { "node": 1 }
                }
              }
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: makeGLB(json: json))
        #expect(doc.version == .vrm1(specVersion: "1.0"))
        #expect(doc.requiresVRM0CoordinateConversion == false)
        #expect(doc.meta.name == "ModernAvatar")
        #expect(doc.nodeConstraints.count == 1)
        #expect(doc.nodeConstraints[0].destinationNode == 2)
        if case .aim(let source, let axis, let weight) = doc.nodeConstraints[0].kind {
            #expect(source == 1)
            #expect(axis == .positiveZ)
            #expect(weight == 0.75)
        } else {
            Issue.record("Expected aim constraint")
        }
        if case .mtoon(let mtoon) = doc.materials.first {
            #expect(abs(mtoon.shadingToonyFactor - 0.95) < 1e-5)
            #expect(abs(mtoon.shadingShiftFactor - (-0.05)) < 1e-5)
        } else {
            Issue.record("Expected MToon1 material")
        }
    }

    @Test func throwsWhenNeitherVRM0NorVRM1ExtensionPresent() async {
        let json = #"{"asset":{"version":"2.0"}}"#
        await #expect(throws: VRMError.missingVRMExtension) {
            _ = try await VRMLoaderCore.load(data: makeGLB(json: json))
        }
    }

    @Test func migratesVRM0MaterialMainTexOrderColorsShadeFallbackAndRenderQueues() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [{ "name": "Hips" }],
          "textures": [{ "source": 0 }],
          "materials": [
            { "name": "Skin" },
            { "name": "Eyeline" },
            { "name": "Eyelash" }
          ],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": { "title": "MatTest" },
              "humanoid": { "humanBones": [{ "bone": "hips", "node": 0 }] },
              "materialProperties": [
                {
                  "name": "Skin",
                  "shader": "VRM/MToon",
                  "renderQueue": -1,
                  "floatProperties": {
                    "_BlendMode": 0,
                    "_CullMode": 1,
                    "_OutlineWidthMode": 2,
                    "_OutlineWidth": 0.4
                  },
                  "vectorProperties": {
                    "_MainTex": [0.0, 0.0, 1.0, 1.0],
                    "_Color": [1.0, 0.5, 0.0, 1.0],
                    "_ShadeColor": [0.5, 0.5, 0.5, 1.0],
                    "_EmissionColor": [0.2, 0.4, 0.6, 1.0]
                  },
                  "textureProperties": {
                    "_MainTex": 0
                  },
                  "keywordMap": {},
                  "tagMap": {}
                },
                {
                  "name": "Eyeline",
                  "shader": "VRM/MToon",
                  "renderQueue": 3000,
                  "floatProperties": { "_BlendMode": 2 },
                  "vectorProperties": { "_MainTex": [0.25, 0.1, 0.5, 0.5] },
                  "textureProperties": { "_MainTex": 0 },
                  "keywordMap": {},
                  "tagMap": { "RenderType": "Transparent" }
                },
                {
                  "name": "Eyelash",
                  "shader": "VRM/MToon",
                  "renderQueue": 4500,
                  "floatProperties": { "_BlendMode": 2 },
                  "vectorProperties": { "_MainTex": [0.0, 0.0, 1.0, 1.0] },
                  "textureProperties": { "_MainTex": 0 },
                  "keywordMap": {},
                  "tagMap": { "RenderType": "Transparent" }
                }
              ]
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: makeGLB(json: json))
        guard doc.materials.count == 3,
              case .mtoon(let skin) = doc.materials[0],
              case .mtoon(let eyeline) = doc.materials[1],
              case .mtoon(let eyelash) = doc.materials[2]
        else {
            Issue.record("Expected 3 migrated MToon materials")
            return
        }

        #expect(skin.textureScale == SIMD2<Float>(1, 1))
        #expect(skin.textureOffset == SIMD2<Float>(0, 0))
        #expect(skin.doubleSided == true)
        #expect(abs(skin.outlineWidthFactor - 0.002) < 1e-5)
        #expect(skin.renderQueueOffsetNumber == 0)
        #expect(skin.shadeMultiplyTextureIndex == 0)
        #expect(skin.matcapFactor == .zero)
        #expect(abs(skin.baseColorFactor.y - VRMLoaderCore.sRGBToLinear(0.5)) < 1e-5)
        #expect(abs(skin.shadeColorFactor.x - VRMLoaderCore.sRGBToLinear(0.5)) < 1e-5)
        #expect(abs(skin.emissiveFactor.y - 0.4) < 1e-5)

        #expect(eyeline.textureScale == SIMD2<Float>(0.5, 0.5))
        #expect(abs(eyeline.textureOffset.x - 0.25) < 1e-5)
        #expect(abs(eyeline.textureOffset.y - 0.4) < 1e-5)

        #expect(eyeline.renderQueueOffsetNumber == -1)
        #expect(eyelash.renderQueueOffsetNumber == 0)
    }

    @Test func migratesVRM0UnlitCutoutTransparentAndZWriteMaterials() async throws {
        // Mirrors UniVRM10 MigrationTests.MigrateMaterials / UnlitTransparentZWrite migration
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "hips" }, { "name": "spine" }, { "name": "head" },
            { "name": "lUpperLeg" }, { "name": "lLowerLeg" }, { "name": "lFoot" },
            { "name": "rUpperLeg" }, { "name": "rLowerLeg" }, { "name": "rFoot" },
            { "name": "lUpperArm" }, { "name": "lLowerArm" }, { "name": "lHand" },
            { "name": "rUpperArm" }, { "name": "rLowerArm" }, { "name": "rHand" }
          ],
          "materials": [
            { "name": "CutoutMat", "pbrMetallicRoughness": { "baseColorFactor": [1, 1, 1, 1] } },
            { "name": "TransMat", "pbrMetallicRoughness": { "baseColorFactor": [1, 1, 1, 0.5] } },
            { "name": "ZWriteMat", "pbrMetallicRoughness": { "baseColorFactor": [1, 1, 1, 0.8] } }
          ],
          "extensionsUsed": ["VRM"],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": {
                "title": "UnlitTest",
                "author": "Tester",
                "allowedUserName": "OnlyAuthor",
                "violentUssageName": "Disallow",
                "sexualUssageName": "Disallow",
                "commercialUssageName": "Disallow",
                "licenseName": "Redistribution_Prohibited"
              },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0 }, { "bone": "spine", "node": 1 }, { "bone": "head", "node": 2 },
                  { "bone": "leftUpperLeg", "node": 3 }, { "bone": "leftLowerLeg", "node": 4 }, { "bone": "leftFoot", "node": 5 },
                  { "bone": "rightUpperLeg", "node": 6 }, { "bone": "rightLowerLeg", "node": 7 }, { "bone": "rightFoot", "node": 8 },
                  { "bone": "leftUpperArm", "node": 9 }, { "bone": "leftLowerArm", "node": 10 }, { "bone": "leftHand", "node": 11 },
                  { "bone": "rightUpperArm", "node": 12 }, { "bone": "rightLowerArm", "node": 13 }, { "bone": "rightHand", "node": 14 }
                ]
              },
              "materialProperties": [
                {
                  "name": "CutoutMat",
                  "shader": "VRM/UnlitCutout",
                  "renderQueue": 2450,
                  "floatProperties": { "_Cutoff": 0.4 },
                  "vectorProperties": { "_Color": [1, 1, 1, 1] }
                },
                {
                  "name": "TransMat",
                  "shader": "VRM/UnlitTransparent",
                  "renderQueue": 3000,
                  "vectorProperties": { "_Color": [1, 1, 1, 0.5] }
                },
                {
                  "name": "ZWriteMat",
                  "shader": "VRM/UnlitTransparentZWrite",
                  "renderQueue": 2501,
                  "vectorProperties": { "_Color": [1, 1, 1, 0.8] }
                }
              ]
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: makeGLB(json: json))
        #expect(doc.meta.allowRedistribution == false)
        #expect(doc.meta.allowExcessivelyViolentUsage == false)
        #expect(doc.meta.allowExcessivelySexualUsage == false)

        guard doc.materials.count == 3,
              case .unlit(let cutout) = doc.materials[0],
              case .unlit(let trans) = doc.materials[1],
              case .mtoon(let zwrite) = doc.materials[2]
        else {
            Issue.record("Expected 2 unlit materials and 1 transparentWithZWrite mtoon material")
            return
        }

        #expect(cutout.alphaMode == .mask)
        #expect(abs(cutout.alphaCutoff - 0.4) < 1e-5)
        #expect(trans.alphaMode == .blend)
        #expect(zwrite.alphaMode == .blend)
        #expect(zwrite.transparentWithZWrite == true)
    }

    @Test func vrm0SpringBoneDeduplicatesAncestorDescendantAndOverlappingBoneGroups() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "hips", "children": [1] },
            { "name": "spine", "children": [2, 9, 12] },
            { "name": "head", "children": [15, 18] },
            { "name": "leftUpperLeg", "children": [4] },
            { "name": "leftLowerLeg", "children": [5] },
            { "name": "leftFoot" },
            { "name": "rightUpperLeg", "children": [7] },
            { "name": "rightLowerLeg", "children": [8] },
            { "name": "rightFoot" },
            { "name": "leftUpperArm", "children": [10] },
            { "name": "leftLowerArm", "children": [11] },
            { "name": "leftHand" },
            { "name": "rightUpperArm", "children": [13] },
            { "name": "rightLowerArm", "children": [14] },
            { "name": "rightHand" },
            { "name": "hairRoot", "children": [16] },
            { "name": "hairMid", "children": [17] },
            { "name": "hairTip" },
            { "name": "ribbonRoot" }
          ],
          "extensionsUsed": ["VRM"],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": { "title": "SpringDedupTest" },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0 }, { "bone": "spine", "node": 1 }, { "bone": "head", "node": 2 },
                  { "bone": "leftUpperLeg", "node": 3 }, { "bone": "leftLowerLeg", "node": 4 }, { "bone": "leftFoot", "node": 5 },
                  { "bone": "rightUpperLeg", "node": 6 }, { "bone": "rightLowerLeg", "node": 7 }, { "bone": "rightFoot", "node": 8 },
                  { "bone": "leftUpperArm", "node": 9 }, { "bone": "leftLowerArm", "node": 10 }, { "bone": "leftHand", "node": 11 },
                  { "bone": "rightUpperArm", "node": 12 }, { "bone": "rightLowerArm", "node": 13 }, { "bone": "rightHand", "node": 14 }
                ]
              },
              "secondaryAnimation": {
                "boneGroups": [
                  { "comment": "Hair", "bones": [15, 16] },
                  { "comment": "OverlapAndRibbon", "bones": [16, 18] }
                ]
              }
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: makeGLB(json: json))
        #expect(doc.springBone.springs.count == 2)
        #expect(doc.springBone.springs[0].joints.map(\.node) == [15, 16, 17])
        #expect(doc.springBone.springs[1].joints.map(\.node) == [18])

        let report = VRMValidator.validate(doc)
        let codes = Set(report.issues.map(\.code))
        #expect(!codes.contains("SPRINGBONE_DUPLICATE_JOINT"))
    }
}

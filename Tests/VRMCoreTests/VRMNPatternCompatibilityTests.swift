import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("N.vrm & glTF 2.0 / VRM 0.x Edge-Case Compatibility Tests")
struct VRMNPatternCompatibilityTests {

    @Test("Normalizes empty VRM 0.x specVersion and metadata strings, and handles firstPersonBone -1 and optional firstPersonFlag")
    func testVRM0EmptySpecVersionMetaAndFirstPersonEdgeCases() async throws {
        let json: [String: Any] = [
            "asset": ["version": "2.0", "generator": "UniGLTF-1.28"],
            "nodes": [
                ["name": "hips", "children": [1, 3, 6]],
                ["name": "spine", "children": [2, 9, 12]],
                ["name": "head"],
                ["name": "leftUpperLeg", "children": [4]],
                ["name": "leftLowerLeg", "children": [5]],
                ["name": "leftFoot"],
                ["name": "rightUpperLeg", "children": [7]],
                ["name": "rightLowerLeg", "children": [8]],
                ["name": "rightFoot"],
                ["name": "leftUpperArm", "children": [10]],
                ["name": "leftLowerArm", "children": [11]],
                ["name": "leftHand"],
                ["name": "rightUpperArm", "children": [13]],
                ["name": "rightLowerArm", "children": [14]],
                ["name": "rightHand"],
            ],
            "extensionsUsed": ["VRM"],
            "extensions": [
                "VRM": [
                    "specVersion": "",
                    "exporterVersion": "",
                    "meta": [
                        "title": "N",
                        "version": "",
                        "author": "n",
                        "contactInformation": "",
                        "reference": "",
                        "texture": -1,
                        "allowedUserName": "OnlyAuthor",
                        "violentUssageName": "Disallow",
                        "sexualUssageName": "Disallow",
                        "commercialUssageName": "Disallow",
                        "licenseName": "Redistribution_Prohibited",
                    ],
                    "humanoid": [
                        "humanBones": [
                            ["bone": "hips", "node": 0],
                            ["bone": "spine", "node": 1],
                            ["bone": "head", "node": 2],
                            ["bone": "leftUpperLeg", "node": 3],
                            ["bone": "leftLowerLeg", "node": 4],
                            ["bone": "leftFoot", "node": 5],
                            ["bone": "rightUpperLeg", "node": 6],
                            ["bone": "rightLowerLeg", "node": 7],
                            ["bone": "rightFoot", "node": 8],
                            ["bone": "leftUpperArm", "node": 9],
                            ["bone": "leftLowerArm", "node": 10],
                            ["bone": "leftHand", "node": 11],
                            ["bone": "rightUpperArm", "node": 12],
                            ["bone": "rightLowerArm", "node": 13],
                            ["bone": "rightHand", "node": 14],
                        ],
                    ],
                    "firstPerson": [
                        "firstPersonBone": -1,
                        "firstPersonBoneOffset": ["x": 0, "y": 0, "z": 0],
                        "meshAnnotations": [
                            ["mesh": 0],
                        ],
                        "lookAtTypeName": "Bone",
                    ],
                ],
            ],
        ]

        let glb = GLBWriter.write(json: try JSONSerialization.data(withJSONObject: json), binary: nil)
        let preview = try await VRMLoaderCore.loadMetadata(data: glb)
        #expect(preview.version == .vrm0(specVersion: "0.0"))
        #expect(preview.meta.name == "N")
        #expect(preview.meta.authors == ["n"])
        #expect(preview.meta.references.isEmpty)
        #expect(preview.meta.contactInformation == nil)
        #expect(preview.meta.version == nil)
        #expect(preview.meta.thumbnailImageIndex == nil)

        let doc = try await VRMLoaderCore.load(data: glb)
        #expect(doc.version == .vrm0(specVersion: "0.0"))
        #expect(doc.meta.references.isEmpty)
        #expect(doc.meta.contactInformation == nil)
        #expect(doc.meta.version == nil)
        #expect(doc.lookAt.offsetFromHeadBone == .zero)
        #expect(VRMValidator.validate(doc).isValid)
    }

    @Test("Migrates VRM 0.x MToon _ALPHATEST_ON keywordMap fallback and preserves non-joint ancestor offset in VRMNodeGraph")
    func testMToonKeywordFallbackAndNonJointAncestorOffset() async throws {
        let json: [String: Any] = [
            "asset": ["version": "2.0"],
            "scenes": [["nodes": [0, 1]]],
            "nodes": [
                ["name": "SkMesh", "mesh": 0, "skin": 0],
                ["name": "Bones_000", "translation": [0, 0.7983093, 0], "children": [2]],
                ["name": "Body_000", "translation": [0, 0, 0], "children": [3]],
                ["name": "Body_1_000", "translation": [0, 0, 0]],
            ],
            "skins": [
                ["joints": [2, 3], "skeleton": 2],
            ],
            "materials": [
                [
                    "name": "CutoutByKeyword",
                    "pbrMetallicRoughness": ["baseColorFactor": [1, 1, 1, 1]],
                ],
            ],
            "extensionsUsed": ["VRM"],
            "extensions": [
                "VRM": [
                    "specVersion": "",
                    "materialProperties": [
                        [
                            "name": "CutoutByKeyword",
                            "shader": "VRM/MToon",
                            "floatProperties": ["_Cutoff": 0.5],
                            "vectorProperties": ["_ShadeColor": [0.5, 0.5, 0.5, 0.5]],
                            "keywordMap": ["_ALPHATEST_ON": true],
                        ],
                    ],
                ],
            ],
        ]

        let glb = GLBWriter.write(json: try JSONSerialization.data(withJSONObject: json), binary: nil)
        let doc = try await VRMLoaderCore.load(data: glb)

        // Material should resolve to .mask via _ALPHATEST_ON even without _BlendMode or RenderType
        guard case .mtoon(let mtoon) = doc.materials.first else {
            Issue.record("Expected MToon material")
            return
        }
        #expect(mtoon.alphaMode == .mask)
        #expect(abs(mtoon.alphaCutoff - 0.5) < 1e-5)

        // Non-joint ancestor Bones_000 (node 1) offset must be preserved when root joint Body_000 (node 2)
        // is queried relative to nil (skin root).
        let graph = VRMNodeGraph(document: doc)
        let rootJointRel = graph.relativeTransform(of: 2, relativeTo: nil)
        #expect(abs(rootJointRel.translation.y - 0.7983093) < 1e-5)
    }
}

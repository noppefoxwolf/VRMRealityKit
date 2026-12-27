import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Metadata Pre-Load & Full VRM 1.0 Validator Tests")
struct VRMMetadataAndValidatorTests {

    // Minimal valid 1x1 transparent PNG
    private static let samplePNGData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    /// Builds a valid minimal VRM 1.0 GLB binary with a 15-bone humanoid hierarchy and embedded PNG thumbnail.
    private func makeValidVRM1GLB(paddingBeforeThumbnail: Int = 64) throws -> Data {
        var bin = Data(repeating: 0xAA, count: paddingBeforeThumbnail)
        let thumbOffset = bin.count
        bin.append(Self.samplePNGData)
        // Extra trailing payload simulating large mesh/texture buffers
        bin.append(Data(repeating: 0xBB, count: 4096))

        let json: [String: Any] = [
            "asset": ["version": "2.0"],
            "buffers": [["byteLength": bin.count]],
            "bufferViews": [
                [
                    "buffer": 0,
                    "byteOffset": thumbOffset,
                    "byteLength": Self.samplePNGData.count,
                ],
            ],
            "images": [
                [
                    "bufferView": 0,
                    "mimeType": "image/png",
                ],
            ],
            "nodes": [
                ["name": "hips", "children": [1, 3, 6]],          // 0
                ["name": "spine", "children": [2, 9, 12]],        // 1
                ["name": "head"],                                 // 2
                ["name": "leftUpperLeg", "children": [4]],        // 3
                ["name": "leftLowerLeg", "children": [5]],        // 4
                ["name": "leftFoot"],                             // 5
                ["name": "rightUpperLeg", "children": [7]],       // 6
                ["name": "rightLowerLeg", "children": [8]],       // 7
                ["name": "rightFoot"],                            // 8
                ["name": "leftUpperArm", "children": [10]],       // 9
                ["name": "leftLowerArm", "children": [11]],       // 10
                ["name": "leftHand"],                             // 11
                ["name": "rightUpperArm", "children": [13]],      // 12
                ["name": "rightLowerArm", "children": [14]],      // 13
                ["name": "rightHand"],                            // 14
            ],
            "extensionsUsed": ["VRMC_vrm"],
            "extensions": [
                "VRMC_vrm": [
                    "specVersion": "1.0",
                    "meta": [
                        "name": "Test Avatar",
                        "version": "1.2",
                        "authors": ["Test Author"],
                        "licenseUrl": "https://vrm.dev/licenses/1.0/",
                        "thumbnailImage": 0,
                    ],
                    "humanoid": [
                        "humanBones": [
                            "hips": ["node": 0],
                            "spine": ["node": 1],
                            "head": ["node": 2],
                            "leftUpperLeg": ["node": 3],
                            "leftLowerLeg": ["node": 4],
                            "leftFoot": ["node": 5],
                            "rightUpperLeg": ["node": 6],
                            "rightLowerLeg": ["node": 7],
                            "rightFoot": ["node": 8],
                            "leftUpperArm": ["node": 9],
                            "leftLowerArm": ["node": 10],
                            "leftHand": ["node": 11],
                            "rightUpperArm": ["node": 12],
                            "rightLowerArm": ["node": 13],
                            "rightHand": ["node": 14],
                        ],
                    ],
                ],
            ],
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: json)
        return GLBWriter.write(json: jsonData, binary: bin)
    }

    @Test("loadMetadata(data:) and loadMetadata(contentsOf:) extract meta and thumbnail bytes")
    func testLoadMetadataDataAndFileURL() async throws {
        let glb = try makeValidVRM1GLB()

        let fromData = try await VRMLoaderCore.loadMetadata(data: glb)
        #expect(fromData.version == .vrm1(specVersion: "1.0"))
        #expect(fromData.meta.name == "Test Avatar")
        #expect(fromData.meta.version == "1.2")
        #expect(fromData.meta.authors == ["Test Author"])
        #expect(fromData.thumbnailImageData == Self.samplePNGData)
        #expect(fromData.thumbnailMimeType == "image/png")

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vrm_meta_test_\(UUID().uuidString).vrm")
        try glb.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let fromURL = try await VRMLoaderCore.loadMetadata(contentsOf: tempURL)
        #expect(fromURL == fromData)

        let doc = try await VRMLoaderCore.load(data: glb)
        #expect(doc.readThumbnailImageData() == Self.samplePNGData)
        #expect(doc.readThumbnailImage()?.mimeType == "image/png")
    }

    @Test("Valid minimal VRM 1.0 passes VRMValidator cleanly")
    func testValidDocumentPassesValidation() async throws {
        let glb = try makeValidVRM1GLB()
        let doc = try await VRMLoaderCore.load(data: glb)
        let report = VRMValidator.validate(doc)
        #expect(report.isValid)
        #expect(report.errors.isEmpty)
        #expect(report.warnings.isEmpty)
    }

    @Test("VRMValidator detects duplicate humanoid nodes, dependent optional parents, invalid hierarchy, and non-positive scale")
    func testHumanoidTopologyAndScaleValidation() throws {
        let gltfJSON: [String: Any] = [
            "asset": ["version": "2.0"],
            "nodes": [
                ["name": "hips", "children": [1, 3, 6], "scale": [1, 1, 1]],       // 0
                ["name": "spine", "children": [2, 9, 12], "scale": [1, -1, 1]],    // 1 (negative Y scale!)
                ["name": "head"],                                                   // 2
                ["name": "leftUpperLeg", "children": [4]],                          // 3
                ["name": "leftLowerLeg", "children": [5]],                          // 4
                ["name": "leftFoot"],                                               // 5
                ["name": "rightUpperLeg", "children": [7]],                         // 6
                ["name": "rightLowerLeg", "children": [8]],                         // 7
                ["name": "rightFoot"],                                              // 8
                ["name": "leftUpperArm", "children": [10]],                         // 9
                ["name": "leftLowerArm", "children": [11]],                         // 10
                ["name": "leftHand"],                                               // 11
                ["name": "rightUpperArm", "children": [13]],                        // 12
                ["name": "rightLowerArm", "children": [14]],                        // 13
                ["name": "rightHand"],                                              // 14
                ["name": "detachedUpperChest"],                                     // 15 (not descendant of spine!)
            ],
        ]
        let gltf = try GLTFDocument.decode(from: try JSONSerialization.data(withJSONObject: gltfJSON))
        let doc = VRMDocument(
            version: .vrm1(specVersion: "1.0"),
            gltf: gltf,
            binaryChunk: nil,
            requiresVRM0CoordinateConversion: false,
            meta: VRMMeta(
                name: "Broken Rig",
                authors: ["Tester"],
                thumbnailImageIndex: 99, // out of bounds
                licenseURL: nil          // missing licenseUrl warning
            ),
            humanoid: VRMHumanoid(humanBones: [
                .hips: 0,
                .spine: 1,
                .upperChest: 15, // requires chest + not descendant of spine
                .head: 2,
                .jaw: 2, // duplicates head node!
                .leftUpperLeg: 3, .leftLowerLeg: 4, .leftFoot: 5,
                .rightUpperLeg: 6, .rightLowerLeg: 7, .rightFoot: 8,
                .leftUpperArm: 9, .leftLowerArm: 10, .leftHand: 11,
                .rightUpperArm: 12, .rightLowerArm: 13, .rightHand: 14,
            ]),
            expressions: [:],
            lookAt: .default,
            firstPerson: VRMFirstPerson(meshAnnotations: [
                VRMFirstPersonAnnotation(node: 50, type: .firstPersonOnly),
            ]),
            springBone: VRMSpringBone(
                colliders: [
                    VRMSpringBoneCollider(node: 99, shape: .sphere(offset: .zero, radius: 0.1)),
                ],
                colliderGroups: [
                    VRMSpringBoneColliderGroup(colliders: [5]),
                ],
                springs: [
                    VRMSpringBoneSpring(
                        joints: [VRMSpringBoneJoint(node: 2)], // < 2 joints
                        colliderGroups: [0],
                        center: 88 // out of bounds center
                    ),
                    VRMSpringBoneSpring(
                        joints: [VRMSpringBoneJoint(node: 2), VRMSpringBoneJoint(node: 5)], // duplicates node 2
                        colliderGroups: []
                    ),
                ]
            ),
            materials: [],
            nodeConstraints: [
                VRMNodeConstraint(destinationNode: 1, kind: .rotation(source: 1, weight: 1.0)), // self reference
            ]
        )

        let report = VRMValidator.validate(doc)
        let codes = Set(report.issues.map(\.code))

        #expect(!report.isValid)
        #expect(codes.contains("META_MISSING_LICENSE_URL"))
        #expect(codes.contains("META_THUMBNAIL_OUT_OF_BOUNDS"))
        #expect(codes.contains("HUMANOID_DUPLICATE_NODE"))
        #expect(codes.contains("HUMANOID_DEPENDENT_BONE_MISSING_PARENT"))
        #expect(codes.contains("HUMANOID_INVALID_HIERARCHY"))
        #expect(codes.contains("HUMANOID_NON_POSITIVE_SCALE"))
        #expect(codes.contains("FIRST_PERSON_NODE_OUT_OF_BOUNDS"))
        #expect(codes.contains("NODE_CONSTRAINT_SELF_REFERENCE"))
        #expect(codes.contains("SPRINGBONE_INSUFFICIENT_JOINTS"))
        #expect(codes.contains("SPRINGBONE_DUPLICATE_JOINT"))
        #expect(codes.contains("SPRINGBONE_CENTER_OUT_OF_BOUNDS"))
        #expect(codes.contains("SPRINGBONE_COLLIDER_NODE_OUT_OF_BOUNDS"))
        #expect(codes.contains("SPRINGBONE_COLLIDER_OUT_OF_BOUNDS"))
    }

    @Test("VRMValidator detects out-of-bounds expression morph target and material binds")
    func testExpressionBoundsValidation() async throws {
        let glb = try makeValidVRM1GLB()
        let base = try await VRMLoaderCore.load(data: glb)
        let doc = VRMDocument(
            version: base.version,
            gltf: base.gltf,
            binaryChunk: base.binaryChunk,
            requiresVRM0CoordinateConversion: false,
            meta: base.meta,
            humanoid: base.humanoid,
            expressions: [
                .preset(.happy): VRMExpression(
                    morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 0, weight: 1.0)], // node 0 has no mesh
                    materialColorBinds: [VRMMaterialColorBind(material: 3, type: .color, targetValue: SIMD4<Float>(1, 1, 1, 1))],
                    textureTransformBinds: [VRMTextureTransformBind(material: 4, scale: SIMD2<Float>(1, 1), offset: .zero)]
                ),
            ],
            lookAt: base.lookAt,
            firstPerson: base.firstPerson,
            springBone: base.springBone,
            materials: base.materials,
            nodeConstraints: base.nodeConstraints
        )

        let report = VRMValidator.validate(doc)
        let codes = Set(report.issues.map(\.code))
        #expect(codes.contains("EXPRESSION_MORPH_NODE_OUT_OF_BOUNDS"))
        #expect(codes.contains("EXPRESSION_MATERIAL_OUT_OF_BOUNDS"))
    }

    @Test("loadMetadata(contentsOf:) aligns error handling with load(contentsOf:) and loadMetadata(data:)")
    func testLoadMetadataContentsOfErrorHandling() async throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("non_existent_vrm_\(UUID().uuidString).vrm")
        await #expect(throws: (any Error).self) {
            _ = try await VRMLoaderCore.loadMetadata(contentsOf: missingURL)
        }

        let invalidGLBURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid_glb_\(UUID().uuidString).vrm")
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: invalidGLBURL)
        defer { try? FileManager.default.removeItem(at: invalidGLBURL) }
        await #expect(throws: VRMError.invalidGLB(.truncatedHeader)) {
            _ = try await VRMLoaderCore.loadMetadata(contentsOf: invalidGLBURL)
        }

        let invalidJSONGLB = GLBWriter.write(json: Data("{bad json".utf8), binary: nil)
        let invalidJSONURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid_json_\(UUID().uuidString).vrm")
        try invalidJSONGLB.write(to: invalidJSONURL)
        defer { try? FileManager.default.removeItem(at: invalidJSONURL) }
        do {
            _ = try await VRMLoaderCore.loadMetadata(contentsOf: invalidJSONURL)
            Issue.record("Expected VRMError.invalidJSON")
        } catch let error as VRMError {
            guard case .invalidJSON = error else {
                Issue.record("Expected .invalidJSON, got \(error)")
                return
            }
        }

        let noVRMGLB = GLBWriter.write(json: Data(#"{"asset":{"version":"2.0"}}"#.utf8), binary: nil)
        let noVRMURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("no_vrm_ext_\(UUID().uuidString).vrm")
        try noVRMGLB.write(to: noVRMURL)
        defer { try? FileManager.default.removeItem(at: noVRMURL) }
        await #expect(throws: VRMError.missingVRMExtension) {
            _ = try await VRMLoaderCore.loadMetadata(contentsOf: noVRMURL)
        }
    }
}

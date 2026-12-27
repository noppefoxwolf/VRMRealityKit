import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Batch 1 Foundation & Issues #10-#12 Parity Tests")
struct VRMBatch1ParityTests {
    private func approxEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, eps: Float = 1e-4) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps && abs(a.z - b.z) < eps
    }

    @Test func matrixInverseAndTransformNormalUnderNonUniformScale() {
        let transform = VRMTransform(
            translation: SIMD3<Float>(2.5, -1.0, 4.0),
            rotation: VRMQuaternion(angle: 0.65, axis: SIMD3<Float>(0, 1, 0)).normalized,
            scale: SIMD3<Float>(2.0, 0.5, 3.0)
        )
        let m = VRMMatrix4x4(transform: transform)
        let inv = m.inverse

        let point = SIMD3<Float>(1.2, -3.4, 0.8)
        let transformed = m.transformPoint(point)
        let recovered = inv.transformPoint(transformed)
        #expect(approxEqual(recovered, point))

        // Transformed normal must remain orthogonal to transformed tangent under non-uniform scale
        let normal = vrmNormalize(SIMD3<Float>(1, 1, 0))
        let tangent = vrmNormalize(SIMD3<Float>(-1, 1, 0))
        let worldNormal = m.transformNormal(normal)
        let worldTangent = vrmNormalize(m.transformDirection(tangent))
        #expect(abs(vrmDot(worldNormal, worldTangent)) < 1e-4)
    }

    @Test func nodeGraphSubtreeUpdateMatchesFullUpdate() {
        let rest: [VRMTransform] = [
            VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
            VRMTransform(translation: SIMD3<Float>(1, 0, 0)),
            VRMTransform(translation: SIMD3<Float>(0, 2, 0)),
            VRMTransform(translation: SIMD3<Float>(0, 0, 3)),
        ]
        var subtreeGraph = VRMNodeGraph(
            restTransforms: rest,
            parents: [nil, 0, 1, 0],
            children: [[1, 3], [2], [], []]
        )
        var fullGraph = subtreeGraph

        subtreeGraph.localTransforms[1].rotation = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        fullGraph.localTransforms[1].rotation = subtreeGraph.localTransforms[1].rotation

        subtreeGraph.updateWorldTransforms(from: 1)
        fullGraph.updateWorldTransforms()

        for i in 0..<4 {
            #expect(approxEqual(subtreeGraph.worldPosition(of: i), fullGraph.worldPosition(of: i)))
            #expect(approxEqual(
                subtreeGraph.modelMatrices[i].transformPoint(.zero),
                fullGraph.modelMatrices[i].transformPoint(.zero)
            ))
        }
    }

    @Test func vrm0ThumbBoneMigrationPreservesMetacarpalProximalDistal() async throws {
        #expect(VRMHumanoidBone(vrm0Name: "leftThumbProximal") == .leftThumbMetacarpal)
        #expect(VRMHumanoidBone(vrm0Name: "leftThumbIntermediate") == .leftThumbProximal)
        #expect(VRMHumanoidBone(vrm0Name: "leftThumbDistal") == .leftThumbDistal)
        #expect(VRMHumanoidBone(vrm0Name: "rightThumbProximal") == .rightThumbMetacarpal)
        #expect(VRMHumanoidBone(vrm0Name: "rightThumbIntermediate") == .rightThumbProximal)
        #expect(VRMHumanoidBone(vrm0Name: "rightThumbDistal") == .rightThumbDistal)

        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "hips" },
            { "name": "lThumb1" },
            { "name": "lThumb2" },
            { "name": "lThumb3" }
          ],
          "extensions": {
            "VRM": {
              "exporterVersion": "UniVRM-0.99",
              "specVersion": "0.0",
              "meta": {
                "title": "ThumbTest",
                "allowedUserName": "Everyone",
                "commercialUssageName": "Allow",
                "licenseName": "CC0",
                "otherLicenseUrl": "https://example.com/custom"
              },
              "humanoid": {
                "humanBones": [
                  { "bone": "hips", "node": 0 },
                  { "bone": "leftThumbProximal", "node": 1 },
                  { "bone": "leftThumbIntermediate", "node": 2 },
                  { "bone": "leftThumbDistal", "node": 3 }
                ]
              }
            }
          }
        }
        """
        let doc = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(json.utf8)))
        #expect(doc.humanoid.nodeIndex(for: .leftThumbMetacarpal) == 1)
        #expect(doc.humanoid.nodeIndex(for: .leftThumbProximal) == 2)
        #expect(doc.humanoid.nodeIndex(for: .leftThumbDistal) == 3)

        // Issue #11: VRM 0.x meta migration enum compliance
        #expect(doc.meta.licenseURL == "https://vrm.dev/licenses/1.0/")
        #expect(doc.meta.otherLicenseUrl == "https://example.com/custom")
        #expect(doc.meta.avatarPermission == "everyone")
        #expect(doc.meta.commercialUsage == "personalProfit")
        #expect(doc.meta.creditNotation == "unnecessary")
        #expect(doc.meta.allowRedistribution == true)
        #expect(doc.meta.modification == "allowModificationRedistribution")
    }

    @Test func vrm1ExtendedColliderInsideFlagAndMetaRoundTrip() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [{ "name": "hips" }, { "name": "tail" }],
          "extensionsUsed": ["VRMC_vrm", "VRMC_springBone", "VRMC_springBone_extended_collider"],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": {
                "name": "MetaRoundTrip",
                "authors": ["Tester"],
                "thirdPartyLicenses": "MIT",
                "licenseUrl": "https://vrm.dev/licenses/1.0/",
                "avatarPermission": "everyone",
                "allowPoliticalOrReligiousUsage": true,
                "allowAntisocialOrHateUsage": false,
                "creditNotation": "required",
                "allowRedistribution": true,
                "modification": "allowModification",
                "otherLicenseUrl": "https://example.com/license"
              },
              "humanoid": {
                "humanBones": { "hips": { "node": 0 } }
              }
            },
            "VRMC_springBone": {
              "specVersion": "1.0",
              "colliders": [
                {
                  "node": 0,
                  "shape": {}
                },
                {
                  "node": 0,
                  "shape": { "sphere": { "offset": [0, 0, 0], "radius": 0 } },
                  "extensions": {
                    "VRMC_springBone_extended_collider": {
                      "specVersion": "1.0",
                      "shape": {
                        "sphere": { "offset": [0, 0.2, 0], "radius": 0.3, "inside": true }
                      }
                    }
                  }
                },
                {
                  "node": 1,
                  "shape": { "sphere": { "offset": [0, 0, 0], "radius": 0 } },
                  "extensions": {
                    "VRMC_springBone_extended_collider": {
                      "specVersion": "1.0",
                      "shape": {
                        "capsule": { "offset": [0, 0, 0], "radius": 0.1, "tail": [0, 0.5, 0], "inside": true }
                      }
                    }
                  }
                }
              ],
              "colliderGroups": [
                { "name": "InsideGroup", "colliders": [1, 2] }
              ],
              "springs": []
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(json.utf8)))
        // Issue #11: all 5 previously dropped VRM 1.0 meta fields preserved
        #expect(doc.meta.thirdPartyLicenses == "MIT")
        #expect(doc.meta.allowPoliticalOrReligiousUsage == true)
        #expect(doc.meta.allowAntisocialOrHateUsage == false)
        #expect(doc.meta.creditNotation == "required")
        #expect(doc.meta.otherLicenseUrl == "https://example.com/license")

        // Issue #12: inside: true decoded & colliderGroups indices remapped after empty collider[0]
        #expect(doc.springBone.colliders.count == 2)
        #expect(doc.springBone.colliderGroups.first?.colliders == [0, 1])
        if case .sphereInside(let offset, let radius) = doc.springBone.colliders[0].shape {
            #expect(approxEqual(offset, SIMD3<Float>(0, 0.2, 0)))
            #expect(abs(radius - 0.3) < 1e-5)
        } else {
            Issue.record("Expected .sphereInside for collider[0]")
        }
        if case .capsuleInside(_, let radius, let tail) = doc.springBone.colliders[1].shape {
            #expect(abs(radius - 0.1) < 1e-5)
            #expect(approxEqual(tail, SIMD3<Float>(0, 0.5, 0)))
        } else {
            Issue.record("Expected .capsuleInside for collider[1]")
        }

        // Export & reload round-trip verifies extensionsUsed + spec-compliant inside: true + all meta fields
        let exported = try VRMExporter.exportVRM1(document: doc)
        let reloaded = try await VRMLoaderCore.load(data: exported)
        #expect(reloaded.gltf.extensionsUsed.contains("VRMC_springBone_extended_collider"))
        #expect(reloaded.meta.thirdPartyLicenses == "MIT")
        #expect(reloaded.meta.allowPoliticalOrReligiousUsage == true)
        #expect(reloaded.meta.creditNotation == "required")
        #expect(reloaded.meta.otherLicenseUrl == "https://example.com/license")
        if case .sphereInside = reloaded.springBone.colliders[0].shape {} else {
            Issue.record("Expected .sphereInside after export round-trip")
        }
        if case .capsuleInside = reloaded.springBone.colliders[1].shape {} else {
            Issue.record("Expected .capsuleInside after export round-trip")
        }
    }
}

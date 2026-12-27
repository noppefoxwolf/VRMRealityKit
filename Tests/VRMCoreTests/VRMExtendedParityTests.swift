import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("UniVRM Extended Parity Tests (Curves, MToon 0->1, Extended Colliders, Validator)")
struct VRMExtendedParityTests {
    @Test func lookAtRangeMapEvaluatesNonLinearHermiteCurve() {
        // S-curve: (0, 0) -> (0.5, 0.25) -> (1.0, 1.0)
        let keyframes = [
            VRMCurveKeyframe(time: 0.0, value: 0.0, inTangent: 0.0, outTangent: 0.0),
            VRMCurveKeyframe(time: 0.5, value: 0.25, inTangent: 1.0, outTangent: 1.0),
            VRMCurveKeyframe(time: 1.0, value: 1.0, inTangent: 2.0, outTangent: 2.0),
        ]
        let map = VRMLookAtRangeMap(inputMaxValue: 90.0, outputScale: 20.0, curveKeyframes: keyframes)
        // At 45 deg (t = 0.5), value is 0.25 -> 0.25 * 20 = 5.0 (whereas linear would be 10.0)
        #expect(abs(map.evaluate(degrees: 45.0) - 5.0) < 1e-4)
        #expect(abs(map.evaluate(degrees: 90.0) - 20.0) < 1e-4)
        #expect(abs(map.evaluate(degrees: 0.0) - 0.0) < 1e-4)
    }

    @Test func mtoon0To1MigrationPreservesExactToonRampBounds() throws {
        // shift0 = -0.2, toony0 = 0.9 -> min0 = -0.2, max0 = -0.08
        // MToon 1.0: edge0 = -(1 - toony1) - shift1, edge1 = (1 - toony1) - shift1
        let (shift1, toony1) = VRMLoaderCore.migrateMToon0Shading(shift0: -0.2, toony0: 0.9)
        let range = 1.0 - toony1
        let edge0 = -range - shift1
        let edge1 = range - shift1
        #expect(abs(edge0 - (-0.2)) < 1e-5)
        #expect(abs(edge1 - (-0.08)) < 1e-5)
    }

    @Test func springBoneExtendedPlaneAndInsideCollidersConstrainTail() {
        // Hair hanging from (0, 1, 0) to (0, 0.8, 0)
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0.1, -0.1732, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )

        // Plane collider at y = 0.95 with normal +Y pushes tip UP above 0.95
        let planeSB = VRMSpringBone(
            colliders: [
                VRMSpringBoneCollider(node: 0, shape: .plane(offset: SIMD3<Float>(0, -0.05, 0), normal: SIMD3<Float>(0, 1, 0)))
            ],
            colliderGroups: [VRMSpringBoneColliderGroup(colliders: [0])],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.01, stiffness: 0.2, gravityPower: 1.0, dragForce: 0.3),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.01, stiffness: 0.2, gravityPower: 1.0, dragForce: 0.3),
                    ],
                    colliderGroups: [0]
                )
            ]
        )

        var runtime = VRMSpringBoneRuntime(springBone: planeSB, graph: graph)
        for _ in 0..<15 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }
        #expect(graph.worldPosition(of: 2).y >= 0.93)

        // Dynamic external collider (e.g. VR hand sphere) pushes tip away
        var graph2 = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0, -0.2, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let emptySB = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.3),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.3),
                    ]
                )
            ]
        )
        var runtime2 = VRMSpringBoneRuntime(springBone: emptySB, graph: graph2)
        runtime2.setExternalCollider(VRMExternalSpringBoneCollider(
            id: "rightHand",
            shape: .sphere(offset: SIMD3<Float>(0.02, 0.8, 0), radius: 0.1)
        ))
        for _ in 0..<10 {
            runtime2.update(deltaTime: 1.0 / 60.0, graph: &graph2)
        }
        #expect(vrmLength(graph2.worldPosition(of: 2) - SIMD3<Float>(0.02, 0.8, 0)) >= 0.115)
    }

    @Test func springBoneSphereInsideColliderKeepsTailInsideVolume() {
        // Horizontal hair from (0, 1, 0) to (0.3, 1, 0), constrained inside sphere of radius 0.25 at (0, 1, 0)
        // Wait: tail is at distance 0.2 from head (0,1,0), sphereInside centered at (-0.1, 1, 0) with radius 0.25 -> max x is 0.15
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0.2, 0, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let sb = VRMSpringBone(
            colliders: [
                VRMSpringBoneCollider(node: 0, shape: .sphereInside(offset: SIMD3<Float>(0.0, 0.15, 0), radius: 0.25))
            ],
            colliderGroups: [VRMSpringBoneColliderGroup(colliders: [0])],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.3),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.3),
                    ],
                    colliderGroups: [0]
                )
            ]
        )
        var runtime = VRMSpringBoneRuntime(springBone: sb, graph: graph)
        for _ in 0..<15 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }
        let distFromCenter = vrmLength(graph.worldPosition(of: 2) - SIMD3<Float>(0.0, 1.15, 0))
        // Must be pulled inside radius - hitRadius = 0.23
        #expect(distFromCenter <= 0.24)
    }

    @Test func validatorReportsMissingRequiredHumanoidBones() async throws {
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [{ "name": "Hips" }],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": { "name": "", "authors": [], "licenseUrl": "https://vrm.dev/licenses/1.0/" },
              "humanoid": { "humanBones": { "hips": { "node": 0 } } }
            }
          }
        }
        """
        let glb = GLBWriter.write(json: Data(json.utf8))
        let doc = try await VRMLoaderCore.load(data: glb)
        let report = VRMValidator.validate(doc)

        #expect(report.isValid == false)
        #expect(report.errors.contains { $0.code == "HUMANOID_MISSING_REQUIRED_BONES" })
        #expect(report.warnings.contains { $0.code == "META_EMPTY_NAME" })
    }
}

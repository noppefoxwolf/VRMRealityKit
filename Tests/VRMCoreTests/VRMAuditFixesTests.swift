import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Deep Audit Fixes (#31, #32, #33)")
struct VRMAuditFixesTests {

    @Test("STEP interpolation uses half-open interval [t0, t1) at exact keyframe timestamps")
    func testStepInterpolationHalfOpenInterval() {
        let track = VRMVec3Track(
            times: [0.0, 1.0, 2.0],
            values: [
                SIMD3<Float>(0, 0, 0),
                SIMD3<Float>(1, 0, 0),
                SIMD3<Float>(2, 0, 0),
            ],
            interpolation: .step
        )
        #expect(track.sample(at: 0.5).x == 0)
        #expect(track.sample(at: 1.0).x == 1)
        #expect(track.sample(at: 1.5).x == 1)
        #expect(track.sample(at: 2.0).x == 2)
    }

    @Test("VRMNormalizedRig does not double-apply missing chest rotation onto neck/shoulders")
    func testNormalizedRigMissingChestSingleApplication() throws {
        // Hierarchy: 0 (hips) -> 1 (spine) -> 2 (upperChest) -> 3 (neck) -> 4 (head)
        // chest is missing, upperChest is present
        let rest = Array(repeating: VRMTransform.identity, count: 5)
        var graph = VRMNodeGraph(
            restTransforms: rest,
            parents: [nil, 0, 1, 2, 3],
            children: [[1], [2], [3], [4], []]
        )
        let humanoid = VRMHumanoid(humanBones: [
            .hips: 0,
            .spine: 1,
            .upperChest: 2,
            .neck: 3,
            .head: 4,
        ])
        var rig = VRMNormalizedRig(humanoid: humanoid, restGraph: graph)
        let rot30 = VRMQuaternion(angle: Float.pi / 6, axis: SIMD3<Float>(0, 1, 0))
        rig.setNormalizedRotation(rot30, for: .chest)
        rig.apply(to: &graph)

        // upperChest gets rot30; neck stays identity (not rot30 again!)
        let ucRot = graph.localTransforms[2].rotation
        let neckRot = graph.localTransforms[3].rotation
        #expect(abs(ucRot.y - rot30.y) < 1e-4)
        #expect(abs(neckRot.w - 1.0) < 1e-4)
    }

    @Test("VRMExpressionRuntime clamps morph weights once after full summation")
    func testExpressionPostSumClamping() {
        let exprA = VRMExpression(morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 0, weight: 0.8)])
        let exprB = VRMExpression(morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 0, weight: 0.6)])
        let exprC = VRMExpression(morphTargetBinds: [VRMMorphTargetBind(node: 0, index: 0, weight: -0.5)])
        var runtime = VRMExpressionRuntime(expressions: [
            .custom("a"): exprA,
            .custom("b"): exprB,
            .custom("c"): exprC,
        ])
        runtime.setWeight(1.0, for: .custom("a"))
        runtime.setWeight(1.0, for: .custom("b"))
        runtime.setWeight(1.0, for: .custom("c"))

        let eval = runtime.evaluate()
        // Sum is 0.8 + 0.6 - 0.5 = 0.9 regardless of dictionary iteration order!
        let w = eval.morphWeights[VRMMorphTargetKey(node: 0, index: 0)] ?? -1
        #expect(abs(w - 0.9) < 1e-4)
    }

    @Test("SpringBone update with deltaTime == 0 preserves current tail rotation instead of snapping to rest")
    func testSpringBoneZeroDeltaTimePreservesPose() {
        let rest: [VRMTransform] = [
            .identity,
            VRMTransform(translation: SIMD3<Float>(0, -0.2, 0), rotation: .identity, scale: SIMD3<Float>(1, 1, 1)),
            VRMTransform(translation: SIMD3<Float>(0, -0.2, 0), rotation: .identity, scale: SIMD3<Float>(1, 1, 1)),
        ]
        var graph = VRMNodeGraph(restTransforms: rest, parents: [nil, 0, 1], children: [[1], [2], []])
        let sb = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 0.1, gravityPower: 0.0, dragForce: 0.2),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 0.1, gravityPower: 0.0, dragForce: 0.2),
                    ],
                    colliderGroups: []
                ),
            ]
        )
        var runtime = VRMSpringBoneRuntime(
            springBone: sb,
            graph: graph,
            configuration: VRMSpringBoneConfiguration(externalForce: SIMD3<Float>(5, 0, 0))
        )

        // Advance several frames so spring bends under wind
        for _ in 0..<10 {
            graph.localTransforms = graph.restTransforms
            graph.updateWorldTransforms()
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }
        let bentRot = graph.localTransforms[1].rotation
        #expect(abs(bentRot.w - 1.0) > 1e-3)

        // Now reset localTransforms and step with deltaTime == 0 -> must preserve bentRot!
        graph.localTransforms = graph.restTransforms
        graph.updateWorldTransforms()
        runtime.update(deltaTime: 0.0, graph: &graph)
        let afterZero = graph.localTransforms[1].rotation
        let dot = abs(bentRot.x * afterZero.x + bentRot.y * afterZero.y + bentRot.z * afterZero.z + bentRot.w * afterZero.w)
        #expect(dot > 0.999)
    }

    @Test("GLBParser.parse handles non-zero startIndex Data slices cleanly")
    func testGLBParserSliceData() throws {
        let json = try JSONSerialization.data(withJSONObject: ["asset": ["version": "2.0"]])
        let glb = GLBWriter.write(json: json, binary: Data([1, 2, 3, 4]))
        var prefixed = Data([0xFF, 0xFE, 0xFD, 0xFC])
        prefixed.append(glb)
        let slice = prefixed[4...]
        let parsed = try GLBParser.parse(slice)
        #expect(parsed.binaryChunk == Data([1, 2, 3, 4]))
    }
}

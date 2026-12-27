import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Batch 3 Expression, LookAt & VRMA (#16-#18) Parity Tests")
struct VRMBatch3ParityTests {
    private func approxEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, eps: Float = 1e-3) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps && abs(a.z - b.z) < eps
    }

    @Test func binaryExpressionForcedToZeroUnderAnyBlendOverride() {
        let expressions: [VRMExpressionKey: VRMExpression] = [
            .preset(.happy): VRMExpression(
                overrideBlink: .blend
            ),
            .preset(.blink): VRMExpression(
                isBinary: true
            ),
        ]
        var runtime = VRMExpressionRuntime(expressions: expressions)
        runtime.setWeight(0.25, for: .preset(.happy))
        runtime.setWeight(1.0, for: .preset(.blink))

        let eval = runtime.evaluate()
        // Per VRMC_vrm-1.0, binary blink MUST be suppressed completely to 0.0 when blinkMultiplier < 1.0
        #expect((eval.effectiveWeights[.preset(.blink)] ?? 0.0) == 0.0)
    }

    @Test func lookAtSpaceCompensatesHeadRestRotationAndPostRangeMapMultiplier() {
        // Head has a 90 deg rest rotation around Y; LookAt space must remove head rest rotation so +Z is still forward
        let headRestRot = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1.5, 0), rotation: headRestRot),
                VRMTransform(translation: SIMD3<Float>(0.03, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(-0.03, 0, 0)),
            ],
            parents: [nil, 0, 0],
            children: [[1, 2], [], []]
        )
        let lookAt = VRMLookAt(
            offsetFromHeadBone: .zero,
            type: .bone,
            rangeMapHorizontalInner: VRMLookAtRangeMap(inputMaxValue: 30, outputScale: 10),
            rangeMapHorizontalOuter: VRMLookAtRangeMap(inputMaxValue: 30, outputScale: 20),
            rangeMapVerticalDown: VRMLookAtRangeMap(inputMaxValue: 30, outputScale: 10),
            rangeMapVerticalUp: VRMLookAtRangeMap(inputMaxValue: 30, outputScale: 10)
        )
        var runtime = VRMLookAtRuntime(lookAt: lookAt, headNode: 0, leftEyeNode: 1, rightEyeNode: 2, restGraph: graph)
        // Straight ahead (+Z) -> yaw should be ~0 despite head having 90 deg rest rotation
        runtime.target = .worldPosition(SIMD3<Float>(0, 1.5, 2.0))
        runtime.apply(to: &graph, multiplier: 1.0)
        // Left eye world rotation should remain aligned with rest model forward (+Z)
        let restEyeRot = graph.restTransforms[1].rotation
        let diff = abs(vrmDot(
            graph.localTransforms[1].rotation.act(SIMD3<Float>(0, 0, 1)),
            restEyeRot.act(SIMD3<Float>(0, 0, 1))
        ))
        #expect(diff > 0.999)

        // Saturated input (90 deg > inputMaxValue 30 deg) with multiplier 0.5 must attenuate output to 50%
        runtime.target = .angles(yawDegrees: 90, pitchDegrees: 0)
        runtime.apply(to: &graph, multiplier: 0.5)
        let worldLeftEye = graph.modelMatrices[1].decomposedTransform().rotation
        let leftDir = worldLeftEye.act(SIMD3<Float>(0, 0, 1))
        let yawDeg = atan2(leftDir.x, leftDir.z) * (180.0 / .pi)
        // Head rest yaw is +90 deg; outer outputScale 20 deg * 0.5 = +10 deg -> +100 deg total (not +110 deg!)
        #expect(abs(yawDeg - 100.0) < 0.5)
    }

    @Test func normalizedRigTransformsHipsDeltaIntoParentSpaceAndComposesMissingOptionalBones() {
        // Parent (Node 0) is rotated +90 deg around Y; Hips (Node 1) is child of Node 0
        let parentRot = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(rotation: parentRot),
                VRMTransform(translation: SIMD3<Float>(0, 1.0, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0.2, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0.3, 0)),
            ],
            parents: [nil, 0, 1, 2],
            children: [[1], [2], [3], []]
        )
        // Avatar has hips(1), spine(2), head(3) — intentionally omits optional neck
        let humanoid = VRMHumanoid(humanBones: [.hips: 1, .spine: 2, .head: 3])
        var rig = VRMNormalizedRig(humanoid: humanoid, restGraph: graph)

        // Move hips +1.0 along +Z in Model Space
        rig.setNormalizedHipsTranslationDelta(SIMD3<Float>(0, 0, 1.0), sourceHipsHeight: 1.0)
        // Rotate missing optional neck by 30 deg around Y -> must compose onto head
        rig.setNormalizedRotation(VRMQuaternion(angle: .pi / 6, axis: SIMD3<Float>(0, 1, 0)), for: .neck)
        rig.apply(to: &graph)

        // Model-space hips position must be (0, 1.0, 1.0) despite rotated parent
        let hipsModelPos = graph.modelMatrices[1].transformPoint(.zero)
        #expect(approxEqual(hipsModelPos, SIMD3<Float>(0, 1.0, 1.0)))

        // Parent rest yaw is +90 deg; composed +30 deg from missing neck -> +120 deg total
        let headForward = graph.modelMatrices[3].decomposedTransform().rotation.act(SIMD3<Float>(0, 0, 1))
        let headYaw = atan2(headForward.x, headForward.z) * (180.0 / .pi)
        #expect(abs(headYaw - 120.0) < 0.5)
    }

    @Test func animationPlayerStopClearsClipSeekAndLookAtRotationWorks() async throws {
        let avatarJSON = """
        {
          "asset": { "version": "2.0" },
          "nodes": [{ "name": "hips", "translation": [0, 1.0, 0] }, { "name": "head", "translation": [0, 0.5, 0] }],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": { "name": "AnimTarget", "authors": ["Test"], "licenseUrl": "https://vrm.dev/licenses/1.0/" },
              "humanoid": { "humanBones": { "hips": { "node": 0 }, "head": { "node": 1 } } },
              "lookAt": { "type": "expression" }
            }
          }
        }
        """
        let doc = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(avatarJSON.utf8)))
        var pipeline = try VRMUpdatePipeline(document: doc)

        let lookLeftRot = VRMQuaternion(angle: .pi / 6, axis: SIMD3<Float>(0, 1, 0))
        let clip = VRMAnimationClip(
            name: "GazeClip",
            duration: 1.0,
            hipsHeight: 1.0,
            hipsRestTranslation: SIMD3<Float>(0, 1, 0),
            hipsTranslationTrack: nil,
            humanoidRotationTracks: [:],
            expressionTracks: [:],
            lookAtRotationTrack: VRMQuatTrack(times: [0, 1], values: [lookLeftRot, lookLeftRot], interpolation: .linear)
        )

        var player = VRMAnimationPlayer()
        player.play(clip, fadeDuration: 0, loop: false)
        player.seek(to: 0.5)
        #expect(abs(player.currentTime - 0.5) < 1e-5)

        player.update(deltaTime: 0, applyingTo: &pipeline)
        if case .angles(let yaw, _) = pipeline.lookAt.target {
            #expect(abs(yaw - 30.0) < 0.5)
        } else {
            Issue.record("Expected .angles LookAt target from VRMA rotation track")
        }

        // Stopping must clear currentClip so subsequent updates do not overwrite pipeline
        player.stop()
        #expect(player.currentClip == nil)
        pipeline.lookAt.target = .none
        player.update(deltaTime: 0.1, applyingTo: &pipeline)
        #expect(pipeline.lookAt.target == .none)
    }
}

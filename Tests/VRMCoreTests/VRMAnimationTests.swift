import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("VRMC_vrm_animation (.vrma) Loader & Player Tests")
struct VRMAnimationTests {
    private func appendFloats(_ data: inout Data, _ values: [Float]) {
        for v in values {
            var le = v.bitPattern.littleEndian
            Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
    }

    @Test func loadsAndPlaysVRMAAnimationDrivingHumanoidExpressionsAndLookAt() async throws {
        // Build a real synthetic .vrma GLB binary:
        // Node 0: hips (at y=1.0, jumps to y=1.4 at t=1.0)
        // Node 1: head (rotates 0 -> +90 deg Y at t=1.0)
        // Node 2: happy expression node (translation.x goes 0.0 -> 1.0 at t=1.0)
        // Node 3: lookAt target node (translation goes (0,1.5,2) -> (2,1.5,2))
        var bin = Data()
        // bv 0: times [0.0, 1.0] (8 bytes)
        appendFloats(&bin, [0.0, 1.0])
        // bv 1: hips translation (2 x VEC3 = 24 bytes)
        appendFloats(&bin, [0, 1.0, 0,   0, 1.4, 0])
        // bv 2: head rotation (2 x VEC4 quat = 32 bytes): identity -> +90 deg Y
        let q90 = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        appendFloats(&bin, [0, 0, 0, 1,   q90.x, q90.y, q90.z, q90.w])
        // bv 3: happy expression translation (2 x VEC3 = 24 bytes)
        appendFloats(&bin, [0, 0, 0,   1.0, 0, 0])
        // bv 4: lookAt translation (2 x VEC3 = 24 bytes)
        appendFloats(&bin, [0, 1.5, 2,   2, 1.5, 2])

        let json = """
        {
          "asset": { "version": "2.0" },
          "extensionsUsed": ["VRMC_vrm_animation"],
          "nodes": [
            { "name": "Hips", "translation": [0, 1.0, 0], "children": [1] },
            { "name": "Head", "translation": [0, 0.5, 0] },
            { "name": "ExprHappy" },
            { "name": "LookAtTarget" }
          ],
          "buffers": [{ "byteLength": \(bin.count) }],
          "bufferViews": [
            { "buffer": 0, "byteOffset": 0, "byteLength": 8 },
            { "buffer": 0, "byteOffset": 8, "byteLength": 24 },
            { "buffer": 0, "byteOffset": 32, "byteLength": 32 },
            { "buffer": 0, "byteOffset": 64, "byteLength": 24 },
            { "buffer": 0, "byteOffset": 88, "byteLength": 24 }
          ],
          "accessors": [
            { "bufferView": 0, "componentType": 5126, "count": 2, "type": "SCALAR" },
            { "bufferView": 1, "componentType": 5126, "count": 2, "type": "VEC3" },
            { "bufferView": 2, "componentType": 5126, "count": 2, "type": "VEC4" },
            { "bufferView": 3, "componentType": 5126, "count": 2, "type": "VEC3" },
            { "bufferView": 4, "componentType": 5126, "count": 2, "type": "VEC3" }
          ],
          "animations": [
            {
              "name": "Greeting",
              "channels": [
                { "sampler": 0, "target": { "node": 0, "path": "translation" } },
                { "sampler": 1, "target": { "node": 1, "path": "rotation" } },
                { "sampler": 2, "target": { "node": 2, "path": "translation" } },
                { "sampler": 3, "target": { "node": 3, "path": "translation" } }
              ],
              "samplers": [
                { "input": 0, "interpolation": "LINEAR", "output": 1 },
                { "input": 0, "interpolation": "LINEAR", "output": 2 },
                { "input": 0, "interpolation": "LINEAR", "output": 3 },
                { "input": 0, "interpolation": "LINEAR", "output": 4 }
              ]
            }
          ],
          "extensions": {
            "VRMC_vrm_animation": {
              "specVersion": "1.0",
              "humanoid": {
                "humanBones": {
                  "hips": { "node": 0 },
                  "head": { "node": 1 }
                }
              },
              "expressions": {
                "preset": {
                  "happy": { "node": 2 }
                }
              },
              "lookAt": { "node": 3 }
            }
          }
        }
        """

        let vrmaData = GLBWriter.write(json: Data(json.utf8), binary: bin)
        let clip = try VRMALoader.load(data: vrmaData)
        #expect(clip.name == "Greeting")
        #expect(abs(clip.duration - 1.0) < 1e-5)
        #expect(clip.humanoidRotationTracks[.head] != nil)
        #expect(clip.expressionTracks[.preset(.happy)] != nil)

        // Create a target VRM avatar (with hips at y=0.5 -> half height)
        let avatarJSON = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "Hips", "translation": [0, 0.5, 0], "children": [1] },
            { "name": "Head", "translation": [0, 0.3, 0] }
          ],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": { "name": "Chibi", "authors": ["Test"], "licenseUrl": "https://vrm.dev/licenses/1.0/" },
              "humanoid": { "humanBones": { "hips": { "node": 0 }, "head": { "node": 1 } } },
              "expressions": {
                "preset": {
                  "happy": { "morphTargetBinds": [{ "node": 1, "index": 0, "weight": 1.0 }] }
                }
              }
            }
          }
        }
        """
        let doc = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(avatarJSON.utf8)))
        var pipeline = try VRMUpdatePipeline(document: doc)

        var player = VRMAnimationPlayer()
        player.play(clip)
        // Advance to t = 0.5 (midpoint)
        player.update(deltaTime: 0.5, applyingTo: &pipeline)
        let frame = pipeline.update(deltaTime: 1.0 / 60.0)

        // Happy expression at t=0.5 should be 0.5
        #expect(abs((frame.expressionEvaluation.morphWeights[VRMMorphTargetKey(node: 1, index: 0)] ?? 0) - 0.5) < 1e-4)
        // Head rotated 45 deg around Y
        let headForward = pipeline.nodeGraph.localTransforms[1].rotation.act(SIMD3<Float>(0, 0, 1))
        #expect(abs(headForward.x - sin(.pi / 4)) < 1e-4)
        // Chibi hips height (0.5) scaled jump delta: +0.2 * (0.5 / 1.0) = +0.1 -> y = 0.6
        #expect(abs(pipeline.nodeGraph.worldPosition(of: 0).y - 0.6) < 1e-4)
        // LookAt target at t=0.5 should be (1.0, 1.5, 2.0)
        if case .worldPosition(let target) = pipeline.lookAt.target {
            #expect(abs(target.x - 1.0) < 1e-4)
        } else {
            Issue.record("Expected worldPosition LookAt target from VRMA")
        }
    }

    @Test func evaluatesStepAndCubicSplineTracksAccurately() {
        let stepTrack = VRMVec3Track(
            times: [0.0, 1.0],
            values: [SIMD3<Float>(0, 0, 0), SIMD3<Float>(10, 0, 0)],
            interpolation: .step
        )
        #expect(stepTrack.sample(at: 0.9) == SIMD3<Float>(0, 0, 0))
        #expect(stepTrack.sample(at: 1.0) == SIMD3<Float>(10, 0, 0))

        // CUBICSPLINE packs [inTangent, value, outTangent] per keyframe
        let splineTrack = VRMVec3Track(
            times: [0.0, 1.0],
            values: [
                SIMD3<Float>(0, 0, 0), SIMD3<Float>(0, 0, 0), SIMD3<Float>(0, 0, 0),
                SIMD3<Float>(0, 0, 0), SIMD3<Float>(2, 0, 0), SIMD3<Float>(0, 0, 0),
            ],
            interpolation: .cubicSpline
        )
        // Smoothstep at t=0.5 is exactly midpoint = 1.0
        #expect(abs(splineTrack.sample(at: 0.5).x - 1.0) < 1e-4)
    }
}

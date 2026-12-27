import Foundation
import Testing
@testable import VRMCore

@Suite("VRMUpdatePipeline Integration Tests")
struct VRMUpdatePipelineTests {
    private func makeGLB(json: String) -> Data {
        var jsonData = Data(json.utf8)
        while jsonData.count % 4 != 0 { jsonData.append(0x20) }
        var out = Data()
        func le(_ v: UInt32) {
            var x = v.littleEndian
            Swift.withUnsafeBytes(of: &x) { out.append(contentsOf: $0) }
        }
        le(0x46546C67); le(2); le(UInt32(12 + 8 + jsonData.count))
        le(UInt32(jsonData.count)); le(0x4E4F534A)
        out.append(jsonData)
        return out
    }

    @Test func executesOfficialVRM1UpdateOrderEndToEnd() async throws {
        // Node 0: Hips, Node 1: Head (child of 0), Node 2: LeftEye (child of 1),
        // Node 3: HairRoot (child of 1), Node 4: HairTip (child of 3),
        // Node 5: ConstrainedNode (follows Head rotation at 0.5 weight)
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "Hips", "translation": [0, 1.0, 0], "children": [1, 5] },
            { "name": "Head", "translation": [0, 0.5, 0], "children": [2, 3] },
            { "name": "LeftEye", "translation": [0.03, 0.05, 0.05] },
            { "name": "HairRoot", "translation": [0, 0.0, -0.1], "children": [4] },
            { "name": "HairTip", "translation": [0.2, 0.0, 0.0] },
            {
              "name": "Necklace",
              "translation": [0, 0.3, 0],
              "extensions": {
                "VRMC_node_constraint": {
                  "specVersion": "1.0",
                  "constraint": {
                    "rotation": { "source": 1, "weight": 0.5 }
                  }
                }
              }
            }
          ],
          "extensions": {
            "VRMC_vrm": {
              "specVersion": "1.0",
              "meta": { "name": "PipelineTest", "authors": ["Test"], "licenseUrl": "https://vrm.dev/licenses/1.0/" },
              "humanoid": {
                "humanBones": {
                  "hips": { "node": 0 },
                  "head": { "node": 1 },
                  "leftEye": { "node": 2 }
                }
              },
              "lookAt": {
                "offsetFromHeadBone": [0, 0.05, 0],
                "type": "bone",
                "rangeMapHorizontalOuter": { "inputMaxValue": 90, "outputScale": 20 }
              },
              "expressions": {
                "preset": {
                  "happy": {
                    "morphTargetBinds": [{ "node": 1, "index": 0, "weight": 1.0 }],
                    "overrideLookAt": "block"
                  }
                }
              }
            },
            "VRMC_springBone": {
              "specVersion": "1.0",
              "springs": [
                {
                  "name": "Hair",
                  "joints": [
                    { "node": 3, "stiffness": 0.4, "gravityPower": 2.0, "gravityDir": [0, -1, 0], "dragForce": 0.3 },
                    { "node": 4, "stiffness": 0.4, "gravityPower": 2.0, "gravityDir": [0, -1, 0], "dragForce": 0.3 }
                  ]
                }
              ]
            }
          }
        }
        """

        let doc = try await VRMLoaderCore.load(data: makeGLB(json: json))
        var pipeline = try VRMUpdatePipeline(document: doc)

        // 1. Pose head +60 deg Y
        pipeline.setHumanoidBoneRotation(.head, VRMQuaternion(angle: .pi / 3, axis: SIMD3<Float>(0, 1, 0)))
        // 2. Set LookAt world target, but also set happy (overrideLookAt: .block)
        pipeline.lookAt.target = .worldPosition(SIMD3<Float>(2, 1.55, 2))
        pipeline.expressions.setWeight(1.0, for: .preset(.happy))

        let frame = pipeline.update(deltaTime: 1.0 / 60.0)

        // Happy morph weight active
        #expect(frame.expressionEvaluation.morphWeights[VRMMorphTargetKey(node: 1, index: 0)] == 1.0)
        // LookAt was blocked by happy (overrideLookAt: .block) -> leftEye stays at rest rotation
        #expect(pipeline.nodeGraph.localTransforms[2].rotation == VRMQuaternion.identity)
        // Constraint on node 5 rotated half of Head's 60 deg = 30 deg
        let necklaceForward = pipeline.nodeGraph.localTransforms[5].rotation.act(SIMD3<Float>(0, 0, 1))
        #expect(abs(necklaceForward.x - sin(.pi / 6)) < 1e-4)

        // Run 20 more frames so SpringBone hair drops under gravity
        for _ in 0..<20 {
            _ = pipeline.update(deltaTime: 1.0 / 60.0)
        }
        #expect(pipeline.nodeGraph.worldPosition(of: 4).y < 1.48)
        #expect(pipeline.elapsedTime > 0.3)
    }
}

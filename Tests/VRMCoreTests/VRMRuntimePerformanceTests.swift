import Foundation
import simd
import Testing
@testable import VRMCore

@Suite("VRMCore Runtime Performance Benchmarks")
struct VRMRuntimePerformanceTests {

    @Test("Benchmark VRMSpringBoneRuntime with multiple chains, colliders, and centerNode")
    func benchmarkSpringBone() {
        // Build a synthetic node hierarchy:
        // node 0 = root/center, nodes 1..4 = collider hosts, nodes 5..44 = 5 chains of 8 joints each
        let chainCount = 5
        let jointsPerChain = 8
        let colliderHostCount = 4
        let totalNodes = 1 + colliderHostCount + chainCount * jointsPerChain

        var restTransforms = [VRMTransform](repeating: .identity, count: totalNodes)
        var parents = [Int?](repeating: nil, count: totalNodes)
        var children = [[Int]](repeating: [], count: totalNodes)

        for c in 1...colliderHostCount {
            parents[c] = 0
            children[0].append(c)
            restTransforms[c].translation = SIMD3<Float>(Float(c) * 0.1 - 0.25, 1.0, 0.0)
        }

        var colliders: [VRMSpringBoneCollider] = []
        for c in 1...colliderHostCount {
            colliders.append(VRMSpringBoneCollider(node: c, shape: .sphere(offset: .zero, radius: 0.12)))
            colliders.append(VRMSpringBoneCollider(node: c, shape: .capsule(offset: SIMD3<Float>(0, -0.1, 0), radius: 0.08, tail: SIMD3<Float>(0, 0.1, 0))))
        }
        let colliderGroup = VRMSpringBoneColliderGroup(name: "body", colliders: Array(0..<colliders.count))

        var springs: [VRMSpringBoneSpring] = []
        var nextNode = 1 + colliderHostCount
        for s in 0..<chainCount {
            var joints: [VRMSpringBoneJoint] = []
            var prev = 0
            for j in 0..<jointsPerChain {
                let idx = nextNode
                nextNode += 1
                parents[idx] = prev
                children[prev].append(idx)
                restTransforms[idx].translation = (j == 0)
                    ? SIMD3<Float>(Float(s) * 0.08 - 0.16, 1.4, -0.1)
                    : SIMD3<Float>(0, -0.08, 0)
                joints.append(VRMSpringBoneJoint(
                    node: idx,
                    hitRadius: 0.03,
                    stiffness: 1.0,
                    gravityPower: 0.5,
                    gravityDir: SIMD3<Float>(0, -1, 0),
                    dragForce: 0.4
                ))
                prev = idx
            }
            springs.append(VRMSpringBoneSpring(
                name: "hair_\(s)",
                joints: joints,
                colliderGroups: [0],
                center: 0
            ))
        }

        let springBone = VRMSpringBone(colliders: colliders, colliderGroups: [colliderGroup], springs: springs)
        var graph = VRMNodeGraph(restTransforms: restTransforms, parents: parents, children: children)
        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)

        let clock = ContinuousClock()
        let frames = 600
        let elapsed = clock.measure {
            for f in 0..<frames {
                let angle = sin(Float(f) * 0.05) * 0.2
                graph.localTransforms[0].rotation = VRMQuaternion(angle: angle, axis: SIMD3<Float>(0, 1, 0))
                graph.updateWorldTransforms()
                runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
            }
        }
        #expect(graph.worldPosition(of: 5).y.isFinite)
        print("[BENCH][CPU] VRMSpringBoneRuntime (\(chainCount) chains x \(jointsPerChain) joints, \(colliders.count) colliders) x\(frames) frames: \(elapsed)")
    }

    @Test("Benchmark VRMExpressionRuntime.evaluate (idle and active)")
    func benchmarkExpressions() {
        var exprs: [VRMExpressionKey: VRMExpression] = [:]
        for preset in [VRMExpressionPreset.happy, .angry, .blink, .aa, .ih, .ou, .ee, .oh] {
            exprs[.preset(preset)] = VRMExpression(
                morphTargetBinds: [
                    VRMMorphTargetBind(node: 0, index: 0, weight: 1.0),
                    VRMMorphTargetBind(node: 0, index: 1, weight: 0.5),
                ]
            )
        }
        var runtime = VRMExpressionRuntime(expressions: exprs)
        let clock = ContinuousClock()
        let iterations = 10_000

        let idleElapsed = clock.measure {
            for _ in 0..<iterations {
                let eval = runtime.evaluate()
                #expect(eval.morphWeights.isEmpty)
            }
        }

        runtime.setWeight(0.8, for: .preset(.happy))
        runtime.setWeight(0.4, for: .preset(.aa))
        let activeElapsed = clock.measure {
            for _ in 0..<iterations {
                let eval = runtime.evaluate()
                #expect(!eval.morphWeights.isEmpty)
            }
        }
        print("[BENCH][CPU] VRMExpressionRuntime.evaluate x\(iterations): idle=\(idleElapsed), active=\(activeElapsed)")
    }
}

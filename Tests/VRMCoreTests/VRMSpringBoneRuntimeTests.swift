import Foundation
import Testing
@testable import VRMCore

@Suite("VRMSpringBoneRuntime Verlet Physics Tests")
struct VRMSpringBoneRuntimeTests {
    @Test func gravityPullsHorizontalSpringBoneDownwardWhilePreservingLength() {
        // Node 0: Root at origin, Node 1: HairRoot at (0, 1, 0), Node 2: HairTip at (0.2, 0, 0) local
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0.2, 0, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let springBone = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    name: "Hair",
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 0.5, gravityPower: 2.0, gravityDir: SIMD3<Float>(0, -1, 0), dragForce: 0.3),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 0.5, gravityPower: 2.0, gravityDir: SIMD3<Float>(0, -1, 0), dragForce: 0.3),
                    ]
                )
            ]
        )

        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)
        let initialTipY = graph.worldPosition(of: 2).y
        #expect(abs(initialTipY - 1.0) < 1e-5)

        for _ in 0..<30 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }

        let tipPos = graph.worldPosition(of: 2)
        let rootPos = graph.worldPosition(of: 1)
        // Tip dropped due to gravity
        #expect(tipPos.y < initialTipY - 0.05)
        // Bone length is strictly preserved (0.2m)
        #expect(abs(vrmLength(tipPos - rootPos) - 0.2) < 1e-4)
    }

    @Test func sphereColliderPushesSpringBoneOutOfCollisionVolume() {
        // Vertical hair hanging straight down from (0, 1, 0) to (0, 0.8, 0)
        // Sphere collider placed right at (0, 0.8, 0) with radius 0.1
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0, -0.2, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let springBone = VRMSpringBone(
            colliders: [
                VRMSpringBoneCollider(node: 0, shape: .sphere(offset: SIMD3<Float>(0.02, -0.2, 0), radius: 0.1))
            ],
            colliderGroups: [
                VRMSpringBoneColliderGroup(name: "Head", colliders: [0])
            ],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 1.0, gravityPower: 0.0, dragForce: 0.4),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 1.0, gravityPower: 0.0, dragForce: 0.4),
                    ],
                    colliderGroups: [0]
                )
            ]
        )

        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)
        for _ in 0..<10 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }

        let colliderCenter = SIMD3<Float>(0.02, 0.8, 0)
        let tipPos = graph.worldPosition(of: 2)
        let dist = vrmLength(tipPos - colliderCenter)
        // Distance must be >= colliderRadius (0.1) + hitRadius (0.02) = 0.12 (with tiny length-constraint tolerance)
        #expect(dist >= 0.115)
    }

    @Test func capsuleColliderPushesSpringBoneOutsideSegment() {
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0, -0.2, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let springBone = VRMSpringBone(
            colliders: [
                VRMSpringBoneCollider(
                    node: 0,
                    shape: .capsule(
                        offset: SIMD3<Float>(0.01, -0.1, 0),
                        radius: 0.08,
                        tail: SIMD3<Float>(0.01, -0.3, 0)
                    )
                )
            ],
            colliderGroups: [VRMSpringBoneColliderGroup(colliders: [0])],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.4),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.4),
                    ],
                    colliderGroups: [0]
                )
            ]
        )

        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)
        for _ in 0..<10 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }

        let tipPos = graph.worldPosition(of: 2)
        // Pushed away in -X from the capsule centered at x = 0.01
        #expect(tipPos.x < -0.05)
    }

    @Test func externalWindForceDeflectsSpringBoneAndResetRestoresState() {
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, -0.3, 0)),
            ],
            parents: [nil, 0],
            children: [[1], []]
        )
        let springBone = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 0, hitRadius: 0.01, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.3),
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.01, stiffness: 0.5, gravityPower: 0.0, dragForce: 0.3),
                    ]
                )
            ]
        )

        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)
        runtime.configuration.externalForce = SIMD3<Float>(5.0, 0, 0)
        for _ in 0..<20 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }
        #expect(graph.worldPosition(of: 1).x > 0.1)

        // Reset restores cleanly without explosion
        graph.resetToRestPose()
        runtime.reset(graph: graph)
        runtime.configuration.externalForce = .zero
        runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        #expect(abs(graph.worldPosition(of: 1).x) < 1e-3)
    }
}

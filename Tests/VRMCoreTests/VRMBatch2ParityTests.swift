import Foundation
import Testing
@testable import VRMCore
@testable import VRMGLTF

@Suite("Batch 2 SpringBone & NodeConstraint (#13-#15) Parity Tests")
struct VRMBatch2ParityTests {
    private func approxEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, eps: Float = 1e-3) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps && abs(a.z - b.z) < eps
    }

    @Test func springBoneCenterSpaceStableUnderScaledAvatarAndScalesBoneLength() {
        // Node 0: Center/Root, Node 1: HairRoot at (0,1,0), Node 2: HairTip at (0,-0.2,0) local
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: .zero),
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0, -0.2, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        // Scale entire avatar down to 0.25x (tabletop/visionOS scale)
        graph.modelRootTransform = VRMTransform(scale: SIMD3<Float>(0.25, 0.25, 0.25))
        graph.updateWorldTransforms()

        let springBone = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    name: "ScaledHair",
                    joints: [
                        VRMSpringBoneJoint(node: 1, hitRadius: 0.02, stiffness: 1.0, gravityPower: 0.0, dragForce: 0.4),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.02, stiffness: 1.0, gravityPower: 0.0, dragForce: 0.4),
                    ],
                    center: 0
                )
            ]
        )

        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)
        let expectedTip = graph.worldPosition(of: 2)
        for _ in 0..<20 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }
        // Under zero gravity & rest pose, scaled center-space must NOT explode or drift
        let tipAfter = graph.worldPosition(of: 2)
        let headAfter = graph.worldPosition(of: 1)
        #expect(approxEqual(tipAfter, expectedTip, eps: 1e-4))
        // World bone length must match 0.2 * 0.25 = 0.05m
        #expect(abs(vrmLength(tipAfter - headAfter) - 0.05) < 1e-4)
    }

    @Test func springBoneNonDirectChildBoneAxisAndVRM0MultiBranchMigration() async throws {
        // Non-direct descendant: Node 0 (head) -> Node 1 (intermediate offset) -> Node 2 (tail)
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1, 0)),
                VRMTransform(translation: SIMD3<Float>(0.1, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0.1, 0, 0)),
            ],
            parents: [nil, 0, 1],
            children: [[1], [2], []]
        )
        let springBone = VRMSpringBone(
            colliders: [],
            colliderGroups: [],
            springs: [
                VRMSpringBoneSpring(
                    joints: [
                        VRMSpringBoneJoint(node: 0, hitRadius: 0.01, stiffness: 1.0, gravityPower: 0.0, dragForce: 0.4),
                        VRMSpringBoneJoint(node: 2, hitRadius: 0.01, stiffness: 1.0, gravityPower: 0.0, dragForce: 0.4),
                    ]
                )
            ]
        )
        var runtime = VRMSpringBoneRuntime(springBone: springBone, graph: graph)
        let initialTip = graph.worldPosition(of: 2)
        for _ in 0..<10 {
            runtime.update(deltaTime: 1.0 / 60.0, graph: &graph)
        }
        // Rest pose stays steady with total distance 0.2m (0.1 + 0.1)
        #expect(approxEqual(graph.worldPosition(of: 2), initialTip, eps: 1e-4))

        // VRM 0.x multi-branch root bone expands all child branches into separate springs
        let json = """
        {
          "asset": { "version": "2.0" },
          "nodes": [
            { "name": "hips", "children": [1] },
            { "name": "hairRoot", "children": [2, 3] },
            { "name": "hairLeft" },
            { "name": "hairRight" }
          ],
          "extensions": {
            "VRM": {
              "specVersion": "0.0",
              "meta": { "title": "MultiBranch" },
              "humanoid": { "humanBones": [{ "bone": "hips", "node": 0 }] },
              "secondaryAnimation": {
                "boneGroups": [
                  { "comment": "Hair", "bones": [1] }
                ]
              }
            }
          }
        }
        """
        let doc = try await VRMLoaderCore.load(data: GLBWriter.write(json: Data(json.utf8)))
        #expect(doc.springBone.springs.count == 2)
        let jointLists = doc.springBone.springs.map { $0.joints.map(\.node) }
        #expect(jointLists.contains([1, 2]))
        #expect(jointLists.contains([3]))
    }

    @Test func nodeConstraintHierarchyDependencyOrderImplicitCycleAndModelSpaceAim() throws {
        // Hierarchy: Node 0 (root) -> Node 1 (parent, constrained by Node 3) -> Node 2 (child, source for Node 4)
        // Constraint A: dst=4 aims at src=2; Constraint B: dst=1 rotates from src=3
        // Even if A is listed before B, B must execute before A because 1 is an ancestor of 2!
        let parents: [Int?] = [nil, 0, 1, 0, 0]
        let cA = VRMNodeConstraint(destinationNode: 4, kind: .aim(source: 2, axis: .positiveZ, weight: 1.0))
        let cB = VRMNodeConstraint(destinationNode: 1, kind: .rotation(source: 3, weight: 1.0))

        let runtime = try VRMNodeConstraintRuntime(constraints: [cA, cB], nodeParents: parents)
        #expect(runtime.orderedConstraints.map(\.destinationNode) == [1, 4])

        // Implicit hierarchy cycle: Node 1 is an ancestor of Node 2, and Node 1 is constrained by Node 2
        let cyclic = VRMNodeConstraint(destinationNode: 1, kind: .aim(source: 2, axis: .positiveZ, weight: 1.0))
        #expect(throws: VRMError.self) {
            _ = try VRMNodeConstraintRuntime(constraints: [cyclic], nodeParents: parents)
        }

        // AimConstraint evaluates in Model Space regardless of non-uniform modelRootTransform scale
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(1, 0, 0)),
                VRMTransform(translation: .zero),
            ],
            parents: [nil, nil],
            children: [[], []]
        )
        graph.modelRootTransform = VRMTransform(scale: SIMD3<Float>(1.0, 5.0, 0.2))
        graph.updateWorldTransforms()

        let aimRuntime = try VRMNodeConstraintRuntime(
            constraints: [VRMNodeConstraint(destinationNode: 1, kind: .aim(source: 0, axis: .positiveZ, weight: 1.0))],
            nodeParents: graph.parents
        )
        aimRuntime.apply(to: &graph)
        let aimedDir = graph.localTransforms[1].rotation.act(SIMD3<Float>(0, 0, 1))
        #expect(approxEqual(aimedDir, SIMD3<Float>(1, 0, 0), eps: 1e-4))
    }
}

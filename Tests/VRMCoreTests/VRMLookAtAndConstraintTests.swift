import Foundation
import Testing
@testable import VRMCore

@Suite("VRMLookAtRuntime & VRMNodeConstraintRuntime Tests")
struct VRMLookAtAndConstraintTests {
    @Test func lookAtBoneModeRotatesEyesTowardWorldTarget() {
        // Node 0: Head at (0, 1.5, 0), Node 1: LeftEye, Node 2: RightEye
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(0, 1.5, 0)),
                VRMTransform(translation: SIMD3<Float>(0.03, 0.06, 0.05)),
                VRMTransform(translation: SIMD3<Float>(-0.03, 0.06, 0.05)),
            ],
            parents: [nil, 0, 0],
            children: [[1, 2], [], []]
        )
        let lookAt = VRMLookAt(
            offsetFromHeadBone: SIMD3<Float>(0, 0.06, 0),
            type: .bone,
            rangeMapHorizontalInner: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 15),
            rangeMapHorizontalOuter: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 20),
            rangeMapVerticalDown: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 10),
            rangeMapVerticalUp: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 10)
        )
        var runtime = VRMLookAtRuntime(lookAt: lookAt, headNode: 0, leftEyeNode: 1, rightEyeNode: 2)
        // Target to avatar's +X (avatar's left) and +Z (front)
        runtime.target = .worldPosition(SIMD3<Float>(1.0, 1.56, 1.0))

        let exprWeights = runtime.apply(to: &graph, multiplier: 1.0)
        #expect(exprWeights.isEmpty) // bone mode

        // Left eye turns outward (outer = 20 deg at 90 deg -> 10 deg at 45 deg), right eye turns inward (inner = 15 deg -> 7.5 deg)
        let leftForward = graph.localTransforms[1].rotation.act(SIMD3<Float>(0, 0, 1))
        let rightForward = graph.localTransforms[2].rotation.act(SIMD3<Float>(0, 0, 1))
        #expect(leftForward.x > 0.1)
        #expect(rightForward.x > 0.08)
        #expect(leftForward.x > rightForward.x) // outer range > inner range
    }

    @Test func lookAtExpressionModeOutputsNormalizedWeights() {
        var graph = VRMNodeGraph(
            restTransforms: [VRMTransform()],
            parents: [nil],
            children: [[]]
        )
        let lookAt = VRMLookAt(
            type: .expression,
            rangeMapHorizontalInner: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 1.0),
            rangeMapHorizontalOuter: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 1.0),
            rangeMapVerticalDown: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 1.0),
            rangeMapVerticalUp: VRMLookAtRangeMap(inputMaxValue: 90, outputScale: 1.0)
        )
        var runtime = VRMLookAtRuntime(lookAt: lookAt, headNode: 0, leftEyeNode: nil, rightEyeNode: nil)
        runtime.target = .angles(yawDegrees: 45, pitchDegrees: 45)

        let weights = runtime.apply(to: &graph, multiplier: 1.0)
        #expect(abs((weights[.lookLeft] ?? 0) - 0.5) < 1e-4)
        #expect(abs((weights[.lookUp] ?? 0) - 0.5) < 1e-4)
    }

    @Test func rotationConstraintTransfersWeightedDeltaRotation() throws {
        var graph = VRMNodeGraph(
            restTransforms: [VRMTransform(), VRMTransform()],
            parents: [nil, nil],
            children: [[], []]
        )
        let constraints = [
            VRMNodeConstraint(destinationNode: 1, kind: .rotation(source: 0, weight: 0.5))
        ]
        let runtime = try VRMNodeConstraintRuntime(constraints: constraints)

        // Rotate source node 0 by 90 deg around Y
        graph.localTransforms[0].rotation = VRMQuaternion(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        graph.updateWorldTransforms()
        runtime.apply(to: &graph)

        // Destination node 1 should rotate by 45 deg around Y
        let forward = graph.localTransforms[1].rotation.act(SIMD3<Float>(0, 0, 1))
        #expect(abs(forward.x - sin(.pi / 4)) < 1e-4)
        #expect(abs(forward.z - cos(.pi / 4)) < 1e-4)
    }

    @Test func aimConstraintPointsDestinationAxisTowardSource() throws {
        // Node 0 (source) at (1, 0, 0), Node 1 (destination) at (0, 0, 0)
        var graph = VRMNodeGraph(
            restTransforms: [
                VRMTransform(translation: SIMD3<Float>(1, 0, 0)),
                VRMTransform(translation: SIMD3<Float>(0, 0, 0)),
            ],
            parents: [nil, nil],
            children: [[], []]
        )
        let constraints = [
            VRMNodeConstraint(destinationNode: 1, kind: .aim(source: 0, axis: .positiveZ, weight: 1.0))
        ]
        let runtime = try VRMNodeConstraintRuntime(constraints: constraints)
        runtime.apply(to: &graph)

        let aimedDir = graph.worldRotation(of: 1).act(SIMD3<Float>(0, 0, 1))
        #expect(abs(aimedDir.x - 1.0) < 1e-4)
        #expect(abs(aimedDir.y) < 1e-4)
        #expect(abs(aimedDir.z) < 1e-4)
    }

    @Test func rollConstraintIsolatesTwistAroundRollAxis() throws {
        var graph = VRMNodeGraph(
            restTransforms: [VRMTransform(), VRMTransform()],
            parents: [nil, nil],
            children: [[], []]
        )
        let constraints = [
            VRMNodeConstraint(destinationNode: 1, kind: .roll(source: 0, axis: .y, weight: 1.0))
        ]
        let runtime = try VRMNodeConstraintRuntime(constraints: constraints)

        // Apply pure Y twist of 60 deg to source node 0
        graph.localTransforms[0].rotation = VRMQuaternion(angle: .pi / 3, axis: SIMD3<Float>(0, 1, 0))
        graph.updateWorldTransforms()
        runtime.apply(to: &graph)

        let dstForward = graph.localTransforms[1].rotation.act(SIMD3<Float>(0, 0, 1))
        #expect(abs(dstForward.x - sin(.pi / 3)) < 1e-4)
        #expect(abs(dstForward.z - cos(.pi / 3)) < 1e-4)
    }

    @Test func detectsCircularConstraintDependency() {
        let cyclic = [
            VRMNodeConstraint(destinationNode: 0, kind: .rotation(source: 1, weight: 1.0)),
            VRMNodeConstraint(destinationNode: 1, kind: .rotation(source: 0, weight: 1.0)),
        ]
        #expect(throws: VRMError.self) {
            _ = try VRMNodeConstraintRuntime(constraints: cyclic)
        }
    }
}

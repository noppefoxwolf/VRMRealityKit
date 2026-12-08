import Foundation

/// Output snapshot produced by a single frame of `VRMUpdatePipeline.update(deltaTime:)`.
public struct VRMFrameResult: Sendable {
    public let expressionEvaluation: VRMExpressionEvaluation
    public let elapsedTime: Float
}

/// Orchestrates the per-frame VRM runtime simulation in the official VRM 1.0 specification order:
/// 1. Humanoid pose overrides
/// 2. Forward kinematics
/// 3. Expressions (override computation) & LookAt
/// 4. Node Constraints (`VRMC_node_constraint`)
/// 5. SpringBone Verlet physics (`VRMC_springBone`)
public struct VRMUpdatePipeline: Sendable {
    public let document: VRMDocument
    public var nodeGraph: VRMNodeGraph
    public var normalizedRig: VRMNormalizedRig
    public var expressions: VRMExpressionRuntime
    public var lookAt: VRMLookAtRuntime
    public let constraints: VRMNodeConstraintRuntime
    public var springBone: VRMSpringBoneRuntime
    public private(set) var elapsedTime: Float = 0

    /// User-supplied local rotation offsets per humanoid bone (applied relative to rest pose).
    public private(set) var humanoidBoneRotations: [VRMHumanoidBone: VRMQuaternion] = [:]
    /// Optional hips translation offset in model space.
    public var hipsTranslationOffset: SIMD3<Float> = .zero

    public init(
        document: VRMDocument,
        springBoneConfiguration: VRMSpringBoneConfiguration = VRMSpringBoneConfiguration()
    ) throws {
        self.document = document
        let graph = VRMNodeGraph(document: document)
        self.nodeGraph = graph
        self.normalizedRig = VRMNormalizedRig(humanoid: document.humanoid, restGraph: graph)
        self.expressions = VRMExpressionRuntime(expressions: document.expressions)
        self.lookAt = VRMLookAtRuntime(
            lookAt: document.lookAt,
            headNode: document.humanoid.nodeIndex(for: .head),
            leftEyeNode: document.humanoid.nodeIndex(for: .leftEye),
            rightEyeNode: document.humanoid.nodeIndex(for: .rightEye),
            restGraph: graph
        )
        self.constraints = try VRMNodeConstraintRuntime(constraints: document.nodeConstraints, nodeParents: graph.parents)
        self.springBone = VRMSpringBoneRuntime(
            springBone: document.springBone,
            graph: graph,
            configuration: springBoneConfiguration
        )
    }

    /// Sets a rotation offset for a humanoid bone relative to its rest pose.
    public mutating func setHumanoidBoneRotation(_ bone: VRMHumanoidBone, _ rotation: VRMQuaternion) {
        humanoidBoneRotations[bone] = rotation.normalized
    }

    public mutating func clearHumanoidPose() {
        humanoidBoneRotations.removeAll()
        hipsTranslationOffset = .zero
    }

    /// Resets SpringBone velocities (call after teleporting the avatar to a new world position).
    public mutating func resetSpringBones() {
        nodeGraph.updateWorldTransforms()
        springBone.reset(graph: nodeGraph)
    }

    /// Advances all VRM subsystems by `deltaTime` seconds.
    @discardableResult
    public mutating func update(deltaTime: Float) -> VRMFrameResult {
        let dt = max(deltaTime, 0)
        elapsedTime += dt

        // 1. Reset posed bones to rest pose, apply Normalized Rig, then raw bone overrides
        nodeGraph.localTransforms = nodeGraph.restTransforms
        normalizedRig.apply(to: &nodeGraph)
        for (bone, rotOffset) in humanoidBoneRotations {
            if let nodeIdx = document.humanoid.nodeIndex(for: bone), nodeIdx < nodeGraph.nodeCount {
                nodeGraph.localTransforms[nodeIdx].rotation = (nodeGraph.restTransforms[nodeIdx].rotation * rotOffset).normalized
            }
        }
        if let hipsIdx = document.humanoid.nodeIndex(for: .hips), hipsIdx < nodeGraph.nodeCount, vrmLengthSquared(hipsTranslationOffset) > 0 {
            nodeGraph.localTransforms[hipsIdx].translation = nodeGraph.localTransforms[hipsIdx].translation + hipsTranslationOffset
        }

        // 2. Update FK before LookAt / Constraints / SpringBone
        nodeGraph.updateWorldTransforms()

        // 3. Expressions pre-pass (for overrideLookAt) + LookAt + final Expressions evaluation
        let preEval = expressions.evaluate()
        // In .expression mode, pass multiplier: 1.0 so VRMExpressionRuntime applies lookAtMultiplier once (and enforces isBinary)
        let lookAtApplyMultiplier: Float = (lookAt.lookAt.type == .expression) ? 1.0 : preEval.lookAtMultiplier
        let lookAtExprWeights = lookAt.apply(to: &nodeGraph, multiplier: lookAtApplyMultiplier)
        let finalEval = lookAtExprWeights.isEmpty
            ? preEval
            : expressions.evaluate(additionalLookAtWeights: lookAtExprWeights)

        // 4. Node Constraints (VRMC_node_constraint)
        constraints.apply(to: &nodeGraph)

        // 5. SpringBone Verlet physics
        springBone.update(deltaTime: dt, graph: &nodeGraph)

        return VRMFrameResult(expressionEvaluation: finalEval, elapsedTime: elapsedTime)
    }
}

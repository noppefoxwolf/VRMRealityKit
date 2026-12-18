import Foundation

/// Output snapshot produced by a single frame of `VRMUpdatePipeline.update(deltaTime:)`.
public struct VRMFrameResult: Sendable {
    public let expressionEvaluation: VRMExpressionEvaluation
    public let elapsedTime: Float
}

/// Orchestrates the per-frame VRM runtime simulation in the official VRM 1.0 specification order:
/// 1. Humanoid pose overrides (or optional external bone transforms)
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

    /// Nodes whose local transforms are driven exclusively by SpringBone or NodeConstraint,
    /// kept at rest pose when reading external transforms so physics/constraints do not accumulate.
    public let protectedRuntimeNodes: Set<Int>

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

        var protected = Set<Int>()
        for constraint in document.nodeConstraints {
            protected.insert(constraint.destinationNode)
        }
        for spring in document.springBone.springs {
            for joint in spring.joints {
                protected.insert(joint.node)
            }
        }
        self.protectedRuntimeNodes = protected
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

    /// Reconstructs SpringBone chains at runtime from a new `VRMSpringBone` definition.
    public mutating func reconstructSpringBones(_ newSpringBone: VRMSpringBone) {
        nodeGraph.updateWorldTransforms()
        springBone.reconstruct(springBone: newSpringBone, graph: nodeGraph)
    }

    /// Advances all VRM subsystems by `deltaTime` seconds.
    ///
    /// - Parameters:
    ///   - deltaTime: Frame time step in seconds.
    ///   - externalLocalTransforms: Optional map of glTF node index -> external local `VRMTransform`
    ///     (e.g., from direct RealityKit `Entity.transform` edits or native animations). Nodes owned
    ///     by `VRMC_node_constraint` destinations or `VRMC_springBone` joints remain rest-anchored
    ///     so constraint and spring evaluations do not accumulate across frames.
    @discardableResult
    public mutating func update(
        deltaTime: Float,
        externalLocalTransforms: [Int: VRMTransform]? = nil
    ) -> VRMFrameResult {
        nodeGraph.localTransforms = nodeGraph.restTransforms
        var externalHipsTranslation: SIMD3<Float>?
        let hipsNodeIndex = document.humanoid.nodeIndex(for: .hips)
        if let externalLocalTransforms {
            for (nodeIdx, transform) in externalLocalTransforms {
                guard nodeIdx >= 0, nodeIdx < nodeGraph.nodeCount,
                      !protectedRuntimeNodes.contains(nodeIdx)
                else { continue }
                nodeGraph.localTransforms[nodeIdx] = transform
                if nodeIdx == hipsNodeIndex {
                    externalHipsTranslation = transform.translation
                }
            }
        }
        return finishUpdate(deltaTime: deltaTime, externalHipsTranslation: externalHipsTranslation)
    }

    /// Advances all VRM subsystems by `deltaTime` seconds using a reusable array buffer of
    /// `(nodeIndex, transform)` pairs to avoid per-frame dictionary allocations.
    @discardableResult
    public mutating func update(
        deltaTime: Float,
        externalLocalTransforms: [(nodeIndex: Int, transform: VRMTransform)]
    ) -> VRMFrameResult {
        nodeGraph.localTransforms = nodeGraph.restTransforms
        var externalHipsTranslation: SIMD3<Float>?
        let hipsNodeIndex = document.humanoid.nodeIndex(for: .hips)
        for entry in externalLocalTransforms {
            guard entry.nodeIndex >= 0, entry.nodeIndex < nodeGraph.nodeCount,
                  !protectedRuntimeNodes.contains(entry.nodeIndex)
            else { continue }
            nodeGraph.localTransforms[entry.nodeIndex] = entry.transform
            if entry.nodeIndex == hipsNodeIndex {
                externalHipsTranslation = entry.transform.translation
            }
        }
        return finishUpdate(deltaTime: deltaTime, externalHipsTranslation: externalHipsTranslation)
    }

    private mutating func finishUpdate(
        deltaTime: Float,
        externalHipsTranslation: SIMD3<Float>?
    ) -> VRMFrameResult {
        let dt = max(deltaTime, 0)
        elapsedTime += dt

        // 1. Apply Normalized Rig & raw humanoid overrides on top of rest/external transforms
        normalizedRig.apply(to: &nodeGraph)
        // `VRMNormalizedRig.apply` starts from rest-pose hips translation. When no normalized
        // hips track is active, retain an externally tracked hips position (e.g. VRIK pelvis/HMD).
        if !normalizedRig.hasNormalizedHipsTranslationDelta,
           let hipsIdx = document.humanoid.nodeIndex(for: .hips),
           hipsIdx >= 0,
           hipsIdx < nodeGraph.nodeCount,
           let externalHipsTranslation {
            nodeGraph.localTransforms[hipsIdx].translation = externalHipsTranslation
        }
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

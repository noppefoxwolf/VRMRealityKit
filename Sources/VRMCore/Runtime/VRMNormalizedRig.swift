import Foundation

/// UniVRM 1.0-compatible Normalized T-Pose Control Rig (`Vrm10RuntimeControlRig` equivalent).
///
/// Allows poses and animations authored in VRM 1.0 Normalized Pose Space (where every bone
/// is aligned with model-space axes in T-pose) to retarget accurately onto any VRM avatar,
/// regardless of the avatar's bind-pose bone orientations or proportions.
public struct VRMNormalizedRig: Sendable {
    public let humanoid: VRMHumanoid
    /// Initial model-space rotations of every node in the model's rest T-pose.
    public let restWorldRotations: [VRMQuaternion]
    /// Initial model-space height (Y coordinate) of the hips bone in rest pose.
    public let restHipsHeight: Float
    /// Model-space matrix of the hips bone's parent node in rest pose (for transforming model-space hips deltas).
    public let restHipsParentModelMatrix: VRMMatrix4x4

    /// Normalized local rotations per humanoid bone (identity = T-pose).
    public private(set) var normalizedRotations: [VRMHumanoidBone: VRMQuaternion] = [:]
    /// Model-space hips translation delta (already scaled by hips height ratio).
    public private(set) var scaledHipsTranslationDelta: SIMD3<Float> = .zero
    /// Whether a normalized hips translation track was explicitly supplied, including a zero delta.
    public private(set) var hasNormalizedHipsTranslationDelta = false

    /// Optional bones whose normalized rotations should be composed onto present child bones if missing on the avatar.
    private static let optionalBoneCompositionMap: [(optional: VRMHumanoidBone, children: [VRMHumanoidBone])] = [
        (.chest, [.upperChest]),
        (.upperChest, [.neck, .leftShoulder, .rightShoulder]),
        (.neck, [.head]),
        (.leftShoulder, [.leftUpperArm]),
        (.rightShoulder, [.rightUpperArm]),
    ]

    public init(humanoid: VRMHumanoid, restGraph: VRMNodeGraph) {
        self.humanoid = humanoid
        self.restWorldRotations = restGraph.worldRotations
        if let hipsIdx = humanoid.nodeIndex(for: .hips), hipsIdx >= 0, hipsIdx < restGraph.nodeCount {
            let hipsModelPos = restGraph.modelMatrices[hipsIdx].transformPoint(.zero)
            self.restHipsHeight = max(abs(hipsModelPos.y), 1e-4)
            if let parentIdx = restGraph.parents[hipsIdx], parentIdx >= 0, parentIdx < restGraph.nodeCount {
                self.restHipsParentModelMatrix = restGraph.modelMatrices[parentIdx]
            } else {
                self.restHipsParentModelMatrix = .identity
            }
        } else {
            self.restHipsHeight = 1.0
            self.restHipsParentModelMatrix = .identity
        }
    }

    public mutating func setNormalizedRotation(_ rotation: VRMQuaternion, for bone: VRMHumanoidBone) {
        normalizedRotations[bone] = rotation.normalized
    }

    /// Sets hips translation delta from a source animation, scaled by `modelHipsHeight / sourceHipsHeight`.
    public mutating func setNormalizedHipsTranslationDelta(
        _ delta: SIMD3<Float>,
        sourceHipsHeight: Float
    ) {
        let ratio = restHipsHeight / max(abs(sourceHipsHeight), 1e-4)
        scaledHipsTranslationDelta = delta * ratio
        hasNormalizedHipsTranslationDelta = true
    }

    public mutating func clear() {
        normalizedRotations.removeAll()
        scaledHipsTranslationDelta = .zero
        hasNormalizedHipsTranslationDelta = false
    }

    /// Converts normalized bone rotations into the model's local bone space and writes them to `graph`.
    ///
    /// Exact retargeting formula:
    /// `localRot(B) = restParentWorldRot(B).inverse * normalizedRot(B) * restWorldRot(B)`
    public func apply(to graph: inout VRMNodeGraph) {
        // Compose rotations from missing optional bones onto their immediate humanoid children
        var effectiveRotations = normalizedRotations
        for entry in Self.optionalBoneCompositionMap {
            guard humanoid.nodeIndex(for: entry.optional) == nil,
                  let missingRot = effectiveRotations.removeValue(forKey: entry.optional) else {
                continue
            }
            for child in entry.children {
                let existing = effectiveRotations[child] ?? .identity
                effectiveRotations[child] = (missingRot * existing).normalized
            }
        }

        for (bone, normRot) in effectiveRotations {
            guard let nodeIdx = humanoid.nodeIndex(for: bone),
                  nodeIdx >= 0, nodeIdx < graph.nodeCount,
                  nodeIdx < restWorldRotations.count else {
                continue
            }
            let restWorldRot = restWorldRotations[nodeIdx]
            let restParentWorldRot: VRMQuaternion
            if let parentIdx = graph.parents[nodeIdx], parentIdx < restWorldRotations.count {
                restParentWorldRot = restWorldRotations[parentIdx]
            } else {
                restParentWorldRot = .identity
            }
            let modelLocalRot = (restParentWorldRot.inverse * normRot * restWorldRot).normalized
            graph.localTransforms[nodeIdx].rotation = modelLocalRot
        }

        if let hipsIdx = humanoid.nodeIndex(for: .hips), hipsIdx >= 0, hipsIdx < graph.nodeCount {
            let localDelta = restHipsParentModelMatrix.inverse.transformDirection(scaledHipsTranslationDelta)
            graph.localTransforms[hipsIdx].translation = graph.restTransforms[hipsIdx].translation + localDelta
        }

        graph.updateWorldTransforms()
    }
}

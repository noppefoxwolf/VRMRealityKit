import Foundation

/// UniVRM 1.0-compatible Normalized T-Pose Control Rig (`Vrm10RuntimeControlRig` equivalent).
///
/// Allows poses and animations authored in VRM 1.0 Normalized Pose Space (where every bone
/// is aligned with model-space axes in T-pose) to retarget accurately onto any VRM avatar,
/// regardless of the avatar's bind-pose bone orientations or proportions.
public struct VRMNormalizedRig: Sendable {
    public let humanoid: VRMHumanoid
    /// Initial world rotations of every node in the model's rest T-pose.
    public let restWorldRotations: [VRMQuaternion]
    /// Initial world-space height (Y coordinate) of the hips bone in rest pose.
    public let restHipsHeight: Float

    /// Normalized local rotations per humanoid bone (identity = T-pose).
    public private(set) var normalizedRotations: [VRMHumanoidBone: VRMQuaternion] = [:]
    /// Model-space hips translation delta (already scaled by hips height ratio).
    public private(set) var scaledHipsTranslationDelta: SIMD3<Float> = .zero

    public init(humanoid: VRMHumanoid, restGraph: VRMNodeGraph) {
        self.humanoid = humanoid
        self.restWorldRotations = restGraph.worldRotations
        if let hipsIdx = humanoid.nodeIndex(for: .hips), hipsIdx < restGraph.nodeCount {
            self.restHipsHeight = max(abs(restGraph.worldPosition(of: hipsIdx).y), 1e-4)
        } else {
            self.restHipsHeight = 1.0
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
    }

    public mutating func clear() {
        normalizedRotations.removeAll()
        scaledHipsTranslationDelta = .zero
    }

    /// Converts normalized bone rotations into the model's local bone space and writes them to `graph`.
    ///
    /// Exact retargeting formula:
    /// `localRot(B) = restParentWorldRot(B).inverse * normalizedRot(B) * restWorldRot(B)`
    public func apply(to graph: inout VRMNodeGraph) {
        for (bone, normRot) in normalizedRotations {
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

        if let hipsIdx = humanoid.nodeIndex(for: .hips), hipsIdx < graph.nodeCount {
            graph.localTransforms[hipsIdx].translation = graph.restTransforms[hipsIdx].translation + scaledHipsTranslationDelta
        }

        graph.updateWorldTransforms()
    }
}

#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

/// RealityKit `Component` storing humanoid skeletal pose overrides for a VRM avatar.
///
/// Prefer `normalizedRotations` (VRM 1.0 Normalized T-Pose space) for cross-avatar poses
/// independent of bind-pose bone roll.
public struct VRMHumanoidPoseComponent: Component, Sendable, Equatable {
    /// Rotations in VRM 1.0 Normalized T-Pose space (independent of bind-pose bone roll).
    public var normalizedRotations: [VRMHumanoidBone: simd_quatf]

    /// Raw local rotations relative to each bone's rest pose.
    public var boneRotations: [VRMHumanoidBone: simd_quatf]

    /// Translation offset applied to the hips bone.
    public var hipsTranslationOffset: SIMD3<Float>

    /// When `true`, `VRMSystem` reads current bone `Entity.transform` values into `VRMNodeGraph`
    /// before evaluating `VRMHumanoidPoseComponent`, `VRMC_node_constraint`, `LookAt`, and `SpringBone`.
    ///
    /// Enable this opt-in mode when driving bones directly via RealityKit `Entity.transform` edits,
    /// RealityKit native animations, or external IK solvers. Defaults to `false` so clearing
    /// `VRMHumanoidPoseComponent` deterministically returns the avatar to its rest pose.
    /// Controls which glTF nodes `VRMSystem` reads from RealityKit `Entity.transform`
    /// when `readsExternalBoneTransforms` is `true`.
    public enum ExternalBoneReadScope: Sendable, Equatable, Hashable {
        /// Reads all non-protected glTF nodes (supports arbitrary node animations).
        case all
        /// Reads only VRM humanoid bone nodes (recommended for VRIK / humanoid IK solvers).
        case humanoidOnly
        /// Reads only the specified glTF node indices.
        case nodes(Set<Int>)
    }

    public var readsExternalBoneTransforms: Bool

    /// Scope of nodes read when `readsExternalBoneTransforms` is `true`. Defaults to `.all`.
    public var externalBoneReadScope: ExternalBoneReadScope

    public init(
        normalizedRotations: [VRMHumanoidBone: simd_quatf] = [:],
        boneRotations: [VRMHumanoidBone: simd_quatf] = [:],
        hipsTranslationOffset: SIMD3<Float> = .zero,
        readsExternalBoneTransforms: Bool = false,
        externalBoneReadScope: ExternalBoneReadScope = .all
    ) {
        self.normalizedRotations = normalizedRotations
        self.boneRotations = boneRotations
        self.hipsTranslationOffset = hipsTranslationOffset
        self.readsExternalBoneTransforms = readsExternalBoneTransforms
        self.externalBoneReadScope = externalBoneReadScope
    }

    /// Sets or reads a rotation in VRM 1.0 Normalized T-Pose space.
    public subscript(normalized bone: VRMHumanoidBone) -> simd_quatf? {
        get { normalizedRotations[bone] }
        set { normalizedRotations[bone] = newValue }
    }

    /// Sets or reads a raw local rotation relative to the rest pose.
    public subscript(bone: VRMHumanoidBone) -> simd_quatf? {
        get { boneRotations[bone] }
        set { boneRotations[bone] = newValue }
    }

    /// Clears all normalized rotations, raw bone rotations, and hips translation offset.
    public mutating func clear() {
        normalizedRotations.removeAll()
        boneRotations.removeAll()
        hipsTranslationOffset = .zero
    }
}
#endif

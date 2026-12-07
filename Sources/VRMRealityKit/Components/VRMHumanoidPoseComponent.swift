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

    public init(
        normalizedRotations: [VRMHumanoidBone: simd_quatf] = [:],
        boneRotations: [VRMHumanoidBone: simd_quatf] = [:],
        hipsTranslationOffset: SIMD3<Float> = .zero
    ) {
        self.normalizedRotations = normalizedRotations
        self.boneRotations = boneRotations
        self.hipsTranslationOffset = hipsTranslationOffset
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

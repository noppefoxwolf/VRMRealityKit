#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

/// Attach this component to any scene `Entity` (such as a tracked hand `AnchorEntity` or scene prop)
/// to expose it automatically as a dynamic world-space SpringBone collider for all active VRM avatars.
public struct VRMSpringBoneColliderEntityComponent: Component, Sendable, Equatable {
    /// Unique identifier for this dynamic collider.
    public var id: String

    /// Whether this collider participates in SpringBone collision checks.
    public var isEnabled: Bool

    /// Collider shape defined in the owning `Entity`'s local coordinate space.
    public var shape: VRMSpringBoneColliderShape

    public init(
        id: String = UUID().uuidString,
        isEnabled: Bool = true,
        shape: VRMSpringBoneColliderShape
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.shape = shape
    }

    /// Creates a local-space sphere collider component.
    public static func sphere(
        id: String = UUID().uuidString,
        offset: SIMD3<Float> = .zero,
        radius: Float
    ) -> VRMSpringBoneColliderEntityComponent {
        VRMSpringBoneColliderEntityComponent(id: id, shape: .sphere(offset: offset, radius: radius))
    }

    /// Creates a local-space capsule collider component.
    public static func capsule(
        id: String = UUID().uuidString,
        offset: SIMD3<Float> = .zero,
        tail: SIMD3<Float>,
        radius: Float
    ) -> VRMSpringBoneColliderEntityComponent {
        VRMSpringBoneColliderEntityComponent(id: id, shape: .capsule(offset: offset, radius: radius, tail: tail))
    }

    /// Creates a local-space plane collider component.
    public static func plane(
        id: String = UUID().uuidString,
        offset: SIMD3<Float> = .zero,
        normal: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    ) -> VRMSpringBoneColliderEntityComponent {
        VRMSpringBoneColliderEntityComponent(id: id, shape: .plane(offset: offset, normal: normal))
    }
}
#endif

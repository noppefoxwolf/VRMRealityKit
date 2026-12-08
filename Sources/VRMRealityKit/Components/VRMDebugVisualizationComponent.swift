#if canImport(RealityKit)
import Foundation
import RealityKit

/// Optional RealityKit `Component` enabling real-time debug gizmo overlays for VRM SpringBone
/// joints (`hitRadius`) and colliders (spheres / capsules) inside a `RealityView`.
public struct VRMDebugVisualizationComponent: Component, Sendable, Equatable {
    /// Renders translucent spheres at each SpringBone joint scaled by `hitRadius`.
    public var showsSpringBoneJoints: Bool

    /// Renders translucent spheres/capsules for internal SpringBone colliders.
    public var showsSpringBoneColliders: Bool

    public var isEnabled: Bool {
        showsSpringBoneJoints || showsSpringBoneColliders
    }

    public init(
        showsSpringBoneJoints: Bool = false,
        showsSpringBoneColliders: Bool = false
    ) {
        self.showsSpringBoneJoints = showsSpringBoneJoints
        self.showsSpringBoneColliders = showsSpringBoneColliders
    }
}
#endif

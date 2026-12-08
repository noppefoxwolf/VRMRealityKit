#if canImport(RealityKit)
import Foundation
import RealityKit
import simd

/// RealityKit `Component` configuring dynamic scene lighting for MToon materials on a VRM avatar.
///
/// Because RealityKit `.unlit` `CustomMaterial` shaders do not receive scene lights automatically,
/// `VRMSystem` bridges either the scene's primary `DirectionalLightComponent` (when
/// `tracksSceneDirectionalLight` is `true`) or the manual properties on this component into
/// MToon's shading uniforms.
public struct VRMLightingComponent: Component, Sendable, Equatable {
    /// Default world-space direction pointing *toward* the key light.
    public static let defaultLightDirection = simd_normalize(SIMD3<Float>(0.45, 0.75, 0.50))

    /// World-space unit direction pointing *toward* the key light source (used when
    /// `tracksSceneDirectionalLight` is `false` or when the scene has no `DirectionalLight`).
    public var lightDirection: SIMD3<Float>

    /// Linear RGB tint of the key light.
    public var lightColor: SIMD3<Float>

    /// Multiplier applied to `lightColor` (default `1.0`).
    public var lightIntensity: Float

    /// When `true`, `VRMSystem` automatically tracks the first active `DirectionalLightComponent`
    /// in the RealityKit `Scene` and syncs its direction, color, and normalized intensity into MToon.
    public var tracksSceneDirectionalLight: Bool

    public init(
        lightDirection: SIMD3<Float> = VRMLightingComponent.defaultLightDirection,
        lightColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        lightIntensity: Float = 1.0,
        tracksSceneDirectionalLight: Bool = true
    ) {
        self.lightDirection = lightDirection
        self.lightColor = lightColor
        self.lightIntensity = lightIntensity
        self.tracksSceneDirectionalLight = tracksSceneDirectionalLight
    }
}
#endif

#if canImport(RealityKit)
import Foundation
import RealityKit

/// RealityKit `Component` controlling uniform screen-space dithered fade (`0.0` = hidden, `1.0` = opaque)
/// across all VRM materials (MToon, PBR, and Unlit) without multi-layer alpha-blend artifacts on eyes
/// or back-facing geometry.
public struct VRMOpacityComponent: Component, Sendable, Equatable {
    /// Target avatar opacity in `0.0...1.0` (default `1.0`).
    ///
    /// At `1.0`, standard materials render with zero overhead. Below `1.0`, `VRMSystem` applies
    /// synchronized screen-space 4x4 Bayer dithering across MToon, PBR, and Unlit slots on iOS/macOS.
    public var opacity: Float

    public init(opacity: Float = 1.0) {
        self.opacity = opacity
    }
}
#endif

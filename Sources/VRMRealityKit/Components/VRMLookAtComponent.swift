#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore

/// RealityKit `Component` configuring VRM eye gaze tracking (`VRMLookAtRuntime`).
///
/// Supports both `.bone` and `.expression` LookAt modes automatically based on the VRM asset.
public struct VRMLookAtComponent: Component, Sendable, Equatable {
    /// Whether LookAt evaluation is enabled.
    public var isEnabled: Bool

    /// Gaze target (world-space 3D position, explicit yaw/pitch angles, or `.none`).
    public var target: VRMLookAtTarget

    public init(
        isEnabled: Bool = true,
        target: VRMLookAtTarget = .none
    ) {
        self.isEnabled = isEnabled
        self.target = target
    }
}
#endif

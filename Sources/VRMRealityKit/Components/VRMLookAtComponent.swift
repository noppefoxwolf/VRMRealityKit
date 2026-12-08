#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

private final class WeakVRMEntityRef: @unchecked Sendable, Equatable {
    weak var entity: Entity?

    init(_ entity: Entity?) {
        self.entity = entity
    }

    static func == (lhs: WeakVRMEntityRef, rhs: WeakVRMEntityRef) -> Bool {
        lhs.entity === rhs.entity
    }
}

/// RealityKit `Component` configuring VRM eye gaze tracking (`VRMLookAtRuntime`).
///
/// Supports both `.bone` and `.expression` LookAt modes automatically based on the VRM asset,
/// as well as live tracking of any scene `Entity` via `targetEntity`.
public struct VRMLookAtComponent: Component, Sendable, Equatable {
    /// Whether LookAt evaluation is enabled.
    public var isEnabled: Bool

    /// Gaze target (world-space 3D position, explicit yaw/pitch angles, or `.none`).
    /// Ignored while `targetEntity` is non-nil and alive.
    public var target: VRMLookAtTarget

    /// Local-space offset applied to `targetEntity` when computing the world-space gaze target.
    public var targetEntityOffset: SIMD3<Float>

    private var targetEntityRef: WeakVRMEntityRef

    /// Optional live scene `Entity` (e.g., camera or hand anchor) to track automatically each frame.
    @MainActor
    public var targetEntity: Entity? {
        get { targetEntityRef.entity }
        set { targetEntityRef = WeakVRMEntityRef(newValue) }
    }

    public init(
        isEnabled: Bool = true,
        target: VRMLookAtTarget = .none,
        targetEntityOffset: SIMD3<Float> = .zero
    ) {
        self.isEnabled = isEnabled
        self.target = target
        self.targetEntityOffset = targetEntityOffset
        self.targetEntityRef = WeakVRMEntityRef(nil)
    }

    @MainActor
    public init(
        isEnabled: Bool = true,
        targetEntity: Entity?,
        targetEntityOffset: SIMD3<Float> = .zero
    ) {
        self.isEnabled = isEnabled
        self.target = .none
        self.targetEntityOffset = targetEntityOffset
        self.targetEntityRef = WeakVRMEntityRef(targetEntity)
    }
}
#endif

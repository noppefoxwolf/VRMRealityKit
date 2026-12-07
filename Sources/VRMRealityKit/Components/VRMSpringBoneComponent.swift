#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

/// RealityKit `Component` configuring VRM SpringBone secondary motion physics and dynamic colliders.
public struct VRMSpringBoneComponent: Component, Sendable, Equatable {
    /// Whether SpringBone Verlet simulation is active.
    public var isEnabled: Bool

    /// Additional world-space external force (such as wind) applied to all spring joints.
    public var externalForce: SIMD3<Float>

    /// Global multiplier applied to SpringBone gravity power.
    public var gravityScale: Float

    /// Maximum single integration sub-step (in seconds) for frame-drop stability.
    public var maxSubStepDeltaTime: Float

    /// Maximum number of sub-steps executed per frame.
    public var maxSubSteps: Int

    /// Dynamic world-space colliders (for example, tracked hands) evaluated against all spring chains.
    public var externalColliders: [String: VRMExternalSpringBoneCollider]

    /// Monotonic counter incremented by `reset()` so `VRMSystem` resets Verlet tails on the next frame.
    internal var resetCount: UInt64 = 0

    public init(
        isEnabled: Bool = true,
        externalForce: SIMD3<Float> = .zero,
        gravityScale: Float = 1.0,
        maxSubStepDeltaTime: Float = 1.0 / 60.0,
        maxSubSteps: Int = 4,
        externalColliders: [String: VRMExternalSpringBoneCollider] = [:]
    ) {
        self.isEnabled = isEnabled
        self.externalForce = externalForce
        self.gravityScale = gravityScale
        self.maxSubStepDeltaTime = maxSubStepDeltaTime
        self.maxSubSteps = maxSubSteps
        self.externalColliders = externalColliders
    }

    public init(configuration: VRMSpringBoneConfiguration) {
        self.init(
            isEnabled: configuration.isEnabled,
            externalForce: configuration.externalForce,
            gravityScale: configuration.gravityScale,
            maxSubStepDeltaTime: configuration.maxSubStepDeltaTime,
            maxSubSteps: configuration.maxSubSteps
        )
    }

    internal var configuration: VRMSpringBoneConfiguration {
        VRMSpringBoneConfiguration(
            isEnabled: isEnabled,
            externalForce: externalForce,
            gravityScale: gravityScale,
            maxSubStepDeltaTime: maxSubStepDeltaTime,
            maxSubSteps: maxSubSteps
        )
    }

    /// Inserts or updates a dynamic world-space external collider.
    public mutating func setExternalCollider(_ collider: VRMExternalSpringBoneCollider) {
        externalColliders[collider.id] = collider
    }

    /// Removes a dynamic world-space external collider by identifier.
    public mutating func removeExternalCollider(id: String) {
        externalColliders.removeValue(forKey: id)
    }

    /// Requests `VRMSystem` to reset all SpringBone chains to their rest pose on the next update.
    public mutating func reset() {
        resetCount &+= 1
    }
}
#endif

#if canImport(RealityKit)
import RealityKit
import VRIKCore

/// Strategy for resolving `VRIKJoint` bones inside a RealityKit `Entity` hierarchy.
public enum VRIKRigMapping: Sendable, Equatable {
    /// Automatically detects standard VRM (`J_Bip_*`), Mixamo (`mixamorig:*`),
    /// Unity Humanoid, Blender, and ARKit bone names.
    case autoDetect
    /// Explicit mapping from `VRIKJoint` to bone `Entity.name`.
    case custom([VRIKJoint: String])
}

/// RealityKit `Component` that attaches full-body VR Inverse Kinematics to any hierarchical avatar `Entity`.
///
/// Works standalone with `VRIKSystem` or ahead of another pipeline system (such as `VRMSystem`)
/// via `VRIKBeforeSystem<OtherSystem>` / `OrderedVRIKSystem<After, Before>` without any
/// cross-package dependency.
public struct VRIKComponent: Component, Sendable, Equatable {
    /// Bone name resolution strategy.
    public var mapping: VRIKRigMapping
    /// Per-effector tracking targets in the avatar root entity's local space.
    public var targets: VRIKTargets
    /// Solver and procedural locomotion tuning parameters.
    public var configuration: VRIKConfiguration
    /// Ground plane Y height in the avatar root entity's local space.
    public var floorY: Float
    /// Toggles IK evaluation on/off without removing the component.
    public var isEnabled: Bool
    /// Monotonically incremented counter to request resetting internal solver state (e.g. locomotion & yaw).
    public private(set) var resetCount: UInt64

    public init(
        mapping: VRIKRigMapping = .autoDetect,
        targets: VRIKTargets = VRIKTargets(),
        configuration: VRIKConfiguration = VRIKConfiguration(),
        floorY: Float = 0,
        isEnabled: Bool = true
    ) {
        self.mapping = mapping
        self.targets = targets
        self.configuration = configuration
        self.floorY = floorY
        self.isEnabled = isEnabled
        self.resetCount = 0
    }

    /// Requests a reset of internal solver smoothing and procedural foot positions on the next update.
    public mutating func reset() {
        resetCount &+= 1
    }
}

public extension Entity {
    /// Convenience accessor for `VRIKComponent`, matching RealityKit ECS conventions.
    var vrik: VRIKComponent? {
        get { components[VRIKComponent.self] }
        set {
            if let newValue {
                components.set(newValue)
            } else {
                components.remove(VRIKComponent.self)
            }
        }
    }
}
#endif

#if canImport(RealityKit)
import RealityKit

/// Ergonomic `Entity` accessors backed by RealityKit `Component` storage,
/// mirroring RealityKit's `HasModel.model` / `HasPhysics.physicsBody` pattern.
public extension Entity {
    /// Core VRM identity and view mode component, if present on this entity.
    var vrm: VRMComponent? {
        get { components[VRMComponent.self] }
        set { components[VRMComponent.self] = newValue }
    }

    /// VRM expression weights component, if present on this entity.
    var vrmExpressions: VRMExpressionComponent? {
        get { components[VRMExpressionComponent.self] }
        set { components[VRMExpressionComponent.self] = newValue }
    }

    /// VRM LookAt gaze tracking component, if present on this entity.
    var vrmLookAt: VRMLookAtComponent? {
        get { components[VRMLookAtComponent.self] }
        set { components[VRMLookAtComponent.self] = newValue }
    }

    /// VRM SpringBone secondary physics component, if present on this entity.
    var vrmSpringBone: VRMSpringBoneComponent? {
        get { components[VRMSpringBoneComponent.self] }
        set { components[VRMSpringBoneComponent.self] = newValue }
    }

    /// VRM humanoid pose overrides component, if present on this entity.
    var vrmHumanoidPose: VRMHumanoidPoseComponent? {
        get { components[VRMHumanoidPoseComponent.self] }
        set { components[VRMHumanoidPoseComponent.self] = newValue }
    }

    /// VRM `.vrma` animation playback component, if present on this entity.
    var vrmAnimation: VRMAnimationComponent? {
        get { components[VRMAnimationComponent.self] }
        set { components[VRMAnimationComponent.self] = newValue }
    }
}
#endif

# Scene Integration, Update Ordering & Debug Gizmos

## Execution Ordering (`SystemDependency` vs. Manual Stepping)

RealityKit does not separate `Update` and `LateUpdate`. To ensure your pose, ARKit, IK, or hand-tracking updates run **before** `VRMSystem` in the same frame (preventing 1-frame lag and SpringBone collider tunneling), choose either:

### Option 1: Declare `SystemDependency` (Automatic Mode)

In any custom RealityKit `System` that writes to `VRMHumanoidPoseComponent`, `VRMExpressionComponent`, `VRMLookAtComponent`, or bone `Entity.transform`s:

```swift
final class MyPoseTrackingSystem: System {
    static var dependencies: [SystemDependency] {
        [.before(VRMSystem.self)]
    }
    ...
}
```

### Option 2: Manual Stepping (`UpdateMode.manual`)

Equivalent to UniVRM's `UpdateType.None`, set `updateMode = .manual` and call `avatar.updateVRM(deltaTime:)` directly after your solver completes:

```swift
avatar.vrm?.updateMode = .manual

// Inside your frame loop, right after ARKit / IK updates:
avatar.updateVRM(deltaTime: dt)
```

---

## Live Scene `Entity` Tracking

### LookAt Target Entity

Bind any live scene `Entity` (such as a `PerspectiveCamera` or tracked anchor) to `VRMLookAtComponent.targetEntity` instead of polling its world position every frame:

```swift
avatar.vrmLookAt?.isEnabled = true
avatar.vrmLookAt?.targetEntity = cameraEntity
avatar.vrmLookAt?.targetEntityOffset = SIMD3(0, -0.05, 0)
```

### SpringBone Scene Colliders (`VRMSpringBoneColliderEntityComponent`)

Attach `VRMSpringBoneColliderEntityComponent` to any scene `Entity` (for example, a visionOS `AnchorEntity(.hand(...))` or an interactive prop) to automatically bridge its world-space transform into SpringBone collision checks for all active VRM avatars:

```swift
let handCollider = Entity()
handCollider.components.set(VRMSpringBoneColliderEntityComponent.sphere(radius: 0.06))
sceneRoot.addChild(handCollider)
```

Supported shapes: `.sphere(offset:radius:)`, `.capsule(offset:tail:radius:)`, `.plane(offset:normal:)`, `.sphereInside`, and `.capsuleInside`.

---

## SpringBone Debug Gizmos (`VRMDebugVisualizationComponent`)

Because `RealityView` has no `OnDrawGizmos` equivalent, attach or toggle `VRMDebugVisualizationComponent` on an avatar entity to visualize SpringBone joints (`hitRadius`, cyan) and internal colliders (orange) in real time:

```swift
avatar.vrmDebug = VRMDebugVisualizationComponent(
    showsSpringBoneJoints: true,
    showsSpringBoneColliders: true
)
```

When both flags are `false` (the default), no debug entities are allocated or updated.

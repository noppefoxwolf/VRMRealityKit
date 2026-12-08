# Pose, Skinning, External Bone Edits, ARKit & IK

## Per-Frame Update Order

Every frame, `VRMSystem` steps each entity with a `VRMComponent` in the VRM 1.0 specification order:

1. **Optional external bone read** (only when `VRMHumanoidPoseComponent.readsExternalBoneTransforms == true`)
2. **Humanoid pose & VRMA animation** (`VRMHumanoidPoseComponent` + `VRMAnimationComponent`)
3. **Forward kinematics** (`VRMNodeGraph.updateWorldTransforms()`)
4. **Expressions & LookAt** (`VRMExpressionComponent` + `VRMLookAtComponent`)
5. **Node Constraints** (`VRMC_node_constraint`: Roll / Aim / Rotation)
6. **SpringBone physics** (`VRMC_springBone`: Verlet integration + colliders)
7. **RealityKit synchronization** (node `Entity.transform`, `SkeletalPosesComponent`, `BlendShapeWeightsComponent`, expression material overrides)

> **Important**: Call `VRMSystem.registerAll()` in your `App.init()` (before `RealityView` creates its `Scene`) so `VRMSystem` is registered for the active scene.

---

## glTF 2.0 Skinning Guarantees

- **Skinned mesh node transform ignored**: Per the glTF 2.0 Skins specification, only joint transforms deform a skinned mesh; the transform of the node holding the skinned mesh is ignored. `Entity.loadVRM(...)` places each skinned `ModelEntity` (and its MToon outline child, if enabled) directly under the avatar root entity at `.identity` transform while keeping the original glTF node in the hierarchy for non-skinned children.
- **Topological joint ordering**: RealityKit requires `parentIndex < jointIndex` in `MeshResource.Skeleton`. `VRMMeshBuilder` topologically sorts `skin.joints` and remaps `inverseBindMatrices` and per-vertex `jointInfluences` automatically.
- **Skipped non-joint intermediate nodes**: When non-joint glTF nodes exist between a joint and its ancestor joint in `skin.joints`, `VRMNodeGraph.relativeTransform(of:relativeTo:)` computes `modelMatrices[parent].inverse * modelMatrices[joint]` so intermediate offsets and rotations are preserved.

---

## Driving Poses: ECS Components vs. External `Entity.transform`

### 1. Default Mode (`readsExternalBoneTransforms == false`)

By default, `VRMUpdatePipeline` starts every frame from the model's rest pose (`restTransforms`) and applies `VRMHumanoidPoseComponent` and `VRMAnimationComponent` deterministically:

```swift
avatar.vrmHumanoidPose?[normalized: .leftUpperArm] = simd_quatf(angle: .pi / 3, axis: SIMD3(0, 0, -1))
```

Clearing the component (`avatar.vrmHumanoidPose?.clear()`) immediately returns the avatar to its rest pose on the next frame.

### 2. Opt-In External Bone Mode (`readsExternalBoneTransforms == true`)

If you want to drive bone `Entity.transform` values directly (via RealityKit `playAnimation`, custom `System`s, or external IK solvers) while keeping `VRMC_node_constraint`, `LookAt`, and `SpringBone` active:

```swift
avatar.vrmHumanoidPose?.readsExternalBoneTransforms = true

// Direct RealityKit bone manipulation now feeds into VRMNodeGraph each frame:
if let head = avatar.vrmBoneEntity(for: .head) {
    head.transform.rotation = simd_quatf(angle: 0.25, axis: SIMD3(0, 1, 0))
}
```

#### Protected Runtime Nodes (UniVRM Parity)
In Unity / UniVRM (`Vrm10Runtime.Process`), `VRMC_node_constraint` destinations and `VRMC_springBone` joints are evaluated from their rest pose each frame so physics stiffness and constraint rotations never accumulate across frames.

When `readsExternalBoneTransforms == true`, `VRMUpdatePipeline` automatically skips reading back nodes owned by `VRMC_node_constraint` destinations or `VRMC_springBone` joints, matching UniVRM's behavior.

#### Trade-Offs to Keep in Mind
- **`readsExternalBoneTransforms == false` (default)**: Deterministic ECS state; clearing `vrmHumanoidPose` or stopping `vrmAnimation` always restores rest pose cleanly.
- **`readsExternalBoneTransforms == true`**: External `Entity.transform` mutations persist frame-to-frame; clearing `vrmHumanoidPose` will not reset externally modified `Entity.transform`s back to T-Pose automatically.

---

## ARKit & IK Integration Notes

- **ARKit FaceTracking (`ARFaceAnchor.blendShapes`)**: Write expression weights to `avatar.vrmExpressions`, gaze to `avatar.vrmLookAt`, and head rotation to `avatar.vrmHumanoidPose?[normalized: .head]`. Works best with the default `readsExternalBoneTransforms == false`.
- **ARKit BodyTracking / visionOS HandTracking**: Either convert joint rotations into VRM 1.0 Normalized T-Pose space and assign `avatar.vrmHumanoidPose?[normalized: bone]` (default mode), or write directly to bone `Entity.transform` with `readsExternalBoneTransforms = true`.
- **External IK Solvers**: When an external IK solver writes final bone rotations to `Entity.transform`, set `readsExternalBoneTransforms = true` so `VRMC_node_constraint` and `VRMC_springBone` follow the IK-solved skeleton.

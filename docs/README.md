# VRMRealityKit Documentation

`VRMRealityKit` is a Swift 6, RealityKit ECS-native library for loading, simulating, and rendering VRM 0.x and VRM 1.0 avatars across iOS, macOS, and visionOS.

## Modules

| Module | Dependencies | Purpose |
| --- | --- | --- |
| `VRMGLTF` | `Foundation` | glTF 2.0 / GLB binary parsing (including header-only chunk layouts and partial file slices), buffer accessors, and GLB writing. |
| `VRMCore` | `VRMGLTF` | Pure-Swift VRM 0.x → 1.0 migration, `VRMDocument`, `VRMMetadataPreview`, `VRMValidator`, `VRMUpdatePipeline` (Humanoid Normalized Rig, Expressions, LookAt, NodeConstraints, SpringBone, VRMA), and `VRMExporter`. Runs on Linux and Apple platforms. |
| `VRMCore_SwiftUI` | `VRMCore` | Apple-platform `ImageIO` + `SwiftUI` extensions for decoding embedded VRM thumbnails into `CGImage` and `SwiftUI.Image` without importing RealityKit. |
| `VRMRealityKit` | `VRMCore`, `VRMGLTF` | RealityKit ECS components (`VRMComponent`, `VRMExpressionComponent`, `VRMLookAtComponent`, `VRMSpringBoneComponent`, `VRMHumanoidPoseComponent`, `VRMAnimationComponent`), `VRMSystem`, `Entity.loadVRM(...)`, mesh/skeleton builder, and MToon Metal shaders. |

## Guides

- [Pose, Skinning, External Bone Edits, ARKit & IK](./pose-and-skinning.md)
- [Metadata Pre-Loading, Thumbnails & VRM 1.0 Validation](./metadata-and-validation.md)
- [FirstPerson Visibility & Head/Body Splitting](./first-person.md)
- [Lighting, Bounds Margin & Shadows](./lighting-and-shadows.md)
- [Scene Integration, Update Ordering & Debug Gizmos](./scene-integration.md)

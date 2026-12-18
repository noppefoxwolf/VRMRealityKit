# VRMRealityKit

A Swift 6 / Swift Package Manager library for loading, rendering, and controlling VRM 0.x and VRM 1.0 avatars with Apple RealityKit.

**Platforms:** iOS 18+, macOS 15+, and visionOS 2+.

<div align="center">
  <img src="docs/images/vrik-seed-san-demo.jpg" alt="Seed-san running with VRIK in the VRMRealityKit sample app" width="360">
  <p><em>Seed-san running with live head and hand targets in the VRIK sample.</em></p>
</div>

## Features

- Parses GLB/glTF 2.0 and VRM 0.x / 1.0. VRM 0.x documents are migrated to the unified VRM 1.0 runtime model.
- Loads VRM assets into RealityKit `Entity` hierarchies and exposes runtime behavior through ECS components and systems.
- Supports VRM expressions, LookAt, FirstPerson rendering, SpringBone, Node Constraints, VRMA playback, and VRM 1.0 export.
- Renders MToon materials with a Metal shader on supported platforms. On visionOS, where `CustomMaterial` is unavailable, the default provider falls back to `PhysicallyBasedMaterial`; custom providers can supply other materials.
- Includes a cross-platform VRIK solver and a RealityKit integration for head, pelvis, hand, and foot targets, two-bone limbs, pole hints, and procedural foot stepping.

## Swift Package products

| Product | Purpose | Dependencies |
| --- | --- | --- |
| `VRMGLTF` | GLB reader/writer, glTF 2.0 decoding, and typed buffer/accessor access | Foundation |
| `VRMCore` | VRM schemas, 0.x migration, document validation, normalized poses, animation, expressions, LookAt, constraints, SpringBone, and export | `VRMGLTF` |
| `VRMCore_SwiftUI` | SwiftUI helpers for VRM metadata and thumbnails | `VRMCore` |
| `VRMRealityKit` | RealityKit loading, ECS components/systems, skinning, materials, and MToon rendering | `VRMCore`, `VRMGLTF`, RealityKit, Metal |
| `VRIKCore` | Platform-independent humanoid skeleton math, analytic limb IK, and locomotion | None |
| `VRIK` | RealityKit `VRIKComponent` and per-frame solver systems | `VRIKCore`, RealityKit |

`VRMGLTF`, `VRMCore`, and `VRIKCore` keep their core logic independent from RealityKit, making them suitable for fast unit tests on supported Swift platforms.

## VRM compatibility

VRM 0.x files are converted to the unified `VRMDocument` representation during loading.

| Feature | VRM 1.0 | VRM 0.x migration |
| --- | --- | --- |
| Coordinates | Right-handed, Y-up, +Z forward | Converts the -Z-forward convention to +Z, including node transforms, mesh data, and related runtime data |
| Humanoid | Standard humanoid bones and required-bone validation | Normalizes the `humanBones` representation and legacy thumb naming |
| Expressions | `VRMC_vrm.expressions`, binary expressions, overrides, morph/material/UV binds | Migrates `blendShapeMaster` presets and binds |
| LookAt | Bone and expression modes with range maps | Migrates `firstPerson.lookAt*` data and offsets |
| FirstPerson | `meshAnnotations` and visibility modes | Resolves legacy mesh annotations to nodes |
| SpringBone | Verlet simulation, colliders, center space, and sub-stepping | Migrates `secondaryAnimation`, chains, gravity, and colliders |
| Node Constraints | Roll, Aim, and Rotation constraints with dependency ordering | — |
| MToon | `VRMC_materials_mtoon` shader/material mapping | Migrates legacy `VRM/MToon` properties |

## Installation

In Xcode, add this package using:

```text
https://github.com/noppefoxwolf/VRMRealityKit.git
```

Then add the products your target uses (for example, `VRMRealityKit`, `VRIK`, and `VRIKCore`). `VRMCore_SwiftUI` is optional.

## Loading and controlling a VRM avatar

Register RealityKit systems **before a `Scene` is created**. When using VRIK with the VRM runtime, register VRIK before `VRMSystem` so that the VRM update pipeline reads the solved bone transforms in the same frame.

```swift
import RealityKit
import SwiftUI
import VRMRealityKit
import VRIK
import VRIKCore

@main
struct AvatarApp: App {
    init() {
        VRMSystem.registerAll()
        VRIKBeforeSystem<VRMSystem>.registerAll()
    }

    var body: some Scene {
        WindowGroup {
            AvatarView()
        }
    }
}

struct AvatarView: View {
    var body: some View {
        RealityView { content in
            let avatar = try await Entity.loadVRM(named: "Seed-san")

            // Let VRMSystem read external IK edits from the humanoid bone entities.
            avatar.vrmHumanoidPose = VRMHumanoidPoseComponent(
                readsExternalBoneTransforms: true,
                externalBoneReadScope: .humanoidOnly
            )

            avatar.vrik = VRIKComponent(
                mapping: .autoDetect,
                targets: VRIKTargets(
                    head: VRIKTarget(
                        position: SIMD3<Float>(0, 1.55, 0),
                        rotation: .identity
                    ),
                    leftHand: VRIKTarget(position: SIMD3<Float>(0.35, 1.2, 0.2)),
                    rightHand: VRIKTarget(position: SIMD3<Float>(-0.35, 1.2, 0.2))
                ),
                isEnabled: true
            )

            content.add(avatar)
        }
    }
}
```

VRIK target positions and rotations are expressed in the avatar root's local/model space. For non-VRM rigs, provide a `VRIKRigMapping.custom` map when automatic name matching is insufficient. If using VRIK without `VRMSystem`, register `VRIKSystem.registerAll()` before creating the scene.

For other loading options, use `Entity.loadVRM(contentsOf:)` or `Entity.loadVRM(data:)`. VRM runtime components can also be controlled independently, for example:

```swift
avatar.vrmExpressions?[.happy] = 0.7
avatar.vrmLookAt?.target = .worldPosition(SIMD3<Float>(0, 1.5, 2.0))
avatar.vrmSpringBone?.externalForce = SIMD3<Float>(0.5, 0, 0)
```

## Sample app

Open `Example/Example.xcodeproj` in Xcode to try the bundled viewer. It includes sample selection, camera presets, expressions, LookAt, SpringBone controls, demo poses, VRIK targets, and `.vrm` file import.

The bundled models are third-party assets and retain their own licenses. See [`Example/Example/Resources/LICENSE_Samples.txt`](Example/Example/Resources/LICENSE_Samples.txt) for attribution and source links.

## Tests

Run the package tests with:

```bash
swift test
```

## License

The original source code and project documentation are licensed under the MIT License; see [`LICENSE`](LICENSE). Bundled VRM models and screenshots depicting those models are not relicensed by the project license and remain subject to their individual notices. See [`LICENSE_Samples.txt`](Example/Example/Resources/LICENSE_Samples.txt).

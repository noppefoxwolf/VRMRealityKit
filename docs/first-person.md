# FirstPerson Visibility & Head/Body Splitting

VRM 1.0 defines per-mesh `firstPerson.meshAnnotations` (`both`, `firstPersonOnly`, `thirdPersonOnly`, `auto`) so an avatar's head does not block the camera in first-person views while remaining visible in third-person views.

## Switching View Mode

```swift
// Hide head / thirdPersonOnly meshes for first-person viewing
avatar.vrm?.viewMode = .firstPerson

// Show full avatar for third-person viewing
avatar.vrm?.viewMode = .thirdPerson
```

You can also set the initial mode at load time via `VRMConfiguration(viewMode: .firstPerson)`.

## VRM 1.0 Compliance Details

- **Implicit `.auto` default**: Any mesh node not listed in `firstPerson.meshAnnotations` (including models without a `firstPerson` block) automatically defaults to `.auto` via `VRMFirstPerson.effectiveType(for:)`.
- **Automatic head/body triangle splitting (`VRMFirstPersonSplitter`)**: For `.auto` skinned meshes (such as VRoid avatars whose head and body share a single mesh), `VRMMeshBuilder` splits triangles influenced by the `head` bone or any of its descendant bones into a dedicated head `ModelEntity` (supporting both 4-influence and 8-influence skins). Both body and head entities share skeletal poses, morph targets, outlines, and expression material overrides, while `.firstPerson` hides only the head triangles.
- **Non-destructive visibility**: Every rendered mesh lives on its own `ModelEntity` rather than on the glTF transform node `Entity`. Toggling `.firstPerson` / `.thirdPerson` never disables child nodes, `.both` child meshes, or props attached to bone entities.
- **Simultaneous multi-camera rendering**: Tracking for simultaneous `.firstPerson` (HMD) + `.thirdPerson` (mirror / spectator camera) rendering via a shared-simulation render proxy is tracked in [Issue #26](https://github.com/noppefoxwolf/VRMRealityKit/issues/26).

# Lighting, Bounds Margin & Shadows

## Dynamic MToon Lighting (`VRMLightingComponent`)

Because RealityKit `.unlit` `CustomMaterial` shaders do not automatically receive scene lights, `Entity.loadVRM(...)` attaches a `VRMLightingComponent` to every loaded avatar root entity.

### Automatic Scene Light Tracking (Default)

When `tracksSceneDirectionalLight` is `true` (the default), `VRMSystem` discovers the first active `DirectionalLightComponent` in the RealityKit `Scene` each frame and feeds its world-space direction, color, and normalized intensity into MToon's shading uniforms (dirty-checked so materials are only updated when lighting changes).

### Manual Light Override

```swift
avatar.vrmLighting?.tracksSceneDirectionalLight = false
avatar.vrmLighting?.lightDirection = simd_normalize(SIMD3(0.2, 0.8, 0.6))
avatar.vrmLighting?.lightColor = SIMD3(1.0, 0.95, 0.9)
avatar.vrmLighting?.lightIntensity = 1.0
```

---

## Anti-Culling & visionOS Bounds Margin

RealityKit does not expose Unity's `SkinnedMeshRenderer.updateWhenOffscreen`. To prevent skinned meshes and outlines from being frustum-culled or clipped during visionOS passthrough depth reprojection when deformed outside their rest-pose bounds, `VRMConfiguration.skinnedMeshBoundsMargin` (default `0.5` meters) is applied to `ModelComponent.boundsMargin` on all skinned mesh and outline entities:

```swift
var config = VRMConfiguration.default
config.skinnedMeshBoundsMargin = 0.75
let avatar = try await Entity.loadVRM(named: "Seed-san", configuration: config)
```

---

## Dynamic & Grounding Shadows

Shadow casting is controlled via `VRMConfiguration`:

```swift
var config = VRMConfiguration.default
config.castsDynamicShadow = true     // DynamicLightShadowComponent
config.castsGroundingShadow = true   // GroundingShadowComponent (visionOS / AR)
```

- Opaque and alpha-cutout (`MASK`) surface meshes cast shadows according to these flags.
- Pure transparent overlay meshes (`BLEND` with `transparentWithZWrite == false`) and MToon outline entities automatically disable shadow casting so they do not produce opaque shadow artifacts.

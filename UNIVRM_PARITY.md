# UniVRM Feature Parity Checklist

This document tracks feature parity between **VRMRealityKit** and **UniVRM (1.0 / 0.x)** across all runtime subsystems.

## 1. GLB / glTF 2.0 Layer (`VRMGLTF`)
- [x] GLB 2.0 binary container parser & validation (`GLBParser`)
- [x] glTF 2.0 JSON schema (`KHR_materials_unlit`, `KHR_materials_emissive_strength`, `KHR_texture_transform`)
- [x] Typed `GLTFBufferReader` (interleaved `byteStride`, normalized integers, sparse accessors, embedded images)
- [x] GLB 2.0 binary writer (`GLBWriter`)
- [x] glTF 2.0 `animations` schema (`channels`, `samplers`, `STEP` / `LINEAR` / `CUBICSPLINE`)
- [x] `data:` URI buffer resolution in `GLTFBufferReader`

## 2. VRM 0.x & 1.0 Compatibility / Migration (`VRMCore`)
- [x] VRM 1.0 extensions (`VRMC_vrm`, `VRMC_springBone`, `VRMC_materials_mtoon`, `VRMC_node_constraint`)
- [x] VRM 0.x (`VRM`) → VRM 1.0 unified `VRMDocument` migration & 180° Y coordinate conversion
- [x] VRM 0.x non-linear `DegreeMap` curve interpolation (`LookAt`)
- [x] VRM 0.x MToon exact UniVRM 1.0 parameter migration (`_ShadeToony`/`_ShadeShift`, `_OutlineColorMode`, sRGB/Linear)
- [x] VRM 1.0 extended SpringBone colliders (`VRMC_springBone_extended_collider`: `plane`, `sphereInside`, `capsuleInside`)
- [x] VRM document validation report (`VRMValidator`)

## 3. Humanoid Normalized Pose & Retargeting (`VRMCore`)
- [x] All 55 standard VRM 1.0 humanoid bones & required 17-bone check
- [x] Normalized T-Pose Control Rig (`VRMNormalizedRig`) — bind-pose-independent retargeting
- [x] Hips height scaling for cross-proportion animation retargeting

## 4. VRM Animation (`VRMC_vrm_animation-1.0` / `.vrma`) (`VRMCore` + `VRMRealityKit`)
- [x] `VRMC_vrm_animation` schema decoding & `VRMALoader`
- [x] `VRMAAnimationPlayer` (`STEP` / `LINEAR` / `CUBICSPLINE` sampling, humanoid + expressions + lookAt, looping, speed, cross-fade)

## 5. SpringBone & Node Constraints (`VRMCore`)
- [x] Verlet physics solver, sphere & capsule colliders, `center` space, sub-stepping, external force
- [x] `VRMC_node_constraint` (`Roll` / `Aim` / `Rotation`) with topological sort & cycle detection
- [x] Extended colliders (`plane`, `sphereInside`, `capsuleInside`) collision resolution
- [x] Runtime dynamic external colliders API (for AR/VR hands, environment colliders)

## 6. FirstPerson Auto Mesh Splitting (`VRMCore` + `VRMRealityKit`)
- [x] Node-level visibility switching (`firstPersonOnly` / `thirdPersonOnly` / `both`)
- [x] Skinning-weight-based `auto` mesh triangle splitter (`VRMFirstPersonSplitter`) separating Head-influenced triangles from Body triangles

## 7. MToon 1.0 Rendering & Expressions (`VRMRealityKit`)
- [x] `MToon.metal` basic toon shading, normal map, emissive, Fresnel rim, World/Screen outline
- [ ] Full `MToon.metal` parity: MatCap sphere mapping, UV animation (scroll/rotation + mask), `shadingShiftTexture`, `outlineWidthMultiplyTexture`, `rimLightingMix`, `outlineLightingMix`, dynamic main light direction/color & GI equalization
- [ ] `renderQueueOffsetNumber` sorting (`ModelSortGroupComponent`) & `transparentWithZWrite` handling
- [ ] Runtime Expression `materialColorBinds` & `textureTransformBinds` propagation to RealityKit materials

## 8. VRM 1.0 Exporter (`VRMCore`)
- [ ] `VRMExporter` serializing `VRMDocument` to VRM 1.0 `.vrm` GLB binary

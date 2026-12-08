#if __has_include(<RealityKit/RealityKit.h>)
#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

/// Helper: linearstep(a, b, x) = clamp((x - a) / (b - a), 0, 1)
static inline float mtoonLinearStep(float a, float b, float x) {
    return clamp((x - a) / max(b - a, 1e-5f), 0.0f, 1.0f);
}

/// Evaluates MToon 1.0 toon shading factor from NdotL, shadingShift, and shadingToony.
static inline float mtoonEvaluateShading(float ndotl, float shadingShift, float shadingToony) {
    float toony = clamp(shadingToony, 0.0f, 1.0f);
    float range = 1.0f - toony;
    float edge0 = -range - shadingShift;
    float edge1 = range - shadingShift;
    return mtoonLinearStep(edge0, edge1, ndotl);
}

/// Applies MToon 1.0 UV animation (scroll X/Y + rotation around (0.5, 0.5)) masked by `maskValue`.
static inline float2 mtoonAnimateUV(
    float2 uv,
    float time,
    float scrollX,
    float scrollY,
    float rotSpeed,
    float maskValue
) {
    float t = time * maskValue;
    if (abs(t) < 1e-6f || (abs(scrollX) < 1e-6f && abs(scrollY) < 1e-6f && abs(rotSpeed) < 1e-6f)) {
        return uv;
    }
    float2 centered = uv - float2(0.5f, 0.5f);
    float angle = t * rotSpeed * 6.2831853f;
    float c = cos(angle);
    float s = sin(angle);
    float2 rotated = float2(centered.x * c - centered.y * s, centered.x * s + centered.y * c) + float2(0.5f, 0.5f);
    return fract(rotated + float2(scrollX, scrollY) * t);
}

/// Computes MToon 1.0 MatCap UV by projecting world normal onto camera-aligned orthonormal basis.
static inline float2 mtoonMatcapUV(float3 worldNormal, float3 viewDir) {
    float3 worldUp = float3(0.0f, 1.0f, 0.0f);
    float3 camRight = normalize(cross(worldUp, viewDir));
    if (length(camRight) < 1e-4f) {
        camRight = float3(1.0f, 0.0f, 0.0f);
    }
    float3 camUp = normalize(cross(viewDir, camRight));
    float2 nView = float2(dot(worldNormal, camRight), dot(worldNormal, camUp));
    return nView * 0.5f + 0.5f;
}

/// Full MToon 1.0 Surface Shader for RealityKit `CustomMaterial` (`.unlit` lighting model).
///
/// Texture slot bindings (unbound slots are explicitly filled with safe 1x1 defaults by VRMDefaultMaterialProvider):
/// - `base_color`: Lit texture (multiplied by `baseColor.tint`)
/// - `custom`: Pre-tinted shade color texture (`shadeColorFactor * shadeMultiplyTexture`)
/// - `normal`: Tangent-space normal map
/// - `emissive_color`: Emissive texture (multiplied by `material_constants().emissive_color()`)
/// - `specular`: MatCap texture (or 1x1 transparent black when disabled)
/// - `roughness`: Rim multiply / parametric rim color texture (or 1x1 black when disabled)
/// - `ambient_occlusion`: packed aux texture (`G - R` = signed `shadingShiftTexture * scale`, `B` = UV animation mask)
///
/// Scalar / vector parameter bindings:
/// - `custom.value`: `(shadingShiftFactor, shadingToonyFactor, parametricRimFresnelPowerFactor, alphaCutoff)`
/// - `metallic.scale`: `parametricRimLiftFactor`
/// - `roughness.scale`: `giEqualizationFactor`
/// - `specular.scale`: `uvAnimationScrollXSpeedFactor`
/// - `clearcoat.scale`: `uvAnimationScrollYSpeedFactor`
/// - `clearcoatRoughness.scale`: `uvAnimationRotationSpeedFactor`
/// - `opacityThreshold`: `rimLightingMixFactor`
/// - `metallic` texture (2x1 raw RGBA): pixel 0 = key light direction (`L * 0.5 + 0.5`), pixel 1 = key light RGB (`color * 0.5`)
[[visible]]
void mtoonSurfaceShader(realitykit::surface_parameters params) {
    constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    constexpr sampler clampSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

    float2 rawUV = params.geometry().uv0();
    float2 baseUV = float2(rawUV.x, 1.0f - rawUV.y);

    float4 customVal = params.uniforms().custom_parameter();
    float shadingShift = customVal.x;
    float shadingToony = customVal.y;
    float rimFresnelPower = max(customVal.z, 0.0001f);
    float alphaCutoff = customVal.w;

    // Sample packed aux texture: UV animation mask (B) and signed shading shift delta (G - R)
    half4 auxSample = params.textures().ambient_occlusion().sample(texSampler, baseUV);
    float uvAnimMask = float(auxSample.b);
    float shadingShiftDelta = float(auxSample.g) - float(auxSample.r);

    float scrollX = float(params.material_constants().specular_scale());
    float scrollY = float(params.material_constants().clearcoat_scale());
    float rotSpeed = float(params.material_constants().clearcoat_roughness_scale());
    float2 uv = mtoonAnimateUV(baseUV, params.uniforms().time(), scrollX, scrollY, rotSpeed, uvAnimMask);

    // 1. Lit & Shade colors
    half4 baseSample = params.textures().base_color().sample(texSampler, uv);
    float3 baseTint = float3(params.material_constants().base_color_tint());
    float4 litColor = float4(float3(baseSample.rgb) * baseTint, float(baseSample.a));

    if (alphaCutoff >= 0.0f && litColor.a < alphaCutoff) {
        discard_fragment();
    }

    half4 shadeSample = params.textures().custom().sample(texSampler, uv);
    float3 shadeColor = float3(shadeSample.rgb);

    // 2. Normal & View vectors
    float3 N = normalize(params.geometry().normal());
    float3 V = normalize(params.geometry().view_direction());

    // 3. Toon Shading Ramp + Dynamic Key Light + GI Equalization
    constexpr sampler nearestClamp(coord::normalized, address::clamp_to_edge, filter::nearest);
    half4 lightDirSample = params.textures().metallic().sample(nearestClamp, float2(0.25f, 0.5f));
    half4 lightColSample = params.textures().metallic().sample(nearestClamp, float2(0.75f, 0.5f));
    float3 rawL = float3(lightDirSample.rgb) * 2.0f - 1.0f;
    float3 L = (length(rawL) > 0.001f) ? normalize(rawL) : normalize(float3(0.45f, 0.75f, 0.50f));
    float3 lightColor = float3(lightColSample.rgb) * 2.0f;
    float ndotl = dot(N, L);
    float giEq = clamp(float(params.material_constants().roughness_scale()), 0.0f, 1.0f);

    float effectiveShift = shadingShift + shadingShiftDelta;
    float shading = mtoonEvaluateShading(ndotl, effectiveShift, shadingToony);
    float3 directLight = mix(shadeColor, litColor.rgb, shading) * lightColor;
    float3 uniformGI = mix(shadeColor, litColor.rgb, 0.5f);
    float3 toonRGB = mix(directLight, uniformGI, giEq * 0.25f);

    // 4. MatCap (View-space Sphere Mapping)
    float2 matcapCoord = mtoonMatcapUV(N, V);
    half4 matcapSample = params.textures().specular().sample(clampSampler, matcapCoord);
    float3 matcapRGB = float3(matcapSample.rgb) * float(matcapSample.a);

    // 5. Parametric Fresnel Rim Lighting + Rim Multiply Texture + Lighting Mix
    float rimLift = float(params.material_constants().metallic_scale());
    float rimLightingMix = clamp(float(params.material_constants().opacity_threshold()), 0.0f, 1.0f);
    float ndotv = saturate(dot(N, V));
    float rimFactor = pow(saturate(1.0f - ndotv + rimLift), rimFresnelPower);
    half4 rimTex = params.textures().roughness().sample(texSampler, uv);
    float3 rimLightTint = mix(float3(1.0f), directLight, rimLightingMix);
    float3 rimRGB = float3(rimTex.rgb) * rimFactor * rimLightTint;

    // 6. Emissive
    float3 emissiveFactor = float3(params.material_constants().emissive_color());
    float3 emissiveTex = float3(params.textures().emissive_color().sample(texSampler, uv).rgb);
    float3 emissive = emissiveTex * emissiveFactor;

    float3 finalRGB = toonRGB + matcapRGB + rimRGB + emissive;
    params.surface().set_emissive_color(half3(finalRGB));
    params.surface().set_opacity(half(litColor.a));
}

/// MToon 1.0 Outline Geometry Modifier: extrudes vertices outward along vertex normals
/// with World/Screen coordinate modes.
/// `custom.value.x`: outlineWidthFactor
/// `custom.value.y`: mode (`1.0` = worldCoordinates, `2.0` = screenCoordinates)
/// `custom.value.z`: outlineLightingMixFactor
/// `custom.value.w`: alphaCutoff (`< 0` disabled)
[[visible]]
void mtoonOutlineGeometryModifier(realitykit::geometry_parameters params) {
    float4 customVal = params.uniforms().custom_parameter();
    float width = customVal.x;
    float mode = customVal.y;

    // Normal length encodes per-vertex outlineWidthMultiplyTexture G-channel mask (0..1)
    float3 normal = params.geometry().normal();
    float extrusion = width;

    if (mode > 1.5f) {
        float4 viewPos = params.uniforms().model_to_view() * float4(params.geometry().model_position(), 1.0f);
        float dist = max(length(viewPos.xyz), 0.1f);
        extrusion = width * dist;
    }

    params.geometry().set_model_position_offset(normal * extrusion);
}

/// MToon 1.0 Outline Surface Shader: blends `outlineColorFactor` with lit color via `outlineLightingMixFactor`.
[[visible]]
void mtoonOutlineSurfaceShader(realitykit::surface_parameters params) {
    constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float2 rawUV = params.geometry().uv0();
    float2 uv = float2(rawUV.x, 1.0f - rawUV.y);

    float4 customVal = params.uniforms().custom_parameter();
    float lightingMix = clamp(customVal.z, 0.0f, 1.0f);
    float alphaCutoff = customVal.w;

    half4 baseSample = params.textures().base_color().sample(texSampler, uv);
    float3 baseTint = float3(params.material_constants().base_color_tint());
    float4 litColor = float4(float3(baseSample.rgb) * baseTint, float(baseSample.a));
    if (alphaCutoff >= 0.0f && litColor.a < alphaCutoff) {
        discard_fragment();
    }

    half4 outlineSample = params.textures().custom().sample(texSampler, uv);
    float3 finalOutline = mix(float3(outlineSample.rgb), float3(outlineSample.rgb) * litColor.rgb, lightingMix);
    params.surface().set_emissive_color(half3(finalOutline));
    params.surface().set_opacity(half(litColor.a));
}

#endif

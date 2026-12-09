#if __has_include(<RealityKit/RealityKit.h>)
#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

/// Evaluates the VRM 1.0 MToon shading ramp (`linearstep`) from N dot L,
/// `shadingShiftFactor`, and `shadingToonyFactor`.
inline float mtoonEvaluateShading(float ndotl, float shadingShift, float shadingToony) {
    float edge0 = mix(-1.0f, 1.0f, shadingToony * 0.5f);
    float edge1 = mix(1.0f, -1.0f, shadingToony * 0.5f);
    float lo = min(edge0, edge1);
    float hi = max(edge0, edge1);
    float denom = max(hi - lo, 0.0001f);
    return saturate((ndotl + shadingShift - lo) / denom);
}

/// Evaluates MToon 1.0 UV scrolling and rotation animation around `(0.5, 0.5)`
/// modulated by `uvAnimationMask` (`0...1`). `rotSpeed` is in radians/sec per VRMC_materials_mtoon-1.0.
/// `uv` is in glTF top-left origin (+V downward) space, so `scrollY` and `rotSpeed` are negated
/// to match VRMC_materials_mtoon-1.0 (+Y upward, counter-clockwise positive).
inline float2 mtoonAnimateUV(
    float2 uv,
    float time,
    float scrollX,
    float scrollY,
    float rotSpeed,
    float mask
) {
    float t = time * mask;
    float2 centered = uv - float2(0.5f, 0.5f);
    float angle = -t * rotSpeed;
    float c = cos(angle);
    float s = sin(angle);
    float2 rotated = float2(
        centered.x * c - centered.y * s,
        centered.x * s + centered.y * c
    ) + float2(0.5f, 0.5f);
    return rotated + float2(scrollX * t, -scrollY * t);
}

/// Computes MatCap view-space spherical texture coordinates for Metal's top-left texture origin.
inline float2 mtoonMatcapUV(float3 normal, float3 viewDir) {
    float3 worldUp = float3(0.0f, 1.0f, 0.0f);
    float3 rawRight = cross(worldUp, viewDir);
    float3 camRight = (length(rawRight) > 1e-4f) ? normalize(rawRight) : float3(1.0f, 0.0f, 0.0f);
    float3 camUp = cross(viewDir, camRight);
    float u = dot(normal, camRight) * 0.495f + 0.5f;
    // Metal top-left origin: +camUp maps toward y = 0 (top)
    float v = -dot(normal, camUp) * 0.495f + 0.5f;
    return float2(u, v);
}

/// VRM 1.0 MToon Surface Shader (`VRMC_materials_mtoon-1.0`).
///
/// Texture slot bindings:
/// - `base_color`: Lit albedo texture (sRGB)
/// - `custom`: Shade multiply texture tinted by `shadeColorFactor` (sRGB)
/// - `normal`: Tangent-space normal map (when bound)
/// - `emissive_color`: Emissive texture (multiplied by `material_constants().emissive_color()`)
/// - `specular`: MatCap texture (or 1x1 black when disabled)
/// - `roughness`: Rim multiply / parametric rim color texture (or 1x1 black when disabled)
/// - `ambient_occlusion`: packed aux texture (`G - R` = signed `shadingShiftTexture.R * scale`, `B` = UV animation mask)
/// - `metallic` texture (16x1 raw, single-channel-safe grayscale):
///   - pixels 0..2: key light direction (`L * 0.5 + 0.5`)
///   - pixels 3..5: key light linear RGB (`color * 0.5`)
///   - pixels 6..9: 16-bit `uvScale / 4` (hi, lo pairs; exact for 1.0)
///   - pixels 10..13: 16-bit `uvOffset / 4 + 0.5` (hi, lo pairs; exact for 0.0, +/-0.25, +/-0.5, +/-0.75)
///   - pixel 14: `baseColorFactor.a`
///   - pixel 15: `isOpaque ? 1 : 0`
///
/// Scalar / vector parameter bindings:
/// - `custom.value`: `(shadingShiftFactor, shadingToonyFactor, parametricRimFresnelPowerFactor, alphaCutoff)`
/// - `metallic.scale`: `parametricRimLiftFactor`
/// - `roughness.scale`: `giEqualizationFactor`
/// - `specular.scale`: `uvAnimationScrollXSpeedFactor`
/// - `clearcoat.scale`: `uvAnimationScrollYSpeedFactor`
/// - `clearcoatRoughness.scale`: `uvAnimationRotationSpeedFactor`
/// - `opacityThreshold`: `rimLightingMixFactor`
[[visible]]
void mtoonSurfaceShader(realitykit::surface_parameters params) {
    constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    constexpr sampler clampSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    constexpr sampler nearestClamp(coord::normalized, address::clamp_to_edge, filter::nearest);

    // Decode 20x1 single-channel-safe control texture (key light + UV transform + alpha/opaque + normalScale + emissiveStrength + rimLightingMix)
    auto ctrlTex = params.textures().metallic();
    constexpr float ctrlW = 20.0f;
    float ctrlLx        = float(ctrlTex.sample(nearestClamp, float2( 0.5f / ctrlW, 0.5f)).r);
    float ctrlLy        = float(ctrlTex.sample(nearestClamp, float2( 1.5f / ctrlW, 0.5f)).r);
    float ctrlLz        = float(ctrlTex.sample(nearestClamp, float2( 2.5f / ctrlW, 0.5f)).r);
    float ctrlCr        = float(ctrlTex.sample(nearestClamp, float2( 3.5f / ctrlW, 0.5f)).r);
    float ctrlCg        = float(ctrlTex.sample(nearestClamp, float2( 4.5f / ctrlW, 0.5f)).r);
    float ctrlCb        = float(ctrlTex.sample(nearestClamp, float2( 5.5f / ctrlW, 0.5f)).r);
    float sxHi          = round(float(ctrlTex.sample(nearestClamp, float2( 6.5f / ctrlW, 0.5f)).r) * 255.0f);
    float sxLo          = round(float(ctrlTex.sample(nearestClamp, float2( 7.5f / ctrlW, 0.5f)).r) * 255.0f);
    float syHi          = round(float(ctrlTex.sample(nearestClamp, float2( 8.5f / ctrlW, 0.5f)).r) * 255.0f);
    float syLo          = round(float(ctrlTex.sample(nearestClamp, float2( 9.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oxHi          = round(float(ctrlTex.sample(nearestClamp, float2(10.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oxLo          = round(float(ctrlTex.sample(nearestClamp, float2(11.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oyHi          = round(float(ctrlTex.sample(nearestClamp, float2(12.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oyLo          = round(float(ctrlTex.sample(nearestClamp, float2(13.5f / ctrlW, 0.5f)).r) * 255.0f);
    float baseAlpha     = float(ctrlTex.sample(nearestClamp, float2(14.5f / ctrlW, 0.5f)).r);
    bool isOpaque       = float(ctrlTex.sample(nearestClamp, float2(15.5f / ctrlW, 0.5f)).r) > 0.5f;
    float normalScale   = float(ctrlTex.sample(nearestClamp, float2(16.5f / ctrlW, 0.5f)).r) * 4.0f;
    float emissiveStr   = max(float(ctrlTex.sample(nearestClamp, float2(17.5f / ctrlW, 0.5f)).r) * 16.0f, 0.0f);
    float rimLightMix   = clamp(float(ctrlTex.sample(nearestClamp, float2(18.5f / ctrlW, 0.5f)).r), 0.0f, 1.0f);

    float2 uvScale = float2(
        ((sxHi * 256.0f + sxLo) / 65536.0f) * 4.0f,
        ((syHi * 256.0f + syLo) / 65536.0f) * 4.0f
    );
    if (uvScale.x < 1e-4f && uvScale.y < 1e-4f) {
        uvScale = float2(1.0f, 1.0f);
    }
    float2 uvOffset = float2(
        (((oxHi * 256.0f + oxLo) / 65536.0f) - 0.5f) * 4.0f,
        (((oyHi * 256.0f + oyLo) / 65536.0f) - 0.5f) * 4.0f
    );

    float2 rawUV = params.geometry().uv0();
    float2 gltfUV = float2(rawUV.x, 1.0f - rawUV.y);
    float2 baseUV = gltfUV * uvScale + uvOffset;

    float4 customVal = params.uniforms().custom_parameter();
    float shadingShift = customVal.x;
    float shadingToony = customVal.y;
    float rimFresnelPower = max(customVal.z, 0.0001f);
    float alphaCutoff = customVal.w;

    // Sample UV animation mask at unanimated baseUV, then animate UV
    half4 maskSample = params.textures().ambient_occlusion().sample(texSampler, baseUV);
    float uvAnimMask = float(maskSample.b);

    float scrollX = float(params.material_constants().specular_scale());
    float scrollY = float(params.material_constants().clearcoat_scale());
    float rotSpeed = float(params.material_constants().clearcoat_roughness_scale());
    float2 uv = mtoonAnimateUV(baseUV, params.uniforms().time(), scrollX, scrollY, rotSpeed, uvAnimMask);

    // Sample shading shift delta at animated UV per VRMC_materials_mtoon-1.0
    half4 shiftSample = params.textures().ambient_occlusion().sample(texSampler, uv);
    float shadingShiftDelta = float(shiftSample.g) - float(shiftSample.r);

    // 1. Lit & Shade colors
    half4 baseSample = params.textures().base_color().sample(texSampler, uv);
    float3 baseTint = float3(params.material_constants().base_color_tint());
    float effectiveAlpha = isOpaque ? 1.0f : (float(baseSample.a) * baseAlpha);
    float4 litColor = float4(float3(baseSample.rgb) * baseTint, effectiveAlpha);

    if (alphaCutoff >= 0.0f && litColor.a < alphaCutoff) {
        discard_fragment();
    }

    half4 shadeSample = params.textures().custom().sample(texSampler, uv);
    float3 shadeColor = float3(shadeSample.rgb);

    // 2. Normal (with zero-length guard + optional tangent-space normal map + doubleSided back-face flip) & View vectors
    float3 rawGeomN = params.geometry().normal();
    float3 geomN = (length(rawGeomN) > 1e-5f) ? normalize(rawGeomN) : float3(0.0f, 1.0f, 0.0f);
    float3 N = geomN;
    half4 normalSample = params.textures().normal().sample(texSampler, uv);
    if (length(float3(normalSample.rgb)) > 0.01f) {
        float3 rawT = params.geometry().tangent();
        float3 rawB = params.geometry().bitangent();
        if (length(rawT) > 1e-4f && length(rawB) > 1e-4f) {
            float3 tsN = float3(normalSample.rgb) * 2.0f - 1.0f;
            tsN.xy *= normalScale;
            float3 perturbed = tsN.x * normalize(rawT) + tsN.y * normalize(rawB) + tsN.z * geomN;
            if (length(perturbed) > 1e-4f) {
                N = normalize(perturbed);
            }
        }
    }
    float3 rawV = params.geometry().view_direction();
    float3 V = (length(rawV) > 1e-5f) ? normalize(rawV) : float3(0.0f, 0.0f, 1.0f);
    if (dot(geomN, V) < 0.0f) {
        N = -N;
    }

    // 3. Toon Shading Ramp + Dynamic Key Light + GI Equalization
    float3 rawL = float3(ctrlLx, ctrlLy, ctrlLz) * 2.0f - 1.0f;
    float3 L = (length(rawL) > 0.001f) ? normalize(rawL) : normalize(float3(0.45f, 0.75f, 0.50f));
    float3 lightColor = float3(ctrlCr, ctrlCg, ctrlCb) * 2.0f;

    float ndotl = dot(N, L);
    float giEq = clamp(float(params.material_constants().roughness_scale()), 0.0f, 1.0f);

    float effectiveShift = shadingShift + shadingShiftDelta;
    float shading = mtoonEvaluateShading(ndotl, effectiveShift, shadingToony);
    float3 directLight = mix(shadeColor, litColor.rgb, shading) * lightColor;
    float3 uniformGI = mix(shadeColor, litColor.rgb, 0.5f) * lightColor;
    float3 toonRGB = mix(directLight, uniformGI, giEq * 0.25f);

    // 4. MatCap (View-space Sphere Mapping) & Parametric Fresnel Rim Lighting
    float2 matcapCoord = mtoonMatcapUV(N, V);
    half4 matcapSample = params.textures().specular().sample(clampSampler, matcapCoord);
    float3 matcapRGB = float3(matcapSample.rgb);

    float rimLift = float(params.material_constants().metallic_scale());
    float ndotv = saturate(dot(N, V));
    float rimFactor = pow(saturate(1.0f - ndotv + rimLift), rimFresnelPower);
    half4 rimTex = params.textures().roughness().sample(texSampler, uv);
    // Per VRMC_materials_mtoon-1.0: rimLightingMix blends with lighting irradiance, not albedo-multiplied toonRGB
    float3 rimLightTint = mix(float3(1.0f), lightColor, rimLightMix);
    float3 rimRGB = (matcapRGB + float3(rimTex.rgb) * rimFactor) * rimLightTint;

    // 5. Emissive (with HDR emissiveStrength)
    float3 emissiveFactor = float3(params.material_constants().emissive_color());
    float3 emissiveTex = float3(params.textures().emissive_color().sample(texSampler, uv).rgb);
    float3 emissive = emissiveTex * emissiveFactor * emissiveStr;

    float3 finalRGB = toonRGB + rimRGB + emissive;
    params.surface().set_emissive_color(half3(finalRGB));
    params.surface().set_opacity(half(isOpaque ? 1.0f : litColor.a));
}

/// MToon 1.0 Outline Geometry Modifier: extrudes vertices outward along vertex normals
/// with World/Screen coordinate modes, compensating for model root scale.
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
    float modelScale = max(length(params.uniforms().model_to_world()[0].xyz), 1e-4f);
    float extrusion = width / modelScale;

    if (mode > 1.5f) {
        float4 viewPos = params.uniforms().model_to_view() * float4(params.geometry().model_position(), 1.0f);
        float projScaleY = max(abs(params.uniforms().view_to_projection()[1][1]), 1e-4f);
        float depth = max(abs(viewPos.z), 0.1f);
        extrusion = (width * depth * 2.0f / projScaleY) / modelScale;
    }

    params.geometry().set_model_position_offset(normal * extrusion);
}

/// MToon 1.0 Outline Surface Shader: blends `outlineColorFactor` with lit color via `outlineLightingMixFactor`.
[[visible]]
void mtoonOutlineSurfaceShader(realitykit::surface_parameters params) {
    constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    constexpr sampler nearestClamp(coord::normalized, address::clamp_to_edge, filter::nearest);

    auto ctrlTex = params.textures().metallic();
    constexpr float ctrlW = 20.0f;
    float ctrlCr    = float(ctrlTex.sample(nearestClamp, float2( 3.5f / ctrlW, 0.5f)).r);
    float ctrlCg    = float(ctrlTex.sample(nearestClamp, float2( 4.5f / ctrlW, 0.5f)).r);
    float ctrlCb    = float(ctrlTex.sample(nearestClamp, float2( 5.5f / ctrlW, 0.5f)).r);
    float sxHi      = round(float(ctrlTex.sample(nearestClamp, float2( 6.5f / ctrlW, 0.5f)).r) * 255.0f);
    float sxLo      = round(float(ctrlTex.sample(nearestClamp, float2( 7.5f / ctrlW, 0.5f)).r) * 255.0f);
    float syHi      = round(float(ctrlTex.sample(nearestClamp, float2( 8.5f / ctrlW, 0.5f)).r) * 255.0f);
    float syLo      = round(float(ctrlTex.sample(nearestClamp, float2( 9.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oxHi      = round(float(ctrlTex.sample(nearestClamp, float2(10.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oxLo      = round(float(ctrlTex.sample(nearestClamp, float2(11.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oyHi      = round(float(ctrlTex.sample(nearestClamp, float2(12.5f / ctrlW, 0.5f)).r) * 255.0f);
    float oyLo      = round(float(ctrlTex.sample(nearestClamp, float2(13.5f / ctrlW, 0.5f)).r) * 255.0f);
    float baseAlpha = float(ctrlTex.sample(nearestClamp, float2(14.5f / ctrlW, 0.5f)).r);
    bool isOpaque   = float(ctrlTex.sample(nearestClamp, float2(15.5f / ctrlW, 0.5f)).r) > 0.5f;

    float2 uvScale = float2(
        ((sxHi * 256.0f + sxLo) / 65536.0f) * 4.0f,
        ((syHi * 256.0f + syLo) / 65536.0f) * 4.0f
    );
    if (uvScale.x < 1e-4f && uvScale.y < 1e-4f) {
        uvScale = float2(1.0f, 1.0f);
    }
    float2 uvOffset = float2(
        (((oxHi * 256.0f + oxLo) / 65536.0f) - 0.5f) * 4.0f,
        (((oyHi * 256.0f + oyLo) / 65536.0f) - 0.5f) * 4.0f
    );

    float2 rawUV = params.geometry().uv0();
    float2 gltfUV = float2(rawUV.x, 1.0f - rawUV.y);
    float2 uv = gltfUV * uvScale + uvOffset;

    float4 customVal = params.uniforms().custom_parameter();
    float lightingMix = clamp(customVal.z, 0.0f, 1.0f);
    float alphaCutoff = customVal.w;

    half4 baseSample = params.textures().base_color().sample(texSampler, uv);
    float3 baseTint = float3(params.material_constants().base_color_tint());
    float effectiveAlpha = isOpaque ? 1.0f : (float(baseSample.a) * baseAlpha);
    float4 litColor = float4(float3(baseSample.rgb) * baseTint, effectiveAlpha);
    if (alphaCutoff >= 0.0f && litColor.a < alphaCutoff) {
        discard_fragment();
    }

    float3 lightColor = float3(ctrlCr, ctrlCg, ctrlCb) * 2.0f;
    half4 outlineSample = params.textures().custom().sample(texSampler, uv);
    float3 finalOutline = mix(float3(outlineSample.rgb), float3(outlineSample.rgb) * litColor.rgb * lightColor, lightingMix);
    params.surface().set_emissive_color(half3(finalOutline));
    params.surface().set_opacity(half(isOpaque ? 1.0f : litColor.a));
}
#endif

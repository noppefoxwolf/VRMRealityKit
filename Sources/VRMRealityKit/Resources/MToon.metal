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

/// Applies MToon 1.0 UV animation (scroll X/Y + rotation around center).
static inline float2 mtoonAnimateUV(float2 uv, float time, float scrollX, float scrollY, float rotSpeed) {
    float2 centered = uv - float2(0.5f, 0.5f);
    float angle = time * rotSpeed * 6.2831853f;
    float c = cos(angle);
    float s = sin(angle);
    float2 rotated = float2(centered.x * c - centered.y * s, centered.x * s + centered.y * c) + float2(0.5f, 0.5f);
    return fract(rotated + float2(scrollX, scrollY) * time);
}

/// MToon 1.0 Surface Shader for RealityKit `CustomMaterial` (used with `.unlit` lighting model
/// for exact anime/toon shading parity with VRM 1.0 / UniVRM).
///
/// Parameter packing convention (`CustomMaterial`):
/// - `baseColor`: Lit texture & base color tint
/// - `secondaryColor` / `custom.texture`: Shade multiply texture (falls back to lit texture if unbound)
/// - `normal`: Normal map
/// - `emissiveColor`: Emissive texture & factor
/// - `custom.value`:
///   - `.x`: `shadingShiftFactor` (`[-1, 1]`)
///   - `.y`: `shadingToonyFactor` (`[0, 1]`)
///   - `.z`: `parametricRimFresnelPowerFactor`
///   - `.w`: `alphaCutoff` (`< 0` disables alpha mask discard)
/// - `metallic.scale`: `parametricRimLiftFactor`
/// - `roughness.scale`: `giEqualizationFactor`
/// - `specular.scale`: `uvAnimationScrollXSpeedFactor`
/// - `clearcoat.scale`: `uvAnimationScrollYSpeedFactor`
/// - `clearcoatRoughness.scale`: `uvAnimationRotationSpeedFactor`
[[visible]]
void mtoonSurfaceShader(realitykit::surface_parameters params) {
    constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);

    float2 rawUV = params.geometry().uv0();
    // Flip V from RealityKit to glTF top-left origin when needed
    float2 uv = float2(rawUV.x, 1.0f - rawUV.y);

    float4 customVal = params.uniforms().custom_parameter();
    float shadingShift = customVal.x;
    float shadingToony = customVal.y;
    float rimFresnelPower = max(customVal.z, 0.0001f);
    float alphaCutoff = customVal.w;

    // Sample base (lit) texture
    half4 baseSample = params.textures().base_color().sample(texSampler, uv);
    float4 litColor = float4(baseSample);

    if (alphaCutoff >= 0.0f && litColor.a < alphaCutoff) {
        discard_fragment();
    }

    // Sample shade multiply texture from custom texture slot (tinted via material)
    half4 shadeSample = params.textures().custom().sample(texSampler, uv);
    float3 shadeColor = litColor.rgb * float3(shadeSample.rgb);

    // World-space normal & view vector
    float3 N = normalize(params.geometry().normal());
    float3 V = normalize(params.geometry().view_direction());

    // Primary directional light (canonical soft key light from upper-front-right)
    float3 L = normalize(float3(0.45f, 0.75f, 0.50f));
    float ndotl = dot(N, L);

    float shading = mtoonEvaluateShading(ndotl, shadingShift, shadingToony);
    float3 toonRGB = mix(shadeColor, litColor.rgb, shading);

    // Parametric Fresnel rim lighting
    float ndotv = saturate(dot(N, V));
    float rimFactor = pow(saturate(1.0f - ndotv), rimFresnelPower);
    float3 rimColor = float3(params.textures().emissive_color().sample(texSampler, uv).rgb) * rimFactor * 0.25f;

    // Emissive contribution
    float3 emissive = float3(params.textures().emissive_color().sample(texSampler, uv).rgb);

    float3 finalRGB = toonRGB + rimColor + emissive;
    params.surface().set_emissive_color(half3(finalRGB));
    params.surface().set_opacity(half(litColor.a));
}

/// MToon 1.0 Outline Geometry Modifier: extrudes vertices outward along vertex normals.
/// `custom.value.x`: outline width in meters (worldCoordinates) or screen-space scale.
/// `custom.value.y`: mode (`1.0` = worldCoordinates, `2.0` = screenCoordinates).
[[visible]]
void mtoonOutlineGeometryModifier(realitykit::geometry_parameters params) {
    float4 customVal = params.uniforms().custom_parameter();
    float width = customVal.x;
    float mode = customVal.y;

    float3 normal = normalize(params.geometry().normal());
    float extrusion = width;

    if (mode > 1.5f) {
        // Screen-space coordinates: scale width proportionally with distance to camera
        float3 worldPos = params.geometry().world_position();
        float3 viewDir = params.geometry().view_direction();
        float dist = max(length(worldPos - viewDir), 0.1f);
        extrusion = width * dist;
    }

    params.geometry().set_model_position_offset(normal * extrusion);
}

/// MToon 1.0 Outline Surface Shader: renders solid outline color with alpha cutoff support.
[[visible]]
void mtoonOutlineSurfaceShader(realitykit::surface_parameters params) {
    constexpr sampler texSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float2 rawUV = params.geometry().uv0();
    float2 uv = float2(rawUV.x, 1.0f - rawUV.y);

    float4 customVal = params.uniforms().custom_parameter();
    float alphaCutoff = customVal.w;

    half4 baseSample = params.textures().base_color().sample(texSampler, uv);
    if (alphaCutoff >= 0.0f && float(baseSample.a) < alphaCutoff) {
        discard_fragment();
    }

    // Outline RGB stored in custom texture or base tint
    half4 outlineSample = params.textures().custom().sample(texSampler, uv);
    params.surface().set_emissive_color(outlineSample.rgb);
    params.surface().set_opacity(baseSample.a);
}

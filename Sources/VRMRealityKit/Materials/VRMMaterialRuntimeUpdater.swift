#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore
#if !os(visionOS) && canImport(Metal)
import Metal
#endif

/// Applies runtime Expression material color & texture transform overrides onto RealityKit `Material`s.
@MainActor
enum VRMMaterialRuntimeUpdater {
    static func applyVertexColorTint(
        _ tint: SIMD4<Float>,
        to material: any Material,
        baseMaterial: VRMMaterial?,
        textures: VRMTextureCache? = nil,
        isOutline: Bool = false
    ) -> any Material {
        let baseColor: SIMD4<Float>
        let mtoonRef: VRMMToonMaterial?
        switch baseMaterial {
        case .mtoon(let m):
            baseColor = m.baseColorFactor
            mtoonRef = m
        case .pbr(let s), .unlit(let s):
            baseColor = s.baseColorFactor
            mtoonRef = nil
        case nil:
            baseColor = SIMD4<Float>(1, 1, 1, 1)
            mtoonRef = nil
        }
        let multiplied = SIMD4<Float>(
            baseColor.x * tint.x,
            baseColor.y * tint.y,
            baseColor.z * tint.z,
            baseColor.w * tint.w
        )

        #if !os(visionOS) && canImport(Metal)
        if var custom = material as? CustomMaterial {
            custom.baseColor.tint = VRMMaterialHelpers.colorFromSIMD4(multiplied)
            if let mtoon = mtoonRef {
                VRMMaterialHelpers.applyMToonControl(for: mtoon, baseAlpha: multiplied.w, to: &custom)
                if !isOutline, let textures {
                    let tintedShade = SIMD3<Float>(
                        mtoon.shadeColorFactor.x * tint.x,
                        mtoon.shadeColorFactor.y * tint.y,
                        mtoon.shadeColorFactor.z * tint.z
                    )
                    if let shadeTex = VRMMaterialHelpers.resolveTintedOrSolidTexture(
                        at: mtoon.shadeMultiplyTextureIndex,
                        factor: tintedShade,
                        textures: textures,
                        cacheResult: false
                    ) {
                        custom.custom.texture = CustomMaterial.Texture(shadeTex)
                    }
                }
            }
            return custom
        }
        #endif

        if var pbr = material as? PhysicallyBasedMaterial {
            pbr.baseColor.tint = VRMMaterialHelpers.colorFromSIMD4(multiplied)
            return pbr
        }
        if var unlit = material as? UnlitMaterial {
            unlit.color.tint = VRMMaterialHelpers.colorFromSIMD4(multiplied)
            return unlit
        }
        return material
    }

    static func applyColorOverrides(
        _ overrides: [VRMMaterialColorOverride],
        to material: any Material,
        baseMaterial: VRMMaterial,
        textures: VRMTextureCache? = nil,
        isOutline: Bool = false,
        ditherOpacity: Float = 1.0
    ) -> any Material {
        let baseColor: SIMD4<Float>
        let baseEmissive: SIMD3<Float>
        let baseShade: SIMD3<Float>
        let baseMatcap: SIMD3<Float>
        let baseRim: SIMD3<Float>
        let baseOutline: SIMD3<Float>
        let mtoonRef: VRMMToonMaterial?

        switch baseMaterial {
        case .mtoon(let m):
            baseColor = m.baseColorFactor
            baseEmissive = m.emissiveFactor * m.emissiveStrength
            baseShade = m.shadeColorFactor
            baseMatcap = m.matcapFactor
            baseRim = m.parametricRimColorFactor
            baseOutline = m.outlineColorFactor
            mtoonRef = m
        case .pbr(let s), .unlit(let s):
            baseColor = s.baseColorFactor
            baseEmissive = s.emissiveFactor * s.emissiveStrength
            baseShade = .zero
            baseMatcap = .zero
            baseRim = .zero
            baseOutline = .zero
            mtoonRef = nil
        }

        // Accumulate deltas per VRMC_vrm-1.0: Base + sum((Target - Base) * Weight)
        var colorDelta = SIMD4<Float>.zero; var hasColor = false
        var emissiveDelta = SIMD3<Float>.zero; var hasEmissive = false
        var shadeDelta = SIMD3<Float>.zero; var hasShade = false
        var matcapDelta = SIMD3<Float>.zero; var hasMatcap = false
        var rimDelta = SIMD3<Float>.zero; var hasRim = false
        var outlineDelta = SIMD3<Float>.zero; var hasOutline = false

        for override in overrides {
            let w = min(max(override.weight, 0), 1)
            guard w > 0 else { continue }
            let t3 = SIMD3<Float>(override.targetValue.x, override.targetValue.y, override.targetValue.z)
            switch override.type {
            case .color:
                colorDelta += (override.targetValue - baseColor) * w
                hasColor = true
            case .emissionColor:
                emissiveDelta += (t3 - baseEmissive) * w
                hasEmissive = true
            case .shadeColor:
                shadeDelta += (t3 - baseShade) * w
                hasShade = true
            case .matcapColor:
                matcapDelta += (t3 - baseMatcap) * w
                hasMatcap = true
            case .rimColor:
                rimDelta += (t3 - baseRim) * w
                hasRim = true
            case .outlineColor:
                outlineDelta += (t3 - baseOutline) * w
                hasOutline = true
            }
        }

        guard hasColor || hasEmissive || hasShade || hasMatcap || hasRim || hasOutline else {
            return material
        }

        #if !os(visionOS) && canImport(Metal)
        if var custom = material as? CustomMaterial {
            if isOutline {
                if hasColor {
                    custom.baseColor.tint = VRMMaterialHelpers.colorFromSIMD4(baseColor + colorDelta)
                }
                if hasOutline, let textures {
                    let c = baseOutline + outlineDelta
                    if let tex = textures.solidColorTexture(rgba: SIMD4<Float>(c.x, c.y, c.z, 1.0)) {
                        custom.custom.texture = CustomMaterial.Texture(tex)
                    }
                }
                return custom
            }

            if hasColor {
                let updatedColor = baseColor + colorDelta
                custom.baseColor.tint = VRMMaterialHelpers.colorFromSIMD4(updatedColor)
                if let mtoon = mtoonRef {
                    VRMMaterialHelpers.applyMToonControl(for: mtoon, baseAlpha: updatedColor.w, ditherOpacity: ditherOpacity, to: &custom)
                }
            }
            if hasEmissive {
                let c = baseEmissive + emissiveDelta
                custom.emissiveColor = CustomMaterial.EmissiveColor(
                    color: VRMMaterialHelpers.colorFromSIMD3(c),
                    texture: custom.emissiveColor.texture
                )
            }
            if hasShade, let mtoon = mtoonRef, let textures {
                if let tex = VRMMaterialHelpers.resolveTintedOrSolidTexture(
                    at: mtoon.shadeMultiplyTextureIndex,
                    factor: baseShade + shadeDelta,
                    textures: textures,
                    cacheResult: false
                ) {
                    custom.custom.texture = CustomMaterial.Texture(tex)
                }
            }
            if hasMatcap, let mtoon = mtoonRef, let textures {
                if let tex = VRMMaterialHelpers.resolveTintedOrSolidTexture(
                    at: mtoon.matcapTextureIndex,
                    factor: baseMatcap + matcapDelta,
                    textures: textures,
                    cacheResult: false
                ) {
                    custom.specular = CustomMaterial.Specular(scale: custom.specular.scale, texture: .init(tex))
                }
            }
            if hasRim, let mtoon = mtoonRef, let textures {
                if let tex = VRMMaterialHelpers.resolveTintedOrSolidTexture(
                    at: mtoon.rimMultiplyTextureIndex,
                    factor: baseRim + rimDelta,
                    textures: textures,
                    cacheResult: false
                ) {
                    custom.roughness = CustomMaterial.Roughness(scale: custom.roughness.scale, texture: .init(tex))
                }
            }
            return custom
        }
        #endif

        if var pbr = material as? PhysicallyBasedMaterial {
            if hasColor {
                pbr.baseColor.tint = VRMMaterialHelpers.colorFromSIMD4(baseColor + colorDelta)
            }
            if hasEmissive {
                let c = baseEmissive + emissiveDelta
                pbr.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(
                    color: VRMMaterialHelpers.colorFromSIMD3(c),
                    texture: pbr.emissiveColor.texture
                )
            }
            return pbr
        }
        if var unlit = material as? UnlitMaterial {
            if hasColor {
                unlit.color.tint = VRMMaterialHelpers.colorFromSIMD4(baseColor + colorDelta)
            }
            return unlit
        }
        return material
    }

    static func applyTextureTransform(
        _ transform: VRMTextureTransformOverride,
        to material: any Material,
        baseMaterial: VRMMaterial,
        lightDirection: SIMD3<Float> = VRMLightingComponent.defaultLightDirection,
        lightColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        ditherOpacity: Float = 1.0
    ) -> any Material {
        let baseScale: SIMD2<Float>
        let baseOffset: SIMD2<Float>
        let baseRotation: Float
        let baseAlpha: Float
        let isOpaque: Bool
        let normalScale: Float
        let emissiveStrength: Float
        let rimLightingMix: Float
        switch baseMaterial {
        case .mtoon(let m):
            baseScale = m.textureScale
            baseOffset = m.textureOffset
            baseRotation = m.textureRotation
            baseAlpha = m.baseColorFactor.w
            isOpaque = (m.alphaMode == .opaque)
            normalScale = m.normalTextureScale
            emissiveStrength = m.emissiveStrength
            rimLightingMix = m.rimLightingMixFactor
        case .pbr(let s), .unlit(let s):
            baseScale = s.textureScale
            baseOffset = s.textureOffset
            baseRotation = s.textureRotation
            baseAlpha = s.baseColorFactor.w
            isOpaque = (s.alphaMode == .opaque)
            normalScale = s.normalTextureScale
            emissiveStrength = s.emissiveStrength
            rimLightingMix = 1.0
        }
        let composedScale = SIMD2<Float>(baseScale.x * transform.scale.x, baseScale.y * transform.scale.y)
        let composedOffset = baseOffset + transform.offset

        #if !os(visionOS) && canImport(Metal)
        if var custom = material as? CustomMaterial {
            if case .mtoon = baseMaterial {
                VRMMaterialHelpers.applyMToonControl(
                    direction: lightDirection,
                    color: lightColor,
                    uvScale: composedScale,
                    uvOffset: composedOffset,
                    baseAlpha: baseAlpha,
                    isOpaque: isOpaque,
                    normalScale: normalScale,
                    emissiveStrength: emissiveStrength,
                    rimLightingMix: rimLightingMix,
                    ditherOpacity: ditherOpacity,
                    to: &custom
                )
            } else {
                custom.textureCoordinateTransform = VRMMaterialHelpers.makeTextureCoordinateTransform(
                    offset: composedOffset,
                    scale: composedScale,
                    rotation: baseRotation
                )
            }
            return custom
        }
        #endif

        let rkTransform = VRMMaterialHelpers.makeTextureCoordinateTransform(
            offset: composedOffset,
            scale: composedScale,
            rotation: baseRotation
        )
        if var pbr = material as? PhysicallyBasedMaterial {
            pbr.textureCoordinateTransform = rkTransform
            return pbr
        }
        if var unlit = material as? UnlitMaterial {
            unlit.textureCoordinateTransform = rkTransform
            return unlit
        }
        return material
    }

    #if !os(visionOS) && canImport(Metal)
    private static let ditherSurfaceShader: CustomMaterial.SurfaceShader? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeDefaultLibrary(bundle: Bundle.module)
        else { return nil }
        return CustomMaterial.SurfaceShader(named: "vrmDitherSurfaceShader", in: library)
    }()

    static func applyMToonLighting(
        direction: SIMD3<Float>,
        color: SIMD3<Float>,
        baseMaterial: VRMMaterial,
        ditherOpacity: Float = 1.0,
        to material: any Material
    ) -> any Material {
        guard var custom = material as? CustomMaterial else { return material }
        if case .mtoon(let m) = baseMaterial {
            VRMMaterialHelpers.applyMToonControl(for: m, direction: direction, color: color, ditherOpacity: ditherOpacity, to: &custom)
        }
        return custom
    }

    static func applyDitherOpacity(
        _ opacity: Float,
        baseMaterial: VRMMaterial,
        originalMaterial: any Material,
        currentMaterial: any Material,
        lightDirection: SIMD3<Float> = VRMLightingComponent.defaultLightDirection,
        lightColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    ) -> any Material {
        let clamped = min(max(opacity, 0.0), 1.0)
        if case .mtoon(let m) = baseMaterial {
            guard var custom = currentMaterial as? CustomMaterial else { return currentMaterial }
            VRMMaterialHelpers.applyMToonControl(
                for: m,
                direction: lightDirection,
                color: lightColor,
                ditherOpacity: clamped,
                to: &custom
            )
            return custom
        }

        // Standard PBR / Unlit: keep the untouched original material at opacity >= 1.0,
        // and wrap with `vrmDitherSurfaceShader` only while fading (< 1.0).
        if clamped >= 0.999 {
            return originalMaterial
        }
        if var custom = currentMaterial as? CustomMaterial {
            custom.custom.value.x = clamped
            return custom
        }
        if let shader = ditherSurfaceShader,
           var wrapped = try? CustomMaterial(from: originalMaterial, surfaceShader: shader) {
            wrapped.custom.value = SIMD4<Float>(clamped, 0.0, 0.0, 0.0)
            return wrapped
        }
        return currentMaterial
    }
    #endif
}
#endif

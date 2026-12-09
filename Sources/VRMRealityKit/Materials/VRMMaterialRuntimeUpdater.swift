#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Applies runtime Expression material color & texture transform overrides onto RealityKit `Material`s.
@MainActor
enum VRMMaterialRuntimeUpdater {
    static func resolveTintedOrSolidTexture(
        at textureIndex: Int?,
        factor: SIMD3<Float>,
        textures: VRMTextureCache,
        cacheResult: Bool
    ) -> TextureResource? {
        if let textureIndex {
            return textures.tintedTexture(at: textureIndex, factor: factor, cacheResult: cacheResult)
        }
        return textures.solidColorTexture(rgba: SIMD4<Float>(factor.x, factor.y, factor.z, 1.0))
    }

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
            custom.baseColor.tint = VRMDefaultMaterialProvider.colorFromSIMD4(multiplied)
            if let mtoon = mtoonRef {
                applyMToonControl(for: mtoon, baseAlpha: multiplied.w, to: &custom)
                if !isOutline, let textures {
                    let tintedShade = SIMD3<Float>(
                        mtoon.shadeColorFactor.x * tint.x,
                        mtoon.shadeColorFactor.y * tint.y,
                        mtoon.shadeColorFactor.z * tint.z
                    )
                    if let shadeTex = resolveTintedOrSolidTexture(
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
            pbr.baseColor.tint = VRMDefaultMaterialProvider.colorFromSIMD4(multiplied)
            return pbr
        }
        if var unlit = material as? UnlitMaterial {
            unlit.color.tint = VRMDefaultMaterialProvider.colorFromSIMD4(multiplied)
            return unlit
        }
        return material
    }

    static func applyColorOverrides(
        _ overrides: [VRMMaterialColorOverride],
        to material: any Material,
        baseMaterial: VRMMaterial,
        textures: VRMTextureCache? = nil,
        isOutline: Bool = false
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
                    custom.baseColor.tint = VRMDefaultMaterialProvider.colorFromSIMD4(baseColor + colorDelta)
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
                custom.baseColor.tint = VRMDefaultMaterialProvider.colorFromSIMD4(updatedColor)
                if let mtoon = mtoonRef {
                    applyMToonControl(for: mtoon, baseAlpha: updatedColor.w, to: &custom)
                }
            }
            if hasEmissive {
                let c = baseEmissive + emissiveDelta
                custom.emissiveColor = CustomMaterial.EmissiveColor(
                    color: VRMDefaultMaterialProvider.colorFromSIMD3(c),
                    texture: custom.emissiveColor.texture
                )
            }
            if hasShade, let mtoon = mtoonRef, let textures {
                if let tex = resolveTintedOrSolidTexture(
                    at: mtoon.shadeMultiplyTextureIndex,
                    factor: baseShade + shadeDelta,
                    textures: textures,
                    cacheResult: false
                ) {
                    custom.custom.texture = CustomMaterial.Texture(tex)
                }
            }
            if hasMatcap, let mtoon = mtoonRef, let textures {
                if let tex = resolveTintedOrSolidTexture(
                    at: mtoon.matcapTextureIndex,
                    factor: baseMatcap + matcapDelta,
                    textures: textures,
                    cacheResult: false
                ) {
                    custom.specular = CustomMaterial.Specular(scale: custom.specular.scale, texture: .init(tex))
                }
            }
            if hasRim, let mtoon = mtoonRef, let textures {
                if let tex = resolveTintedOrSolidTexture(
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
                pbr.baseColor.tint = VRMDefaultMaterialProvider.colorFromSIMD4(baseColor + colorDelta)
            }
            if hasEmissive {
                let c = baseEmissive + emissiveDelta
                pbr.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(
                    color: VRMDefaultMaterialProvider.colorFromSIMD3(c),
                    texture: pbr.emissiveColor.texture
                )
            }
            return pbr
        }
        if var unlit = material as? UnlitMaterial {
            if hasColor {
                unlit.color.tint = VRMDefaultMaterialProvider.colorFromSIMD4(baseColor + colorDelta)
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
        lightColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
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
            applyMToonControl(
                direction: lightDirection,
                color: lightColor,
                uvScale: composedScale,
                uvOffset: composedOffset,
                baseAlpha: baseAlpha,
                isOpaque: isOpaque,
                normalScale: normalScale,
                emissiveStrength: emissiveStrength,
                rimLightingMix: rimLightingMix,
                to: &custom
            )
            return custom
        }
        #endif

        let rkOffset = SIMD2<Float>(composedOffset.x, 1.0 - composedOffset.y - composedScale.y)
        let rkTransform = MaterialParameterTypes.TextureCoordinateTransform(
            offset: rkOffset,
            scale: composedScale,
            rotation: -baseRotation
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
    static func makeMToonControlTexture(
        direction: SIMD3<Float>,
        color: SIMD3<Float>,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        baseAlpha: Float,
        isOpaque: Bool,
        normalScale: Float = 1.0,
        emissiveStrength: Float = 1.0,
        rimLightingMix: Float = 1.0
    ) -> TextureResource? {
        let len = simd_length(direction)
        let dir = len > 1e-5 ? (direction / len) : VRMLightingComponent.defaultLightDirection
        func toByte(_ v: Float) -> UInt8 {
            UInt8((min(max(v, 0.0), 1.0) * 255.0).rounded())
        }
        func toU16(_ normalized: Float) -> (UInt8, UInt8) {
            let q = Int((min(max(normalized, 0.0), 1.0) * 65536.0).rounded())
            let clamped = min(max(q, 0), 65535)
            return (UInt8(clamped >> 8), UInt8(clamped & 0xFF))
        }
        let (sxHi, sxLo) = toU16(uvScale.x * 0.25)
        let (syHi, syLo) = toU16(uvScale.y * 0.25)
        let (oxHi, oxLo) = toU16(uvOffset.x * 0.25 + 0.5)
        let (oyHi, oyLo) = toU16(uvOffset.y * 0.25 + 0.5)
        let scalars: [UInt8] = [
            toByte(dir.x * 0.5 + 0.5),
            toByte(dir.y * 0.5 + 0.5),
            toByte(dir.z * 0.5 + 0.5),
            toByte(color.x * 0.5),
            toByte(color.y * 0.5),
            toByte(color.z * 0.5),
            sxHi, sxLo,
            syHi, syLo,
            oxHi, oxLo,
            oyHi, oyLo,
            toByte(baseAlpha),
            isOpaque ? 255 : 0,
            toByte(normalScale * 0.25),
            toByte(emissiveStrength / 16.0),
            toByte(rimLightingMix),
            0,
        ]
        var bytes: [UInt8] = []
        bytes.reserveCapacity(scalars.count * 4)
        for v in scalars {
            bytes.append(v)
            bytes.append(v)
            bytes.append(v)
            bytes.append(255)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                  width: scalars.count,
                  height: 1,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: scalars.count * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else {
            return nil
        }
        return try? TextureResource(image: cgImage, options: .init(semantic: .raw))
    }

    static func applyMToonControl(
        for mtoon: VRMMToonMaterial,
        baseAlpha: Float? = nil,
        direction: SIMD3<Float> = VRMLightingComponent.defaultLightDirection,
        color: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        to material: inout CustomMaterial
    ) {
        applyMToonControl(
            direction: direction,
            color: color,
            uvScale: mtoon.textureScale,
            uvOffset: mtoon.textureOffset,
            baseAlpha: baseAlpha ?? mtoon.baseColorFactor.w,
            isOpaque: mtoon.alphaMode == .opaque,
            normalScale: mtoon.normalTextureScale,
            emissiveStrength: mtoon.emissiveStrength,
            rimLightingMix: mtoon.rimLightingMixFactor,
            to: &material
        )
    }

    static func applyMToonControl(
        direction: SIMD3<Float>,
        color: SIMD3<Float>,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        baseAlpha: Float,
        isOpaque: Bool,
        normalScale: Float = 1.0,
        emissiveStrength: Float = 1.0,
        rimLightingMix: Float = 1.0,
        to material: inout CustomMaterial
    ) {
        guard let tex = makeMToonControlTexture(
            direction: direction,
            color: color,
            uvScale: uvScale,
            uvOffset: uvOffset,
            baseAlpha: baseAlpha,
            isOpaque: isOpaque,
            normalScale: normalScale,
            emissiveStrength: emissiveStrength,
            rimLightingMix: rimLightingMix
        ) else { return }
        material.metallic = CustomMaterial.Metallic(
            scale: material.metallic.scale,
            texture: CustomMaterial.Texture(tex)
        )
    }

    static func applyMToonLighting(
        direction: SIMD3<Float>,
        color: SIMD3<Float>,
        baseMaterial: VRMMaterial,
        to material: any Material
    ) -> any Material {
        guard var custom = material as? CustomMaterial else { return material }
        if case .mtoon(let m) = baseMaterial {
            applyMToonControl(for: m, direction: direction, color: color, to: &custom)
        }
        return custom
    }
    #endif
}
#endif

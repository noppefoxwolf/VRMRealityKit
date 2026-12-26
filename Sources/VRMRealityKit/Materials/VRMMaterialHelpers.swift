#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Shared RealityKit material construction and MToon control-texture helpers used by
/// `VRMDefaultMaterialProvider` and `VRMMaterialRuntimeUpdater`.
@MainActor
enum VRMMaterialHelpers {
    static func colorFromSIMD3(_ v: SIMD3<Float>, alpha: Float = 1.0) -> PhysicallyBasedMaterial.Color {
        colorFromSIMD4(SIMD4<Float>(v.x, v.y, v.z, alpha))
    }

    static func colorFromSIMD4(_ v: SIMD4<Float>) -> PhysicallyBasedMaterial.Color {
        let r = CGFloat(VRMColorSpace.linearToSRGB(v.x))
        let g = CGFloat(VRMColorSpace.linearToSRGB(v.y))
        let b = CGFloat(VRMColorSpace.linearToSRGB(v.z))
        let a = CGFloat(min(max(v.w, 0.0), 1.0))
        #if canImport(UIKit)
        return .init(red: r, green: g, blue: b, alpha: a)
        #elseif canImport(AppKit)
        return .init(srgbRed: r, green: g, blue: b, alpha: a)
        #endif
    }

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

    /// Converts glTF top-left `KHR_texture_transform` (`offset`, `scale`, `rotation`)
    /// into RealityKit bottom-left (USD) `TextureCoordinateTransform`.
    static func makeTextureCoordinateTransform(
        offset: SIMD2<Float>,
        scale: SIMD2<Float>,
        rotation: Float
    ) -> MaterialParameterTypes.TextureCoordinateTransform {
        let rkOffset = SIMD2<Float>(offset.x, 1.0 - offset.y - scale.y)
        return MaterialParameterTypes.TextureCoordinateTransform(
            offset: rkOffset,
            scale: scale,
            rotation: -rotation
        )
    }

    static func applyEmissive(
        factor: SIMD3<Float>,
        strength: Float,
        textureIndex: Int?,
        textures: VRMTextureCache,
        to material: inout PhysicallyBasedMaterial
    ) {
        guard factor.x > 0 || factor.y > 0 || factor.z > 0 else { return }
        let emissiveColor = colorFromSIMD3(factor)
        if let emissiveTex = textures.texture(at: textureIndex, semantic: .color) {
            material.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(color: emissiveColor, texture: .init(emissiveTex))
        } else {
            material.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(color: emissiveColor)
        }
        material.emissiveIntensity = strength
    }

    #if !os(visionOS) && canImport(Metal)
    static let mtoonControlTextureWidth = 7

    /// Encodes MToon 1.0 runtime control parameters into a 7x1 RGBA8 pixel buffer
    /// (RGB channels used per pixel, A=255 to avoid premultiplied-alpha corruption).
    static func encodeMToonControlBytes(
        direction: SIMD3<Float>,
        color: SIMD3<Float>,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        baseAlpha: Float,
        isOpaque: Bool,
        normalScale: Float = 1.0,
        emissiveStrength: Float = 1.0,
        rimLightingMix: Float = 1.0,
        ditherOpacity: Float = 1.0
    ) -> [UInt8] {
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

        // 7x1 RGB-packed layout (A=255):
        // px0: (Lx, Ly, Lz)
        // px1: (Cr, Cg, Cb)
        // px2: (sxHi, sxLo, syHi)
        // px3: (syLo, oxHi, oxLo)
        // px4: (oyHi, oyLo, baseAlpha)
        // px5: (isOpaque, normalScale/4, emissiveStrength/16)
        // px6: (rimLightingMix, ditherOpacity, 0)
        return [
            toByte(dir.x * 0.5 + 0.5), toByte(dir.y * 0.5 + 0.5), toByte(dir.z * 0.5 + 0.5), 255,
            toByte(color.x * 0.5), toByte(color.y * 0.5), toByte(color.z * 0.5), 255,
            sxHi, sxLo, syHi, 255,
            syLo, oxHi, oxLo, 255,
            oyHi, oyLo, toByte(baseAlpha), 255,
            isOpaque ? 255 : 0, toByte(normalScale * 0.25), toByte(emissiveStrength / 16.0), 255,
            toByte(rimLightingMix), toByte(ditherOpacity), 0, 255,
        ]
    }

    static func makeMToonControlTexture(
        direction: SIMD3<Float>,
        color: SIMD3<Float>,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        baseAlpha: Float,
        isOpaque: Bool,
        normalScale: Float = 1.0,
        emissiveStrength: Float = 1.0,
        rimLightingMix: Float = 1.0,
        ditherOpacity: Float = 1.0
    ) -> TextureResource? {
        let bytes = encodeMToonControlBytes(
            direction: direction,
            color: color,
            uvScale: uvScale,
            uvOffset: uvOffset,
            baseAlpha: baseAlpha,
            isOpaque: isOpaque,
            normalScale: normalScale,
            emissiveStrength: emissiveStrength,
            rimLightingMix: rimLightingMix,
            ditherOpacity: ditherOpacity
        )
        let width = mtoonControlTextureWidth
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: 1,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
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
        ditherOpacity: Float = 1.0,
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
            ditherOpacity: ditherOpacity,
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
        ditherOpacity: Float = 1.0,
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
            rimLightingMix: rimLightingMix,
            ditherOpacity: ditherOpacity
        ) else { return }
        material.metallic = CustomMaterial.Metallic(
            scale: material.metallic.scale,
            texture: CustomMaterial.Texture(tex)
        )
    }
    #endif
}
#endif

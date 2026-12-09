#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore
import VRMGLTF
#if canImport(Metal)
import Metal
#endif

/// Output produced by a `VRMMaterialProvider` for a single VRM material slot.
public struct VRMBuiltMaterial: @unchecked Sendable {
    public let surface: any Material
    /// Optional back-face outline material when MToon outline is enabled.
    public let outline: (any Material)?
    /// Render queue sorting offset derived from MToon `renderQueueOffsetNumber` and `transparentWithZWrite`.
    public let renderOrderOffset: Int

    public init(surface: any Material, outline: (any Material)? = nil, renderOrderOffset: Int = 0) {
        self.surface = surface
        self.outline = outline
        self.renderOrderOffset = renderOrderOffset
    }
}

/// Extensible protocol allowing apps (for example, visionOS apps using `ShaderGraphMaterial`)
/// to customize how `VRMMaterial` definitions map to RealityKit `Material` instances.
@MainActor
public protocol VRMMaterialProvider {
    func makeMaterial(
        for vrmMaterial: VRMMaterial,
        textures: VRMTextureCache
    ) throws -> VRMBuiltMaterial
}

/// Default `VRMMaterialProvider` supporting full MToon 1.0 Metal `CustomMaterial` (iOS/macOS)
/// and PBR/Unlit materials across all Apple platforms (including visionOS).
@MainActor
public final class VRMDefaultMaterialProvider: VRMMaterialProvider {
    public let mode: VRMConfiguration.MaterialMode
    #if !os(visionOS) && canImport(Metal)
    private let metalLibrary: (any MTLLibrary)?
    #endif

    public init(mode: VRMConfiguration.MaterialMode = .automatic) {
        self.mode = mode
        #if !os(visionOS) && canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            self.metalLibrary = try? device.makeDefaultLibrary(bundle: Bundle.module)
        } else {
            self.metalLibrary = nil
        }
        #endif
    }

    public func makeMaterial(
        for vrmMaterial: VRMMaterial,
        textures: VRMTextureCache
    ) throws -> VRMBuiltMaterial {
        switch vrmMaterial {
        case .mtoon(let mtoon):
            return try buildMToon(mtoon, textures: textures)
        case .unlit(let std):
            return VRMBuiltMaterial(surface: buildUnlit(std, textures: textures))
        case .pbr(let std):
            return VRMBuiltMaterial(surface: buildPBR(std, textures: textures))
        }
    }

    // MARK: - MToon Builder

    private func buildMToon(_ mtoon: VRMMToonMaterial, textures: VRMTextureCache) throws -> VRMBuiltMaterial {
        let baseQueueOffset = mtoon.alphaMode == .blend
            ? (mtoon.transparentWithZWrite ? 100 : 200)
            : 0
        let renderOrder = baseQueueOffset + mtoon.renderQueueOffsetNumber

        #if !os(visionOS) && canImport(Metal)
        if mode == .automatic, let library = metalLibrary {
            let surfaceShader = CustomMaterial.SurfaceShader(named: "mtoonSurfaceShader", in: library)
            var material = try CustomMaterial(
                surfaceShader: surfaceShader,
                lightingModel: .unlit
            )

            let baseTint = Self.colorFromSIMD4(mtoon.baseColorFactor)
            if let baseTex = textures.texture(at: mtoon.baseColorTextureIndex, semantic: .color) {
                material.baseColor = CustomMaterial.BaseColor(tint: baseTint, texture: .init(baseTex))
            } else {
                material.baseColor = CustomMaterial.BaseColor(tint: baseTint)
            }
            // UV scale/offset are applied once inside MToon.metal via the control texture (avoiding double transform).

            if let normalTex = textures.texture(at: mtoon.normalTextureIndex, semantic: .raw) {
                material.normal = CustomMaterial.Normal(texture: .init(normalTex))
            } else if let zeroNormal = textures.solidColorTexture(rgba: SIMD4<Float>(0, 0, 0, 1), semantic: .raw) {
                material.normal = CustomMaterial.Normal(texture: .init(zeroNormal))
            }

            // Emissive: keep emissiveColor in [0, 1]; HDR emissiveStrength is passed via control texture
            let emissiveColor = Self.colorFromSIMD3(mtoon.emissiveFactor)
            if let emissiveTex = textures.texture(at: mtoon.emissiveTextureIndex, semantic: .color) {
                material.emissiveColor = CustomMaterial.EmissiveColor(color: emissiveColor, texture: .init(emissiveTex))
            } else {
                material.emissiveColor = CustomMaterial.EmissiveColor(color: emissiveColor)
            }

            // Shade color: shadeColorFactor * shadeMultiplyTexture (undefined texture samples as white per spec)
            if let shadeTex = VRMMaterialRuntimeUpdater.resolveTintedOrSolidTexture(
                at: mtoon.shadeMultiplyTextureIndex,
                factor: mtoon.shadeColorFactor,
                textures: textures,
                cacheResult: true
            ) {
                material.custom.texture = CustomMaterial.Texture(shadeTex)
            }

            // MatCap -> specular slot (bind 1x1 transparent black when disabled so unbound white doesn't wash out)
            let hasMatcap = mtoon.matcapTextureIndex != nil && (mtoon.matcapFactor.x > 0 || mtoon.matcapFactor.y > 0 || mtoon.matcapFactor.z > 0)
            let matcapTex = hasMatcap
                ? textures.tintedTexture(at: mtoon.matcapTextureIndex, factor: mtoon.matcapFactor)
                : textures.solidColorTexture(rgba: SIMD4<Float>(0, 0, 0, 0))
            material.specular = CustomMaterial.Specular(
                scale: mtoon.uvAnimationScrollXSpeedFactor,
                texture: matcapTex.map { .init($0) }
            )

            // Rim -> roughness slot (bind parametricRimColorFactor tint or 1x1 black when disabled)
            let hasRimColor = mtoon.parametricRimColorFactor.x > 0 || mtoon.parametricRimColorFactor.y > 0 || mtoon.parametricRimColorFactor.z > 0
            let rimTex: TextureResource?
            if mtoon.rimMultiplyTextureIndex != nil || hasRimColor {
                rimTex = VRMMaterialRuntimeUpdater.resolveTintedOrSolidTexture(
                    at: mtoon.rimMultiplyTextureIndex,
                    factor: mtoon.parametricRimColorFactor,
                    textures: textures,
                    cacheResult: true
                )
            } else {
                rimTex = textures.solidColorTexture(rgba: SIMD4<Float>(0, 0, 0, 1))
            }
            material.roughness = CustomMaterial.Roughness(
                scale: mtoon.giEqualizationFactor,
                texture: rimTex.map { .init($0) }
            )

            // Packed shadingShiftTexture (G - R) & uvAnimationMaskTexture (B) -> AO slot
            if let auxTex = textures.packedAuxTexture(
                shadingShiftTexIndex: mtoon.shadingShiftTextureIndex,
                shadingShiftScale: mtoon.shadingShiftTextureScale,
                uvMaskTexIndex: mtoon.uvAnimationMaskTextureIndex
            ) {
                material.ambientOcclusion = CustomMaterial.AmbientOcclusion(texture: .init(auxTex))
            }

            // Pack remaining MToon 1.0 scalar factors into CustomMaterial parameter slots
            let cutoff: Float = (mtoon.alphaMode == .mask) ? mtoon.alphaCutoff : -1.0
            material.custom.value = SIMD4<Float>(
                mtoon.shadingShiftFactor,
                mtoon.shadingToonyFactor,
                mtoon.parametricRimFresnelPowerFactor,
                cutoff
            )
            material.metallic = CustomMaterial.Metallic(scale: mtoon.parametricRimLiftFactor)
            material.clearcoat = CustomMaterial.Clearcoat(scale: mtoon.uvAnimationScrollYSpeedFactor)
            material.clearcoatRoughness = CustomMaterial.ClearcoatRoughness(scale: mtoon.uvAnimationRotationSpeedFactor)
            VRMMaterialRuntimeUpdater.applyMToonControl(for: mtoon, to: &material)

            material.faceCulling = mtoon.doubleSided ? .none : .back
            if mtoon.alphaMode == .blend {
                material.blending = .transparent(opacity: .init(floatLiteral: mtoon.baseColorFactor.w))
            }
            material.writesDepth = (mtoon.alphaMode != .blend) || mtoon.transparentWithZWrite

            var outlineMaterial: (any Material)?
            if mtoon.outlineWidthMode != .none && mtoon.outlineWidthFactor > 0 {
                let outlineSurface = CustomMaterial.SurfaceShader(named: "mtoonOutlineSurfaceShader", in: library)
                let outlineGeom = CustomMaterial.GeometryModifier(named: "mtoonOutlineGeometryModifier", in: library)
                var outline = try CustomMaterial(
                    surfaceShader: outlineSurface,
                    geometryModifier: outlineGeom,
                    lightingModel: .unlit
                )
                outline.faceCulling = .front
                outline.baseColor = material.baseColor
                if let outlineColorTex = textures.solidColorTexture(rgba: SIMD4<Float>(
                    mtoon.outlineColorFactor.x,
                    mtoon.outlineColorFactor.y,
                    mtoon.outlineColorFactor.z,
                    1.0
                )) {
                    outline.custom.texture = CustomMaterial.Texture(outlineColorTex)
                }
                let modeVal: Float = (mtoon.outlineWidthMode == .screenCoordinates) ? 2.0 : 1.0
                outline.custom.value = SIMD4<Float>(
                    mtoon.outlineWidthFactor,
                    modeVal,
                    mtoon.outlineLightingMixFactor,
                    cutoff
                )
                if mtoon.alphaMode == .blend {
                    outline.blending = .transparent(opacity: .init(floatLiteral: mtoon.baseColorFactor.w))
                }
                VRMMaterialRuntimeUpdater.applyMToonControl(for: mtoon, to: &outline)
                outline.writesDepth = (mtoon.alphaMode != .blend) || mtoon.transparentWithZWrite
                outlineMaterial = outline
            }

            return VRMBuiltMaterial(surface: material, outline: outlineMaterial, renderOrderOffset: renderOrder)
        }
        #endif

        // Fallback (visionOS or `.standardOnly`): PhysicallyBasedMaterial
        var fallback = PhysicallyBasedMaterial()
        let tint = Self.colorFromSIMD4(mtoon.baseColorFactor)
        if let baseTex = textures.texture(at: mtoon.baseColorTextureIndex, semantic: .color) {
            fallback.baseColor = PhysicallyBasedMaterial.BaseColor(tint: tint, texture: .init(baseTex))
        } else {
            fallback.baseColor = PhysicallyBasedMaterial.BaseColor(tint: tint)
        }
        if let normalTex = textures.texture(at: mtoon.normalTextureIndex, semantic: .normal) {
            fallback.normal = PhysicallyBasedMaterial.Normal(texture: .init(normalTex))
        }
        fallback.roughness = .init(floatLiteral: 0.9)
        fallback.metallic = .init(floatLiteral: 0.0)
        fallback.faceCulling = mtoon.doubleSided ? .none : .back
        if mtoon.alphaMode == .blend {
            fallback.blending = .transparent(opacity: .init(floatLiteral: mtoon.baseColorFactor.w))
        } else if mtoon.alphaMode == .mask {
            fallback.opacityThreshold = mtoon.alphaCutoff
        }
        return VRMBuiltMaterial(surface: fallback, outline: nil, renderOrderOffset: renderOrder)
    }

    // MARK: - Standard PBR & Unlit Builders

    private func buildUnlit(_ std: VRMStandardMaterial, textures: VRMTextureCache) -> UnlitMaterial {
        var mat = UnlitMaterial()
        let tint = Self.colorFromSIMD4(std.baseColorFactor)
        if let tex = textures.materialTexture(at: std.baseColorTextureIndex, semantic: .color) {
            mat.color = UnlitMaterial.BaseColor(tint: tint, texture: tex)
        } else {
            mat.color = UnlitMaterial.BaseColor(tint: tint)
        }
        if std.textureScale != SIMD2<Float>(1, 1) || std.textureOffset != .zero || std.textureRotation != 0 {
            let rkOffset = SIMD2<Float>(std.textureOffset.x, 1.0 - std.textureOffset.y - std.textureScale.y)
            mat.textureCoordinateTransform = MaterialParameterTypes.TextureCoordinateTransform(
                offset: rkOffset,
                scale: std.textureScale,
                rotation: -std.textureRotation
            )
        }
        mat.faceCulling = std.doubleSided ? .none : .back
        if std.alphaMode == .blend {
            mat.blending = .transparent(opacity: .init(floatLiteral: std.baseColorFactor.w))
        } else if std.alphaMode == .mask {
            mat.opacityThreshold = std.alphaCutoff
        }
        mat.writesDepth = (std.alphaMode != .blend) || std.transparentWithZWrite
        return mat
    }

    private func buildPBR(_ std: VRMStandardMaterial, textures: VRMTextureCache) -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        let tint = Self.colorFromSIMD4(std.baseColorFactor)
        if let tex = textures.materialTexture(at: std.baseColorTextureIndex, semantic: .color) {
            mat.baseColor = PhysicallyBasedMaterial.BaseColor(tint: tint, texture: tex)
        } else {
            mat.baseColor = PhysicallyBasedMaterial.BaseColor(tint: tint)
        }
        if let metallicTex = textures.channelTexture(at: std.metallicRoughnessTextureIndex, channelIndex: 2) {
            mat.metallic = PhysicallyBasedMaterial.Metallic(scale: std.metallicFactor, texture: .init(metallicTex))
        } else {
            mat.metallic = .init(floatLiteral: std.metallicFactor)
        }
        if let roughnessTex = textures.channelTexture(at: std.metallicRoughnessTextureIndex, channelIndex: 1) {
            mat.roughness = PhysicallyBasedMaterial.Roughness(scale: std.roughnessFactor, texture: .init(roughnessTex))
        } else {
            mat.roughness = .init(floatLiteral: std.roughnessFactor)
        }
        if let normalTex = textures.materialTexture(at: std.normalTextureIndex, semantic: .normal) {
            mat.normal = PhysicallyBasedMaterial.Normal(texture: normalTex)
        }
        if let occlusionTex = textures.materialTexture(at: std.occlusionTextureIndex, semantic: .raw) {
            mat.ambientOcclusion = PhysicallyBasedMaterial.AmbientOcclusion(texture: occlusionTex)
        }
        if std.textureScale != SIMD2<Float>(1, 1) || std.textureOffset != .zero || std.textureRotation != 0 {
            let rkOffset = SIMD2<Float>(std.textureOffset.x, 1.0 - std.textureOffset.y - std.textureScale.y)
            mat.textureCoordinateTransform = MaterialParameterTypes.TextureCoordinateTransform(
                offset: rkOffset,
                scale: std.textureScale,
                rotation: -std.textureRotation
            )
        }
        if std.emissiveFactor.x > 0 || std.emissiveFactor.y > 0 || std.emissiveFactor.z > 0 {
            let emissiveColor = Self.colorFromSIMD3(std.emissiveFactor)
            if let emissiveTex = textures.texture(at: std.emissiveTextureIndex, semantic: .color) {
                mat.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(color: emissiveColor, texture: .init(emissiveTex))
            } else {
                mat.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(color: emissiveColor)
            }
            mat.emissiveIntensity = std.emissiveStrength
        }
        mat.faceCulling = std.doubleSided ? .none : .back
        if std.alphaMode == .blend {
            mat.blending = .transparent(opacity: .init(floatLiteral: std.baseColorFactor.w))
        } else if std.alphaMode == .mask {
            mat.opacityThreshold = std.alphaCutoff
        }
        return mat
    }

    /// Exact IEC 61966-2-1 Linear RGB -> sRGB transfer function.
    static func linearToSRGB(_ linear: Float) -> Float {
        let c = max(linear, 0.0)
        if c <= 0.0031308 {
            return c * 12.92
        }
        return 1.055 * pow(c, 1.0 / 2.4) - 0.055
    }

    static func colorFromSIMD3(_ v: SIMD3<Float>, alpha: Float = 1.0) -> PhysicallyBasedMaterial.Color {
        colorFromSIMD4(SIMD4<Float>(v.x, v.y, v.z, alpha))
    }

    static func colorFromSIMD4(_ v: SIMD4<Float>) -> PhysicallyBasedMaterial.Color {
        let r = CGFloat(linearToSRGB(v.x))
        let g = CGFloat(linearToSRGB(v.y))
        let b = CGFloat(linearToSRGB(v.z))
        let a = CGFloat(min(max(v.w, 0.0), 1.0))
        #if canImport(UIKit)
        return .init(red: r, green: g, blue: b, alpha: a)
        #elseif canImport(AppKit)
        return .init(srgbRed: r, green: g, blue: b, alpha: a)
        #endif
    }
}
#endif

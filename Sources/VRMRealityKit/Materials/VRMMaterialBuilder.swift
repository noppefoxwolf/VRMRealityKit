#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore
import VRMGLTF
#if canImport(Metal)
import Metal
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Strategy controlling how VRM materials are translated into RealityKit `Material`s.
public enum VRMMaterialStrategy: Sendable {
    /// Uses MToon Metal `CustomMaterial` on iOS/macOS and falls back to PBR/Unlit on visionOS.
    case automatic
    /// Always uses standard RealityKit `PhysicallyBasedMaterial` / `UnlitMaterial`.
    case standardOnly
}

/// Output produced by a `VRMMaterialFactory` for a single VRM material slot.
public struct VRMBuiltMaterial: @unchecked Sendable {
    public let surface: any Material
    /// Optional back-face outline material when MToon outline is enabled.
    public let outline: (any Material)?
    /// Render queue sorting offset derived from MToon `renderQueueOffsetNumber` & `transparentWithZWrite`.
    public let renderOrderOffset: Int

    public init(surface: any Material, outline: (any Material)? = nil, renderOrderOffset: Int = 0) {
        self.surface = surface
        self.outline = outline
        self.renderOrderOffset = renderOrderOffset
    }
}

/// Extensible factory protocol allowing apps (e.g., visionOS apps using `ShaderGraphMaterial`)
/// to customize how `VRMMaterial` definitions map to RealityKit `Material` instances.
@MainActor
public protocol VRMMaterialFactory {
    func makeMaterial(
        for vrmMaterial: VRMMaterial,
        textures: VRMTextureCache
    ) throws -> VRMBuiltMaterial
}

/// Caches decoded RealityKit `TextureResource`s by glTF texture index.
@MainActor
public final class VRMTextureCache {
    private let document: VRMDocument
    private let reader: GLTFBufferReader
    private var cache: [Int: TextureResource] = [:]

    public init(document: VRMDocument) {
        self.document = document
        self.reader = document.bufferReader
    }

    public func texture(at gltfTextureIndex: Int?, semantic: TextureResource.Semantic = .color) -> TextureResource? {
        guard let texIdx = gltfTextureIndex,
              texIdx >= 0, texIdx < document.gltf.textures.count,
              let imageIdx = document.gltf.textures[texIdx].source else {
            return nil
        }
        if let existing = cache[texIdx] {
            return existing
        }
        guard let (data, _) = try? reader.readImageData(imageIndex: imageIdx),
              let cgImage = Self.decodeCGImage(from: data) else {
            return nil
        }
        let options = TextureResource.CreateOptions(semantic: semantic)
        guard let resource = try? TextureResource(image: cgImage, options: options) else {
            return nil
        }
        cache[texIdx] = resource
        return resource
    }

    private static func decodeCGImage(from data: Data) -> CGImage? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
        #else
        return nil
        #endif
    }
}

/// Default `VRMMaterialFactory` supporting full MToon 1.0 Metal `CustomMaterial` (iOS/macOS)
/// and PBR/Unlit materials across all Apple platforms (including visionOS).
@MainActor
public final class VRMDefaultMaterialFactory: VRMMaterialFactory {
    public let strategy: VRMMaterialStrategy
    #if !os(visionOS) && canImport(Metal)
    private let metalLibrary: (any MTLLibrary)?
    #endif

    public init(strategy: VRMMaterialStrategy = .automatic) {
        self.strategy = strategy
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
        if strategy == .automatic, let library = metalLibrary {
            let surfaceShader = CustomMaterial.SurfaceShader(named: "mtoonSurfaceShader", in: library)
            var material = try CustomMaterial(
                surfaceShader: surfaceShader,
                lightingModel: .unlit
            )

            let baseTint = colorFromSIMD4(mtoon.baseColorFactor)
            if let baseTex = textures.texture(at: mtoon.baseColorTextureIndex, semantic: .color) {
                material.baseColor = CustomMaterial.BaseColor(tint: baseTint, texture: .init(baseTex))
            } else {
                material.baseColor = CustomMaterial.BaseColor(tint: baseTint)
            }

            if let normalTex = textures.texture(at: mtoon.normalTextureIndex, semantic: .normal) {
                material.normal = CustomMaterial.Normal(texture: .init(normalTex))
            }

            if let emissiveTex = textures.texture(at: mtoon.emissiveTextureIndex, semantic: .color) {
                material.emissiveColor = CustomMaterial.EmissiveColor(texture: .init(emissiveTex))
            }

            if let shadeTex = textures.texture(at: mtoon.shadeMultiplyTextureIndex, semantic: .color) {
                material.custom.texture = CustomMaterial.Texture(shadeTex)
            }

            // MatCap texture -> specular slot; Rim multiply -> roughness slot; UV mask -> AO slot
            if let matcapTex = textures.texture(at: mtoon.matcapTextureIndex, semantic: .color) {
                material.specular = CustomMaterial.Specular(texture: .init(matcapTex))
            }
            if let rimTex = textures.texture(at: mtoon.rimMultiplyTextureIndex, semantic: .color) {
                material.roughness = CustomMaterial.Roughness(texture: .init(rimTex))
            }
            if let uvMaskTex = textures.texture(at: mtoon.uvAnimationMaskTextureIndex, semantic: .raw) {
                material.ambientOcclusion = CustomMaterial.AmbientOcclusion(texture: .init(uvMaskTex))
            }

            // Pack MToon 1.0 scalar factors into CustomMaterial parameter slots
            let cutoff: Float = (mtoon.alphaMode == .mask) ? mtoon.alphaCutoff : -1.0
            material.custom.value = SIMD4<Float>(
                mtoon.shadingShiftFactor,
                mtoon.shadingToonyFactor,
                mtoon.parametricRimFresnelPowerFactor,
                cutoff
            )
            material.metallic = CustomMaterial.Metallic(scale: mtoon.parametricRimLiftFactor)
            material.roughness = CustomMaterial.Roughness(scale: mtoon.giEqualizationFactor)
            material.specular = CustomMaterial.Specular(scale: mtoon.uvAnimationScrollXSpeedFactor)
            material.clearcoat = CustomMaterial.Clearcoat(scale: mtoon.uvAnimationScrollYSpeedFactor)
            material.clearcoatRoughness = CustomMaterial.ClearcoatRoughness(scale: mtoon.uvAnimationRotationSpeedFactor)
            material.anisotropyLevel = CustomMaterial.AnisotropyLevel(scale: mtoon.rimLightingMixFactor)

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
                let modeVal: Float = (mtoon.outlineWidthMode == .screenCoordinates) ? 2.0 : 1.0
                outline.custom.value = SIMD4<Float>(
                    mtoon.outlineWidthFactor,
                    modeVal,
                    mtoon.outlineLightingMixFactor,
                    cutoff
                )
                outlineMaterial = outline
            }

            return VRMBuiltMaterial(surface: material, outline: outlineMaterial, renderOrderOffset: renderOrder)
        }
        #endif

        // Fallback (visionOS or `.standardOnly`): PhysicallyBasedMaterial
        var fallback = PhysicallyBasedMaterial()
        let tint = colorFromSIMD4(mtoon.baseColorFactor)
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
        }
        return VRMBuiltMaterial(surface: fallback, outline: nil, renderOrderOffset: renderOrder)
    }

    // MARK: - Standard PBR & Unlit Builders

    private func buildUnlit(_ std: VRMStandardMaterial, textures: VRMTextureCache) -> UnlitMaterial {
        var mat = UnlitMaterial()
        let tint = colorFromSIMD4(std.baseColorFactor)
        if let tex = textures.texture(at: std.baseColorTextureIndex, semantic: .color) {
            mat.color = UnlitMaterial.BaseColor(tint: tint, texture: .init(tex))
        } else {
            mat.color = UnlitMaterial.BaseColor(tint: tint)
        }
        mat.faceCulling = std.doubleSided ? .none : .back
        if std.alphaMode == .blend {
            mat.blending = .transparent(opacity: .init(floatLiteral: std.baseColorFactor.w))
        }
        return mat
    }

    private func buildPBR(_ std: VRMStandardMaterial, textures: VRMTextureCache) -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        let tint = colorFromSIMD4(std.baseColorFactor)
        if let tex = textures.texture(at: std.baseColorTextureIndex, semantic: .color) {
            mat.baseColor = PhysicallyBasedMaterial.BaseColor(tint: tint, texture: .init(tex))
        } else {
            mat.baseColor = PhysicallyBasedMaterial.BaseColor(tint: tint)
        }
        mat.metallic = .init(floatLiteral: std.metallicFactor)
        mat.roughness = .init(floatLiteral: std.roughnessFactor)
        if let normalTex = textures.texture(at: std.normalTextureIndex, semantic: .normal) {
            mat.normal = PhysicallyBasedMaterial.Normal(texture: .init(normalTex))
        }
        mat.faceCulling = std.doubleSided ? .none : .back
        if std.alphaMode == .blend {
            mat.blending = .transparent(opacity: .init(floatLiteral: std.baseColorFactor.w))
        }
        return mat
    }

    static func colorFromSIMD4(_ v: SIMD4<Float>) -> PhysicallyBasedMaterial.BaseColor.Tint {
        #if canImport(UIKit)
        return .init(red: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: CGFloat(v.w))
        #elseif canImport(AppKit)
        return .init(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: CGFloat(v.w))
        #endif
    }
}

/// Applies runtime Expression material color & texture transform overrides onto RealityKit `Material`s.
@MainActor
enum VRMMaterialRuntimeUpdater {
    static func applyColorOverride(
        _ override: VRMMaterialColorOverride,
        to material: any Material,
        baseMaterial: VRMMaterial
    ) -> any Material {
        let w = min(max(override.weight, 0), 1)
        guard w > 0 else { return material }

        let baseColor: SIMD4<Float>
        switch baseMaterial {
        case .mtoon(let m): baseColor = m.baseColorFactor
        case .pbr(let s), .unlit(let s): baseColor = s.baseColorFactor
        }

        let blended = baseColor + (override.targetValue - baseColor) * w
        let tint = VRMDefaultMaterialFactory.colorFromSIMD4(blended)

        #if !os(visionOS) && canImport(Metal)
        if var custom = material as? CustomMaterial {
            if override.type == .color {
                custom.baseColor.tint = tint
            }
            return custom
        }
        #endif

        if var pbr = material as? PhysicallyBasedMaterial {
            if override.type == .color {
                pbr.baseColor.tint = tint
            }
            return pbr
        }
        if var unlit = material as? UnlitMaterial {
            if override.type == .color {
                unlit.color.tint = tint
            }
            return unlit
        }
        return material
    }

    static func applyTextureTransform(
        _ transform: VRMTextureTransformOverride,
        to material: any Material
    ) -> any Material {
        let rkTransform = MaterialParameters.TextureCoordinateTransform(
            offset: transform.offset,
            scale: transform.scale
        )
        #if !os(visionOS) && canImport(Metal)
        if var custom = material as? CustomMaterial {
            custom.textureCoordinateTransform = rkTransform
            return custom
        }
        #endif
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
}
#endif

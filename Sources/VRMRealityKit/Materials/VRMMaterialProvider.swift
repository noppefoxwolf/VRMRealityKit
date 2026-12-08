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

/// Normalized green-channel lookup table (`0...1`) sampled on CPU for MToon outline masks.
struct VRMGreenChannelMap: Sendable {
    let width: Int
    let height: Int
    let values: [Float]
}

/// Pre-decoded images and CPU lookup maps produced off `@MainActor` during async VRM loading.
struct VRMPredecodedTextureAssets: @unchecked Sendable {
    #if canImport(CoreGraphics)
    let cgImages: [Int: CGImage]
    #endif
    let greenChannels: [Int: VRMGreenChannelMap]
}

/// Caches decoded RealityKit `TextureResource`s by glTF texture index.
@MainActor
public final class VRMTextureCache {
    private let document: VRMDocument
    private let reader: GLTFBufferReader
    public let maxTextureSize: Int?
    private var cache: [String: TextureResource] = [:]
    private var solidCache: [String: TextureResource] = [:]
    #if canImport(CoreGraphics)
    private var predecodedCGImages: [Int: CGImage] = [:]
    #endif
    private var greenChannelCache: [Int: VRMGreenChannelMap] = [:]

    public init(document: VRMDocument, maxTextureSize: Int? = nil) {
        self.document = document
        self.reader = document.bufferReader
        self.maxTextureSize = maxTextureSize
    }

    internal init(
        document: VRMDocument,
        maxTextureSize: Int? = nil,
        predecoded: VRMPredecodedTextureAssets
    ) {
        self.document = document
        self.reader = document.bufferReader
        self.maxTextureSize = maxTextureSize
        #if canImport(CoreGraphics)
        self.predecodedCGImages = predecoded.cgImages
        #endif
        self.greenChannelCache = predecoded.greenChannels
    }

    /// Releases transient CPU `CGImage` caches once initial GPU `TextureResource` upload completes.
    internal func purgePredecodedImages() {
        #if canImport(CoreGraphics)
        predecodedCGImages.removeAll()
        #endif
    }

    #if canImport(CoreGraphics)
    private func decodedCGImage(for imageIdx: Int) -> CGImage? {
        if let cached = predecodedCGImages[imageIdx] {
            return cached
        }
        guard let (data, _) = try? reader.readImageData(imageIndex: imageIdx),
              let decoded = Self.decodeCGImage(from: data, maxTextureSize: maxTextureSize) else {
            return nil
        }
        predecodedCGImages[imageIdx] = decoded
        return decoded
    }
    #endif

    /// Pre-decodes all glTF images (and MToon outline width mask green-channel maps) off `@MainActor`
    /// with bounded concurrency so async VRM loads do not stall the main thread or spike memory.
    nonisolated static func predecodeAssets(
        for document: VRMDocument,
        maxTextureSize: Int? = nil,
        maxConcurrent: Int = 4
    ) async throws -> VRMPredecodedTextureAssets {
        let imageCount = document.gltf.images.count
        guard imageCount > 0 else {
            #if canImport(CoreGraphics)
            return VRMPredecodedTextureAssets(cgImages: [:], greenChannels: [:])
            #else
            return VRMPredecodedTextureAssets(greenChannels: [:])
            #endif
        }

        var outlineMaskImageIndices = Set<Int>()
        for material in document.materials {
            if case .mtoon(let mtoon) = material,
               let texIdx = mtoon.outlineWidthMultiplyTextureIndex,
               texIdx >= 0, texIdx < document.gltf.textures.count,
               let imgIdx = document.gltf.textures[texIdx].source {
                outlineMaskImageIndices.insert(imgIdx)
            }
        }

        struct DecodedEntry: @unchecked Sendable {
            let imageIndex: Int
            #if canImport(CoreGraphics)
            let cgImage: CGImage?
            #endif
            let greenChannel: VRMGreenChannelMap?
        }

        let reader = document.bufferReader
        let maskIndices = outlineMaskImageIndices
        let concurrencyLimit = max(1, min(maxConcurrent, imageCount))

        #if canImport(CoreGraphics)
        var cgImages: [Int: CGImage] = [:]
        cgImages.reserveCapacity(imageCount)
        #endif
        var greenChannels: [Int: VRMGreenChannelMap] = [:]
        greenChannels.reserveCapacity(maskIndices.count)

        try await withThrowingTaskGroup(of: DecodedEntry.self) { group in
            var nextIndex = 0

            func enqueue(_ imgIdx: Int) {
                group.addTask {
                    try Task.checkCancellation()
                    guard let (data, _) = try? reader.readImageData(imageIndex: imgIdx) else {
                        #if canImport(CoreGraphics)
                        return DecodedEntry(imageIndex: imgIdx, cgImage: nil, greenChannel: nil)
                        #else
                        return DecodedEntry(imageIndex: imgIdx, greenChannel: nil)
                        #endif
                    }
                    #if canImport(CoreGraphics)
                    let cgImage = Self.decodeCGImage(
                        from: data,
                        maxTextureSize: maxTextureSize,
                        shouldCacheImmediately: true
                    )
                    var gMap: VRMGreenChannelMap?
                    if maskIndices.contains(imgIdx), let cgImage,
                       let rgba = Self.renderRGBA8(cgImage: cgImage, width: cgImage.width, height: cgImage.height) {
                        let pixelCount = cgImage.width * cgImage.height
                        var gVals = [Float](repeating: 1.0, count: pixelCount)
                        for i in 0..<pixelCount {
                            gVals[i] = Float(rgba[i * 4 + 1]) / 255.0
                        }
                        gMap = VRMGreenChannelMap(width: cgImage.width, height: cgImage.height, values: gVals)
                    }
                    return DecodedEntry(imageIndex: imgIdx, cgImage: cgImage, greenChannel: gMap)
                    #else
                    return DecodedEntry(imageIndex: imgIdx, greenChannel: nil)
                    #endif
                }
            }

            while nextIndex < concurrencyLimit {
                enqueue(nextIndex)
                nextIndex += 1
            }

            for try await entry in group {
                #if canImport(CoreGraphics)
                if let img = entry.cgImage {
                    cgImages[entry.imageIndex] = img
                }
                #endif
                if let gMap = entry.greenChannel {
                    greenChannels[entry.imageIndex] = gMap
                }
                if nextIndex < imageCount {
                    try Task.checkCancellation()
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }
        }

        #if canImport(CoreGraphics)
        return VRMPredecodedTextureAssets(cgImages: cgImages, greenChannels: greenChannels)
        #else
        return VRMPredecodedTextureAssets(greenChannels: greenChannels)
        #endif
    }

    public func texture(at gltfTextureIndex: Int?, semantic: TextureResource.Semantic = .color) -> TextureResource? {
        guard let texIdx = gltfTextureIndex,
              texIdx >= 0, texIdx < document.gltf.textures.count,
              let imageIdx = document.gltf.textures[texIdx].source else {
            return nil
        }
        let sampler = gltfSampler(for: texIdx)
        let usesMipmaps = Self.usesMipmaps(minFilter: sampler?.minFilter)
        let key = "\(imageIdx)_\(semantic)_\(usesMipmaps)"
        if let existing = cache[key] {
            return existing
        }
        #if canImport(CoreGraphics)
        guard let cgImage = decodedCGImage(for: imageIdx) else {
            return nil
        }
        #else
        return nil
        #endif
        let options = TextureResource.CreateOptions(
            semantic: semantic,
            mipmapsMode: usesMipmaps ? .allocateAndGenerateAll : .none
        )
        guard let resource = try? TextureResource(image: cgImage, options: options) else {
            return nil
        }
        cache[key] = resource
        return resource
    }

    /// Returns a `MaterialParameters.Texture` configured with the glTF texture's `GLTFSampler` (wrap/filter/mipmap).
    public func materialTexture(
        at gltfTextureIndex: Int?,
        semantic: TextureResource.Semantic = .color
    ) -> MaterialParameters.Texture? {
        guard let texIdx = gltfTextureIndex,
              let resource = texture(at: texIdx, semantic: semantic) else {
            return nil
        }
        #if canImport(Metal)
        if let gltfSampler = gltfSampler(for: texIdx) {
            let desc = MTLSamplerDescriptor()
            desc.sAddressMode = Self.addressMode(gltfSampler.wrapS)
            desc.tAddressMode = Self.addressMode(gltfSampler.wrapT)
            desc.magFilter = (gltfSampler.magFilter == 9728) ? .nearest : .linear
            switch gltfSampler.minFilter {
            case 9728: // NEAREST
                desc.minFilter = .nearest
                desc.mipFilter = .notMipmapped
            case 9729: // LINEAR
                desc.minFilter = .linear
                desc.mipFilter = .notMipmapped
            case 9984: // NEAREST_MIPMAP_NEAREST
                desc.minFilter = .nearest
                desc.mipFilter = .nearest
            case 9985: // LINEAR_MIPMAP_NEAREST
                desc.minFilter = .linear
                desc.mipFilter = .nearest
            case 9986: // NEAREST_MIPMAP_LINEAR
                desc.minFilter = .nearest
                desc.mipFilter = .linear
            case 9987: // LINEAR_MIPMAP_LINEAR
                desc.minFilter = .linear
                desc.mipFilter = .linear
            default:
                desc.minFilter = .linear
                desc.mipFilter = .linear
            }
            return MaterialParameters.Texture(resource, sampler: MaterialParameters.Texture.Sampler(desc))
        }
        #endif
        return MaterialParameters.Texture(resource)
    }

    /// Extracts a single color channel (0=R, 1=G, 2=B) into a grayscale `.raw` `TextureResource`
    /// (used for glTF `metallicRoughnessTexture` where G=roughness and B=metallic).
    func channelTexture(at gltfTextureIndex: Int?, channelIndex: Int) -> TextureResource? {
        guard let texIdx = gltfTextureIndex,
              texIdx >= 0, texIdx < document.gltf.textures.count,
              let imageIdx = document.gltf.textures[texIdx].source,
              channelIndex >= 0, channelIndex < 4 else {
            return nil
        }
        let key = "ch_\(imageIdx)_\(channelIndex)"
        if let existing = cache[key] {
            return existing
        }
        guard let sourceImage = decodedCGImage(for: imageIdx) else {
            return nil
        }
        #if canImport(CoreGraphics)
        let width = sourceImage.width
        let height = sourceImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let drawn: Bool = rgba.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else { return false }
            ctx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var gray = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            gray[i] = rgba[i * 4 + channelIndex]
        }
        let graySpace = CGColorSpaceCreateDeviceGray()
        let grayImage: CGImage? = gray.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
        guard let grayImage,
              let resource = try? TextureResource(image: grayImage, options: .init(semantic: .raw)) else {
            return nil
        }
        cache[key] = resource
        return resource
        #else
        return nil
        #endif
    }

    private func gltfSampler(for gltfTextureIndex: Int) -> GLTFSampler? {
        guard gltfTextureIndex >= 0, gltfTextureIndex < document.gltf.textures.count,
              let samplerIdx = document.gltf.textures[gltfTextureIndex].sampler,
              samplerIdx >= 0, samplerIdx < document.gltf.samplers.count else {
            return nil
        }
        return document.gltf.samplers[samplerIdx]
    }

    private static func usesMipmaps(minFilter: Int?) -> Bool {
        guard let f = minFilter else { return true }
        return f >= 9984 && f <= 9987
    }

    #if canImport(Metal)
    private static func addressMode(_ wrap: Int) -> MTLSamplerAddressMode {
        switch wrap {
        case 33071: return .clampToEdge
        case 33648: return .mirrorRepeat
        default: return .repeat
        }
    }
    #endif

    /// Returns a 1x1 solid color `TextureResource` (used for safe MToon defaults and color factors).
    func solidColorTexture(rgba: SIMD4<Float>, semantic: TextureResource.Semantic = .color) -> TextureResource? {
        let encR = (semantic == .color) ? VRMDefaultMaterialProvider.linearToSRGB(rgba.x) : rgba.x
        let encG = (semantic == .color) ? VRMDefaultMaterialProvider.linearToSRGB(rgba.y) : rgba.y
        let encB = (semantic == .color) ? VRMDefaultMaterialProvider.linearToSRGB(rgba.z) : rgba.z
        let r = UInt8(clamping: Int((min(max(encR, 0), 1) * 255.0).rounded()))
        let g = UInt8(clamping: Int((min(max(encG, 0), 1) * 255.0).rounded()))
        let b = UInt8(clamping: Int((min(max(encB, 0), 1) * 255.0).rounded()))
        let a = UInt8(clamping: Int((min(max(rgba.w, 0), 1) * 255.0).rounded()))
        let key = "\(r)_\(g)_\(b)_\(a)_\(semantic)"
        if let existing = solidCache[key] {
            return existing
        }
        #if canImport(CoreGraphics)
        var bytes: [UInt8] = [r, g, b, a]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let cgImage: CGImage? = bytes.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
        guard let cgImage,
              let resource = try? TextureResource(image: cgImage, options: .init(semantic: semantic)) else {
            return nil
        }
        solidCache[key] = resource
        return resource
        #else
        return nil
        #endif
    }

    /// Returns a shade texture multiplied by `shadeColorFactor` (or a 1x1 `shadeColorFactor` texture if unbound).
    func tintedTexture(at gltfTextureIndex: Int?, factor: SIMD3<Float>, cacheResult: Bool = true) -> TextureResource? {
        guard let texIdx = gltfTextureIndex,
              texIdx >= 0, texIdx < document.gltf.textures.count,
              let imageIdx = document.gltf.textures[texIdx].source else {
            return solidColorTexture(rgba: SIMD4<Float>(factor.x, factor.y, factor.z, 1.0))
        }
        let fr = Int((min(max(factor.x, 0), 1) * 255.0).rounded())
        let fg = Int((min(max(factor.y, 0), 1) * 255.0).rounded())
        let fb = Int((min(max(factor.z, 0), 1) * 255.0).rounded())
        let key = "tinted_\(texIdx)_\(fr)_\(fg)_\(fb)"
        if let existing = cache[key] {
            return existing
        }
        guard let sourceImage = decodedCGImage(for: imageIdx) else {
            return solidColorTexture(rgba: SIMD4<Float>(factor.x, factor.y, factor.z, 1.0))
        }
        if fr == 255 && fg == 255 && fb == 255 {
            return texture(at: gltfTextureIndex, semantic: .color)
        }
        #if canImport(CoreGraphics)
        let width = sourceImage.width
        let height = sourceImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let drawn: Bool = rgba.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else { return false }
            ctx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            return texture(at: gltfTextureIndex, semantic: .color)
        }
        let pixelCount = width * height
        for i in 0..<pixelCount {
            let p = i * 4
            let aByte = rgba[p + 3]
            if aByte == 0 {
                rgba[p] = 0; rgba[p + 1] = 0; rgba[p + 2] = 0
                continue
            }
            let a = Float(aByte) / 255.0
            let invA = 1.0 / a
            let sr = min(Float(rgba[p]) / 255.0 * invA, 1.0)
            let sg = min(Float(rgba[p + 1]) / 255.0 * invA, 1.0)
            let sb = min(Float(rgba[p + 2]) / 255.0 * invA, 1.0)
            let lr = VRMLoaderCore.sRGBToLinear(sr) * factor.x
            let lg = VRMLoaderCore.sRGBToLinear(sg) * factor.y
            let lb = VRMLoaderCore.sRGBToLinear(sb) * factor.z
            let or = VRMDefaultMaterialProvider.linearToSRGB(min(max(lr, 0.0), 1.0)) * a
            let og = VRMDefaultMaterialProvider.linearToSRGB(min(max(lg, 0.0), 1.0)) * a
            let ob = VRMDefaultMaterialProvider.linearToSRGB(min(max(lb, 0.0), 1.0)) * a
            rgba[p] = UInt8(clamping: Int((or * 255.0).rounded()))
            rgba[p + 1] = UInt8(clamping: Int((og * 255.0).rounded()))
            rgba[p + 2] = UInt8(clamping: Int((ob * 255.0).rounded()))
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let tinted = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ),
              let resource = try? TextureResource(image: tinted, options: .init(semantic: .color)) else {
            return texture(at: gltfTextureIndex, semantic: .color)
        }
        if cacheResult {
            cache[key] = resource
        }
        return resource
        #else
        return texture(at: gltfTextureIndex, semantic: .color)
        #endif
    }

    /// Samples and caches the normalized green channel (`0...1`) of a glTF texture for CPU vertex lookups
    /// (such as MToon `outlineWidthMultiplyTexture`).
    func greenChannelMap(at gltfTextureIndex: Int?) -> VRMGreenChannelMap? {
        guard let texIdx = gltfTextureIndex,
              texIdx >= 0, texIdx < document.gltf.textures.count,
              let imageIdx = document.gltf.textures[texIdx].source else {
            return nil
        }
        if let existing = greenChannelCache[imageIdx] {
            return existing
        }
        guard let cgImage = decodedCGImage(for: imageIdx),
              let rgba = Self.renderRGBA8(cgImage: cgImage, width: cgImage.width, height: cgImage.height) else {
            return nil
        }
        let pixelCount = cgImage.width * cgImage.height
        var gVals = [Float](repeating: 1.0, count: pixelCount)
        for i in 0..<pixelCount {
            gVals[i] = Float(rgba[i * 4 + 1]) / 255.0
        }
        let entry = VRMGreenChannelMap(width: cgImage.width, height: cgImage.height, values: gVals)
        greenChannelCache[imageIdx] = entry
        return entry
    }

    /// Packs MToon `shadingShiftTexture` (G channel * scale, split into positive G and negative R)
    /// and `uvAnimationMaskTexture` (B channel, default 255) into a single `.raw` RGBA8 texture.
    func packedAuxTexture(
        shadingShiftTexIndex: Int?,
        shadingShiftScale: Float,
        uvMaskTexIndex: Int?
    ) -> TextureResource? {
        let shiftImg: CGImage? = shadingShiftTexIndex.flatMap { texIdx in
            guard texIdx >= 0, texIdx < document.gltf.textures.count,
                  let imgIdx = document.gltf.textures[texIdx].source
            else { return nil }
            return decodedCGImage(for: imgIdx)
        }
        let maskImg: CGImage? = uvMaskTexIndex.flatMap { texIdx in
            guard texIdx >= 0, texIdx < document.gltf.textures.count,
                  let imgIdx = document.gltf.textures[texIdx].source
            else { return nil }
            return decodedCGImage(for: imgIdx)
        }

        if shiftImg == nil && maskImg == nil {
            // R=0, G=0 (no shading shift delta), B=1 (full UV anim mask)
            return solidColorTexture(rgba: SIMD4<Float>(0, 0, 1, 1), semantic: .raw)
        }

        let width = max(shiftImg?.width ?? 1, maskImg?.width ?? 1)
        let height = max(shiftImg?.height ?? 1, maskImg?.height ?? 1)
        let shiftBytes = shiftImg.flatMap { Self.renderRGBA8(cgImage: $0, width: width, height: height) }
        let maskBytes = maskImg.flatMap { Self.renderRGBA8(cgImage: $0, width: width, height: height) }

        let pixelCount = width * height
        var out = [UInt8](repeating: 255, count: pixelCount * 4)
        for i in 0..<pixelCount {
            let p = i * 4
            let signedShift: Float
            if let shiftBytes {
                signedShift = (Float(shiftBytes[p]) / 255.0) * shadingShiftScale
            } else {
                signedShift = 0.0
            }
            let neg = min(max(-signedShift, 0.0), 1.0)
            let pos = min(max(signedShift, 0.0), 1.0)
            out[p] = UInt8(neg * 255.0)
            out[p + 1] = UInt8(pos * 255.0)
            out[p + 2] = maskBytes?[p + 2] ?? 255
            out[p + 3] = 255
        }

        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let packed = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else {
            return solidColorTexture(rgba: SIMD4<Float>(0, 0, 1, 1), semantic: .raw)
        }
        return try? TextureResource(image: packed, options: .init(semantic: .raw))
    }

    nonisolated private static func renderRGBA8(cgImage: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }

    nonisolated private static func decodeCGImage(
        from data: Data,
        maxTextureSize: Int? = nil,
        shouldCacheImmediately: Bool = false
    ) -> CGImage? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if let maxTextureSize, maxTextureSize > 0,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           max(pixelWidth, pixelHeight) > maxTextureSize {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxTextureSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: shouldCacheImmediately,
                kCGImageSourceShouldCache: shouldCacheImmediately,
            ]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return thumbnail
            }
        }
        if shouldCacheImmediately {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: true,
            ]
            return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
        #else
        return nil
        #endif
    }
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
            let emissiveColor = Self.colorFromSIMD4(SIMD4<Float>(mtoon.emissiveFactor.x, mtoon.emissiveFactor.y, mtoon.emissiveFactor.z, 1.0))
            if let emissiveTex = textures.texture(at: mtoon.emissiveTextureIndex, semantic: .color) {
                material.emissiveColor = CustomMaterial.EmissiveColor(color: emissiveColor, texture: .init(emissiveTex))
            } else {
                material.emissiveColor = CustomMaterial.EmissiveColor(color: emissiveColor)
            }

            // Shade color: shadeColorFactor * shadeMultiplyTexture (undefined texture samples as white per spec)
            let shadeTex: TextureResource?
            if let shadeIdx = mtoon.shadeMultiplyTextureIndex {
                shadeTex = textures.tintedTexture(at: shadeIdx, factor: mtoon.shadeColorFactor)
            } else {
                shadeTex = textures.solidColorTexture(rgba: SIMD4<Float>(
                    mtoon.shadeColorFactor.x,
                    mtoon.shadeColorFactor.y,
                    mtoon.shadeColorFactor.z,
                    1.0
                ))
            }
            if let shadeTex {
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
            if mtoon.rimMultiplyTextureIndex != nil {
                rimTex = textures.tintedTexture(at: mtoon.rimMultiplyTextureIndex, factor: mtoon.parametricRimColorFactor)
            } else if hasRimColor {
                rimTex = textures.solidColorTexture(rgba: SIMD4<Float>(
                    mtoon.parametricRimColorFactor.x,
                    mtoon.parametricRimColorFactor.y,
                    mtoon.parametricRimColorFactor.z,
                    1.0
                ))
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
            VRMMaterialRuntimeUpdater.applyMToonControl(
                direction: VRMLightingComponent.defaultLightDirection,
                color: SIMD3<Float>(1, 1, 1),
                uvScale: mtoon.textureScale,
                uvOffset: mtoon.textureOffset,
                baseAlpha: mtoon.baseColorFactor.w,
                isOpaque: mtoon.alphaMode == .opaque,
                normalScale: mtoon.normalTextureScale,
                emissiveStrength: mtoon.emissiveStrength,
                rimLightingMix: mtoon.rimLightingMixFactor,
                to: &material
            )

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
                VRMMaterialRuntimeUpdater.applyMToonControl(
                    direction: VRMLightingComponent.defaultLightDirection,
                    color: SIMD3<Float>(1, 1, 1),
                    uvScale: mtoon.textureScale,
                    uvOffset: mtoon.textureOffset,
                    baseAlpha: mtoon.baseColorFactor.w,
                    isOpaque: mtoon.alphaMode == .opaque,
                    normalScale: mtoon.normalTextureScale,
                    emissiveStrength: mtoon.emissiveStrength,
                    rimLightingMix: mtoon.rimLightingMixFactor,
                    to: &outline
                )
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
            let emissiveColor = Self.colorFromSIMD4(SIMD4<Float>(std.emissiveFactor.x, std.emissiveFactor.y, std.emissiveFactor.z, 1.0))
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
            custom.baseColor.tint = VRMDefaultMaterialProvider.colorFromSIMD4(multiplied)
            if let mtoon = mtoonRef {
                applyMToonControl(
                    direction: VRMLightingComponent.defaultLightDirection,
                    color: SIMD3<Float>(1, 1, 1),
                    uvScale: mtoon.textureScale,
                    uvOffset: mtoon.textureOffset,
                    baseAlpha: multiplied.w,
                    isOpaque: mtoon.alphaMode == .opaque,
                    normalScale: mtoon.normalTextureScale,
                    emissiveStrength: mtoon.emissiveStrength,
                    rimLightingMix: mtoon.rimLightingMixFactor,
                    to: &custom
                )
                if !isOutline, let textures {
                    let tintedShade = SIMD3<Float>(
                        mtoon.shadeColorFactor.x * tint.x,
                        mtoon.shadeColorFactor.y * tint.y,
                        mtoon.shadeColorFactor.z * tint.z
                    )
                    let shadeTex = mtoon.shadeMultiplyTextureIndex != nil
                        ? textures.tintedTexture(at: mtoon.shadeMultiplyTextureIndex, factor: tintedShade, cacheResult: false)
                        : textures.solidColorTexture(rgba: SIMD4<Float>(tintedShade.x, tintedShade.y, tintedShade.z, 1.0))
                    if let shadeTex {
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
                    applyMToonControl(
                        direction: VRMLightingComponent.defaultLightDirection,
                        color: SIMD3<Float>(1, 1, 1),
                        uvScale: mtoon.textureScale,
                        uvOffset: mtoon.textureOffset,
                        baseAlpha: updatedColor.w,
                        isOpaque: mtoon.alphaMode == .opaque,
                        normalScale: mtoon.normalTextureScale,
                        emissiveStrength: mtoon.emissiveStrength,
                        rimLightingMix: mtoon.rimLightingMixFactor,
                        to: &custom
                    )
                }
            }
            if hasEmissive {
                let c = baseEmissive + emissiveDelta
                custom.emissiveColor = CustomMaterial.EmissiveColor(
                    color: VRMDefaultMaterialProvider.colorFromSIMD4(SIMD4<Float>(c.x, c.y, c.z, 1.0)),
                    texture: custom.emissiveColor.texture
                )
            }
            if hasShade, let mtoon = mtoonRef, let textures {
                let c = baseShade + shadeDelta
                let tex = mtoon.shadeMultiplyTextureIndex != nil
                    ? textures.tintedTexture(at: mtoon.shadeMultiplyTextureIndex, factor: c, cacheResult: false)
                    : textures.solidColorTexture(rgba: SIMD4<Float>(c.x, c.y, c.z, 1.0))
                if let tex {
                    custom.custom.texture = CustomMaterial.Texture(tex)
                }
            }
            if hasMatcap, let mtoon = mtoonRef, let textures {
                let c = baseMatcap + matcapDelta
                let tex = mtoon.matcapTextureIndex != nil
                    ? textures.tintedTexture(at: mtoon.matcapTextureIndex, factor: c, cacheResult: false)
                    : textures.solidColorTexture(rgba: SIMD4<Float>(c.x, c.y, c.z, 1.0))
                if let tex {
                    custom.specular = CustomMaterial.Specular(scale: custom.specular.scale, texture: .init(tex))
                }
            }
            if hasRim, let mtoon = mtoonRef, let textures {
                let c = baseRim + rimDelta
                let tex = mtoon.rimMultiplyTextureIndex != nil
                    ? textures.tintedTexture(at: mtoon.rimMultiplyTextureIndex, factor: c, cacheResult: false)
                    : textures.solidColorTexture(rgba: SIMD4<Float>(c.x, c.y, c.z, 1.0))
                if let tex {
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
                    color: VRMDefaultMaterialProvider.colorFromSIMD4(SIMD4<Float>(c.x, c.y, c.z, 1.0)),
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
            applyMToonControl(
                direction: direction,
                color: color,
                uvScale: m.textureScale,
                uvOffset: m.textureOffset,
                baseAlpha: m.baseColorFactor.w,
                isOpaque: m.alphaMode == .opaque,
                normalScale: m.normalTextureScale,
                emissiveStrength: m.emissiveStrength,
                rimLightingMix: m.rimLightingMixFactor,
                to: &custom
            )
        }
        return custom
    }
    #endif
}
#endif

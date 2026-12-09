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
#endif

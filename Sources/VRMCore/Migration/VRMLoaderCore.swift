import Foundation
import VRMGLTF

public extension VRMDocument {
    /// Asynchronously parses `.vrm` binary data (both VRM 0.x and VRM 1.0) into a normalized `VRMDocument`.
    @concurrent
    init(data: Data) async throws {
        self = try await VRMLoaderCore.load(data: data)
    }

    /// Asynchronously loads a `.vrm` file from a local URL using memory-mapped I/O when safe.
    @concurrent
    init(contentsOf url: URL) async throws {
        self = try await VRMLoaderCore.load(contentsOf: url)
    }
}

public extension VRMMetadataPreview {
    /// Asynchronously extracts VRM version, metadata, and raw thumbnail image bytes from `.vrm` data
    /// without building full humanoid, material, expression, constraint, or SpringBone structures.
    @concurrent
    init(data: Data) async throws {
        self = try await VRMLoaderCore.loadMetadata(data: data)
    }

    /// Asynchronously extracts VRM version, metadata, and raw thumbnail image bytes from a local `.vrm` file URL,
    /// reading only the GLB JSON chunk and the thumbnail's `bufferView` byte range from disk.
    @concurrent
    init(contentsOf url: URL) async throws {
        self = try await VRMLoaderCore.loadMetadata(contentsOf: url)
    }
}

/// Internal loader implementation backing `VRMDocument.init(...)` and `VRMMetadataPreview.init(...)`.
enum VRMLoaderCore {
    @concurrent
    static func load(data: Data) async throws -> VRMDocument {
        try Task.checkCancellation()
        let glb: GLBContainer
        do {
            glb = try GLBParser.parse(data)
        } catch {
            throw VRMError.invalidGLB(error)
        }

        try Task.checkCancellation()
        let gltf = try decodeGLTF(from: glb.jsonChunk)

        let supportedExtensions: Set<String> = [
            "VRMC_vrm",
            "VRMC_springBone",
            "VRMC_springBone_extended_collider",
            "VRMC_materials_mtoon",
            "VRMC_node_constraint",
            "VRM",
            "KHR_materials_unlit",
            "KHR_materials_emissive_strength",
            "KHR_texture_transform",
        ]
        let unsupported = gltf.extensionsRequired.filter { !supportedExtensions.contains($0) }
        if !unsupported.isEmpty {
            throw VRMError.unsupportedRequiredExtensions(unsupported)
        }

        if let vrm1Raw = gltf.extensions?["VRMC_vrm"] {
            let vrm1 = try vrm1Raw.decode(VRM1Extension.self)
            return try VRM1DocumentBuilder.build(vrm1: vrm1, gltf: gltf, binaryChunk: glb.binaryChunk)
        }

        if let vrm0Raw = gltf.extensions?["VRM"] {
            let vrm0 = try vrm0Raw.decode(VRM0Extension.self)
            return VRM0Migrator.build(vrm0: vrm0, gltf: gltf, binaryChunk: glb.binaryChunk)
        }

        throw VRMError.missingVRMExtension
    }

    @concurrent
    static func load(contentsOf url: URL) async throws -> VRMDocument {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try await load(data: data)
    }

    // MARK: - Lightweight Metadata & Thumbnail Pre-Load

    /// Extracts VRM version, metadata, and raw thumbnail image bytes from `.vrm` data
    /// without building full humanoid, material, expression, constraint, or SpringBone structures.
    @concurrent
    static func loadMetadata(data: Data) async throws -> VRMMetadataPreview {
        try Task.checkCancellation()
        let glb: GLBContainer
        do {
            glb = try GLBParser.parse(data)
        } catch {
            throw VRMError.invalidGLB(error)
        }

        try Task.checkCancellation()
        let gltf = try decodeGLTF(from: glb.jsonChunk)

        let (version, meta) = try extractVersionAndMeta(from: gltf)
        var thumbData: Data?
        var thumbMime: String?
        if let thumbIdx = meta.thumbnailImageIndex {
            let reader = GLTFBufferReader(document: gltf, binaryChunk: glb.binaryChunk)
            if let img = try? reader.readImageData(imageIndex: thumbIdx) {
                thumbData = img.data
                thumbMime = img.mimeType
            }
        }

        return VRMMetadataPreview(
            version: version,
            meta: meta,
            thumbnailImageData: thumbData,
            thumbnailMimeType: thumbMime
        )
    }

    /// Extracts VRM version, metadata, and raw thumbnail image bytes from a local `.vrm` file URL,
    /// reading only the GLB JSON chunk and the thumbnail's `bufferView` byte range from disk.
    @concurrent
    static func loadMetadata(contentsOf url: URL) async throws -> VRMMetadataPreview {
        try Task.checkCancellation()
        let layout: GLBChunkLayout
        do {
            layout = try GLBParser.parseChunkLayout(contentsOf: url)
        } catch let glbError as GLBError {
            throw VRMError.invalidGLB(glbError)
        } catch {
            // Propagate file I/O errors directly, matching `load(contentsOf:)`.
            throw error
        }

        try Task.checkCancellation()
        let gltf = try decodeGLTF(from: layout.jsonChunk)

        let (version, meta) = try extractVersionAndMeta(from: gltf)
        let (thumbData, thumbMime) = readThumbnailSlice(
            from: url,
            gltf: gltf,
            layout: layout,
            imageIndex: meta.thumbnailImageIndex
        )

        return VRMMetadataPreview(
            version: version,
            meta: meta,
            thumbnailImageData: thumbData,
            thumbnailMimeType: thumbMime
        )
    }

    static func normalizedVRM0SpecVersion(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "0.0" : trimmed
    }

    private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
    }

    private static func extractVersionAndMeta(from gltf: GLTFDocument) throws -> (VRMVersion, VRMMeta) {
        if let vrm1Raw = gltf.extensions?["VRMC_vrm"] {
            let vrm1 = try vrm1Raw.decode(VRM1Extension.self)
            return (.vrm1(specVersion: vrm1.specVersion), makeVRM1Meta(vrm1))
        }
        if let vrm0Raw = gltf.extensions?["VRM"] {
            let vrm0 = try vrm0Raw.decode(VRM0Extension.self)
            return (.vrm0(specVersion: normalizedVRM0SpecVersion(vrm0.specVersion)), makeVRM0Meta(vrm0, gltf: gltf))
        }
        throw VRMError.missingVRMExtension
    }

    private static func readThumbnailSlice(
        from url: URL,
        gltf: GLTFDocument,
        layout: GLBChunkLayout,
        imageIndex: Int?
    ) -> (Data?, String?) {
        guard let imageIndex, imageIndex >= 0, imageIndex < gltf.images.count else {
            return (nil, nil)
        }
        let image = gltf.images[imageIndex]

        if let uri = image.uri, uri.hasPrefix("data:") {
            let parsed = try? GLTFDataURI.decode(uri)
            return (parsed?.data, parsed?.mimeType ?? image.mimeType)
        }

        guard let bvIndex = image.bufferView, bvIndex >= 0, bvIndex < gltf.bufferViews.count else {
            return (nil, image.mimeType)
        }
        let view = gltf.bufferViews[bvIndex]
        guard view.byteOffset >= 0, view.byteLength >= 0 else { return (nil, image.mimeType) }

        if view.buffer >= 0, view.buffer < gltf.buffers.count,
           let uri = gltf.buffers[view.buffer].uri, uri.hasPrefix("data:") {
            guard let bin = try? GLTFDataURI.decode(uri).data,
                  view.byteOffset + view.byteLength <= bin.count
            else {
                return (nil, image.mimeType)
            }
            return (bin.subdata(in: view.byteOffset..<(view.byteOffset + view.byteLength)), image.mimeType)
        }

        guard let binOffset = layout.binaryChunkOffset,
              let binLength = layout.binaryChunkLength,
              view.byteOffset + view.byteLength <= binLength,
              let slice = try? GLBParser.readSlice(
                  contentsOf: url,
                  offset: binOffset + view.byteOffset,
                  length: view.byteLength
              )
        else {
            return (nil, image.mimeType)
        }
        return (slice, image.mimeType)
    }

    static func makeVRM1Meta(_ vrm1: VRM1Extension) -> VRMMeta {
        VRMMeta(
            name: vrm1.meta.name,
            version: vrm1.meta.version,
            authors: vrm1.meta.authors,
            copyrightInformation: vrm1.meta.copyrightInformation,
            contactInformation: vrm1.meta.contactInformation,
            references: vrm1.meta.references ?? [],
            thirdPartyLicenses: vrm1.meta.thirdPartyLicenses,
            thumbnailImageIndex: vrm1.meta.thumbnailImage,
            licenseURL: vrm1.meta.licenseUrl,
            avatarPermission: vrm1.meta.avatarPermission,
            allowExcessivelyViolentUsage: vrm1.meta.allowExcessivelyViolentUsage ?? false,
            allowExcessivelySexualUsage: vrm1.meta.allowExcessivelySexualUsage ?? false,
            commercialUsage: vrm1.meta.commercialUsage,
            allowPoliticalOrReligiousUsage: vrm1.meta.allowPoliticalOrReligiousUsage ?? false,
            allowAntisocialOrHateUsage: vrm1.meta.allowAntisocialOrHateUsage ?? false,
            creditNotation: vrm1.meta.creditNotation,
            allowRedistribution: vrm1.meta.allowRedistribution ?? false,
            modification: vrm1.meta.modification,
            otherLicenseUrl: vrm1.meta.otherLicenseUrl
        )
    }

    static func makeVRM0Meta(_ vrm0: VRM0Extension, gltf: GLTFDocument) -> VRMMeta {
        let m0 = vrm0.meta
        let thumbnailImageIndex: Int? = m0?.texture.flatMap { texIdx in
            texIdx >= 0 && texIdx < gltf.textures.count ? gltf.textures[texIdx].source : nil
        }
        let migratedPermission: String
        switch m0?.allowedUserName {
        case "Everyone": migratedPermission = "everyone"
        case "ExplicitlyLicensedPerson": migratedPermission = "onlySeparatelyLicensedPerson"
        default: migratedPermission = "onlyAuthor"
        }

        // Per UniVRM MigrationVrmMeta: map VRM 0.x Allow -> "personalProfit" to avoid loosening license terms.
        let migratedCommercial: String = (m0?.commercialUssageName == "Allow")
            ? "personalProfit"
            : "personalNonProfit"

        let (migratedCredit, migratedRedistribution, migratedModification): (String, Bool, String)
        switch m0?.licenseName {
        case "CC0":
            migratedCredit = "unnecessary"
            migratedRedistribution = true
            migratedModification = "allowModificationRedistribution"
        case "CC_BY", "CC_BY_NC", "CC_BY_SA", "CC_BY_NC_SA":
            migratedCredit = "required"
            migratedRedistribution = true
            migratedModification = "allowModificationRedistribution"
        case "CC_BY_ND", "CC_BY_NC_ND":
            migratedCredit = "required"
            migratedRedistribution = true
            migratedModification = "prohibited"
        default:
            migratedCredit = "required"
            migratedRedistribution = false
            migratedModification = "prohibited"
        }

        let licUrl = (m0?.otherLicenseUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let permUrl = (m0?.otherPermissionUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyOtherLicense: String?
        if !licUrl.isEmpty && !permUrl.isEmpty && licUrl != permUrl {
            nonEmptyOtherLicense = "'\(licUrl)', '\(permUrl)'"
        } else if !licUrl.isEmpty {
            nonEmptyOtherLicense = licUrl
        } else if !permUrl.isEmpty {
            nonEmptyOtherLicense = permUrl
        } else {
            nonEmptyOtherLicense = nil
        }

        return VRMMeta(
            name: m0?.title ?? "Untitled VRM",
            version: nonEmptyTrimmed(m0?.version),
            authors: nonEmptyTrimmed(m0?.author).map { [$0] } ?? [],
            contactInformation: nonEmptyTrimmed(m0?.contactInformation),
            references: nonEmptyTrimmed(m0?.reference).map { [$0] } ?? [],
            thumbnailImageIndex: thumbnailImageIndex,
            licenseURL: "https://vrm.dev/licenses/1.0/",
            avatarPermission: migratedPermission,
            allowExcessivelyViolentUsage: m0?.violentUssageName == "Allow",
            allowExcessivelySexualUsage: m0?.sexualUssageName == "Allow",
            commercialUsage: migratedCommercial,
            allowPoliticalOrReligiousUsage: false,
            allowAntisocialOrHateUsage: false,
            creditNotation: migratedCredit,
            allowRedistribution: migratedRedistribution,
            modification: migratedModification,
            otherLicenseUrl: nonEmptyOtherLicense
        )
    }

    private static func decodeGLTF(from jsonChunk: Data) throws -> GLTFDocument {
        do {
            return try GLTFDocument.decode(from: jsonChunk)
        } catch {
            throw VRMError.invalidJSON(String(describing: error))
        }
    }

    // MARK: - Public Compatibility Helpers

    /// IEC 61966-2-1 sRGB -> Linear RGB transfer function for VRM 0.x material colors.
    public static func sRGBToLinear(_ c: Float) -> Float {
        VRMColorSpace.sRGBToLinear(c)
    }

    /// Exact algebraic migration from MToon 0.x (`_ShadeShift`, `_ShadeToony`) to MToon 1.0
    /// (`shadingShiftFactor`, `shadingToonyFactor`), preserving identical ramp `[edge0, edge1]`.
    public static func migrateMToon0Shading(shift0: Float, toony0: Float) -> (shadingShift: Float, shadingToony: Float) {
        VRM0Migrator.migrateMToon0Shading(shift0: shift0, toony0: toony0)
    }

    // MARK: - Vector Helpers

    static func vec2(_ arr: [Float]?, default def: SIMD2<Float>) -> SIMD2<Float> {
        guard let arr, arr.count >= 2 else { return def }
        return SIMD2<Float>(arr[0], arr[1])
    }

    static func vec3(_ arr: [Float]?, default def: SIMD3<Float>) -> SIMD3<Float> {
        guard let arr, arr.count >= 3 else { return def }
        return SIMD3<Float>(arr[0], arr[1], arr[2])
    }

    static func vec4(_ arr: [Float]?, default def: SIMD4<Float>) -> SIMD4<Float> {
        guard let arr, arr.count >= 4 else { return def }
        return SIMD4<Float>(arr[0], arr[1], arr[2], arr[3])
    }
}

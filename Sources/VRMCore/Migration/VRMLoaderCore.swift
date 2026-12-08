import Foundation
import VRMGLTF

/// Loads `.vrm` binary data (both VRM 0.x and VRM 1.0) and normalizes it into a unified `VRMDocument`.
public enum VRMLoaderCore {
    public static func load(data: Data) throws -> VRMDocument {
        let glb: GLBContainer
        do {
            glb = try GLBParser.parse(data)
        } catch {
            throw VRMError.invalidGLB(error)
        }

        let gltf: GLTFDocument
        do {
            gltf = try GLTFDocument.decode(from: glb.jsonChunk)
        } catch {
            throw VRMError.invalidJSON(String(describing: error))
        }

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
            return try buildFromVRM1(vrm1: vrm1, gltf: gltf, binaryChunk: glb.binaryChunk)
        }

        if let vrm0Raw = gltf.extensions?["VRM"] {
            let vrm0 = try vrm0Raw.decode(VRM0Extension.self)
            return buildFromVRM0(vrm0: vrm0, gltf: gltf, binaryChunk: glb.binaryChunk)
        }

        throw VRMError.missingVRMExtension
    }

    public static func load(contentsOf url: URL) throws -> VRMDocument {
        let data = try Data(contentsOf: url)
        return try load(data: data)
    }

    // MARK: - Lightweight Metadata & Thumbnail Pre-Load

    /// Extracts VRM version, metadata, and raw thumbnail image bytes from `.vrm` data
    /// without building full humanoid, material, expression, constraint, or SpringBone structures.
    public static func loadMetadata(data: Data) throws -> VRMMetadataPreview {
        let glb: GLBContainer
        do {
            glb = try GLBParser.parse(data)
        } catch {
            throw VRMError.invalidGLB(error)
        }

        let gltf: GLTFDocument
        do {
            gltf = try GLTFDocument.decode(from: glb.jsonChunk)
        } catch {
            throw VRMError.invalidJSON(String(describing: error))
        }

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
    public static func loadMetadata(contentsOf url: URL) throws -> VRMMetadataPreview {
        let layout: GLBChunkLayout
        do {
            layout = try GLBParser.parseChunkLayout(contentsOf: url)
        } catch let glbError as GLBError {
            throw VRMError.invalidGLB(glbError)
        }

        let gltf: GLTFDocument
        do {
            gltf = try GLTFDocument.decode(from: layout.jsonChunk)
        } catch {
            throw VRMError.invalidJSON(String(describing: error))
        }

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

    private static func normalizedVRM0SpecVersion(_ raw: String?) -> String {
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
            guard let commaIndex = uri.firstIndex(of: ",") else { return (nil, image.mimeType) }
            let header = String(uri[uri.index(uri.startIndex, offsetBy: 5)..<commaIndex])
            let mime = header.split(separator: ";").first.map(String.init) ?? image.mimeType
            let payload = String(uri[uri.index(after: commaIndex)...])
            let decoded = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            return (decoded, mime)
        }

        guard let bvIndex = image.bufferView, bvIndex >= 0, bvIndex < gltf.bufferViews.count else {
            return (nil, image.mimeType)
        }
        let view = gltf.bufferViews[bvIndex]
        guard view.byteOffset >= 0, view.byteLength >= 0 else { return (nil, image.mimeType) }

        if view.buffer >= 0, view.buffer < gltf.buffers.count,
           let uri = gltf.buffers[view.buffer].uri, uri.hasPrefix("data:") {
            guard let commaIndex = uri.firstIndex(of: ",") else { return (nil, image.mimeType) }
            let payload = String(uri[uri.index(after: commaIndex)...])
            guard let bin = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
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

    private static func makeVRM1Meta(_ vrm1: VRM1Extension) -> VRMMeta {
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

    private static func makeVRM0Meta(_ vrm0: VRM0Extension, gltf: GLTFDocument) -> VRMMeta {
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

    // MARK: - VRM 1.0 Builder

    private static func buildFromVRM1(
        vrm1: VRM1Extension,
        gltf: GLTFDocument,
        binaryChunk: Data?
    ) throws -> VRMDocument {
        let meta = makeVRM1Meta(vrm1)

        var boneMap: [VRMHumanoidBone: Int] = [:]
        for (name, bone) in vrm1.humanoid.humanBones {
            if let mapped = VRMHumanoidBone(vrm1Name: name) {
                boneMap[mapped] = bone.node
            }
        }
        let humanoid = VRMHumanoid(humanBones: boneMap)

        var expressions: [VRMExpressionKey: VRMExpression] = [:]
        if let presets = vrm1.expressions?.preset {
            for (name, expr) in presets {
                if let preset = VRMExpressionPreset(rawValue: name) {
                    expressions[.preset(preset)] = convertVRM1Expression(expr)
                } else {
                    expressions[.custom(name)] = convertVRM1Expression(expr)
                }
            }
        }
        if let customs = vrm1.expressions?.custom {
            for (name, expr) in customs {
                expressions[.custom(name)] = convertVRM1Expression(expr)
            }
        }

        let lookAt = convertVRM1LookAt(vrm1.lookAt)
        let firstPerson = VRMFirstPerson(
            meshAnnotations: (vrm1.firstPerson?.meshAnnotations ?? []).map {
                VRMFirstPersonAnnotation(
                    node: $0.node,
                    type: VRMFirstPersonType(rawValue: $0.type) ?? .auto
                )
            }
        )

        let springBone: VRMSpringBone
        if let sbRaw = gltf.extensions?["VRMC_springBone"] {
            let sb1 = try sbRaw.decode(VRM1SpringBoneExtension.self)
            springBone = convertVRM1SpringBone(sb1)
        } else {
            springBone = .empty
        }

        let materials = gltf.materials.map { convertVRM1Material($0) }
        let nodeConstraints = extractNodeConstraints(from: gltf)

        return VRMDocument(
            version: .vrm1(specVersion: vrm1.specVersion),
            gltf: gltf,
            binaryChunk: binaryChunk,
            requiresVRM0CoordinateConversion: false,
            meta: meta,
            humanoid: humanoid,
            expressions: expressions,
            lookAt: lookAt,
            firstPerson: firstPerson,
            springBone: springBone,
            materials: materials,
            nodeConstraints: nodeConstraints
        )
    }

    private static func convertVRM1Expression(_ e: VRM1Expression) -> VRMExpression {
        VRMExpression(
            morphTargetBinds: (e.morphTargetBinds ?? []).map {
                VRMMorphTargetBind(node: $0.node, index: $0.index, weight: $0.weight)
            },
            materialColorBinds: (e.materialColorBinds ?? []).compactMap { bind in
                guard let type = VRMMaterialColorType(rawValue: bind.type) else { return nil }
                return VRMMaterialColorBind(material: bind.material, type: type, targetValue: vec4(bind.targetValue, default: SIMD4<Float>(1, 1, 1, 1)))
            },
            textureTransformBinds: (e.textureTransformBinds ?? []).map { bind in
                VRMTextureTransformBind(
                    material: bind.material,
                    scale: vec2(bind.scale, default: SIMD2<Float>(1, 1)),
                    offset: vec2(bind.offset, default: .zero)
                )
            },
            isBinary: e.isBinary ?? false,
            overrideBlink: VRMExpressionOverrideType(rawValue: e.overrideBlink ?? "none") ?? .none,
            overrideLookAt: VRMExpressionOverrideType(rawValue: e.overrideLookAt ?? "none") ?? .none,
            overrideMouth: VRMExpressionOverrideType(rawValue: e.overrideMouth ?? "none") ?? .none
        )
    }

    private static func convertVRM1LookAt(_ l: VRM1LookAt?) -> VRMLookAt {
        guard let l else { return .default }
        return VRMLookAt(
            offsetFromHeadBone: vec3(l.offsetFromHeadBone, default: SIMD3<Float>(0, 0.06, 0)),
            type: VRMLookAtType(rawValue: l.type ?? "bone") ?? .bone,
            rangeMapHorizontalInner: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapHorizontalInner?.inputMaxValue ?? 90,
                outputScale: l.rangeMapHorizontalInner?.outputScale ?? 10
            ),
            rangeMapHorizontalOuter: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapHorizontalOuter?.inputMaxValue ?? 90,
                outputScale: l.rangeMapHorizontalOuter?.outputScale ?? 10
            ),
            rangeMapVerticalDown: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapVerticalDown?.inputMaxValue ?? 90,
                outputScale: l.rangeMapVerticalDown?.outputScale ?? 10
            ),
            rangeMapVerticalUp: VRMLookAtRangeMap(
                inputMaxValue: l.rangeMapVerticalUp?.inputMaxValue ?? 90,
                outputScale: l.rangeMapVerticalUp?.outputScale ?? 10
            )
        )
    }

    private static func convertVRM1SpringBone(_ sb: VRM1SpringBoneExtension) -> VRMSpringBone {
        var colliders: [VRMSpringBoneCollider] = []
        var indexRemap: [Int: Int] = [:]
        colliders.reserveCapacity(sb.colliders.count)

        for (rawIdx, c) in sb.colliders.enumerated() {
            var converted: VRMSpringBoneCollider?
            if let extRaw = c.extensions?["VRMC_springBone_extended_collider"],
               let ext = try? extRaw.decode(VRM1SpringBoneExtendedColliderExtension.self) {
                if let plane = ext.shape.plane {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .plane(
                            offset: vec3(plane.offset, default: .zero),
                            normal: vrmNormalize(vec3(plane.normal, default: SIMD3<Float>(0, 1, 0)))
                        )
                    )
                } else if let extSphere = ext.shape.sphere {
                    let offset = vec3(extSphere.offset, default: .zero)
                    let radius = extSphere.radius ?? 0
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: (extSphere.inside == true)
                            ? .sphereInside(offset: offset, radius: radius)
                            : .sphere(offset: offset, radius: radius)
                    )
                } else if let extCapsule = ext.shape.capsule {
                    let offset = vec3(extCapsule.offset, default: .zero)
                    let radius = extCapsule.radius ?? 0
                    let tail = vec3(extCapsule.tail, default: .zero)
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: (extCapsule.inside == true)
                            ? .capsuleInside(offset: offset, radius: radius, tail: tail)
                            : .capsule(offset: offset, radius: radius, tail: tail)
                    )
                } else if let si = ext.shape.sphereInside {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .sphereInside(offset: vec3(si.offset, default: .zero), radius: si.radius ?? 0)
                    )
                } else if let ci = ext.shape.capsuleInside {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .capsuleInside(
                            offset: vec3(ci.offset, default: .zero),
                            radius: ci.radius ?? 0,
                            tail: vec3(ci.tail, default: .zero)
                        )
                    )
                }
            }
            if converted == nil {
                if let sphere = c.shape.sphere {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .sphere(offset: vec3(sphere.offset, default: .zero), radius: sphere.radius ?? 0)
                    )
                } else if let capsule = c.shape.capsule {
                    converted = VRMSpringBoneCollider(
                        node: c.node,
                        shape: .capsule(
                            offset: vec3(capsule.offset, default: .zero),
                            radius: capsule.radius ?? 0,
                            tail: vec3(capsule.tail, default: .zero)
                        )
                    )
                }
            }
            if let converted {
                indexRemap[rawIdx] = colliders.count
                colliders.append(converted)
            }
        }

        let groups = sb.colliderGroups.map { group in
            VRMSpringBoneColliderGroup(
                name: group.name,
                colliders: group.colliders.compactMap { indexRemap[$0] }
            )
        }

        let springs = sb.springs.map { s in
            VRMSpringBoneSpring(
                name: s.name,
                joints: s.joints.map { j in
                    VRMSpringBoneJoint(
                        node: j.node,
                        hitRadius: j.hitRadius ?? 0,
                        stiffness: j.stiffness ?? 1.0,
                        gravityPower: j.gravityPower ?? 0,
                        gravityDir: vec3(j.gravityDir, default: SIMD3<Float>(0, -1, 0)),
                        dragForce: j.dragForce ?? 0.5
                    )
                },
                colliderGroups: s.colliderGroups,
                center: s.center
            )
        }

        return VRMSpringBone(colliders: colliders, colliderGroups: groups, springs: springs)
    }

    private static func convertVRM1Material(_ mat: GLTFMaterial) -> VRMMaterial {
        let pbr = mat.pbrMetallicRoughness
        let baseColor = vec4(pbr?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
        let emissive = vec3(mat.emissiveFactor, default: .zero)

        if let mtoonRaw = mat.extensions?["VRMC_materials_mtoon"],
           let m = try? mtoonRaw.decode(VRM1MToonExtension.self) {
            let transform = pbr?.baseColorTexture?.textureTransform
            return .mtoon(VRMMToonMaterial(
                name: mat.name,
                alphaMode: mat.alphaMode,
                alphaCutoff: mat.alphaCutoff,
                doubleSided: mat.doubleSided,
                transparentWithZWrite: m.transparentWithZWrite ?? false,
                renderQueueOffsetNumber: m.renderQueueOffsetNumber ?? 0,
                baseColorFactor: baseColor,
                baseColorTextureIndex: pbr?.baseColorTexture?.index,
                shadeColorFactor: vec3(m.shadeColorFactor, default: SIMD3<Float>(1, 1, 1)),
                shadeMultiplyTextureIndex: m.shadeMultiplyTexture?.index,
                shadingShiftFactor: m.shadingShiftFactor ?? 0,
                shadingShiftTextureIndex: m.shadingShiftTexture?.index,
                shadingShiftTextureScale: m.shadingShiftTexture?.scale ?? 1.0,
                shadingToonyFactor: m.shadingToonyFactor ?? 0.9,
                giEqualizationFactor: m.giEqualizationFactor ?? 0.9,
                normalTextureIndex: mat.normalTexture?.index,
                normalTextureScale: mat.normalTexture?.scale ?? 1.0,
                emissiveFactor: emissive,
                emissiveTextureIndex: mat.emissiveTexture?.index,
                emissiveStrength: mat.emissiveStrength,
                matcapFactor: vec3(m.matcapFactor, default: SIMD3<Float>(1, 1, 1)),
                matcapTextureIndex: m.matcapTexture?.index,
                parametricRimColorFactor: vec3(m.parametricRimColorFactor, default: .zero),
                rimMultiplyTextureIndex: m.rimMultiplyTexture?.index,
                rimLightingMixFactor: m.rimLightingMixFactor ?? 1.0,
                parametricRimFresnelPowerFactor: m.parametricRimFresnelPowerFactor ?? 5.0,
                parametricRimLiftFactor: m.parametricRimLiftFactor ?? 0.0,
                outlineWidthMode: VRMMToonOutlineWidthMode(rawValue: m.outlineWidthMode ?? "none") ?? .none,
                outlineWidthFactor: m.outlineWidthFactor ?? 0.0,
                outlineWidthMultiplyTextureIndex: m.outlineWidthMultiplyTexture?.index,
                outlineColorFactor: vec3(m.outlineColorFactor, default: .zero),
                outlineLightingMixFactor: m.outlineLightingMixFactor ?? 1.0,
                uvAnimationMaskTextureIndex: m.uvAnimationMaskTexture?.index,
                uvAnimationScrollXSpeedFactor: m.uvAnimationScrollXSpeedFactor ?? 0.0,
                uvAnimationScrollYSpeedFactor: m.uvAnimationScrollYSpeedFactor ?? 0.0,
                uvAnimationRotationSpeedFactor: m.uvAnimationRotationSpeedFactor ?? 0.0,
                textureScale: vec2(transform?.scale, default: SIMD2<Float>(1, 1)),
                textureOffset: vec2(transform?.offset, default: .zero),
                textureRotation: transform?.rotation ?? 0.0
            ))
        }

        let stdTransform = pbr?.baseColorTexture?.textureTransform
        let std = VRMStandardMaterial(
            name: mat.name,
            alphaMode: mat.alphaMode,
            alphaCutoff: mat.alphaCutoff,
            doubleSided: mat.doubleSided,
            baseColorFactor: baseColor,
            baseColorTextureIndex: pbr?.baseColorTexture?.index,
            metallicFactor: pbr?.metallicFactor ?? 1.0,
            roughnessFactor: pbr?.roughnessFactor ?? 1.0,
            metallicRoughnessTextureIndex: pbr?.metallicRoughnessTexture?.index,
            normalTextureIndex: mat.normalTexture?.index,
            normalTextureScale: mat.normalTexture?.scale ?? 1.0,
            occlusionTextureIndex: mat.occlusionTexture?.index,
            occlusionStrength: mat.occlusionTexture?.strength ?? 1.0,
            emissiveFactor: emissive,
            emissiveTextureIndex: mat.emissiveTexture?.index,
            emissiveStrength: mat.emissiveStrength,
            isUnlit: mat.isUnlit,
            textureScale: vec2(stdTransform?.scale, default: SIMD2<Float>(1, 1)),
            textureOffset: vec2(stdTransform?.offset, default: .zero),
            textureRotation: stdTransform?.rotation ?? 0.0
        )
        return mat.isUnlit ? .unlit(std) : .pbr(std)
    }

    private static func extractNodeConstraints(from gltf: GLTFDocument) -> [VRMNodeConstraint] {
        var result: [VRMNodeConstraint] = []
        for (nodeIndex, node) in gltf.nodes.enumerated() {
            guard let extRaw = node.extensions?["VRMC_node_constraint"],
                  let ext = try? extRaw.decode(VRM1NodeConstraintExtension.self) else {
                continue
            }
            if let roll = ext.constraint.roll, let axis = VRMRollAxis(rawValue: roll.rollAxis) {
                result.append(VRMNodeConstraint(
                    destinationNode: nodeIndex,
                    kind: .roll(source: roll.source, axis: axis, weight: roll.weight ?? 1.0)
                ))
            } else if let aim = ext.constraint.aim, let axis = VRMAimAxis(rawValue: aim.aimAxis) {
                result.append(VRMNodeConstraint(
                    destinationNode: nodeIndex,
                    kind: .aim(source: aim.source, axis: axis, weight: aim.weight ?? 1.0)
                ))
            } else if let rot = ext.constraint.rotation {
                result.append(VRMNodeConstraint(
                    destinationNode: nodeIndex,
                    kind: .rotation(source: rot.source, weight: rot.weight ?? 1.0)
                ))
            }
        }
        return result
    }

    // MARK: - VRM 0.x -> VRM 1.0 Migration Engine

    private static func buildFromVRM0(
        vrm0: VRM0Extension,
        gltf: GLTFDocument,
        binaryChunk: Data?
    ) -> VRMDocument {
        // 1. Meta migration
        let meta = makeVRM0Meta(vrm0, gltf: gltf)

        // 2. Humanoid migration
        var boneMap: [VRMHumanoidBone: Int] = [:]
        for hb in vrm0.humanoid?.humanBones ?? [] {
            if hb.node >= 0, hb.node < gltf.nodes.count, let bone = VRMHumanoidBone(vrm0Name: hb.bone) {
                boneMap[bone] = hb.node
            }
        }
        let humanoid = VRMHumanoid(humanBones: boneMap)

        // Build meshIndex -> [nodeIndex] lookup for VRM 0.x mesh-indexed binds/annotations
        var meshToNodes: [Int: [Int]] = [:]
        for (nodeIdx, node) in gltf.nodes.enumerated() {
            if let meshIdx = node.mesh {
                meshToNodes[meshIdx, default: []].append(nodeIdx)
            }
        }

        // Build materialName -> materialIndex lookup
        var materialNameToIndex: [String: Int] = [:]
        for (idx, mat) in gltf.materials.enumerated() {
            if let name = mat.name, materialNameToIndex[name] == nil {
                materialNameToIndex[name] = idx
            }
        }

        // 3. Expressions (BlendShapeMaster -> VRM 1.0 Expressions)
        var expressions: [VRMExpressionKey: VRMExpression] = [:]
        for group in vrm0.blendShapeMaster?.blendShapeGroups ?? [] {
            let key = mapVRM0PresetKey(presetName: group.presetName, fallbackName: group.name)
            var morphBinds: [VRMMorphTargetBind] = []
            for bind in group.binds {
                let normalizedWeight = bind.weight / 100.0
                for nodeIdx in meshToNodes[bind.mesh] ?? [] {
                    morphBinds.append(VRMMorphTargetBind(node: nodeIdx, index: bind.index, weight: normalizedWeight))
                }
            }

            var colorBinds: [VRMMaterialColorBind] = []
            var uvBinds: [VRMTextureTransformBind] = []
            var seenUVMaterials = Set<Int>()
            for mv in group.materialValues {
                guard let matIdx = materialNameToIndex[mv.materialName] else { continue }
                if mv.propertyName == "_MainTex_ST" && mv.targetValue.count >= 4 {
                    if seenUVMaterials.insert(matIdx).inserted {
                        let scaleX = mv.targetValue[0]
                        let scaleY = mv.targetValue[1]
                        let offsetX = mv.targetValue[2]
                        let offsetY = 1.0 - mv.targetValue[3] - scaleY
                        uvBinds.append(VRMTextureTransformBind(
                            material: matIdx,
                            scale: SIMD2<Float>(scaleX, scaleY),
                            offset: SIMD2<Float>(offsetX, offsetY)
                        ))
                    }
                } else if mv.propertyName == "_MainTex_ST_S" && mv.targetValue.count >= 4 {
                    if seenUVMaterials.insert(matIdx).inserted {
                        uvBinds.append(VRMTextureTransformBind(
                            material: matIdx,
                            scale: SIMD2<Float>(mv.targetValue[0], 1.0),
                            offset: SIMD2<Float>(mv.targetValue[2], 0.0)
                        ))
                    }
                } else if mv.propertyName == "_MainTex_ST_T" && mv.targetValue.count >= 4 {
                    if seenUVMaterials.insert(matIdx).inserted {
                        let scaleY = mv.targetValue[1]
                        uvBinds.append(VRMTextureTransformBind(
                            material: matIdx,
                            scale: SIMD2<Float>(1.0, scaleY),
                            offset: SIMD2<Float>(0.0, 1.0 - mv.targetValue[3] - scaleY)
                        ))
                    }
                } else if let colorType = mapVRM0MaterialPropertyColorType(mv.propertyName) {
                    colorBinds.append(VRMMaterialColorBind(
                        material: matIdx,
                        type: colorType,
                        targetValue: vec4(mv.targetValue, default: SIMD4<Float>(1, 1, 1, 1))
                    ))
                }
            }

            if expressions[key] == nil {
                expressions[key] = VRMExpression(
                    morphTargetBinds: morphBinds,
                    materialColorBinds: colorBinds,
                    textureTransformBinds: uvBinds,
                    isBinary: group.isBinary ?? false
                )
            }
        }

        // 4. FirstPerson & LookAt migration (applying VRM 0 -> 1 coordinate conversion on offset)
        let fp0 = vrm0.firstPerson
        let offset0 = fp0?.firstPersonBoneOffset?.simd ?? SIMD3<Float>(0, 0.06, 0)
        var lookAtOffset1 = VRMCoordinateConverter.convertVRM0JSONVector3ToVRM1(offset0)
        if let fpBone = fp0?.firstPersonBone,
           let headIdx = humanoid.nodeIndex(for: .head),
           fpBone != headIdx,
           fpBone >= 0, fpBone < gltf.nodes.count,
           headIdx >= 0, headIdx < gltf.nodes.count {
            var restTransforms: [VRMTransform] = []
            restTransforms.reserveCapacity(gltf.nodes.count)
            var parents = [Int?](repeating: nil, count: gltf.nodes.count)
            var children = [[Int]](repeating: [], count: gltf.nodes.count)
            for (idx, node) in gltf.nodes.enumerated() {
                var transform: VRMTransform
                if let mat = node.matrix, mat.count == 16 {
                    transform = VRMMatrix4x4(columnMajor: mat).decomposedTransform()
                } else {
                    let t = node.translation.flatMap { $0.count >= 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil } ?? .zero
                    let r = node.rotation.map { VRMQuaternion(array: $0).normalized } ?? .identity
                    let sc = node.scale.flatMap { $0.count >= 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil } ?? SIMD3<Float>(1, 1, 1)
                    transform = VRMTransform(translation: t, rotation: r, scale: sc)
                }
                transform = VRMCoordinateConverter.convertVRM0TransformToVRM1(transform)
                restTransforms.append(transform)
                for c in node.children where c >= 0 && c < gltf.nodes.count {
                    parents[c] = idx
                    children[idx].append(c)
                }
            }
            let restGraph = VRMNodeGraph(restTransforms: restTransforms, parents: parents, children: children)
            let fpPos = restGraph.modelMatrices[fpBone].transformPoint(.zero)
            let localDelta = restGraph.modelMatrices[headIdx].inverse.transformPoint(fpPos)
            lookAtOffset1 += localDelta
        }
        let lookAtType: VRMLookAtType = (fp0?.lookAtTypeName?.lowercased() == "blendshape") ? .expression : .bone
        let defaultOutputScale: Float = (lookAtType == .expression) ? 1.0 : 10.0
        let lookAt = VRMLookAt(
            offsetFromHeadBone: lookAtOffset1,
            type: lookAtType,
            rangeMapHorizontalInner: makeRangeMap(from: fp0?.lookAtHorizontalInner, defaultOutputScale: defaultOutputScale),
            rangeMapHorizontalOuter: makeRangeMap(from: fp0?.lookAtHorizontalOuter, defaultOutputScale: defaultOutputScale),
            rangeMapVerticalDown: makeRangeMap(from: fp0?.lookAtVerticalDown, defaultOutputScale: defaultOutputScale),
            rangeMapVerticalUp: makeRangeMap(from: fp0?.lookAtVerticalUp, defaultOutputScale: defaultOutputScale)
        )

        var fpAnnotations: [VRMFirstPersonAnnotation] = []
        for ann in fp0?.meshAnnotations ?? [] {
            let fpType = mapVRM0FirstPersonFlag(ann.firstPersonFlag ?? "Auto")
            for nodeIdx in meshToNodes[ann.mesh] ?? [] {
                fpAnnotations.append(VRMFirstPersonAnnotation(node: nodeIdx, type: fpType))
            }
        }
        let firstPerson = VRMFirstPerson(meshAnnotations: fpAnnotations)

        // 5. SpringBone migration (secondaryAnimation -> VRMC_springBone)
        let springBone = migrateVRM0SpringBone(vrm0.secondaryAnimation, gltf: gltf)

        // 6. Material migration (VRM0 materialProperties -> VRMMToonMaterial)
        let materials = migrateVRM0Materials(vrm0.materialProperties, gltf: gltf)

        return VRMDocument(
            version: .vrm0(specVersion: normalizedVRM0SpecVersion(vrm0.specVersion)),
            gltf: gltf,
            binaryChunk: binaryChunk,
            requiresVRM0CoordinateConversion: true,
            meta: meta,
            humanoid: humanoid,
            expressions: expressions,
            lookAt: lookAt,
            firstPerson: firstPerson,
            springBone: springBone,
            materials: materials,
            nodeConstraints: []
        )
    }

    private static func mapVRM0PresetKey(presetName: String?, fallbackName: String?) -> VRMExpressionKey {
        func matchPreset(_ raw: String) -> VRMExpressionPreset? {
            switch raw.lowercased() {
            case "joy": return .happy
            case "angry": return .angry
            case "sorrow": return .sad
            case "fun": return .relaxed
            case "surprised": return .surprised
            case "a": return .aa
            case "i": return .ih
            case "u": return .ou
            case "e": return .ee
            case "o": return .oh
            case "blink": return .blink
            case "blink_l": return .blinkLeft
            case "blink_r": return .blinkRight
            case "lookup": return .lookUp
            case "lookdown": return .lookDown
            case "lookleft": return .lookLeft
            case "lookright": return .lookRight
            case "neutral": return .neutral
            default: return nil
            }
        }
        let rawPreset = (presetName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawPreset.isEmpty && rawPreset.lowercased() != "unknown",
           let preset = matchPreset(rawPreset) {
            return .preset(preset)
        }
        if let fallback = fallbackName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty,
           let preset = matchPreset(fallback) {
            return .preset(preset)
        }
        return .custom(fallbackName ?? presetName ?? "unknown")
    }

    private static func mapVRM0MaterialPropertyColorType(_ propertyName: String) -> VRMMaterialColorType? {
        switch propertyName {
        case "_Color": return .color
        case "_ShadeColor": return .shadeColor
        case "_EmissionColor": return .emissionColor
        case "_RimColor": return .rimColor
        case "_OutlineColor": return .outlineColor
        default: return nil
        }
    }

    private static func mapVRM0FirstPersonFlag(_ flag: String) -> VRMFirstPersonType {
        switch flag.lowercased() {
        case "firstpersononly": return .firstPersonOnly
        case "thirdpersononly": return .thirdPersonOnly
        case "both": return .both
        default: return .auto
        }
    }

    private static func migrateVRM0SpringBone(
        _ sec: VRM0SecondaryAnimation?,
        gltf: GLTFDocument
    ) -> VRMSpringBone {
        guard let sec else { return .empty }
        var colliders: [VRMSpringBoneCollider] = []
        var colliderGroups: [VRMSpringBoneColliderGroup] = []

        for cg in sec.colliderGroups {
            var indices: [Int] = []
            if let nodeIdx = cg.node, nodeIdx >= 0, nodeIdx < gltf.nodes.count {
                for c in cg.colliders {
                    let offset0 = c.offset?.simd ?? .zero
                    let offset1 = VRMCoordinateConverter.convertVRM0JSONVector3ToVRM1(offset0)
                    let idx = colliders.count
                    colliders.append(VRMSpringBoneCollider(
                        node: nodeIdx,
                        shape: .sphere(offset: offset1, radius: c.radius ?? 0)
                    ))
                    indices.append(idx)
                }
            }
            colliderGroups.append(VRMSpringBoneColliderGroup(colliders: indices))
        }

        var springs: [VRMSpringBoneSpring] = []
        for bg in sec.boneGroups {
            let gravityDir1 = VRMCoordinateConverter.convertVRM0JSONVector3ToVRM1(
                bg.gravityDir?.simd ?? SIMD3<Float>(0, -1, 0)
            )
            let centerNode: Int? = (bg.center ?? -1) >= 0 ? bg.center : nil
            for rootBone in bg.bones {
                let branches = expandBoneBranches(rootNode: rootBone, nodes: gltf.nodes)
                for chainNodes in branches {
                    let joints = chainNodes.map { nodeIdx in
                        VRMSpringBoneJoint(
                            node: nodeIdx,
                            hitRadius: bg.hitRadius ?? 0.02,
                            stiffness: bg.stiffiness ?? 1.0,
                            gravityPower: bg.gravityPower ?? 0.0,
                            gravityDir: gravityDir1,
                            dragForce: bg.dragForce ?? 0.4
                        )
                    }
                    if !joints.isEmpty {
                        springs.append(VRMSpringBoneSpring(
                            name: bg.comment,
                            joints: joints,
                            colliderGroups: bg.colliderGroups,
                            center: centerNode,
                            hasVirtualTail: true
                        ))
                    }
                }
            }
        }

        return VRMSpringBone(colliders: colliders, colliderGroups: colliderGroups, springs: springs)
    }

    /// VRM 0.x specifies only root bones; expands every root-to-leaf branch into non-overlapping chains
    /// so shared ancestor bones are owned by a single spring and never clobbered by sibling branches.
    private static func expandBoneBranches(rootNode: Int, nodes: [GLTFNode]) -> [[Int]] {
        guard rootNode >= 0, rootNode < nodes.count else { return [] }
        var branches: [[Int]] = []
        var visited = Set<Int>()
        func walk(_ node: Int, currentChain: [Int]) {
            guard node >= 0, node < nodes.count, visited.insert(node).inserted else { return }
            let nextChain = currentChain + [node]
            let validChildren = nodes[node].children.filter { $0 >= 0 && $0 < nodes.count && !visited.contains($0) }
            if validChildren.isEmpty {
                branches.append(nextChain)
            } else {
                walk(validChildren[0], currentChain: nextChain)
                for sibling in validChildren.dropFirst() {
                    walk(sibling, currentChain: [])
                }
            }
        }
        walk(rootNode, currentChain: [])
        return branches
    }

    private static func migrateVRM0Materials(
        _ props: [VRM0MaterialProperty],
        gltf: GLTFDocument
    ) -> [VRMMaterial] {
        // Precompute UniVRM-compatible renderQueueOffsetNumber mappings:
        // Transparent -> [-9, 0], TransparentWithZWrite -> [0, +9], Opaque/Cutout -> 0.
        var transparentQueues: Set<Int> = []
        var transparentZWriteQueues: Set<Int> = []
        for p in props {
            if p.shader == "VRM/UnlitTransparentZWrite" {
                let rq = (p.renderQueue ?? -1) >= 0 ? (p.renderQueue ?? 2501) : 2501
                transparentZWriteQueues.insert(rq)
            } else if p.shader == "VRM/MToon" {
                let (alphaMode, zWrite) = resolveVRM0MToonBlendMode(p, fallbackAlphaMode: .opaque)
                if alphaMode == .blend {
                    if zWrite {
                        let rq = (p.renderQueue ?? -1) >= 0 ? (p.renderQueue ?? 2501) : 2501
                        transparentZWriteQueues.insert(rq)
                    } else {
                        let rq = (p.renderQueue ?? -1) >= 0 ? (p.renderQueue ?? 3000) : 3000
                        transparentQueues.insert(rq)
                    }
                }
            }
        }
        let sortedTransparent = transparentQueues.sorted()
        let sortedTransparentZWrite = transparentZWriteQueues.sorted()
        var transparentMap: [Int: Int] = [:]
        for (i, rq) in sortedTransparent.enumerated() {
            transparentMap[rq] = max(-9, i - (sortedTransparent.count - 1))
        }
        var transparentZWriteMap: [Int: Int] = [:]
        for (i, rq) in sortedTransparentZWrite.enumerated() {
            transparentZWriteMap[rq] = min(9, i)
        }

        return gltf.materials.enumerated().map { idx, gltfMat in
            guard idx < props.count else {
                return convertVRM1Material(gltfMat)
            }
            let p = props[idx]

            // VRM 0.x vectorProperties["_MainTex"] stores [offsetX, offsetY, scaleX, scaleY] (UniVRM MigrationMToonMaterial).
            let mainTexST = p.vectorProperties["_MainTex"]
            let uvScale: SIMD2<Float>
            let uvOffset: SIMD2<Float>
            if let st = mainTexST, st.count >= 4 {
                uvScale = SIMD2<Float>(st[2], st[3])
                uvOffset = SIMD2<Float>(st[0], 1.0 - st[1] - uvScale.y)
            } else {
                uvScale = SIMD2<Float>(1, 1)
                uvOffset = .zero
            }

            if p.shader == "VRM/UnlitTransparentZWrite" {
                // Per UniVRM MigrationUnlitTransparentZWriteMaterial, migrate to MToon 1.0 with transparentWithZWrite
                // because KHR_materials_unlit does not support depth-writing transparency.
                let linearColor: SIMD4<Float>
                if let raw = p.vectorProperties["_Color"], raw.count >= 4 {
                    linearColor = sRGBToLinear4(SIMD4<Float>(raw[0], raw[1], raw[2], raw[3]))
                } else {
                    linearColor = vec4(gltfMat.pbrMetallicRoughness?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
                }
                let mainTexIdx = p.textureProperties["_MainTex"] ?? gltfMat.pbrMetallicRoughness?.baseColorTexture?.index
                let cullMode = Int(p.floatProperties["_CullMode"] ?? 2)
                let doubleSided = (cullMode == 0 || cullMode == 1) || gltfMat.doubleSided
                let rqKey = (p.renderQueue ?? -1) >= 0 ? (p.renderQueue ?? 2501) : 2501
                let rqOffset = transparentZWriteMap[rqKey] ?? 0
                return .mtoon(VRMMToonMaterial(
                    name: p.name ?? gltfMat.name,
                    alphaMode: .blend,
                    alphaCutoff: p.floatProperties["_Cutoff"] ?? gltfMat.alphaCutoff,
                    doubleSided: doubleSided,
                    transparentWithZWrite: true,
                    renderQueueOffsetNumber: rqOffset,
                    baseColorFactor: SIMD4<Float>(0, 0, 0, linearColor.w),
                    baseColorTextureIndex: mainTexIdx,
                    shadeColorFactor: .zero,
                    shadeMultiplyTextureIndex: nil,
                    shadingShiftFactor: 0.0,
                    shadingToonyFactor: 0.9,
                    giEqualizationFactor: 0.9,
                    emissiveFactor: SIMD3<Float>(linearColor.x, linearColor.y, linearColor.z),
                    emissiveTextureIndex: mainTexIdx,
                    emissiveStrength: 1.0,
                    matcapFactor: .zero,
                    parametricRimColorFactor: .zero,
                    rimLightingMixFactor: 1.0,
                    outlineWidthMode: .none,
                    outlineWidthFactor: 0.0,
                    textureScale: uvScale,
                    textureOffset: uvOffset
                ))
            }

            if p.shader == "VRM/UnlitTexture"
                || p.shader == "VRM/UnlitCutout"
                || p.shader == "VRM/UnlitTransparent"
                || p.shader == "Unlit/Color"
                || p.shader == "Unlit/Texture"
                || p.shader == "Unlit/Transparent"
                || p.shader == "Unlit/Transparent Cutout" {
                let alphaMode: GLTFAlphaMode
                switch p.shader {
                case "VRM/UnlitCutout", "Unlit/Transparent Cutout":
                    alphaMode = .mask
                case "VRM/UnlitTransparent", "Unlit/Transparent":
                    alphaMode = .blend
                default:
                    alphaMode = .opaque
                }
                let baseColor: SIMD4<Float>
                if let raw = p.vectorProperties["_Color"], raw.count >= 4 {
                    baseColor = sRGBToLinear4(SIMD4<Float>(raw[0], raw[1], raw[2], raw[3]))
                } else {
                    baseColor = vec4(gltfMat.pbrMetallicRoughness?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
                }
                let cullMode = Int(p.floatProperties["_CullMode"] ?? 2)
                return .unlit(VRMStandardMaterial(
                    name: p.name ?? gltfMat.name,
                    alphaMode: alphaMode,
                    alphaCutoff: p.floatProperties["_Cutoff"] ?? gltfMat.alphaCutoff,
                    doubleSided: (cullMode == 0 || cullMode == 1) || gltfMat.doubleSided,
                    baseColorFactor: baseColor,
                    baseColorTextureIndex: p.textureProperties["_MainTex"] ?? gltfMat.pbrMetallicRoughness?.baseColorTexture?.index,
                    emissiveFactor: vec3(gltfMat.emissiveFactor, default: .zero),
                    emissiveTextureIndex: gltfMat.emissiveTexture?.index,
                    emissiveStrength: gltfMat.emissiveStrength,
                    isUnlit: true,
                    transparentWithZWrite: false,
                    textureScale: uvScale,
                    textureOffset: uvOffset
                ))
            }

            guard p.shader == "VRM/MToon" else {
                return convertVRM1Material(gltfMat)
            }

            let toony0 = p.floatProperties["_ShadeToony"] ?? 0.9
            let shift0 = p.floatProperties["_ShadeShift"] ?? 0.0
            let (shadingShift1, shadingToony1) = migrateMToon0Shading(shift0: shift0, toony0: toony0)

            let outlineModeRaw = Int(p.floatProperties["_OutlineWidthMode"] ?? 0)
            let outlineMode: VRMMToonOutlineWidthMode
            let outlineWidthFactor: Float
            switch outlineModeRaw {
            case 1:
                outlineMode = .worldCoordinates
                outlineWidthFactor = (p.floatProperties["_OutlineWidth"] ?? 0.5) * 0.01
            case 2:
                outlineMode = .screenCoordinates
                // VRM 0.x screenCoordinates width is % of half viewport height; VRM 1.0 uses full viewport height.
                outlineWidthFactor = (p.floatProperties["_OutlineWidth"] ?? 0.5) * 0.005
            default:
                outlineMode = .none
                outlineWidthFactor = 0.0
            }

            let (alphaMode, transparentWithZWrite) = resolveVRM0MToonBlendMode(p, fallbackAlphaMode: gltfMat.alphaMode)

            let cullMode = Int(p.floatProperties["_CullMode"] ?? 2)
            let doubleSided = (cullMode == 0 || cullMode == 1) || gltfMat.doubleSided

            // VRM 0.x _Color, _ShadeColor, _RimColor, _OutlineColor are sRGB; _EmissionColor is Linear HDR.
            let baseColor: SIMD4<Float>
            if let raw = p.vectorProperties["_Color"], raw.count >= 4 {
                baseColor = sRGBToLinear4(SIMD4<Float>(raw[0], raw[1], raw[2], raw[3]))
            } else {
                baseColor = vec4(gltfMat.pbrMetallicRoughness?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
            }
            let shadeColor: SIMD3<Float>
            if let raw = p.vectorProperties["_ShadeColor"], raw.count >= 3 {
                shadeColor = sRGBToLinear3(SIMD3<Float>(raw[0], raw[1], raw[2]))
            } else {
                shadeColor = sRGBToLinear3(SIMD3<Float>(0.97, 0.81, 0.86))
            }
            let rimColor: SIMD3<Float>
            if let raw = p.vectorProperties["_RimColor"], raw.count >= 3 {
                rimColor = sRGBToLinear3(SIMD3<Float>(raw[0], raw[1], raw[2]))
            } else {
                rimColor = .zero
            }
            let outlineColor: SIMD3<Float>
            if let raw = p.vectorProperties["_OutlineColor"], raw.count >= 3 {
                outlineColor = sRGBToLinear3(SIMD3<Float>(raw[0], raw[1], raw[2]))
            } else {
                outlineColor = .zero
            }
            let rawEmissive = vec3(p.vectorProperties["_EmissionColor"], default: vec3(gltfMat.emissiveFactor, default: .zero))
            let maxEmissive = max(rawEmissive.x, max(rawEmissive.y, rawEmissive.z))
            let emissiveStrength: Float = maxEmissive > 1.0 ? maxEmissive : gltfMat.emissiveStrength
            let emissiveColor: SIMD3<Float> = maxEmissive > 1.0 ? (rawEmissive / maxEmissive) : rawEmissive

            let rqOffset: Int
            if alphaMode == .blend {
                if transparentWithZWrite {
                    let rqKey = (p.renderQueue ?? -1) >= 0 ? (p.renderQueue ?? 2501) : 2501
                    rqOffset = transparentZWriteMap[rqKey] ?? 0
                } else {
                    let rqKey = (p.renderQueue ?? -1) >= 0 ? (p.renderQueue ?? 3000) : 3000
                    rqOffset = transparentMap[rqKey] ?? 0
                }
            } else {
                rqOffset = 0
            }

            let mainTexIdx = p.textureProperties["_MainTex"] ?? gltfMat.pbrMetallicRoughness?.baseColorTexture?.index
            let matcapTexIdx = p.textureProperties["_SphereAdd"]
            let giEq = min(max(1.0 - (p.floatProperties["_IndirectLightIntensity"] ?? 0.1), 0.0), 1.0)

            return .mtoon(VRMMToonMaterial(
                name: p.name ?? gltfMat.name,
                alphaMode: alphaMode,
                alphaCutoff: p.floatProperties["_Cutoff"] ?? gltfMat.alphaCutoff,
                doubleSided: doubleSided,
                transparentWithZWrite: transparentWithZWrite,
                renderQueueOffsetNumber: rqOffset,
                baseColorFactor: baseColor,
                baseColorTextureIndex: mainTexIdx,
                shadeColorFactor: shadeColor,
                // Per UniVRM MigrationMToonMaterial: fallback to _MainTex when _ShadeTexture is omitted.
                shadeMultiplyTextureIndex: p.textureProperties["_ShadeTexture"] ?? mainTexIdx,
                shadingShiftFactor: shadingShift1,
                shadingToonyFactor: shadingToony1,
                giEqualizationFactor: giEq,
                normalTextureIndex: p.textureProperties["_BumpMap"] ?? gltfMat.normalTexture?.index,
                normalTextureScale: p.floatProperties["_BumpScale"] ?? 1.0,
                emissiveFactor: emissiveColor,
                emissiveTextureIndex: p.textureProperties["_EmissionMap"] ?? gltfMat.emissiveTexture?.index,
                emissiveStrength: emissiveStrength,
                matcapFactor: matcapTexIdx != nil ? SIMD3<Float>(1, 1, 1) : .zero,
                matcapTextureIndex: matcapTexIdx,
                parametricRimColorFactor: rimColor,
                rimMultiplyTextureIndex: p.textureProperties["_RimTexture"],
                // Per UniVRM MigrationMToonMaterial: MToon 1.0 applies rimLightingMix to both rim and MatCap.
                rimLightingMixFactor: 1.0,
                parametricRimFresnelPowerFactor: p.floatProperties["_RimFresnelPower"] ?? 1.0,
                parametricRimLiftFactor: p.floatProperties["_RimLift"] ?? 0.0,
                outlineWidthMode: outlineMode,
                outlineWidthFactor: outlineWidthFactor,
                outlineWidthMultiplyTextureIndex: p.textureProperties["_OutlineWidthTexture"],
                outlineColorFactor: outlineColor,
                outlineLightingMixFactor: Int(p.floatProperties["_OutlineColorMode"] ?? 0) == 0 ? 0.0 : (p.floatProperties["_OutlineLightingMix"] ?? 1.0),
                uvAnimationMaskTextureIndex: p.textureProperties["_UvAnimMaskTexture"],
                uvAnimationScrollXSpeedFactor: p.floatProperties["_UvAnimScrollX"] ?? 0.0,
                uvAnimationScrollYSpeedFactor: -(p.floatProperties["_UvAnimScrollY"] ?? 0.0),
                uvAnimationRotationSpeedFactor: (p.floatProperties["_UvAnimRotation"] ?? 0.0) * 2.0 * Float.pi,
                textureScale: uvScale,
                textureOffset: uvOffset
            ))
        }
    }

    private static func resolveVRM0MToonBlendMode(
        _ p: VRM0MaterialProperty,
        fallbackAlphaMode: GLTFAlphaMode
    ) -> (alphaMode: GLTFAlphaMode, transparentWithZWrite: Bool) {
        if let blendModeRaw = p.floatProperties["_BlendMode"] {
            switch Int(blendModeRaw.rounded()) {
            case 0: return (.opaque, false)
            case 1: return (.mask, false)
            case 2: return (.blend, false)
            case 3: return (.blend, true)
            default: break
            }
        }
        switch p.tagMap["RenderType"] {
        case "TransparentCutout":
            return (.mask, false)
        case "Transparent":
            return (.blend, (p.floatProperties["_ZWrite"] ?? 0) > 0.5)
        case "Opaque":
            return (.opaque, false)
        default:
            if p.keywordMap["_ALPHATEST_ON"] == true {
                return (.mask, false)
            }
            if p.keywordMap["_ALPHABLEND_ON"] == true {
                return (.blend, (p.floatProperties["_ZWrite"] ?? 0) > 0.5)
            }
            return (fallbackAlphaMode, false)
        }
    }

    /// IEC 61966-2-1 sRGB -> Linear RGB transfer function for VRM 0.x material colors.
    public static func sRGBToLinear(_ c: Float) -> Float {
        let clamped = max(c, 0.0)
        if clamped <= 0.04045 {
            return clamped / 12.92
        }
        return pow((clamped + 0.055) / 1.055, 2.4)
    }

    private static func sRGBToLinear3(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(sRGBToLinear(v.x), sRGBToLinear(v.y), sRGBToLinear(v.z))
    }

    private static func sRGBToLinear4(_ v: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(sRGBToLinear(v.x), sRGBToLinear(v.y), sRGBToLinear(v.z), v.w)
    }

    /// Exact algebraic migration from MToon 0.x (`_ShadeShift`, `_ShadeToony`) to MToon 1.0
    /// (`shadingShiftFactor`, `shadingToonyFactor`), preserving identical ramp `[edge0, edge1]`.
    public static func migrateMToon0Shading(shift0: Float, toony0: Float) -> (shadingShift: Float, shadingToony: Float) {
        let clampedToony = min(max(toony0, 0.0), 1.0)
        let clampedShift = min(max(shift0, -1.0), 1.0)
        let min0 = clampedShift
        let max0 = clampedShift + (1.0 - clampedShift) * (1.0 - clampedToony)
        let center = (min0 + max0) * 0.5
        let halfWidth = (max0 - min0) * 0.5
        let shift1 = min(max(-center, -1.0), 1.0)
        let toony1 = min(max(1.0 - halfWidth, 0.0), 1.0)
        return (shift1, toony1)
    }

    private static func makeRangeMap(from degreeMap: VRM0DegreeMap?, defaultOutputScale: Float = 10) -> VRMLookAtRangeMap {
        var keyframes: [VRMCurveKeyframe]?
        if let curve = degreeMap?.curve, curve.count >= 8, curve.count % 4 == 0 {
            var parsed: [VRMCurveKeyframe] = []
            for i in stride(from: 0, to: curve.count, by: 4) {
                parsed.append(VRMCurveKeyframe(
                    time: curve[i],
                    value: curve[i + 1],
                    inTangent: curve[i + 2],
                    outTangent: curve[i + 3]
                ))
            }
            keyframes = parsed
        }
        return VRMLookAtRangeMap(
            inputMaxValue: degreeMap?.xRange ?? 90,
            outputScale: degreeMap?.yRange ?? defaultOutputScale,
            curveKeyframes: keyframes
        )
    }

    // MARK: - Vector Helpers

    private static func vec2(_ arr: [Float]?, default def: SIMD2<Float>) -> SIMD2<Float> {
        guard let arr, arr.count >= 2 else { return def }
        return SIMD2<Float>(arr[0], arr[1])
    }

    private static func vec3(_ arr: [Float]?, default def: SIMD3<Float>) -> SIMD3<Float> {
        guard let arr, arr.count >= 3 else { return def }
        return SIMD3<Float>(arr[0], arr[1], arr[2])
    }

    private static func vec4(_ arr: [Float]?, default def: SIMD4<Float>) -> SIMD4<Float> {
        guard let arr, arr.count >= 4 else { return def }
        return SIMD4<Float>(arr[0], arr[1], arr[2], arr[3])
    }
}

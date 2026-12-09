import Foundation
import VRMGLTF

/// Serializes a normalized `VRMDocument` into a spec-compliant VRM 1.0 `.vrm` (GLB 2.0) binary.
public enum VRMExporter {
    public static func exportVRM1(document: VRMDocument) throws -> Data {
        let encoder = JSONEncoder()

        // Encode existing glTF structure to mutable JSON dictionary, then inject VRM 1.0 extensions
        let gltfData = try encoder.encode(document.gltf)
        guard var rootObj = try JSONSerialization.jsonObject(with: gltfData) as? [String: Any] else {
            throw VRMError.invalidJSON("Failed to serialize glTF root object.")
        }

        // Update extensionsUsed
        var extUsed = Set((rootObj["extensionsUsed"] as? [String]) ?? [])
        extUsed.remove("VRM")
        extUsed.insert("VRMC_vrm")
        if !document.springBone.springs.isEmpty || !document.springBone.colliders.isEmpty {
            extUsed.insert("VRMC_springBone")
        }
        let hasExtendedCollider = document.springBone.colliders.contains {
            switch $0.shape {
            case .plane, .sphereInside, .capsuleInside: return true
            case .sphere, .capsule: return false
            }
        }
        if hasExtendedCollider {
            extUsed.insert("VRMC_springBone_extended_collider")
        }
        if document.materials.contains(where: { if case .mtoon = $0 { return true }; return false }) {
            extUsed.insert("VRMC_materials_mtoon")
        }
        if document.materials.contains(where: { if case .unlit = $0 { return true }; return false }) {
            extUsed.insert("KHR_materials_unlit")
        }
        let hasMToonTexTransform = document.materials.contains {
            if case .mtoon(let m) = $0 {
                return m.textureScale != SIMD2<Float>(1, 1) || m.textureOffset != .zero
            }
            return false
        }
        if hasMToonTexTransform {
            extUsed.insert("KHR_texture_transform")
        }
        if !document.nodeConstraints.isEmpty {
            extUsed.insert("VRMC_node_constraint")
        }
        rootObj["extensionsUsed"] = Array(extUsed).sorted()

        // Root extensions
        var rootExts = (rootObj["extensions"] as? [String: Any]) ?? [:]
        rootExts.removeValue(forKey: "VRM")
        rootExts["VRMC_vrm"] = try encodeToDictionary(makeVRMCVRM(document), encoder: encoder)
        if !document.springBone.springs.isEmpty || !document.springBone.colliders.isEmpty {
            rootExts["VRMC_springBone"] = try encodeToDictionary(makeSpringBone(document.springBone, encoder: encoder), encoder: encoder)
        }
        rootObj["extensions"] = rootExts

        // Material extensions & synced core glTF material fields (MToon, Unlit, PBR)
        if var mats = rootObj["materials"] as? [[String: Any]] {
            for idx in 0..<min(mats.count, document.materials.count) {
                switch document.materials[idx] {
                case .mtoon(let mtoon):
                    mats[idx]["alphaMode"] = mtoon.alphaMode.rawValue
                    if mtoon.alphaMode == .mask {
                        mats[idx]["alphaCutoff"] = mtoon.alphaCutoff
                    }
                    mats[idx]["doubleSided"] = mtoon.doubleSided
                    var pbr = (mats[idx]["pbrMetallicRoughness"] as? [String: Any]) ?? [:]
                    pbr["baseColorFactor"] = [mtoon.baseColorFactor.x, mtoon.baseColorFactor.y, mtoon.baseColorFactor.z, mtoon.baseColorFactor.w]
                    if mtoon.textureScale != SIMD2<Float>(1, 1) || mtoon.textureOffset != .zero,
                       var baseTex = pbr["baseColorTexture"] as? [String: Any] {
                        var texExts = (baseTex["extensions"] as? [String: Any]) ?? [:]
                        texExts["KHR_texture_transform"] = [
                            "offset": [mtoon.textureOffset.x, mtoon.textureOffset.y],
                            "scale": [mtoon.textureScale.x, mtoon.textureScale.y],
                        ]
                        baseTex["extensions"] = texExts
                        pbr["baseColorTexture"] = baseTex
                    }
                    mats[idx]["pbrMetallicRoughness"] = pbr
                    var matExts = (mats[idx]["extensions"] as? [String: Any]) ?? [:]
                    matExts["VRMC_materials_mtoon"] = try encodeToDictionary(makeMToon(mtoon), encoder: encoder)
                    mats[idx]["extensions"] = matExts
                case .unlit(let std):
                    mats[idx]["alphaMode"] = std.alphaMode.rawValue
                    if std.alphaMode == .mask {
                        mats[idx]["alphaCutoff"] = std.alphaCutoff
                    }
                    mats[idx]["doubleSided"] = std.doubleSided
                    var pbr = (mats[idx]["pbrMetallicRoughness"] as? [String: Any]) ?? [:]
                    pbr["baseColorFactor"] = [std.baseColorFactor.x, std.baseColorFactor.y, std.baseColorFactor.z, std.baseColorFactor.w]
                    if let texIdx = std.baseColorTextureIndex {
                        var baseTex = (pbr["baseColorTexture"] as? [String: Any]) ?? ["index": texIdx]
                        baseTex["index"] = texIdx
                        pbr["baseColorTexture"] = baseTex
                    }
                    mats[idx]["pbrMetallicRoughness"] = pbr
                    var matExts = (mats[idx]["extensions"] as? [String: Any]) ?? [:]
                    matExts["KHR_materials_unlit"] = [String: Any]()
                    mats[idx]["extensions"] = matExts
                case .pbr:
                    break
                }
            }
            rootObj["materials"] = mats
        }

        // Node extensions (VRMC_node_constraint)
        if var nodes = rootObj["nodes"] as? [[String: Any]] {
            for constraint in document.nodeConstraints {
                let dst = constraint.destinationNode
                guard dst >= 0, dst < nodes.count else { continue }
                var nodeExts = (nodes[dst]["extensions"] as? [String: Any]) ?? [:]
                nodeExts["VRMC_node_constraint"] = try encodeToDictionary(makeNodeConstraint(constraint.kind), encoder: encoder)
                nodes[dst]["extensions"] = nodeExts
            }
            rootObj["nodes"] = nodes
        }

        var outputBinary = document.binaryChunk
        if document.requiresVRM0CoordinateConversion {
            rebakeVRM0CoordinatesToVRM1(document: document, rootObj: &rootObj, binaryChunk: &outputBinary)
        }

        // Omit empty top-level glTF arrays that violate glTF 2.0 minItems: 1
        for key in ["extensionsRequired", "scenes", "nodes", "meshes", "accessors", "bufferViews", "buffers", "materials", "textures", "images", "samplers", "skins", "animations"] {
            if let arr = rootObj[key] as? [Any], arr.isEmpty {
                rootObj.removeValue(forKey: key)
            }
        }
        let jsonData = try JSONSerialization.data(withJSONObject: rootObj, options: [.sortedKeys])
        return GLBWriter.write(json: jsonData, binary: outputBinary)
    }

    /// Re-bakes VRM 0.x (-Z forward) node transforms, vertex positions/normals/tangents,
    /// morph target deltas, and skin inverse bind matrices into VRM 1.0 (+Z forward) coordinates.
    private static func rebakeVRM0CoordinatesToVRM1(
        document: VRMDocument,
        rootObj: inout [String: Any],
        binaryChunk: inout Data?
    ) {
        // 1. Re-bake node transforms
        if var nodes = rootObj["nodes"] as? [[String: Any]] {
            for idx in 0..<min(nodes.count, document.gltf.nodes.count) {
                let gltfNode = document.gltf.nodes[idx]
                if let mat = gltfNode.matrix, mat.count == 16 {
                    let converted = VRMCoordinateConverter.convertVRM0MatrixToVRM1(VRMMatrix4x4(columnMajor: mat))
                    nodes[idx]["matrix"] = converted.columnMajorArray
                } else {
                    if let t = gltfNode.translation, t.count >= 3 {
                        let ct = VRMCoordinateConverter.convertVRM0PositionToVRM1(SIMD3<Float>(t[0], t[1], t[2]))
                        nodes[idx]["translation"] = [ct.x, ct.y, ct.z]
                    }
                    if let r = gltfNode.rotation, r.count >= 4 {
                        let cr = VRMCoordinateConverter.convertVRM0RotationToVRM1(VRMQuaternion(array: r))
                        nodes[idx]["rotation"] = [cr.x, cr.y, cr.z, cr.w]
                    }
                }
            }
            rootObj["nodes"] = nodes
        }

        guard var bin = binaryChunk else { return }
        let gltf = document.gltf

        var vec3Accessors = Set<Int>()
        var vec4TangentAccessors = Set<Int>()
        var mat4Accessors = Set<Int>()

        for mesh in gltf.meshes {
            for prim in mesh.primitives {
                if let p = prim.attributes["POSITION"] { vec3Accessors.insert(p) }
                if let n = prim.attributes["NORMAL"] { vec3Accessors.insert(n) }
                if let t = prim.attributes["TANGENT"] { vec4TangentAccessors.insert(t) }
                for target in prim.targets {
                    if let dp = target["POSITION"] { vec3Accessors.insert(dp) }
                    if let dn = target["NORMAL"] { vec3Accessors.insert(dn) }
                    if let dt = target["TANGENT"] { vec3Accessors.insert(dt) }
                }
            }
        }
        for skin in gltf.skins {
            if let ibm = skin.inverseBindMatrices {
                mat4Accessors.insert(ibm)
            }
        }

        func readFloatLE(_ data: Data, at offset: Int) -> Float {
            let base = data.startIndex + offset
            let b0 = UInt32(data[base])
            let b1 = UInt32(data[base + 1]) << 8
            let b2 = UInt32(data[base + 2]) << 16
            let b3 = UInt32(data[base + 3]) << 24
            return Float(bitPattern: b0 | b1 | b2 | b3)
        }

        func writeFloatLE(_ value: Float, to data: inout Data, at offset: Int) {
            let base = data.startIndex + offset
            let bits = value.bitPattern
            data[base] = UInt8(bits & 0xFF)
            data[base + 1] = UInt8((bits >> 8) & 0xFF)
            data[base + 2] = UInt8((bits >> 16) & 0xFF)
            data[base + 3] = UInt8((bits >> 24) & 0xFF)
        }
        var flippedByteOffsets = Set<Int>()

        var accessorsJSON = rootObj["accessors"] as? [[String: Any]]

        // 2. Flip X & Z on VEC3 Float32 accessors (positions, normals, morph deltas)
        for accIdx in vec3Accessors {
            guard accIdx >= 0, accIdx < gltf.accessors.count else { continue }
            let acc = gltf.accessors[accIdx]
            guard acc.componentType == .float, acc.type == .vec3 else { continue }

            var minVal = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var maxVal = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            var updatedBounds = false

            if let bvIdx = acc.bufferView, bvIdx >= 0, bvIdx < gltf.bufferViews.count {
                let bv = gltf.bufferViews[bvIdx]
                let stride = bv.byteStride ?? 12
                let base = bv.byteOffset + acc.byteOffset
                for i in 0..<acc.count {
                    let off = base + i * stride
                    guard off >= 0, off + 12 <= bin.count else { continue }
                    let x: Float
                    let y = readFloatLE(bin, at: off + 4)
                    let z: Float
                    if flippedByteOffsets.insert(off).inserted {
                        x = -readFloatLE(bin, at: off)
                        z = -readFloatLE(bin, at: off + 8)
                        writeFloatLE(x, to: &bin, at: off)
                        writeFloatLE(z, to: &bin, at: off + 8)
                    } else {
                        x = readFloatLE(bin, at: off)
                        z = readFloatLE(bin, at: off + 8)
                    }
                    minVal = SIMD3<Float>(min(minVal.x, x), min(minVal.y, y), min(minVal.z, z))
                    maxVal = SIMD3<Float>(max(maxVal.x, x), max(maxVal.y, y), max(maxVal.z, z))
                    updatedBounds = true
                }
            }
            if let sparse = acc.sparse, sparse.count > 0,
               sparse.values.bufferView >= 0, sparse.values.bufferView < gltf.bufferViews.count {
                let bv = gltf.bufferViews[sparse.values.bufferView]
                let base = bv.byteOffset + sparse.values.byteOffset
                for i in 0..<sparse.count {
                    let off = base + i * 12
                    guard off >= 0, off + 12 <= bin.count else { continue }
                    guard flippedByteOffsets.insert(off).inserted else { continue }
                    let x = -readFloatLE(bin, at: off)
                    let z = -readFloatLE(bin, at: off + 8)
                    writeFloatLE(x, to: &bin, at: off)
                    writeFloatLE(z, to: &bin, at: off + 8)
                }
            }
            if updatedBounds, var accs = accessorsJSON, accIdx < accs.count {
                accs[accIdx]["min"] = [minVal.x, minVal.y, minVal.z]
                accs[accIdx]["max"] = [maxVal.x, maxVal.y, maxVal.z]
                accessorsJSON = accs
            }
        }

        // 3. Flip X & Z on VEC4 Float32 TANGENT accessors (preserving handedness W)
        for accIdx in vec4TangentAccessors {
            guard accIdx >= 0, accIdx < gltf.accessors.count else { continue }
            let acc = gltf.accessors[accIdx]
            guard acc.componentType == .float, acc.type == .vec4,
                  let bvIdx = acc.bufferView, bvIdx >= 0, bvIdx < gltf.bufferViews.count
            else { continue }
            let bv = gltf.bufferViews[bvIdx]
            let stride = bv.byteStride ?? 16
            let base = bv.byteOffset + acc.byteOffset
            for i in 0..<acc.count {
                let off = base + i * stride
                guard off >= 0, off + 16 <= bin.count else { continue }
                guard flippedByteOffsets.insert(off).inserted else { continue }
                writeFloatLE(-readFloatLE(bin, at: off), to: &bin, at: off)
                writeFloatLE(-readFloatLE(bin, at: off + 8), to: &bin, at: off + 8)
            }
        }

        // 4. Convert MAT4 Float32 inverseBindMatrices via R_y(180) * M * R_y(180)
        for accIdx in mat4Accessors {
            guard accIdx >= 0, accIdx < gltf.accessors.count else { continue }
            let acc = gltf.accessors[accIdx]
            guard acc.componentType == .float, acc.type == .mat4,
                  let bvIdx = acc.bufferView, bvIdx >= 0, bvIdx < gltf.bufferViews.count
            else { continue }
            let bv = gltf.bufferViews[bvIdx]
            let stride = bv.byteStride ?? 64
            let base = bv.byteOffset + acc.byteOffset
            for i in 0..<acc.count {
                let off = base + i * stride
                guard off >= 0, off + 64 <= bin.count else { continue }
                guard flippedByteOffsets.insert(off).inserted else { continue }
                var elems = [Float](repeating: 0, count: 16)
                for k in 0..<16 {
                    elems[k] = readFloatLE(bin, at: off + k * 4)
                }
                let converted = VRMCoordinateConverter.convertVRM0MatrixToVRM1(VRMMatrix4x4(columnMajor: elems)).columnMajorArray
                for k in 0..<16 {
                    writeFloatLE(converted[k], to: &bin, at: off + k * 4)
                }
            }
        }

        if let accs = accessorsJSON {
            rootObj["accessors"] = accs
        }
        binaryChunk = bin
    }

    private static func encodeToDictionary<T: Encodable>(_ value: T, encoder: JSONEncoder) throws -> [String: Any] {
        let data = try encoder.encode(value)
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VRMError.invalidJSON("Failed to serialize \(T.self) to JSON object.")
        }
        return dict
    }

    private static func encodeToJSONValue<T: Encodable>(_ value: T, encoder: JSONEncoder) throws -> GLTFJSONValue {
        let data = try encoder.encode(value)
        return try JSONDecoder().decode(GLTFJSONValue.self, from: data)
    }

    private static func makeVRMCVRM(_ doc: VRMDocument) -> VRM1Extension {
        let meta = VRM1Meta(
            name: doc.meta.name,
            version: doc.meta.version,
            authors: doc.meta.authors.isEmpty ? ["Unknown"] : doc.meta.authors,
            copyrightInformation: doc.meta.copyrightInformation,
            contactInformation: doc.meta.contactInformation,
            references: doc.meta.references.isEmpty ? nil : doc.meta.references,
            thirdPartyLicenses: doc.meta.thirdPartyLicenses,
            thumbnailImage: doc.meta.thumbnailImageIndex,
            licenseUrl: doc.meta.licenseURL ?? "https://vrm.dev/licenses/1.0/",
            avatarPermission: doc.meta.avatarPermission,
            allowExcessivelyViolentUsage: doc.meta.allowExcessivelyViolentUsage,
            allowExcessivelySexualUsage: doc.meta.allowExcessivelySexualUsage,
            commercialUsage: doc.meta.commercialUsage,
            allowPoliticalOrReligiousUsage: doc.meta.allowPoliticalOrReligiousUsage,
            allowAntisocialOrHateUsage: doc.meta.allowAntisocialOrHateUsage,
            creditNotation: doc.meta.creditNotation,
            allowRedistribution: doc.meta.allowRedistribution,
            modification: doc.meta.modification,
            otherLicenseUrl: doc.meta.otherLicenseUrl
        )

        var humanBones: [String: VRM1HumanBone] = [:]
        for (bone, nodeIdx) in doc.humanoid.humanBones {
            humanBones[bone.rawValue] = VRM1HumanBone(node: nodeIdx)
        }

        var presetExprs: [String: VRM1Expression] = [:]
        var customExprs: [String: VRM1Expression] = [:]
        for (key, expr) in doc.expressions {
            let encoded = makeExpression(expr)
            switch key {
            case .preset(let p): presetExprs[p.rawValue] = encoded
            case .custom(let name): customExprs[name] = encoded
            }
        }

        let lookAt = VRM1LookAt(
            offsetFromHeadBone: [doc.lookAt.offsetFromHeadBone.x, doc.lookAt.offsetFromHeadBone.y, doc.lookAt.offsetFromHeadBone.z],
            type: doc.lookAt.type.rawValue,
            rangeMapHorizontalInner: VRM1LookAtRangeMap(
                inputMaxValue: doc.lookAt.rangeMapHorizontalInner.inputMaxValue,
                outputScale: doc.lookAt.rangeMapHorizontalInner.outputScale
            ),
            rangeMapHorizontalOuter: VRM1LookAtRangeMap(
                inputMaxValue: doc.lookAt.rangeMapHorizontalOuter.inputMaxValue,
                outputScale: doc.lookAt.rangeMapHorizontalOuter.outputScale
            ),
            rangeMapVerticalDown: VRM1LookAtRangeMap(
                inputMaxValue: doc.lookAt.rangeMapVerticalDown.inputMaxValue,
                outputScale: doc.lookAt.rangeMapVerticalDown.outputScale
            ),
            rangeMapVerticalUp: VRM1LookAtRangeMap(
                inputMaxValue: doc.lookAt.rangeMapVerticalUp.inputMaxValue,
                outputScale: doc.lookAt.rangeMapVerticalUp.outputScale
            )
        )

        let firstPerson = VRM1FirstPerson(
            meshAnnotations: doc.firstPerson.meshAnnotations.map {
                VRM1MeshAnnotation(node: $0.node, type: $0.type.rawValue)
            }
        )

        return VRM1Extension(
            specVersion: "1.0",
            meta: meta,
            humanoid: VRM1Humanoid(humanBones: humanBones),
            firstPerson: firstPerson,
            lookAt: lookAt,
            expressions: VRM1Expressions(preset: presetExprs, custom: customExprs)
        )
    }

    private static func makeExpression(_ expr: VRMExpression) -> VRM1Expression {
        VRM1Expression(
            morphTargetBinds: expr.morphTargetBinds.map {
                VRM1MorphTargetBind(node: $0.node, index: $0.index, weight: $0.weight)
            },
            materialColorBinds: expr.materialColorBinds.map {
                VRM1MaterialColorBind(
                    material: $0.material,
                    type: $0.type.rawValue,
                    targetValue: [$0.targetValue.x, $0.targetValue.y, $0.targetValue.z, $0.targetValue.w]
                )
            },
            textureTransformBinds: expr.textureTransformBinds.map {
                VRM1TextureTransformBind(
                    material: $0.material,
                    scale: [$0.scale.x, $0.scale.y],
                    offset: [$0.offset.x, $0.offset.y]
                )
            },
            isBinary: expr.isBinary,
            overrideBlink: expr.overrideBlink.rawValue,
            overrideLookAt: expr.overrideLookAt.rawValue,
            overrideMouth: expr.overrideMouth.rawValue
        )
    }

    private static func makeSpringBone(_ sb: VRMSpringBone, encoder: JSONEncoder) throws -> VRM1SpringBoneExtension {
        let zeroSphere = VRM1SpringBoneColliderShape(
            sphere: VRM1SpringBoneSphere(offset: [0, 0, 0], radius: 0, inside: nil),
            capsule: nil
        )

        let colliders: [VRM1SpringBoneCollider] = try sb.colliders.map { col in
            let shape: VRM1SpringBoneColliderShape
            var extensions: [String: GLTFJSONValue]?

            switch col.shape {
            case .sphere(let offset, let radius):
                shape = VRM1SpringBoneColliderShape(
                    sphere: VRM1SpringBoneSphere(offset: [offset.x, offset.y, offset.z], radius: radius, inside: nil),
                    capsule: nil
                )
            case .capsule(let offset, let radius, let tail):
                shape = VRM1SpringBoneColliderShape(
                    sphere: nil,
                    capsule: VRM1SpringBoneCapsule(offset: [offset.x, offset.y, offset.z], radius: radius, tail: [tail.x, tail.y, tail.z], inside: nil)
                )
            case .plane(let offset, let normal):
                shape = zeroSphere
                let ext = VRM1SpringBoneExtendedColliderExtension(
                    specVersion: "1.0",
                    shape: VRM1SpringBoneExtendedColliderShape(
                        sphere: nil,
                        capsule: nil,
                        plane: VRM1SpringBonePlane(offset: [offset.x, offset.y, offset.z], normal: [normal.x, normal.y, normal.z]),
                        sphereInside: nil,
                        capsuleInside: nil
                    )
                )
                extensions = ["VRMC_springBone_extended_collider": try encodeToJSONValue(ext, encoder: encoder)]
            case .sphereInside(let offset, let radius):
                shape = zeroSphere
                let ext = VRM1SpringBoneExtendedColliderExtension(
                    specVersion: "1.0",
                    shape: VRM1SpringBoneExtendedColliderShape(
                        sphere: VRM1SpringBoneSphere(offset: [offset.x, offset.y, offset.z], radius: radius, inside: true),
                        capsule: nil,
                        plane: nil,
                        sphereInside: nil,
                        capsuleInside: nil
                    )
                )
                extensions = ["VRMC_springBone_extended_collider": try encodeToJSONValue(ext, encoder: encoder)]
            case .capsuleInside(let offset, let radius, let tail):
                shape = zeroSphere
                let ext = VRM1SpringBoneExtendedColliderExtension(
                    specVersion: "1.0",
                    shape: VRM1SpringBoneExtendedColliderShape(
                        sphere: nil,
                        capsule: VRM1SpringBoneCapsule(offset: [offset.x, offset.y, offset.z], radius: radius, tail: [tail.x, tail.y, tail.z], inside: true),
                        plane: nil,
                        sphereInside: nil,
                        capsuleInside: nil
                    )
                )
                extensions = ["VRMC_springBone_extended_collider": try encodeToJSONValue(ext, encoder: encoder)]
            }

            return VRM1SpringBoneCollider(node: col.node, shape: shape, extensions: extensions)
        }

        let groups = sb.colliderGroups.map { g in
            VRM1SpringBoneColliderGroup(name: g.name, colliders: g.colliders)
        }

        let springs = sb.springs.map { s in
            VRM1SpringBoneSpring(
                name: s.name,
                joints: s.joints.map { j in
                    VRM1SpringBoneJoint(
                        node: j.node,
                        hitRadius: j.hitRadius,
                        stiffness: j.stiffness,
                        gravityPower: j.gravityPower,
                        gravityDir: [j.gravityDir.x, j.gravityDir.y, j.gravityDir.z],
                        dragForce: j.dragForce
                    )
                },
                colliderGroups: s.colliderGroups,
                center: s.center
            )
        }

        return VRM1SpringBoneExtension(
            specVersion: "1.0",
            colliders: colliders,
            colliderGroups: groups,
            springs: springs
        )
    }

    private static func makeMToon(_ m: VRMMToonMaterial) -> VRM1MToonExtension {
        VRM1MToonExtension(
            specVersion: "1.0",
            transparentWithZWrite: m.transparentWithZWrite,
            renderQueueOffsetNumber: m.renderQueueOffsetNumber,
            shadeColorFactor: [m.shadeColorFactor.x, m.shadeColorFactor.y, m.shadeColorFactor.z],
            shadeMultiplyTexture: m.shadeMultiplyTextureIndex.map { GLTFTextureInfo(index: $0) },
            shadingShiftFactor: m.shadingShiftFactor,
            shadingShiftTexture: m.shadingShiftTextureIndex.map {
                VRM1MToonShadingShiftTextureInfo(index: $0, texCoord: nil, scale: m.shadingShiftTextureScale)
            },
            shadingToonyFactor: m.shadingToonyFactor,
            giEqualizationFactor: m.giEqualizationFactor,
            matcapFactor: [m.matcapFactor.x, m.matcapFactor.y, m.matcapFactor.z],
            matcapTexture: m.matcapTextureIndex.map { GLTFTextureInfo(index: $0) },
            parametricRimColorFactor: [m.parametricRimColorFactor.x, m.parametricRimColorFactor.y, m.parametricRimColorFactor.z],
            rimMultiplyTexture: m.rimMultiplyTextureIndex.map { GLTFTextureInfo(index: $0) },
            rimLightingMixFactor: m.rimLightingMixFactor,
            parametricRimFresnelPowerFactor: m.parametricRimFresnelPowerFactor,
            parametricRimLiftFactor: m.parametricRimLiftFactor,
            outlineWidthMode: m.outlineWidthMode.rawValue,
            outlineWidthFactor: m.outlineWidthFactor,
            outlineWidthMultiplyTexture: m.outlineWidthMultiplyTextureIndex.map { GLTFTextureInfo(index: $0) },
            outlineColorFactor: [m.outlineColorFactor.x, m.outlineColorFactor.y, m.outlineColorFactor.z],
            outlineLightingMixFactor: m.outlineLightingMixFactor,
            uvAnimationMaskTexture: m.uvAnimationMaskTextureIndex.map { GLTFTextureInfo(index: $0) },
            uvAnimationScrollXSpeedFactor: m.uvAnimationScrollXSpeedFactor,
            uvAnimationScrollYSpeedFactor: m.uvAnimationScrollYSpeedFactor,
            uvAnimationRotationSpeedFactor: m.uvAnimationRotationSpeedFactor
        )
    }

    private static func makeNodeConstraint(_ kind: VRMNodeConstraintKind) -> VRM1NodeConstraintExtension {
        let constraint: VRM1Constraint
        switch kind {
        case .roll(let source, let axis, let weight):
            constraint = VRM1Constraint(
                roll: VRM1RollConstraint(source: source, rollAxis: axis.rawValue, weight: weight),
                aim: nil,
                rotation: nil
            )
        case .aim(let source, let axis, let weight):
            constraint = VRM1Constraint(
                roll: nil,
                aim: VRM1AimConstraint(source: source, aimAxis: axis.rawValue, weight: weight),
                rotation: nil
            )
        case .rotation(let source, let weight):
            constraint = VRM1Constraint(
                roll: nil,
                aim: nil,
                rotation: VRM1RotationConstraint(source: source, weight: weight)
            )
        }
        return VRM1NodeConstraintExtension(specVersion: "1.0", constraint: constraint)
    }
}

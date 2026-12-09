import Foundation
import VRMGLTF

/// Migrates VRM 0.x (`VRM`) extensions and material/SpringBone/LookAt definitions into unified VRM 1.0 `VRMDocument` models.
enum VRM0Migrator {

    static func build(
        vrm0: VRM0Extension,
        gltf: GLTFDocument,
        binaryChunk: Data?
    ) -> VRMDocument {
        // 1. Meta migration
        let meta = VRMLoaderCore.makeVRM0Meta(vrm0, gltf: gltf)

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
                        targetValue: VRMLoaderCore.vec4(mv.targetValue, default: SIMD4<Float>(1, 1, 1, 1))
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
            version: .vrm0(specVersion: VRMLoaderCore.normalizedVRM0SpecVersion(vrm0.specVersion)),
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
                return VRM1DocumentBuilder.convertVRM1Material(gltfMat)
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
                    linearColor = VRMColorSpace.sRGBToLinear(SIMD4<Float>(raw[0], raw[1], raw[2], raw[3]))
                } else {
                    linearColor = VRMLoaderCore.vec4(gltfMat.pbrMetallicRoughness?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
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
                    baseColor = VRMColorSpace.sRGBToLinear(SIMD4<Float>(raw[0], raw[1], raw[2], raw[3]))
                } else {
                    baseColor = VRMLoaderCore.vec4(gltfMat.pbrMetallicRoughness?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
                }
                let cullMode = Int(p.floatProperties["_CullMode"] ?? 2)
                return .unlit(VRMStandardMaterial(
                    name: p.name ?? gltfMat.name,
                    alphaMode: alphaMode,
                    alphaCutoff: p.floatProperties["_Cutoff"] ?? gltfMat.alphaCutoff,
                    doubleSided: (cullMode == 0 || cullMode == 1) || gltfMat.doubleSided,
                    baseColorFactor: baseColor,
                    baseColorTextureIndex: p.textureProperties["_MainTex"] ?? gltfMat.pbrMetallicRoughness?.baseColorTexture?.index,
                    emissiveFactor: VRMLoaderCore.vec3(gltfMat.emissiveFactor, default: .zero),
                    emissiveTextureIndex: gltfMat.emissiveTexture?.index,
                    emissiveStrength: gltfMat.emissiveStrength,
                    isUnlit: true,
                    transparentWithZWrite: false,
                    textureScale: uvScale,
                    textureOffset: uvOffset
                ))
            }

            guard p.shader == "VRM/MToon" else {
                return VRM1DocumentBuilder.convertVRM1Material(gltfMat)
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
                baseColor = VRMColorSpace.sRGBToLinear(SIMD4<Float>(raw[0], raw[1], raw[2], raw[3]))
            } else {
                baseColor = VRMLoaderCore.vec4(gltfMat.pbrMetallicRoughness?.baseColorFactor, default: SIMD4<Float>(1, 1, 1, 1))
            }
            let shadeColor: SIMD3<Float>
            if let raw = p.vectorProperties["_ShadeColor"], raw.count >= 3 {
                shadeColor = VRMColorSpace.sRGBToLinear(SIMD3<Float>(raw[0], raw[1], raw[2]))
            } else {
                shadeColor = VRMColorSpace.sRGBToLinear(SIMD3<Float>(0.97, 0.81, 0.86))
            }
            let rimColor: SIMD3<Float>
            if let raw = p.vectorProperties["_RimColor"], raw.count >= 3 {
                rimColor = VRMColorSpace.sRGBToLinear(SIMD3<Float>(raw[0], raw[1], raw[2]))
            } else {
                rimColor = .zero
            }
            let outlineColor: SIMD3<Float>
            if let raw = p.vectorProperties["_OutlineColor"], raw.count >= 3 {
                outlineColor = VRMColorSpace.sRGBToLinear(SIMD3<Float>(raw[0], raw[1], raw[2]))
            } else {
                outlineColor = .zero
            }
            let rawEmissive = VRMLoaderCore.vec3(p.vectorProperties["_EmissionColor"], default: VRMLoaderCore.vec3(gltfMat.emissiveFactor, default: .zero))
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

    /// Exact algebraic migration from MToon 0.x (`_ShadeShift`, `_ShadeToony`) to MToon 1.0
    /// (`shadingShiftFactor`, `shadingToonyFactor`), preserving identical ramp `[edge0, edge1]`.
    static func migrateMToon0Shading(shift0: Float, toony0: Float) -> (shadingShift: Float, shadingToony: Float) {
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
}

#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore
import VRMGLTF

enum VRMRenderBucketCategory: Int, Hashable, Comparable, Sendable {
    case opaqueOrMask = 0
    case transparentWithZWrite = 1
    case transparentOverlay = 2

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct VRMRenderBucketKey: Hashable, Comparable, Sendable {
    let category: VRMRenderBucketCategory
    let renderOrderOffset: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.category != rhs.category { return lhs.category < rhs.category }
        return lhs.renderOrderOffset < rhs.renderOrderOffset
    }
}

@MainActor
struct VRMBuiltMeshBucket {
    let key: VRMRenderBucketKey
    let meshResource: MeshResource
    let materials: [any Material]
    /// Exact glTF material index corresponding 1:1 to `materials` (or `-1` for default material).
    let materialIndices: [Int]
    let outlineMeshResource: MeshResource?
    let outlineMaterials: [any Material]
    let outlineMaterialIndices: [Int]
}

/// Result of building a glTF mesh node for RealityKit.
@MainActor
struct VRMBuiltMesh {
    /// Body / primary render buckets grouped by `(renderCategory, renderOrderOffset)`.
    let bodyBuckets: [VRMBuiltMeshBucket]
    /// Head-only render buckets split out for VRM FirstPerson `.auto` mode (hidden in `.firstPerson`, visible in `.thirdPerson`).
    let headBuckets: [VRMBuiltMeshBucket]

    let skeleton: MeshResource.Skeleton?
    let skeletonID: String?
    let jointNodeIndices: [Int]
    let jointParentIndices: [Int?]
    let jointNames: [String]
    let morphTargetNames: [String]
}

/// Sendable material metadata required during off-main-actor mesh preparation.
struct VRMMaterialMeshMeta: Sendable {
    let renderOrderOffset: Int
    let hasOutline: Bool
}

/// CPU-prepared bucket contents ready for `@MainActor` `MeshResource.generate(from:)` upload.
struct VRMPreparedMeshBucket: @unchecked Sendable {
    let key: VRMRenderBucketKey
    let surfaceContents: MeshResource.Contents
    let materialIndices: [Int]
    let vertexColorTints: [SIMD4<Float>?]
    let outlineContents: MeshResource.Contents?
    let outlineMaterialIndices: [Int]
    let outlineVertexColorTints: [SIMD4<Float>?]
}

/// CPU-prepared mesh geometry, skinning skeleton, and morph metadata built off `@MainActor`.
struct VRMPreparedMesh: @unchecked Sendable {
    let bodyBuckets: [VRMPreparedMeshBucket]
    let headBuckets: [VRMPreparedMeshBucket]
    let skeleton: MeshResource.Skeleton?
    let skeletonID: String?
    let jointNodeIndices: [Int]
    let jointParentIndices: [Int?]
    let jointNames: [String]
    let morphTargetNames: [String]
}

/// Converts glTF 2.0 meshes, skins, and morph targets inside a `VRMDocument` into
/// RealityKit `MeshResource`s with GPU skinning and BlendShape support.
enum VRMMeshBuilder {
    /// Synchronously builds and uploads a glTF mesh on `@MainActor`.
    @MainActor
    static func buildMesh(
        meshIndex: Int,
        skinIndex: Int?,
        document: VRMDocument,
        nodeGraph: VRMNodeGraph? = nil,
        builtMaterials: [VRMBuiltMaterial],
        textures: VRMTextureCache? = nil,
        firstPersonHeadNodes: Set<Int>? = nil,
        invertWinding: Bool = false
    ) throws -> VRMBuiltMesh {
        let materialMeta = builtMaterials.map {
            VRMMaterialMeshMeta(renderOrderOffset: $0.renderOrderOffset, hasOutline: $0.outline != nil)
        }
        var greenChannels: [Int: VRMGreenChannelMap] = [:]
        if let textures {
            for material in document.materials {
                if case .mtoon(let mtoon) = material,
                   let maskTexIdx = mtoon.outlineWidthMultiplyTextureIndex,
                   maskTexIdx >= 0, maskTexIdx < document.gltf.textures.count,
                   let imgIdx = document.gltf.textures[maskTexIdx].source,
                   greenChannels[imgIdx] == nil,
                   let gMap = textures.greenChannelMap(at: maskTexIdx) {
                    greenChannels[imgIdx] = gMap
                }
            }
        }
        let prepared = try prepareMesh(
            meshIndex: meshIndex,
            skinIndex: skinIndex,
            document: document,
            nodeGraph: nodeGraph,
            materialMeta: materialMeta,
            greenChannels: greenChannels,
            firstPersonHeadNodes: firstPersonHeadNodes,
            invertWinding: invertWinding
        )
        return try finalizeMesh(prepared, builtMaterials: builtMaterials, documentMaterials: document.materials, textures: textures)
    }

    /// Uploads CPU-prepared `MeshResource.Contents` into RealityKit `MeshResource`s on `@MainActor`.
    @MainActor
    static func finalizeMesh(
        _ prepared: VRMPreparedMesh,
        builtMaterials: [VRMBuiltMaterial],
        documentMaterials: [VRMMaterial] = [],
        textures: VRMTextureCache? = nil
    ) throws -> VRMBuiltMesh {
        func finalizeBuckets(_ buckets: [VRMPreparedMeshBucket]) throws -> [VRMBuiltMeshBucket] {
            var out: [VRMBuiltMeshBucket] = []
            out.reserveCapacity(buckets.count)
            for bucket in buckets {
                let meshRes = try MeshResource.generate(from: bucket.surfaceContents)
                let surfaceMaterials: [any Material] = bucket.materialIndices.enumerated().map { slotIdx, matIdx in
                    let base: any Material = (matIdx >= 0 && matIdx < builtMaterials.count) ? builtMaterials[matIdx].surface : SimpleMaterial()
                    if slotIdx < bucket.vertexColorTints.count, let tint = bucket.vertexColorTints[slotIdx] {
                        let vrmMat: VRMMaterial? = (matIdx >= 0 && matIdx < documentMaterials.count) ? documentMaterials[matIdx] : nil
                        return VRMMaterialRuntimeUpdater.applyVertexColorTint(tint, to: base, baseMaterial: vrmMat, textures: textures, isOutline: false)
                    }
                    return base
                }
                let outlineRes: MeshResource?
                let outlineMaterials: [any Material]
                if let outlineContents = bucket.outlineContents {
                    outlineRes = try MeshResource.generate(from: outlineContents)
                    outlineMaterials = bucket.outlineMaterialIndices.enumerated().map { slotIdx, matIdx in
                        let base: any Material = (matIdx >= 0 && matIdx < builtMaterials.count)
                            ? (builtMaterials[matIdx].outline ?? SimpleMaterial())
                            : SimpleMaterial()
                        if slotIdx < bucket.outlineVertexColorTints.count, let tint = bucket.outlineVertexColorTints[slotIdx] {
                            let vrmMat: VRMMaterial? = (matIdx >= 0 && matIdx < documentMaterials.count) ? documentMaterials[matIdx] : nil
                            return VRMMaterialRuntimeUpdater.applyVertexColorTint(tint, to: base, baseMaterial: vrmMat, textures: textures, isOutline: true)
                        }
                        return base
                    }
                } else {
                    outlineRes = nil
                    outlineMaterials = []
                }
                out.append(VRMBuiltMeshBucket(
                    key: bucket.key,
                    meshResource: meshRes,
                    materials: surfaceMaterials,
                    materialIndices: bucket.materialIndices,
                    outlineMeshResource: outlineRes,
                    outlineMaterials: outlineMaterials,
                    outlineMaterialIndices: bucket.outlineMaterialIndices
                ))
            }
            return out
        }

        return VRMBuiltMesh(
            bodyBuckets: try finalizeBuckets(prepared.bodyBuckets),
            headBuckets: try finalizeBuckets(prepared.headBuckets),
            skeleton: prepared.skeleton,
            skeletonID: prepared.skeletonID,
            jointNodeIndices: prepared.jointNodeIndices,
            jointParentIndices: prepared.jointParentIndices,
            jointNames: prepared.jointNames,
            morphTargetNames: prepared.morphTargetNames
        )
    }

    private struct BucketAccumulator {
        var parts: [MeshResource.Part] = []
        var materialIndices: [Int] = []
        var vertexColorTints: [SIMD4<Float>?] = []
        var outlineParts: [MeshResource.Part] = []
        var outlineMaterialIndices: [Int] = []
        var outlineVertexColorTints: [SIMD4<Float>?] = []
    }

    /// Performs all CPU vertex/normal/tangent/skinning/morph/outline/skeleton preparation off `@MainActor`.
    static func prepareMesh(
        meshIndex: Int,
        skinIndex: Int?,
        document: VRMDocument,
        nodeGraph: VRMNodeGraph? = nil,
        materialMeta: [VRMMaterialMeshMeta],
        greenChannels: [Int: VRMGreenChannelMap] = [:],
        firstPersonHeadNodes: Set<Int>? = nil,
        invertWinding: Bool = false
    ) throws -> VRMPreparedMesh {
        let gltfMesh = document.gltf.meshes[meshIndex]
        let reader = document.bufferReader

        var bodyAccum: [VRMRenderBucketKey: BucketAccumulator] = [:]
        var headAccum: [VRMRenderBucketKey: BucketAccumulator] = [:]

        var skinJointsForSplit: [Int] = []
        var skeleton: MeshResource.Skeleton?
        var skeletonID: String?
        var jointNodeIndices: [Int] = []
        var jointParentIndices: [Int?] = []
        var jointNames: [String] = []
        var oldToNewJointIndex: [Int] = []

        // Build topologically sorted Skeleton (parentIndex < jointIndex and single root required by RealityKit)
        if let skinIdx = skinIndex, skinIdx >= 0, skinIdx < document.gltf.skins.count {
            let skin = document.gltf.skins[skinIdx]
            if !skin.joints.isEmpty {
                let skelID = "vrm_skeleton_\(skinIdx)"
                let graph = nodeGraph ?? VRMNodeGraph(document: document)
                let built = try buildSkeleton(id: skelID, skin: skin, document: document, graph: graph, reader: reader)
                skeleton = built.skeleton
                skeletonID = skelID
                skinJointsForSplit = skin.joints
                jointNodeIndices = built.sortedNodeIndices
                jointParentIndices = built.sortedParentIndices
                jointNames = built.jointNames
                oldToNewJointIndex = built.oldToNewJointIndex
            }
        }

        // Collect morph target names
        let maxTargets = gltfMesh.primitives.map { $0.targets.count }.max() ?? 0
        let morphTargetNames: [String] = (0..<maxTargets).map { idx in
            "vrm_morph_\(idx)"
        }

        for (primIndex, prim) in gltfMesh.primitives.enumerated() {
            try preparePrimitive(
                prim,
                primIndex: primIndex,
                meshIndex: meshIndex,
                document: document,
                reader: reader,
                materialMeta: materialMeta,
                greenChannels: greenChannels,
                skeletonID: skeletonID,
                skinJointsForSplit: skinJointsForSplit,
                oldToNewJointIndex: oldToNewJointIndex,
                firstPersonHeadNodes: firstPersonHeadNodes,
                morphTargetNames: morphTargetNames,
                invertWinding: invertWinding,
                bodyAccum: &bodyAccum,
                headAccum: &headAccum
            )
        }

        let bodyBuckets = prepareBuckets(bodyAccum, meshIndex: meshIndex, prefix: "", skeleton: skeleton)
        let headBuckets = prepareBuckets(headAccum, meshIndex: meshIndex, prefix: "_head", skeleton: skeleton)

        return VRMPreparedMesh(
            bodyBuckets: bodyBuckets,
            headBuckets: headBuckets,
            skeleton: skeleton,
            skeletonID: skeletonID,
            jointNodeIndices: jointNodeIndices,
            jointParentIndices: jointParentIndices,
            jointNames: jointNames,
            morphTargetNames: morphTargetNames
        )
    }

    // MARK: - Primitive Preparation Helpers

    private static func preparePrimitive(
        _ prim: GLTFPrimitive,
        primIndex: Int,
        meshIndex: Int,
        document: VRMDocument,
        reader: GLTFBufferReader,
        materialMeta: [VRMMaterialMeshMeta],
        greenChannels: [Int: VRMGreenChannelMap],
        skeletonID: String?,
        skinJointsForSplit: [Int],
        oldToNewJointIndex: [Int],
        firstPersonHeadNodes: Set<Int>?,
        morphTargetNames: [String],
        invertWinding: Bool,
        bodyAccum: inout [VRMRenderBucketKey: BucketAccumulator],
        headAccum: inout [VRMRenderBucketKey: BucketAccumulator]
    ) throws {
        guard prim.mode == .triangles || prim.mode == .triangleStrip || prim.mode == .triangleFan,
              let posAccessor = prim.attributes["POSITION"] else {
            return
        }

        let convertVRM0 = document.requiresVRM0CoordinateConversion
        var positions = try reader.readVec3(accessorIndex: posAccessor)
        if convertVRM0 {
            positions = positions.map { VRMCoordinateConverter.convertVRM0PositionToVRM1($0) }
        }

        let rawIndices: [UInt32]
        if let idxAccessor = prim.indices {
            rawIndices = try reader.readIndices(accessorIndex: idxAccessor)
        } else {
            rawIndices = (0..<UInt32(positions.count)).map { $0 }
        }

        let preInvertIndices = Self.triangulate(indices: rawIndices, mode: prim.mode)
        guard !preInvertIndices.isEmpty else { return }
        var indices = preInvertIndices
        if invertWinding {
            for t in stride(from: 0, to: indices.count - 2, by: 3) {
                indices.swapAt(t + 1, t + 2)
            }
        }

        let normals = resolveNormals(
            for: prim,
            positions: positions,
            preInvertIndices: preInvertIndices,
            reader: reader,
            convertVRM0: convertVRM0
        )

        var uvs: [SIMD2<Float>]?
        if let uvAccessor = prim.attributes["TEXCOORD_0"] {
            // Convert glTF top-left UV origin to RealityKit bottom-left (USD) UV origin
            uvs = try reader.readVec2(accessorIndex: uvAccessor).map {
                SIMD2<Float>($0.x, 1.0 - $0.y)
            }
        }

        var uvs1: [SIMD2<Float>]?
        if let uv1Accessor = prim.attributes["TEXCOORD_1"] {
            uvs1 = try reader.readVec2(accessorIndex: uv1Accessor).map {
                SIMD2<Float>($0.x, 1.0 - $0.y)
            }
        }

        let tangentResult = resolveTangents(
            for: prim,
            positions: positions,
            normals: normals,
            uvs: uvs,
            indices: indices,
            reader: reader,
            convertVRM0: convertVRM0
        )

        var part = MeshResource.Part(id: "prim_\(meshIndex)_\(primIndex)", materialIndex: 0)
        part.positions = MeshBuffers.Positions(positions)
        part.normals = MeshBuffers.Normals(normals)
        if let uvs {
            part.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        }
        if let uvs1 {
            part[MeshBuffers.custom("TEXCOORD_1", type: SIMD2<Float>.self)] = MeshBuffer(uvs1)
        }
        let vertexColorTint = applyVertexColors(to: &part, prim: prim, vertexCount: positions.count, reader: reader)
        if let tangentResult {
            part.tangents = MeshBuffers.Tangents(tangentResult.tangents)
            part.bitangents = MeshBuffers.Tangents(tangentResult.bitangents)
        }
        part.triangleIndices = MeshBuffers.TriangleIndices(indices)

        let fpSplitResult = applySkinning(
            to: &part,
            prim: prim,
            vertexCount: positions.count,
            indices: indices,
            reader: reader,
            skeletonID: skeletonID,
            skinJointsForSplit: skinJointsForSplit,
            oldToNewJointIndex: oldToNewJointIndex,
            firstPersonHeadNodes: firstPersonHeadNodes
        )

        try applyMorphTargets(
            to: &part,
            prim: prim,
            morphTargetNames: morphTargetNames,
            reader: reader,
            convertVRM0: convertVRM0
        )

        let resolvedMatIdx: Int = (prim.material != nil && prim.material! >= 0 && prim.material! < materialMeta.count) ? prim.material! : -1
        let resolvedOrder: Int = resolvedMatIdx >= 0 ? materialMeta[resolvedMatIdx].renderOrderOffset : 0
        let hasOutline: Bool = resolvedMatIdx >= 0 ? materialMeta[resolvedMatIdx].hasOutline : false
        let outlineMaskValues = hasOutline
            ? sampleOutlineMaskValues(
                materialIndex: resolvedMatIdx,
                document: document,
                uvs: uvs,
                vertexCount: positions.count,
                greenChannels: greenChannels
            )
            : nil

        let bucketKey = resolveBucketKey(
            materialIndex: resolvedMatIdx,
            materials: document.materials,
            renderOrderOffset: resolvedOrder
        )

        if let split = fpSplitResult {
            if !split.bodyIndices.isEmpty {
                var bodyPart = part
                bodyPart.triangleIndices = MeshBuffers.TriangleIndices(split.bodyIndices)
                appendToBucket(
                    &bodyAccum,
                    bucketKey: bucketKey,
                    sourcePart: bodyPart,
                    partIndices: split.bodyIndices,
                    partID: "prim_\(meshIndex)_\(primIndex)",
                    outlineID: "outline_\(meshIndex)_\(primIndex)",
                    resolvedMatIdx: resolvedMatIdx,
                    vertexColorTint: vertexColorTint,
                    hasOutline: hasOutline,
                    normals: normals,
                    outlineMaskValues: outlineMaskValues
                )
            }
            if !split.headIndices.isEmpty {
                var headPart = part
                headPart.triangleIndices = MeshBuffers.TriangleIndices(split.headIndices)
                appendToBucket(
                    &headAccum,
                    bucketKey: bucketKey,
                    sourcePart: headPart,
                    partIndices: split.headIndices,
                    partID: "head_prim_\(meshIndex)_\(primIndex)",
                    outlineID: "head_outline_\(meshIndex)_\(primIndex)",
                    resolvedMatIdx: resolvedMatIdx,
                    vertexColorTint: vertexColorTint,
                    hasOutline: hasOutline,
                    normals: normals,
                    outlineMaskValues: outlineMaskValues
                )
            }
        } else {
            appendToBucket(
                &bodyAccum,
                bucketKey: bucketKey,
                sourcePart: part,
                partIndices: indices,
                partID: "prim_\(meshIndex)_\(primIndex)",
                outlineID: "outline_\(meshIndex)_\(primIndex)",
                resolvedMatIdx: resolvedMatIdx,
                vertexColorTint: vertexColorTint,
                hasOutline: hasOutline,
                normals: normals,
                outlineMaskValues: outlineMaskValues
            )
        }
    }

    private static func resolveNormals(
        for prim: GLTFPrimitive,
        positions: [SIMD3<Float>],
        preInvertIndices: [UInt32],
        reader: GLTFBufferReader,
        convertVRM0: Bool
    ) -> [SIMD3<Float>] {
        if let normAccessor = prim.attributes["NORMAL"],
           var rawNormals = try? reader.readVec3(accessorIndex: normAccessor),
           rawNormals.count == positions.count {
            if convertVRM0 {
                rawNormals = rawNormals.map { VRMCoordinateConverter.convertVRM0VectorToVRM1($0) }
            }
            let needsSanitize = rawNormals.contains { n in
                !n.x.isFinite || !n.y.isFinite || !n.z.isFinite || vrmLengthSquared(n) <= 1e-12
            }
            if needsSanitize {
                let fallbackNormals = Self.computeVertexNormals(positions: positions, indices: preInvertIndices)
                return (0..<rawNormals.count).map { v in
                    let n = rawNormals[v]
                    if n.x.isFinite && n.y.isFinite && n.z.isFinite && vrmLengthSquared(n) > 1e-12 {
                        return vrmNormalize(n, fallback: fallbackNormals[v])
                    }
                    return fallbackNormals[v]
                }
            }
            return rawNormals.map { vrmNormalize($0, fallback: SIMD3<Float>(0, 1, 0)) }
        }
        return Self.computeVertexNormals(positions: positions, indices: preInvertIndices)
    }

    private static func resolveTangents(
        for prim: GLTFPrimitive,
        positions: [SIMD3<Float>],
        normals: [SIMD3<Float>],
        uvs: [SIMD2<Float>]?,
        indices: [UInt32],
        reader: GLTFBufferReader,
        convertVRM0: Bool
    ) -> (tangents: [SIMD3<Float>], bitangents: [SIMD3<Float>])? {
        if let tanAcc = prim.attributes["TANGENT"],
           let rawTangents = try? reader.readVec4(accessorIndex: tanAcc),
           rawTangents.count == positions.count {
            var tArr: [SIMD3<Float>] = []
            var bArr: [SIMD3<Float>] = []
            tArr.reserveCapacity(positions.count)
            bArr.reserveCapacity(positions.count)
            for v in 0..<positions.count {
                var t3 = SIMD3<Float>(rawTangents[v].x, rawTangents[v].y, rawTangents[v].z)
                if convertVRM0 {
                    t3 = VRMCoordinateConverter.convertVRM0VectorToVRM1(t3)
                }
                let n = normals[v]
                let fallbackT = Self.orthogonalTangentFallback(for: n)
                let orthoT = vrmNormalize(t3 - n * vrmDot(n, t3), fallback: fallbackT)
                let sign: Float = rawTangents[v].w < 0 ? 1.0 : -1.0
                let bNorm = vrmNormalize(vrmCross(n, orthoT) * sign, fallback: vrmNormalize(vrmCross(n, fallbackT)))
                tArr.append(orthoT)
                bArr.append(bNorm)
            }
            return (tArr, bArr)
        } else if let uvs, uvs.count == positions.count {
            return Self.computeTangents(positions: positions, normals: normals, uvs: uvs, indices: indices)
        }
        return nil
    }

    private static func applyVertexColors(
        to part: inout MeshResource.Part,
        prim: GLTFPrimitive,
        vertexCount: Int,
        reader: GLTFBufferReader
    ) -> SIMD4<Float>? {
        guard let colorAcc = prim.attributes["COLOR_0"],
              let colors = try? reader.readColor0(accessorIndex: colorAcc),
              colors.count == vertexCount,
              !colors.isEmpty else {
            return nil
        }
        part[MeshBuffers.custom("COLOR_0", type: SIMD4<Float>.self)] = MeshBuffer(colors)
        let first = colors[0]
        let isUniform = colors.allSatisfy { c in
            abs(c.x - first.x) < 1e-4 &&
            abs(c.y - first.y) < 1e-4 &&
            abs(c.z - first.z) < 1e-4 &&
            abs(c.w - first.w) < 1e-4
        }
        if isUniform,
           abs(first.x - 1.0) > 1e-4 || abs(first.y - 1.0) > 1e-4 || abs(first.z - 1.0) > 1e-4 || abs(first.w - 1.0) > 1e-4 {
            return first
        }
        return nil
    }

    private static func applySkinning(
        to part: inout MeshResource.Part,
        prim: GLTFPrimitive,
        vertexCount: Int,
        indices: [UInt32],
        reader: GLTFBufferReader,
        skeletonID: String?,
        skinJointsForSplit: [Int],
        oldToNewJointIndex: [Int],
        firstPersonHeadNodes: Set<Int>?
    ) -> VRMFirstPersonSplitResult? {
        guard let skeletonID,
              let jointsAcc = prim.attributes["JOINTS_0"],
              let weightsAcc = prim.attributes["WEIGHTS_0"],
              let jointIndices0 = try? reader.readJointIndices(accessorIndex: jointsAcc),
              let jointWeights0 = try? reader.readVec4(accessorIndex: weightsAcc),
              jointIndices0.count >= vertexCount,
              jointWeights0.count >= vertexCount else {
            return nil
        }

        var jointIndices1: [SIMD4<UInt16>]?
        var jointWeights1: [SIMD4<Float>]?
        if let j1Acc = prim.attributes["JOINTS_1"],
           let w1Acc = prim.attributes["WEIGHTS_1"],
           let j1 = try? reader.readJointIndices(accessorIndex: j1Acc),
           let w1 = try? reader.readVec4(accessorIndex: w1Acc),
           j1.count >= vertexCount,
           w1.count >= vertexCount {
            jointIndices1 = j1
            jointWeights1 = w1
        }

        let influencesPerVertex = (jointIndices1 != nil && jointWeights1 != nil) ? 8 : 4
        var influences: [MeshJointInfluence] = []
        influences.reserveCapacity(vertexCount * influencesPerVertex)

        func remapJoint(_ raw: UInt16) -> Int {
            let idx = Int(raw)
            return (idx >= 0 && idx < oldToNewJointIndex.count) ? oldToNewJointIndex[idx] : 0
        }

        for v in 0..<vertexCount {
            let j0 = jointIndices0[v]
            let w0 = SIMD4<Float>(
                max(jointWeights0[v].x, 0),
                max(jointWeights0[v].y, 0),
                max(jointWeights0[v].z, 0),
                max(jointWeights0[v].w, 0)
            )
            if let j1Arr = jointIndices1, let w1Arr = jointWeights1 {
                let j1 = j1Arr[v]
                let w1 = SIMD4<Float>(
                    max(w1Arr[v].x, 0),
                    max(w1Arr[v].y, 0),
                    max(w1Arr[v].z, 0),
                    max(w1Arr[v].w, 0)
                )
                let sum = w0.x + w0.y + w0.z + w0.w + w1.x + w1.y + w1.z + w1.w
                if sum > 1e-6 {
                    let invSum = 1.0 / sum
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.x), weight: w0.x * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.y), weight: w0.y * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.z), weight: w0.z * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.w), weight: w0.w * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.x), weight: w1.x * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.y), weight: w1.y * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.z), weight: w1.z * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.w), weight: w1.w * invSum))
                } else {
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.x), weight: 1.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.y), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.z), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.w), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.x), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.y), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.z), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j1.w), weight: 0.0))
                }
            } else {
                let sum = w0.x + w0.y + w0.z + w0.w
                if sum > 1e-6 {
                    let invSum = 1.0 / sum
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.x), weight: w0.x * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.y), weight: w0.y * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.z), weight: w0.z * invSum))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.w), weight: w0.w * invSum))
                } else {
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.x), weight: 1.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.y), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.z), weight: 0.0))
                    influences.append(MeshJointInfluence(jointIndex: remapJoint(j0.w), weight: 0.0))
                }
            }
        }

        part.skeletonID = skeletonID
        part.jointInfluences = MeshResource.JointInfluences(
            influences: MeshBuffer(influences),
            influencesPerVertex: influencesPerVertex
        )

        if let headNodes = firstPersonHeadNodes, !headNodes.isEmpty, !skinJointsForSplit.isEmpty {
            return VRMFirstPersonSplitter.splitTriangles(
                indices: indices,
                jointIndices: jointIndices0,
                jointWeights: jointWeights0,
                secondaryJointIndices: jointIndices1,
                secondaryJointWeights: jointWeights1,
                skinJoints: skinJointsForSplit,
                headDescendantNodes: headNodes
            )
        }
        return nil
    }

    private static func applyMorphTargets(
        to part: inout MeshResource.Part,
        prim: GLTFPrimitive,
        morphTargetNames: [String],
        reader: GLTFBufferReader,
        convertVRM0: Bool
    ) throws {
        guard !prim.targets.isEmpty else { return }
        for (tIdx, targetAttrs) in prim.targets.enumerated() {
            let name = tIdx < morphTargetNames.count ? morphTargetNames[tIdx] : "morph_\(tIdx)"
            if let dPosAcc = targetAttrs["POSITION"] {
                var deltaPos = try reader.readVec3(accessorIndex: dPosAcc)
                if convertVRM0 {
                    deltaPos = deltaPos.map { VRMCoordinateConverter.convertVRM0PositionToVRM1($0) }
                }
                part.setBlendShapeOffsets(named: name, buffer: MeshBuffers.BlendShapeOffsets(deltaPos))
            }
        }
    }

    private static func sampleOutlineMaskValues(
        materialIndex: Int,
        document: VRMDocument,
        uvs: [SIMD2<Float>]?,
        vertexCount: Int,
        greenChannels: [Int: VRMGreenChannelMap]
    ) -> [Float]? {
        guard materialIndex >= 0,
              materialIndex < document.materials.count,
              case .mtoon(let mtoon) = document.materials[materialIndex],
              let maskTexIdx = mtoon.outlineWidthMultiplyTextureIndex,
              maskTexIdx >= 0, maskTexIdx < document.gltf.textures.count,
              let maskImgIdx = document.gltf.textures[maskTexIdx].source,
              let uvs,
              uvs.count == vertexCount,
              let gMap = greenChannels[maskImgIdx],
              gMap.width > 0, gMap.height > 0
        else {
            return nil
        }

        let sampler: GLTFSampler? = {
            guard maskTexIdx >= 0, maskTexIdx < document.gltf.textures.count,
                  let sIdx = document.gltf.textures[maskTexIdx].sampler,
                  sIdx >= 0, sIdx < document.gltf.samplers.count
            else { return nil }
            return document.gltf.samplers[sIdx]
        }()
        let wrapS = sampler?.wrapS ?? 10497
        let wrapT = sampler?.wrapT ?? 10497
        let cosR = cos(mtoon.textureRotation)
        let sinR = sin(mtoon.textureRotation)
        var out = [Float](repeating: 1.0, count: vertexCount)
        for v in 0..<vertexCount {
            // Convert RealityKit bottom-left UV back to glTF top-left image UV and apply KHR_texture_transform
            let rawU = uvs[v].x
            let rawV = 1.0 - uvs[v].y
            let su = rawU * mtoon.textureScale.x
            let sv = rawV * mtoon.textureScale.y
            let tu = su * cosR - sv * sinR + mtoon.textureOffset.x
            let tv = su * sinR + sv * cosR + mtoon.textureOffset.y
            let u = Self.wrapUV(tu, mode: wrapS)
            let gltfV = Self.wrapUV(tv, mode: wrapT)
            let px = min(max(Int((u * Float(max(gMap.width - 1, 0))).rounded()), 0), gMap.width - 1)
            let py = min(max(Int((gltfV * Float(max(gMap.height - 1, 0))).rounded()), 0), gMap.height - 1)
            out[v] = gMap.values[py * gMap.width + px]
        }
        return out
    }

    private static func makeMaskedOutlinePart(
        from sourcePart: MeshResource.Part,
        normals: [SIMD3<Float>],
        outlineMaskValues: [Float]?,
        sourceIndices: [UInt32],
        id: String,
        materialIndex: Int
    ) -> MeshResource.Part? {
        var op = sourcePart
        op.id = id
        op.materialIndex = materialIndex
        guard let mask = outlineMaskValues else {
            return op
        }
        var maskedNormals = normals
        for v in 0..<maskedNormals.count {
            maskedNormals[v] = maskedNormals[v] * mask[v]
        }
        op.normals = MeshBuffers.Normals(maskedNormals)

        // Drop triangles completely masked to 0 (e.g., mouth interior & lips) to prevent Z-fighting
        var keptIndices: [UInt32] = []
        keptIndices.reserveCapacity(sourceIndices.count)
        let triCount = sourceIndices.count / 3
        for t in 0..<triCount {
            let i0 = sourceIndices[t * 3]
            let i1 = sourceIndices[t * 3 + 1]
            let i2 = sourceIndices[t * 3 + 2]
            let m0 = Int(i0) < mask.count ? mask[Int(i0)] : 1.0
            let m1 = Int(i1) < mask.count ? mask[Int(i1)] : 1.0
            let m2 = Int(i2) < mask.count ? mask[Int(i2)] : 1.0
            if m0 > 1e-4 || m1 > 1e-4 || m2 > 1e-4 {
                keptIndices.append(i0); keptIndices.append(i1); keptIndices.append(i2)
            }
        }
        guard !keptIndices.isEmpty else { return nil }
        op.triangleIndices = MeshBuffers.TriangleIndices(keptIndices)
        return op
    }

    private static func resolveBucketKey(
        materialIndex: Int,
        materials: [VRMMaterial],
        renderOrderOffset: Int
    ) -> VRMRenderBucketKey {
        guard materialIndex >= 0, materialIndex < materials.count else {
            return VRMRenderBucketKey(category: .opaqueOrMask, renderOrderOffset: 0)
        }
        switch materials[materialIndex] {
        case .mtoon(let m) where m.alphaMode == .blend:
            let cat: VRMRenderBucketCategory = m.transparentWithZWrite ? .transparentWithZWrite : .transparentOverlay
            return VRMRenderBucketKey(category: cat, renderOrderOffset: renderOrderOffset)
        case .pbr(let s) where s.alphaMode == .blend,
             .unlit(let s) where s.alphaMode == .blend:
            let cat: VRMRenderBucketCategory = s.transparentWithZWrite ? .transparentWithZWrite : .transparentOverlay
            return VRMRenderBucketKey(category: cat, renderOrderOffset: renderOrderOffset)
        default:
            return VRMRenderBucketKey(category: .opaqueOrMask, renderOrderOffset: 0)
        }
    }

    private static func appendToBucket(
        _ dict: inout [VRMRenderBucketKey: BucketAccumulator],
        bucketKey: VRMRenderBucketKey,
        sourcePart: MeshResource.Part,
        partIndices: [UInt32],
        partID: String,
        outlineID: String,
        resolvedMatIdx: Int,
        vertexColorTint: SIMD4<Float>?,
        hasOutline: Bool,
        normals: [SIMD3<Float>],
        outlineMaskValues: [Float]?
    ) {
        var acc = dict[bucketKey] ?? BucketAccumulator()
        var p = sourcePart
        p.id = partID
        p.materialIndex = acc.materialIndices.count
        acc.parts.append(p)
        acc.materialIndices.append(resolvedMatIdx)
        acc.vertexColorTints.append(vertexColorTint)
        if hasOutline,
           let op = makeMaskedOutlinePart(
               from: p,
               normals: normals,
               outlineMaskValues: outlineMaskValues,
               sourceIndices: partIndices,
               id: outlineID,
               materialIndex: acc.outlineMaterialIndices.count
           ) {
            acc.outlineParts.append(op)
            acc.outlineMaterialIndices.append(resolvedMatIdx)
            acc.outlineVertexColorTints.append(vertexColorTint)
        }
        dict[bucketKey] = acc
    }

    private static func makeMeshContents(
        meshIndex: Int,
        idSuffix: String,
        parts list: [MeshResource.Part],
        skeleton: MeshResource.Skeleton?
    ) -> MeshResource.Contents? {
        guard !list.isEmpty else { return nil }
        var c = MeshResource.Contents()
        if let skeleton {
            c.skeletons = MeshSkeletonCollection([skeleton])
        }
        let modelID = "mesh_\(meshIndex)\(idSuffix)"
        c.models = MeshModelCollection([MeshResource.Model(id: modelID, parts: list)])
        c.instances = MeshInstanceCollection([MeshResource.Instance(id: "inst_\(meshIndex)\(idSuffix)", model: modelID)])
        return c
    }

    private static func prepareBuckets(
        _ dict: [VRMRenderBucketKey: BucketAccumulator],
        meshIndex: Int,
        prefix: String,
        skeleton: MeshResource.Skeleton?
    ) -> [VRMPreparedMeshBucket] {
        var out: [VRMPreparedMeshBucket] = []
        for (idx, key) in dict.keys.sorted().enumerated() {
            guard let acc = dict[key],
                  let surfaceContents = makeMeshContents(meshIndex: meshIndex, idSuffix: "\(prefix)_b\(idx)", parts: acc.parts, skeleton: skeleton)
            else { continue }
            let outlineContents = makeMeshContents(meshIndex: meshIndex, idSuffix: "\(prefix)_b\(idx)_outline", parts: acc.outlineParts, skeleton: skeleton)
            out.append(VRMPreparedMeshBucket(
                key: key,
                surfaceContents: surfaceContents,
                materialIndices: acc.materialIndices,
                vertexColorTints: acc.vertexColorTints,
                outlineContents: outlineContents,
                outlineMaterialIndices: acc.outlineMaterialIndices,
                outlineVertexColorTints: acc.outlineVertexColorTints
            ))
        }
        return out
    }

    // MARK: - Geometry Helpers (Triangulation, Normals, Tangents)

    private static func triangulate(indices: [UInt32], mode: GLTFPrimitiveMode) -> [UInt32] {
        switch mode {
        case .triangles:
            return indices
        case .triangleStrip:
            guard indices.count >= 3 else { return [] }
            var out: [UInt32] = []
            out.reserveCapacity((indices.count - 2) * 3)
            for i in 0..<(indices.count - 2) {
                if i % 2 == 0 {
                    out.append(indices[i])
                    out.append(indices[i + 1])
                    out.append(indices[i + 2])
                } else {
                    out.append(indices[i + 1])
                    out.append(indices[i])
                    out.append(indices[i + 2])
                }
            }
            return out
        case .triangleFan:
            guard indices.count >= 3 else { return [] }
            var out: [UInt32] = []
            out.reserveCapacity((indices.count - 2) * 3)
            let root = indices[0]
            for i in 1..<(indices.count - 1) {
                out.append(root)
                out.append(indices[i])
                out.append(indices[i + 1])
            }
            return out
        default:
            return []
        }
    }

    private static func computeVertexNormals(positions: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var accum = [SIMD3<Float>](repeating: .zero, count: positions.count)
        let triCount = indices.count / 3
        for t in 0..<triCount {
            let i0 = Int(indices[t * 3])
            let i1 = Int(indices[t * 3 + 1])
            let i2 = Int(indices[t * 3 + 2])
            guard i0 < positions.count, i1 < positions.count, i2 < positions.count else { continue }
            let e1 = positions[i1] - positions[i0]
            let e2 = positions[i2] - positions[i0]
            let faceNormal = vrmCross(e1, e2)
            accum[i0] += faceNormal
            accum[i1] += faceNormal
            accum[i2] += faceNormal
        }
        return accum.map { vrmNormalize($0, fallback: SIMD3<Float>(0, 1, 0)) }
    }

    private static func computeTangents(
        positions: [SIMD3<Float>],
        normals: [SIMD3<Float>],
        uvs: [SIMD2<Float>],
        indices: [UInt32]
    ) -> (tangents: [SIMD3<Float>], bitangents: [SIMD3<Float>]) {
        var tan1 = [SIMD3<Float>](repeating: .zero, count: positions.count)
        var tan2 = [SIMD3<Float>](repeating: .zero, count: positions.count)
        let triCount = indices.count / 3
        for t in 0..<triCount {
            let i0 = Int(indices[t * 3])
            let i1 = Int(indices[t * 3 + 1])
            let i2 = Int(indices[t * 3 + 2])
            guard i0 < positions.count, i1 < positions.count, i2 < positions.count else { continue }
            let p0 = positions[i0], p1 = positions[i1], p2 = positions[i2]
            let w0 = uvs[i0], w1 = uvs[i1], w2 = uvs[i2]
            let x1 = p1.x - p0.x, x2 = p2.x - p0.x
            let y1 = p1.y - p0.y, y2 = p2.y - p0.y
            let z1 = p1.z - p0.z, z2 = p2.z - p0.z
            let s1 = w1.x - w0.x, s2 = w2.x - w0.x
            let t1 = w1.y - w0.y, t2 = w2.y - w0.y
            let denom = s1 * t2 - s2 * t1
            guard abs(denom) > 1e-8 else { continue }
            let r = 1.0 / denom
            let sdir = SIMD3<Float>((t2 * x1 - t1 * x2) * r, (t2 * y1 - t1 * y2) * r, (t2 * z1 - t1 * z2) * r)
            let tdir = SIMD3<Float>((s1 * x2 - s2 * x1) * r, (s1 * y2 - s2 * y1) * r, (s1 * z2 - s2 * z1) * r)
            tan1[i0] += sdir; tan1[i1] += sdir; tan1[i2] += sdir
            tan2[i0] += tdir; tan2[i1] += tdir; tan2[i2] += tdir
        }

        var tangents: [SIMD3<Float>] = []
        var bitangents: [SIMD3<Float>] = []
        tangents.reserveCapacity(positions.count)
        bitangents.reserveCapacity(positions.count)
        for v in 0..<positions.count {
            let n = normals[v]
            let t = tan1[v]
            let fallbackT = Self.orthogonalTangentFallback(for: n)
            let orthoT = vrmNormalize(t - n * vrmDot(n, t), fallback: fallbackT)
            let handedness: Float = vrmDot(vrmCross(n, orthoT), tan2[v]) < 0 ? -1.0 : 1.0
            let b = vrmNormalize(vrmCross(n, orthoT) * handedness, fallback: vrmNormalize(vrmCross(n, fallbackT)))
            tangents.append(orthoT)
            bitangents.append(b)
        }
        return (tangents, bitangents)
    }

    private static func orthogonalTangentFallback(for n: SIMD3<Float>) -> SIMD3<Float> {
        let axis = abs(n.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        return vrmNormalize(vrmCross(axis, n), fallback: SIMD3<Float>(1, 0, 0))
    }

    private static func wrapUV(_ c: Float, mode: Int) -> Float {
        switch mode {
        case 33071: // CLAMP_TO_EDGE
            return min(max(c, 0.0), 1.0)
        case 33648: // MIRRORED_REPEAT
            let tile = floor(c)
            let frac = c - tile
            let isOdd = Int(tile) & 1 != 0
            return isOdd ? (1.0 - frac) : frac
        default: // REPEAT
            if c >= 0.0 && c <= 1.0 {
                return c
            }
            return c - floor(c)
        }
    }

    private struct BuiltSkeleton {
        let skeleton: MeshResource.Skeleton
        let sortedNodeIndices: [Int]
        let sortedParentIndices: [Int?]
        let jointNames: [String]
        let oldToNewJointIndex: [Int]
    }

    private static func sanitizedJointName(nodeName: String?, fallbackIndex: Int, nodeIndex: Int) -> String {
        let raw = nodeName ?? "joint_\(fallbackIndex)"
        let safe = raw.replacingOccurrences(of: "/", with: "_")
        return "\(safe)_\(nodeIndex)"
    }

    private static func buildSkeleton(
        id: String,
        skin: GLTFSkin,
        document: VRMDocument,
        graph: VRMNodeGraph,
        reader: GLTFBufferReader
    ) throws -> BuiltSkeleton {
        let jointCount = skin.joints.count

        // Map glTF nodeIndex -> original skin joint index
        var nodeToOldJoint: [Int: Int] = [:]
        for (jIdx, nodeIdx) in skin.joints.enumerated() {
            nodeToOldJoint[nodeIdx] = jIdx
        }

        // Compute nearest ancestor joint in original joint indices (skipping non-joint intermediate nodes)
        var oldParent: [Int?] = Array(repeating: nil, count: jointCount)
        for (jIdx, nodeIdx) in skin.joints.enumerated() {
            guard nodeIdx >= 0, nodeIdx < graph.nodeCount else { continue }
            var ancestor = graph.parents[nodeIdx]
            var seen = Set<Int>([nodeIdx])
            while let anc = ancestor {
                if !seen.insert(anc).inserted { break }
                if let pj = nodeToOldJoint[anc] {
                    oldParent[jIdx] = pj
                    break
                }
                ancestor = graph.parents[anc]
            }
        }

        // Topologically sort joints so parentIndex < jointIndex is strictly guaranteed for RealityKit
        var sortedOldIndices: [Int] = []
        sortedOldIndices.reserveCapacity(jointCount)
        var visited = [Bool](repeating: false, count: jointCount)
        func visit(_ oldIdx: Int) {
            guard oldIdx >= 0, oldIdx < jointCount, !visited[oldIdx] else { return }
            visited[oldIdx] = true
            if let p = oldParent[oldIdx] {
                visit(p)
            }
            sortedOldIndices.append(oldIdx)
        }
        for i in 0..<jointCount {
            visit(i)
        }

        let rootCount = oldParent.filter { $0 == nil }.count
        let needsSyntheticRoot = rootCount > 1
        let indexShift = needsSyntheticRoot ? 1 : 0

        var oldToNew = [Int](repeating: 0, count: jointCount)
        for (newIdx, oldIdx) in sortedOldIndices.enumerated() {
            oldToNew[oldIdx] = newIdx + indexShift
        }

        let rawIBMs: [simd_float4x4]
        if let ibmAccessor = skin.inverseBindMatrices {
            let rawMatrices = try reader.readMat4(accessorIndex: ibmAccessor)
            rawIBMs = rawMatrices.map { elements in
                var m = VRMMatrix4x4(columnMajor: elements)
                if document.requiresVRM0CoordinateConversion {
                    m = VRMCoordinateConverter.convertVRM0MatrixToVRM1(m)
                }
                return m.simdMatrix
            }
        } else {
            rawIBMs = Array(repeating: matrix_identity_float4x4, count: jointCount)
        }

        var sortedNodeIndices: [Int] = []
        var sortedParentIndices: [Int?] = []
        var jointNames: [String] = []
        var joints: [MeshResource.Skeleton.Joint] = []
        sortedNodeIndices.reserveCapacity(jointCount + indexShift)
        sortedParentIndices.reserveCapacity(jointCount + indexShift)
        jointNames.reserveCapacity(jointCount + indexShift)
        joints.reserveCapacity(jointCount + indexShift)

        if needsSyntheticRoot {
            let rootName = "\(id)_root"
            sortedNodeIndices.append(-1)
            sortedParentIndices.append(nil)
            jointNames.append(rootName)
            joints.append(MeshResource.Skeleton.Joint(
                name: rootName,
                parentIndex: nil,
                inverseBindPoseMatrix: matrix_identity_float4x4,
                restPoseTransform: .identity
            ))
        }

        for (i, oldIdx) in sortedOldIndices.enumerated() {
            let newIdx = i + indexShift
            let nodeIdx = skin.joints[oldIdx]
            let rawNodeName = (nodeIdx >= 0 && nodeIdx < document.gltf.nodes.count)
                ? document.gltf.nodes[nodeIdx].name
                : nil
            let jointName = sanitizedJointName(
                nodeName: rawNodeName,
                fallbackIndex: newIdx,
                nodeIndex: nodeIdx
            )
            let parentOldIdx = oldParent[oldIdx]
            let parentNewIdx: Int? = parentOldIdx.map { oldToNew[$0] } ?? (needsSyntheticRoot ? 0 : nil)
            let rawParentNodeIdx: Int? = parentOldIdx.map { skin.joints[$0] }
            let parentNodeIdx: Int? = rawParentNodeIdx.flatMap { ($0 >= 0 && $0 < graph.nodeCount) ? $0 : nil }

            let rest: VRMTransform = (nodeIdx >= 0 && nodeIdx < graph.nodeCount)
                ? graph.relativeTransform(of: nodeIdx, relativeTo: parentNodeIdx)
                : .identity
            let restTransform = Transform(
                scale: rest.scale,
                rotation: rest.rotation.simdQuat,
                translation: rest.translation
            )
            let ibm = (oldIdx < rawIBMs.count) ? rawIBMs[oldIdx] : matrix_identity_float4x4

            sortedNodeIndices.append(nodeIdx)
            sortedParentIndices.append(parentNewIdx)
            jointNames.append(jointName)
            joints.append(MeshResource.Skeleton.Joint(
                name: jointName,
                parentIndex: parentNewIdx,
                inverseBindPoseMatrix: ibm,
                restPoseTransform: restTransform
            ))
        }

        return BuiltSkeleton(
            skeleton: MeshResource.Skeleton(id: id, joints: joints),
            sortedNodeIndices: sortedNodeIndices,
            sortedParentIndices: sortedParentIndices,
            jointNames: jointNames,
            oldToNewJointIndex: oldToNew
        )
    }
}
#endif

#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore
import VRMGLTF

/// Errors thrown while loading a VRM asset into RealityKit.
public enum VRMLoadError: Error, LocalizedError, Sendable, Equatable {
    case resourceNotFound(name: String)

    public var errorDescription: String? {
        switch self {
        case .resourceNotFound(let name):
            return "VRM resource '\(name)' could not be found in the specified bundle."
        }
    }
}

/// Configuration controlling how `Entity.loadVRM(...)` builds materials, outlines, and ECS components.
@MainActor
public struct VRMConfiguration {
    /// Strategy controlling how VRM materials are translated into RealityKit `Material`s.
    public enum MaterialMode: Sendable, Equatable, Hashable, CaseIterable {
        /// Uses MToon Metal `CustomMaterial` on iOS/macOS and falls back to PBR/Unlit on visionOS.
        case automatic
        /// Always uses standard RealityKit `PhysicallyBasedMaterial` / `UnlitMaterial`.
        case standardOnly
    }

    public var materialMode: MaterialMode
    public var materialProvider: (any VRMMaterialProvider)?
    public var springBone: VRMSpringBoneConfiguration
    public var viewMode: VRMComponent.ViewMode
    public var updateMode: VRMComponent.UpdateMode
    public var isOutlineEnabled: Bool
    /// Extra bounding-box margin (meters) applied to skinned `ModelComponent.boundsMargin` to prevent
    /// frustum culling and visionOS passthrough depth-reprojection clipping when deformed beyond rest pose.
    public var skinnedMeshBoundsMargin: Float
    /// Enables `DynamicLightShadowComponent` on opaque/cutout surface meshes (transparent overlays are excluded).
    public var castsDynamicShadow: Bool
    /// Enables `GroundingShadowComponent` on opaque/cutout surface meshes (useful on visionOS and AR).
    public var castsGroundingShadow: Bool
    /// Optional maximum pixel dimension (width or height) applied when decoding textures.
    /// Images larger than this limit are downscaled during decode via ImageIO, reducing VRAM and load time.
    /// `nil` disables downscaling and preserves original texture dimensions.
    public var maxTextureSize: Int?
    public var registersSystemAutomatically: Bool

    public static var `default`: VRMConfiguration {
        VRMConfiguration()
    }

    public init(
        materialMode: MaterialMode = .automatic,
        materialProvider: (any VRMMaterialProvider)? = nil,
        springBone: VRMSpringBoneConfiguration = VRMSpringBoneConfiguration(),
        viewMode: VRMComponent.ViewMode = .thirdPerson,
        updateMode: VRMComponent.UpdateMode = .automatic,
        isOutlineEnabled: Bool = true,
        skinnedMeshBoundsMargin: Float = 0.5,
        castsDynamicShadow: Bool = true,
        castsGroundingShadow: Bool = true,
        maxTextureSize: Int? = nil,
        registersSystemAutomatically: Bool = true
    ) {
        self.materialMode = materialMode
        self.materialProvider = materialProvider
        self.springBone = springBone
        self.viewMode = viewMode
        self.updateMode = updateMode
        self.isOutlineEnabled = isOutlineEnabled
        self.skinnedMeshBoundsMargin = skinnedMeshBoundsMargin
        self.castsDynamicShadow = castsDynamicShadow
        self.castsGroundingShadow = castsGroundingShadow
        self.maxTextureSize = maxTextureSize
        self.registersSystemAutomatically = registersSystemAutomatically
    }
}

public extension Entity {
    /// Loads a `.vrm` file (VRM 0.x or VRM 1.0) from a local file URL into a RealityKit `Entity`
    /// configured with `VRMComponent`, `VRMExpressionComponent`, `VRMLookAtComponent`,
    /// `VRMSpringBoneComponent`, `VRMHumanoidPoseComponent`, and `VRMAnimationComponent`.
    @MainActor
    static func loadVRM(
        contentsOf url: URL,
        configuration: VRMConfiguration = .default
    ) async throws -> Entity {
        let data = try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: url)
        }.value
        return try await loadVRM(data: data, configuration: configuration)
    }

    /// Loads a bundled `.vrm` resource by name into a RealityKit `Entity`.
    ///
    /// Accepts names with or without the `.vrm` extension (matching `Entity.load(named:in:)`).
    @MainActor
    static func loadVRM(
        named name: String,
        in bundle: Bundle? = nil,
        configuration: VRMConfiguration = .default
    ) async throws -> Entity {
        let targetBundle = bundle ?? .main
        let baseName = name.hasSuffix(".vrm") ? String(name.dropLast(4)) : name
        guard let url = targetBundle.url(forResource: baseName, withExtension: "vrm")
            ?? targetBundle.url(forResource: name, withExtension: nil)
        else {
            throw VRMLoadError.resourceNotFound(name: name)
        }
        return try await loadVRM(contentsOf: url, configuration: configuration)
    }

    /// Loads a `.vrm` binary payload into a RealityKit `Entity`.
    @MainActor
    static func loadVRM(
        data: Data,
        configuration: VRMConfiguration = .default
    ) async throws -> Entity {
        let document = try await Task.detached(priority: .userInitiated) {
            try VRMLoaderCore.load(data: data)
        }.value
        return try await loadVRM(document: document, configuration: configuration)
    }

    /// Asynchronously builds a RealityKit `Entity` hierarchy and VRM ECS components from an
    /// already-parsed `VRMDocument`, offloading image decoding and CPU mesh preparation off `@MainActor`
    /// so UI loading indicators remain responsive.
    @MainActor
    static func loadVRM(
        document: VRMDocument,
        configuration: VRMConfiguration = .default
    ) async throws -> Entity {
        if configuration.registersSystemAutomatically {
            VRMSystem.registerAll()
        }

        let springBoneConfig = configuration.springBone
        let maxTextureSize = configuration.maxTextureSize
        let (pipeline, headDescendantNodes, activeSceneNodes, predecodedTextures) = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let pipeline = try VRMUpdatePipeline(
                document: document,
                springBoneConfiguration: springBoneConfig
            )
            let headNodes = Self.computeHeadDescendantNodes(document: document, nodeGraph: pipeline.nodeGraph)
            let activeNodes = Self.computeActiveSceneNodes(document: document)
            let predecoded = try await VRMTextureCache.predecodeAssets(
                for: document,
                maxTextureSize: maxTextureSize
            )
            return (pipeline, headNodes, activeNodes, predecoded)
        }.value

        let textureCache = VRMTextureCache(
            document: document,
            maxTextureSize: maxTextureSize,
            predecoded: predecodedTextures
        )
        let provider: any VRMMaterialProvider = configuration.materialProvider
            ?? VRMDefaultMaterialProvider(mode: configuration.materialMode)

        var builtMaterials: [VRMBuiltMaterial] = []
        builtMaterials.reserveCapacity(document.materials.count)
        for (idx, material) in document.materials.enumerated() {
            try Task.checkCancellation()
            builtMaterials.append(try provider.makeMaterial(for: material, textures: textureCache))
            if idx & 1 == 1 {
                await Task.yield()
            }
        }

        let materialMeta = builtMaterials.map {
            VRMMaterialMeshMeta(renderOrderOffset: $0.renderOrderOffset, hasOutline: $0.outline != nil)
        }
        let nodeGraph = pipeline.nodeGraph
        let greenChannels = predecodedTextures.greenChannels

        let preparedMeshes: [Int: VRMPreparedMesh] = try await Task.detached(priority: .userInitiated) {
            var prepared: [Int: VRMPreparedMesh] = [:]
            for (nodeIdx, gltfNode) in document.gltf.nodes.enumerated() {
                try Task.checkCancellation()
                if let activeSceneNodes, !activeSceneNodes.contains(nodeIdx) {
                    continue
                }
                guard let meshIdx = gltfNode.mesh, meshIdx >= 0, meshIdx < document.gltf.meshes.count else {
                    continue
                }
                let effectiveFirstPerson = document.firstPerson.effectiveType(for: nodeIdx)
                let splitHeadNodes: Set<Int>? = (effectiveFirstPerson == .auto && gltfNode.skin != nil && !headDescendantNodes.isEmpty)
                    ? headDescendantNodes
                    : nil
                let nodeDet = nodeGraph.modelMatrices[nodeIdx].decomposedTransform().scale
                let invertWinding = (gltfNode.skin == nil) && (nodeDet.x * nodeDet.y * nodeDet.z < 0)
                prepared[nodeIdx] = try VRMMeshBuilder.prepareMesh(
                    meshIndex: meshIdx,
                    skinIndex: gltfNode.skin,
                    document: document,
                    nodeGraph: nodeGraph,
                    materialMeta: materialMeta,
                    greenChannels: greenChannels,
                    firstPersonHeadNodes: splitHeadNodes,
                    invertWinding: invertWinding
                )
            }
            return prepared
        }.value

        var builtMeshesByNode: [Int: VRMBuiltMesh] = [:]
        builtMeshesByNode.reserveCapacity(preparedMeshes.count)
        for (nodeIdx, prepared) in preparedMeshes.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            builtMeshesByNode[nodeIdx] = try VRMMeshBuilder.finalizeMesh(prepared, builtMaterials: builtMaterials, documentMaterials: document.materials, textures: textureCache)
            await Task.yield()
        }

        textureCache.purgePredecodedImages()
        return assembleVRMEntity(
            document: document,
            configuration: configuration,
            pipeline: pipeline,
            textureCache: textureCache,
            headDescendantNodes: headDescendantNodes,
            activeSceneNodes: activeSceneNodes,
            builtMeshesByNode: builtMeshesByNode
        )
    }

    /// Synchronously builds a RealityKit `Entity` hierarchy and VRM ECS components from an already-parsed `VRMDocument`.
    @MainActor
    static func loadVRM(
        document: VRMDocument,
        configuration: VRMConfiguration = .default
    ) throws -> Entity {
        if configuration.registersSystemAutomatically {
            VRMSystem.registerAll()
        }

        let pipeline = try VRMUpdatePipeline(
            document: document,
            springBoneConfiguration: configuration.springBone
        )

        let textureCache = VRMTextureCache(
            document: document,
            maxTextureSize: configuration.maxTextureSize
        )
        let provider: any VRMMaterialProvider = configuration.materialProvider
            ?? VRMDefaultMaterialProvider(mode: configuration.materialMode)
        let builtMaterials = try document.materials.map {
            try provider.makeMaterial(for: $0, textures: textureCache)
        }

        let headDescendantNodes = Self.computeHeadDescendantNodes(document: document, nodeGraph: pipeline.nodeGraph)
        let activeSceneNodes = Self.computeActiveSceneNodes(document: document)

        var builtMeshesByNode: [Int: VRMBuiltMesh] = [:]
        for (nodeIdx, gltfNode) in document.gltf.nodes.enumerated() {
            if let activeSceneNodes, !activeSceneNodes.contains(nodeIdx) {
                continue
            }
            guard let meshIdx = gltfNode.mesh, meshIdx >= 0, meshIdx < document.gltf.meshes.count else {
                continue
            }
            let effectiveFirstPerson = document.firstPerson.effectiveType(for: nodeIdx)
            let splitHeadNodes: Set<Int>? = (effectiveFirstPerson == .auto && gltfNode.skin != nil && !headDescendantNodes.isEmpty)
                ? headDescendantNodes
                : nil
            let nodeDet = pipeline.nodeGraph.modelMatrices[nodeIdx].decomposedTransform().scale
            let invertWinding = (gltfNode.skin == nil) && (nodeDet.x * nodeDet.y * nodeDet.z < 0)
            builtMeshesByNode[nodeIdx] = try VRMMeshBuilder.buildMesh(
                meshIndex: meshIdx,
                skinIndex: gltfNode.skin,
                document: document,
                nodeGraph: pipeline.nodeGraph,
                builtMaterials: builtMaterials,
                textures: textureCache,
                firstPersonHeadNodes: splitHeadNodes,
                invertWinding: invertWinding
            )
        }

        textureCache.purgePredecodedImages()
        return assembleVRMEntity(
            document: document,
            configuration: configuration,
            pipeline: pipeline,
            textureCache: textureCache,
            headDescendantNodes: headDescendantNodes,
            activeSceneNodes: activeSceneNodes,
            builtMeshesByNode: builtMeshesByNode
        )
    }

    private nonisolated static func computeHeadDescendantNodes(
        document: VRMDocument,
        nodeGraph: VRMNodeGraph
    ) -> Set<Int> {
        if let headNode = document.humanoid.nodeIndex(for: .head) {
            return VRMFirstPersonSplitter.collectHeadDescendantNodes(
                headNode: headNode,
                graph: nodeGraph
            )
        }
        return []
    }

    private nonisolated static func computeActiveSceneNodes(document: VRMDocument) -> Set<Int>? {
        guard !document.gltf.scenes.isEmpty else { return nil }
        let sceneIdx = min(max(document.gltf.scene ?? 0, 0), document.gltf.scenes.count - 1)
        var visited = Set<Int>()
        var stack = document.gltf.scenes[sceneIdx].nodes
        while let curr = stack.popLast() {
            guard curr >= 0, curr < document.gltf.nodes.count, visited.insert(curr).inserted else { continue }
            for child in document.gltf.nodes[curr].children {
                stack.append(child)
            }
        }
        return visited.isEmpty ? nil : visited
    }

    @MainActor
    private static func assembleVRMEntity(
        document: VRMDocument,
        configuration: VRMConfiguration,
        pipeline: VRMUpdatePipeline,
        textureCache: VRMTextureCache,
        headDescendantNodes: Set<Int>,
        activeSceneNodes: Set<Int>?,
        builtMeshesByNode: [Int: VRMBuiltMesh]
    ) -> Entity {
        let rootEntity = Entity()
        rootEntity.name = document.meta.name
        let sortGroup = ModelSortGroup(depthPass: .none)

        var nodeEntities: [Int: Entity] = [:]
        var skinnedBindings: [VRMSkinnedMeshBinding] = []
        var morphBindings: [VRMMorphMeshBinding] = []
        var materialBindings: [VRMMaterialSlotBinding] = []
        var firstPersonBindings: [VRMFirstPersonBinding] = []

        for (nodeIdx, gltfNode) in document.gltf.nodes.enumerated() {
            // Keep every glTF node as a pure transform Entity so toggling FirstPerson mesh visibility
            // never recursively disables child nodes, child meshes, or user-attached props.
            let nodeEntity = Entity()
            nodeEntity.name = gltfNode.name ?? "node_\(nodeIdx)"
            nodeEntity.components.set(VRMNodeTagComponent(nodeIndex: nodeIdx))
            let rest = pipeline.nodeGraph.restTransforms[nodeIdx]
            nodeEntity.transform = Transform(
                scale: rest.scale,
                rotation: rest.rotation.simdQuat,
                translation: rest.translation
            )
            nodeEntities[nodeIdx] = nodeEntity

            guard let meshIdx = gltfNode.mesh,
                  meshIdx >= 0, meshIdx < document.gltf.meshes.count,
                  let built = builtMeshesByNode[nodeIdx]
            else {
                continue
            }

            let effectiveFirstPerson = document.firstPerson.effectiveType(for: nodeIdx)
            let initialMorphWeights = gltfNode.weights ?? document.gltf.meshes[meshIdx].weights

            let jointNames = built.jointNames
            let isSkinned = built.skeletonID != nil

            func attachRenderBucket(
                _ bucket: VRMBuiltMeshBucket,
                bucketIndex: Int,
                role: VRMRenderMeshTagComponent.Role,
                outlineRole: VRMRenderMeshTagComponent.Role,
                nameSuffix: String,
                visibility: VRMFirstPersonType
            ) {
                let modelEntity = ModelEntity(mesh: bucket.meshResource, materials: bucket.materials)
                let suffix = bucketIndex == 0 ? nameSuffix : "\(nameSuffix)_b\(bucketIndex)"
                modelEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")\(suffix)"
                modelEntity.components.set(VRMRenderMeshTagComponent(nodeIndex: nodeIdx, role: role, bucketIndex: bucketIndex))

                if isSkinned && configuration.skinnedMeshBoundsMargin > 0 {
                    modelEntity.model?.boundsMargin = configuration.skinnedMeshBoundsMargin
                }

                let isTransparent = (bucket.key.category != .opaqueOrMask)
                if isTransparent {
                    modelEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(bucket.key.renderOrderOffset)))
                }
                modelEntity.components.set(DynamicLightShadowComponent(
                    castsShadow: configuration.castsDynamicShadow && !isTransparent
                ))
                modelEntity.components.set(GroundingShadowComponent(
                    castsShadow: configuration.castsGroundingShadow && !isTransparent
                ))

                materialBindings.append(VRMMaterialSlotBinding(
                    nodeIndex: nodeIdx,
                    role: role,
                    bucketIndex: bucketIndex,
                    entity: modelEntity,
                    materialIndices: bucket.materialIndices,
                    baseMaterials: bucket.materials
                ))

                if let skelID = built.skeletonID, let skel = built.skeleton {
                    modelEntity.components.set(SkeletalPosesComponent(poses: [SkeletalPose(id: skelID, from: skel)]))
                    skinnedBindings.append(VRMSkinnedMeshBinding(
                        nodeIndex: nodeIdx,
                        role: role,
                        bucketIndex: bucketIndex,
                        entity: modelEntity,
                        skeletonID: skelID,
                        jointNodeIndices: built.jointNodeIndices,
                        jointParentIndices: built.jointParentIndices,
                        jointNames: jointNames
                    ))
                }

                if !built.morphTargetNames.isEmpty {
                    let mapping = BlendShapeWeightsMapping(meshResource: bucket.meshResource)
                    var comp = BlendShapeWeightsComponent(weightsMapping: mapping)
                    if !comp.weightSet.isEmpty {
                        let weightSetMappings = VRMMorphMeshBinding.makeWeightSetMappings(
                            nodeIndex: nodeIdx,
                            morphTargetNames: built.morphTargetNames,
                            defaultWeights: initialMorphWeights,
                            component: comp
                        )
                        if !initialMorphWeights.isEmpty {
                            for setIdx in comp.weightSet.indices {
                                let slots = weightSetMappings[setIdx]
                                var wVals = comp.weightSet[setIdx].weights
                                let count = min(wVals.count, slots.count)
                                for wIdx in 0..<count {
                                    wVals[wIdx] = slots[wIdx].defaultWeight
                                }
                                comp.weightSet[setIdx].weights = wVals
                            }
                        }
                        modelEntity.components.set(comp)
                        morphBindings.append(VRMMorphMeshBinding(
                            nodeIndex: nodeIdx,
                            role: role,
                            bucketIndex: bucketIndex,
                            entity: modelEntity,
                            morphTargetNames: built.morphTargetNames,
                            defaultWeights: initialMorphWeights,
                            weightSetMappings: weightSetMappings
                        ))
                    }
                }

                if configuration.isOutlineEnabled,
                   let outlineMesh = bucket.outlineMeshResource,
                   !bucket.outlineMaterials.isEmpty {
                    let outlineEntity = ModelEntity(mesh: outlineMesh, materials: bucket.outlineMaterials)
                    outlineEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")\(suffix)_outline"
                    outlineEntity.components.set(VRMRenderMeshTagComponent(nodeIndex: nodeIdx, role: outlineRole, bucketIndex: bucketIndex))
                    if isTransparent {
                        outlineEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(bucket.key.renderOrderOffset)))
                    }
                    outlineEntity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    outlineEntity.components.set(GroundingShadowComponent(castsShadow: false))
                    if isSkinned && configuration.skinnedMeshBoundsMargin > 0 {
                        outlineEntity.model?.boundsMargin = configuration.skinnedMeshBoundsMargin
                    }
                    if let skelID = built.skeletonID, let skel = built.skeleton {
                        outlineEntity.components.set(SkeletalPosesComponent(poses: [SkeletalPose(id: skelID, from: skel)]))
                        skinnedBindings.append(VRMSkinnedMeshBinding(
                            nodeIndex: nodeIdx,
                            role: outlineRole,
                            bucketIndex: bucketIndex,
                            entity: outlineEntity,
                            skeletonID: skelID,
                            jointNodeIndices: built.jointNodeIndices,
                            jointParentIndices: built.jointParentIndices,
                            jointNames: jointNames
                        ))
                    }
                    if !built.morphTargetNames.isEmpty {
                        let mapping = BlendShapeWeightsMapping(meshResource: outlineMesh)
                        var comp = BlendShapeWeightsComponent(weightsMapping: mapping)
                        if !comp.weightSet.isEmpty {
                            let weightSetMappings = VRMMorphMeshBinding.makeWeightSetMappings(
                                nodeIndex: nodeIdx,
                                morphTargetNames: built.morphTargetNames,
                                defaultWeights: initialMorphWeights,
                                component: comp
                            )
                            if !initialMorphWeights.isEmpty {
                                for setIdx in comp.weightSet.indices {
                                    let slots = weightSetMappings[setIdx]
                                    var wVals = comp.weightSet[setIdx].weights
                                    let count = min(wVals.count, slots.count)
                                    for wIdx in 0..<count {
                                        wVals[wIdx] = slots[wIdx].defaultWeight
                                    }
                                    comp.weightSet[setIdx].weights = wVals
                                }
                            }
                            outlineEntity.components.set(comp)
                            morphBindings.append(VRMMorphMeshBinding(
                                nodeIndex: nodeIdx,
                                role: outlineRole,
                                bucketIndex: bucketIndex,
                                entity: outlineEntity,
                                morphTargetNames: built.morphTargetNames,
                                defaultWeights: initialMorphWeights,
                                weightSetMappings: weightSetMappings
                            ))
                        }
                    }
                    materialBindings.append(VRMMaterialSlotBinding(
                        nodeIndex: nodeIdx,
                        role: outlineRole,
                        bucketIndex: bucketIndex,
                        entity: outlineEntity,
                        materialIndices: bucket.outlineMaterialIndices,
                        baseMaterials: bucket.outlineMaterials
                    ))
                    modelEntity.addChild(outlineEntity)
                }

                // Per glTF 2.0 Skins spec, skinned meshes ignore their node transform and live at identity under rootEntity.
                // Non-skinned meshes attach as a dedicated child of nodeEntity so hiding them preserves child subtrees.
                if isSkinned {
                    rootEntity.addChild(modelEntity)
                } else {
                    nodeEntity.addChild(modelEntity)
                }

                firstPersonBindings.append(VRMFirstPersonBinding(
                    nodeIndex: nodeIdx,
                    role: role,
                    bucketIndex: bucketIndex,
                    entity: modelEntity,
                    visibility: visibility
                ))
            }

            if !built.bodyBuckets.isEmpty {
                let primaryVisibility: VRMFirstPersonType
                if effectiveFirstPerson == .auto {
                    if isSkinned {
                        // Head triangles (if any) were split into built.headBuckets
                        primaryVisibility = .both
                    } else {
                        primaryVisibility = headDescendantNodes.contains(nodeIdx) ? .thirdPersonOnly : .both
                    }
                } else {
                    primaryVisibility = effectiveFirstPerson
                }

                for (bucketIdx, bucket) in built.bodyBuckets.enumerated() {
                    attachRenderBucket(
                        bucket,
                        bucketIndex: bucketIdx,
                        role: .primary,
                        outlineRole: .primaryOutline,
                        nameSuffix: isSkinned ? "_skinned" : "_mesh",
                        visibility: primaryVisibility
                    )
                }
            }

            for (bucketIdx, bucket) in built.headBuckets.enumerated() {
                attachRenderBucket(
                    bucket,
                    bucketIndex: bucketIdx,
                    role: .firstPersonHead,
                    outlineRole: .firstPersonHeadOutline,
                    nameSuffix: "_head",
                    visibility: .thirdPersonOnly
                )
            }
        }

        for (nodeIdx, entity) in nodeEntities {
            if let activeSceneNodes, !activeSceneNodes.contains(nodeIdx) {
                continue
            }
            if let parentIdx = pipeline.nodeGraph.parents[nodeIdx],
               let parentEntity = nodeEntities[parentIdx] {
                parentEntity.addChild(entity)
            } else {
                rootEntity.addChild(entity)
            }
        }

        let runtimeState = VRMRuntimeState(
            ownerEntity: rootEntity,
            document: document,
            pipeline: pipeline,
            textures: textureCache,
            nodeEntities: nodeEntities,
            skinnedBindings: skinnedBindings,
            morphBindings: morphBindings,
            materialBindings: materialBindings,
            firstPersonBindings: firstPersonBindings,
            initialViewMode: configuration.viewMode
        )

        rootEntity.components.set(VRMComponent(document: document, viewMode: configuration.viewMode, updateMode: configuration.updateMode))
        rootEntity.components.set(VRMExpressionComponent())
        rootEntity.components.set(VRMLookAtComponent())
        rootEntity.components.set(VRMSpringBoneComponent(configuration: configuration.springBone))
        rootEntity.components.set(VRMHumanoidPoseComponent())
        rootEntity.components.set(VRMAnimationComponent())
        rootEntity.components.set(VRMLightingComponent())
        rootEntity.components.set(VRMDebugVisualizationComponent())
        rootEntity.components.set(VRMRuntimeComponent(state: runtimeState))

        return rootEntity
    }
}
#endif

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
        return try loadVRM(document: document, configuration: configuration)
    }

    /// Builds a RealityKit `Entity` hierarchy and VRM ECS components from an already-parsed `VRMDocument`.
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

        let textureCache = VRMTextureCache(document: document)
        let provider: any VRMMaterialProvider = configuration.materialProvider
            ?? VRMDefaultMaterialProvider(mode: configuration.materialMode)
        let builtMaterials = try document.materials.map {
            try provider.makeMaterial(for: $0, textures: textureCache)
        }

        let rootEntity = Entity()
        rootEntity.name = document.meta.name
        let sortGroup = ModelSortGroup(depthPass: .prePass)

        let headDescendantNodes: Set<Int>
        if let headNode = document.humanoid.nodeIndex(for: .head) {
            headDescendantNodes = VRMFirstPersonSplitter.collectHeadDescendantNodes(
                headNode: headNode,
                graph: pipeline.nodeGraph
            )
        } else {
            headDescendantNodes = []
        }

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

            guard let meshIdx = gltfNode.mesh, meshIdx >= 0, meshIdx < document.gltf.meshes.count else {
                continue
            }

            let effectiveFirstPerson = document.firstPerson.effectiveType(for: nodeIdx)
            let splitHeadNodes: Set<Int>? = (effectiveFirstPerson == .auto && gltfNode.skin != nil && !headDescendantNodes.isEmpty)
                ? headDescendantNodes
                : nil

            let nodeDet = pipeline.nodeGraph.modelMatrices[nodeIdx].decomposedTransform().scale
            let invertWinding = (gltfNode.skin == nil) && (nodeDet.x * nodeDet.y * nodeDet.z < 0)
            let initialMorphWeights = gltfNode.weights ?? document.gltf.meshes[meshIdx].weights
            let built = try VRMMeshBuilder.buildMesh(
                meshIndex: meshIdx,
                skinIndex: gltfNode.skin,
                document: document,
                builtMaterials: builtMaterials,
                textures: textureCache,
                firstPersonHeadNodes: splitHeadNodes,
                invertWinding: invertWinding
            )

            let jointNames: [String] = built.jointNodeIndices.enumerated().map { jIdx, nIdx in
                let base = document.gltf.nodes[nIdx].name ?? "joint_\(jIdx)"
                return "\(base)_\(nIdx)"
            }
            let isSkinned = built.skeletonID != nil

            func attachRenderMesh(
                meshResource: MeshResource,
                materials: [any Material],
                materialIndices: [Int],
                renderOrderOffsets: [Int],
                outlineMeshResource: MeshResource?,
                outlineMaterials: [any Material],
                outlineMaterialIndices: [Int],
                role: VRMRenderMeshTagComponent.Role,
                outlineRole: VRMRenderMeshTagComponent.Role,
                nameSuffix: String,
                visibility: VRMFirstPersonType
            ) {
                let modelEntity = ModelEntity(mesh: meshResource, materials: materials)
                modelEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")\(nameSuffix)"
                modelEntity.components.set(VRMRenderMeshTagComponent(nodeIndex: nodeIdx, role: role))

                let maxOrder = renderOrderOffsets.max() ?? 0
                modelEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(maxOrder)))

                if isSkinned && configuration.skinnedMeshBoundsMargin > 0 {
                    modelEntity.model?.boundsMargin = configuration.skinnedMeshBoundsMargin
                }

                let validMatIndices = materialIndices.filter { $0 >= 0 && $0 < document.materials.count }
                let isTransparentOverlay = !validMatIndices.isEmpty && validMatIndices.allSatisfy { idx in
                    switch document.materials[idx] {
                    case .mtoon(let m):
                        return m.alphaMode == .blend && !m.transparentWithZWrite
                    case .pbr(let s), .unlit(let s):
                        return s.alphaMode == .blend
                    }
                }
                modelEntity.components.set(DynamicLightShadowComponent(
                    castsShadow: configuration.castsDynamicShadow && !isTransparentOverlay
                ))
                modelEntity.components.set(GroundingShadowComponent(
                    castsShadow: configuration.castsGroundingShadow && !isTransparentOverlay
                ))

                materialBindings.append(VRMMaterialSlotBinding(
                    nodeIndex: nodeIdx,
                    role: role,
                    entity: modelEntity,
                    materialIndices: materialIndices,
                    baseMaterials: materials
                ))

                if let skelID = built.skeletonID, let skel = built.skeleton {
                    modelEntity.components.set(SkeletalPosesComponent(poses: [SkeletalPose(id: skelID, from: skel)]))
                    skinnedBindings.append(VRMSkinnedMeshBinding(
                        nodeIndex: nodeIdx,
                        role: role,
                        entity: modelEntity,
                        skeletonID: skelID,
                        jointNodeIndices: built.jointNodeIndices,
                        jointParentIndices: built.jointParentIndices,
                        jointNames: jointNames
                    ))
                }

                if !built.morphTargetNames.isEmpty {
                    let mapping = BlendShapeWeightsMapping(meshResource: meshResource)
                    modelEntity.components.set(BlendShapeWeightsComponent(weightsMapping: mapping))
                    morphBindings.append(VRMMorphMeshBinding(
                        nodeIndex: nodeIdx,
                        role: role,
                        entity: modelEntity,
                        morphTargetNames: built.morphTargetNames,
                        defaultWeights: initialMorphWeights
                    ))
                }

                if configuration.isOutlineEnabled,
                   let outlineMesh = outlineMeshResource,
                   !outlineMaterials.isEmpty {
                    let outlineEntity = ModelEntity(mesh: outlineMesh, materials: outlineMaterials)
                    outlineEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")\(nameSuffix)_outline"
                    outlineEntity.components.set(VRMRenderMeshTagComponent(nodeIndex: nodeIdx, role: outlineRole))
                    outlineEntity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    outlineEntity.components.set(GroundingShadowComponent(castsShadow: false))
                    outlineEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(maxOrder)))
                    if isSkinned && configuration.skinnedMeshBoundsMargin > 0 {
                        outlineEntity.model?.boundsMargin = configuration.skinnedMeshBoundsMargin
                    }
                    if let skelID = built.skeletonID, let skel = built.skeleton {
                        outlineEntity.components.set(SkeletalPosesComponent(poses: [SkeletalPose(id: skelID, from: skel)]))
                        skinnedBindings.append(VRMSkinnedMeshBinding(
                            nodeIndex: nodeIdx,
                            role: outlineRole,
                            entity: outlineEntity,
                            skeletonID: skelID,
                            jointNodeIndices: built.jointNodeIndices,
                            jointParentIndices: built.jointParentIndices,
                            jointNames: jointNames
                        ))
                    }
                    if !built.morphTargetNames.isEmpty {
                        let mapping = BlendShapeWeightsMapping(meshResource: outlineMesh)
                        outlineEntity.components.set(BlendShapeWeightsComponent(weightsMapping: mapping))
                        morphBindings.append(VRMMorphMeshBinding(
                            nodeIndex: nodeIdx,
                            role: outlineRole,
                            entity: outlineEntity,
                            morphTargetNames: built.morphTargetNames,
                            defaultWeights: initialMorphWeights
                        ))
                    }
                    materialBindings.append(VRMMaterialSlotBinding(
                        nodeIndex: nodeIdx,
                        role: outlineRole,
                        entity: outlineEntity,
                        materialIndices: outlineMaterialIndices,
                        baseMaterials: outlineMaterials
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
                    entity: modelEntity,
                    visibility: visibility
                ))
            }

            if let primaryMesh = built.meshResource {
                let primaryVisibility: VRMFirstPersonType
                if effectiveFirstPerson == .auto {
                    if isSkinned {
                        // Head triangles (if any) were split into built.headMeshResource
                        primaryVisibility = .both
                    } else {
                        primaryVisibility = headDescendantNodes.contains(nodeIdx) ? .thirdPersonOnly : .both
                    }
                } else {
                    primaryVisibility = effectiveFirstPerson
                }

                attachRenderMesh(
                    meshResource: primaryMesh,
                    materials: built.materials,
                    materialIndices: built.materialIndices,
                    renderOrderOffsets: built.renderOrderOffsets,
                    outlineMeshResource: built.outlineMeshResource,
                    outlineMaterials: built.outlineMaterials,
                    outlineMaterialIndices: built.outlineMaterialIndices,
                    role: .primary,
                    outlineRole: .primaryOutline,
                    nameSuffix: isSkinned ? "_skinned" : "_mesh",
                    visibility: primaryVisibility
                )
            }

            if let headMesh = built.headMeshResource {
                attachRenderMesh(
                    meshResource: headMesh,
                    materials: built.headMaterials,
                    materialIndices: built.headMaterialIndices,
                    renderOrderOffsets: built.headRenderOrderOffsets,
                    outlineMeshResource: built.headOutlineMeshResource,
                    outlineMaterials: built.headOutlineMaterials,
                    outlineMaterialIndices: built.headOutlineMaterialIndices,
                    role: .firstPersonHead,
                    outlineRole: .firstPersonHeadOutline,
                    nameSuffix: "_head",
                    visibility: .thirdPersonOnly
                )
            }
        }

        for (nodeIdx, entity) in nodeEntities {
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

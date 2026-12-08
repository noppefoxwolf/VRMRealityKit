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
    public var isOutlineEnabled: Bool
    public var registersSystemAutomatically: Bool

    public static var `default`: VRMConfiguration {
        VRMConfiguration()
    }

    public init(
        materialMode: MaterialMode = .automatic,
        materialProvider: (any VRMMaterialProvider)? = nil,
        springBone: VRMSpringBoneConfiguration = VRMSpringBoneConfiguration(),
        viewMode: VRMComponent.ViewMode = .thirdPerson,
        isOutlineEnabled: Bool = true,
        registersSystemAutomatically: Bool = true
    ) {
        self.materialMode = materialMode
        self.materialProvider = materialProvider
        self.springBone = springBone
        self.viewMode = viewMode
        self.isOutlineEnabled = isOutlineEnabled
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

        var nodeEntities: [Int: Entity] = [:]
        var renderMeshEntities: [Int: ModelEntity] = [:]
        var firstPersonHiddenNodeIndices: [Int] = []
        var skinnedBindings: [VRMSkinnedMeshBinding] = []
        var morphBindings: [VRMMorphMeshBinding] = []
        var materialBindings: [VRMMaterialSlotBinding] = []

        for (nodeIdx, gltfNode) in document.gltf.nodes.enumerated() {
            let entity: Entity
            if let meshIdx = gltfNode.mesh, meshIdx >= 0, meshIdx < document.gltf.meshes.count {
                let built = try VRMMeshBuilder.buildMesh(
                    meshIndex: meshIdx,
                    skinIndex: gltfNode.skin,
                    document: document,
                    builtMaterials: builtMaterials
                )
                let modelEntity = ModelEntity(mesh: built.meshResource, materials: built.materials)

                let maxOrder = built.renderOrderOffsets.max() ?? 0
                modelEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(maxOrder)))

                materialBindings.append(VRMMaterialSlotBinding(
                    nodeIndex: nodeIdx,
                    entity: modelEntity,
                    materialIndices: built.materialIndices,
                    baseMaterials: built.materials
                ))

                let jointNames: [String] = built.jointNodeIndices.enumerated().map { jIdx, nIdx in
                    let base = document.gltf.nodes[nIdx].name ?? "joint_\(jIdx)"
                    return "\(base)_\(nIdx)"
                }

                if let skelID = built.skeletonID, let skel = built.skeleton {
                    modelEntity.components.set(SkeletalPosesComponent(poses: [SkeletalPose(id: skelID, from: skel)]))
                    skinnedBindings.append(VRMSkinnedMeshBinding(
                        nodeIndex: nodeIdx,
                        isOutline: false,
                        entity: modelEntity,
                        skeletonID: skelID,
                        jointNodeIndices: built.jointNodeIndices,
                        jointParentIndices: built.jointParentIndices,
                        jointNames: jointNames
                    ))
                }

                if !built.morphTargetNames.isEmpty {
                    let mapping = BlendShapeWeightsMapping(meshResource: built.meshResource)
                    modelEntity.components.set(BlendShapeWeightsComponent(weightsMapping: mapping))
                    morphBindings.append(VRMMorphMeshBinding(
                        nodeIndex: nodeIdx,
                        isOutline: false,
                        entity: modelEntity,
                        morphTargetNames: built.morphTargetNames
                    ))
                }

                if configuration.isOutlineEnabled,
                   let outlineMesh = built.outlineMeshResource,
                   !built.outlineMaterials.isEmpty {
                    let outlineEntity = ModelEntity(mesh: outlineMesh, materials: built.outlineMaterials)
                    outlineEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")_outline"
                    outlineEntity.components.set(VRMOutlineTagComponent(nodeIndex: nodeIdx))
                    outlineEntity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    outlineEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(maxOrder)))
                    if let skelID = built.skeletonID, let skel = built.skeleton {
                        outlineEntity.components.set(SkeletalPosesComponent(poses: [SkeletalPose(id: skelID, from: skel)]))
                        skinnedBindings.append(VRMSkinnedMeshBinding(
                            nodeIndex: nodeIdx,
                            isOutline: true,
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
                            isOutline: true,
                            entity: outlineEntity,
                            morphTargetNames: built.morphTargetNames
                        ))
                    }
                    modelEntity.addChild(outlineEntity)
                }

                if built.skeletonID != nil {
                    // Per glTF 2.0 Skins spec, the transform of the skinned mesh node MUST be ignored.
                    // Place the skinned ModelEntity at identity directly under rootEntity while keeping
                    // the glTF node itself in the hierarchy for any non-skinned children.
                    modelEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")_skinned"
                    modelEntity.components.set(VRMRenderMeshTagComponent(nodeIndex: nodeIdx))
                    rootEntity.addChild(modelEntity)
                    renderMeshEntities[nodeIdx] = modelEntity
                    entity = Entity()
                } else {
                    entity = modelEntity
                }
            } else {
                entity = Entity()
            }

            entity.name = gltfNode.name ?? "node_\(nodeIdx)"
            entity.components.set(VRMNodeTagComponent(nodeIndex: nodeIdx))
            let rest = pipeline.nodeGraph.restTransforms[nodeIdx]
            entity.transform = Transform(
                scale: rest.scale,
                rotation: rest.rotation.simdQuat,
                translation: rest.translation
            )
            nodeEntities[nodeIdx] = entity
        }

        for (nodeIdx, entity) in nodeEntities {
            if let parentIdx = pipeline.nodeGraph.parents[nodeIdx],
               let parentEntity = nodeEntities[parentIdx] {
                parentEntity.addChild(entity)
            } else {
                rootEntity.addChild(entity)
            }
        }

        if let headNode = document.humanoid.nodeIndex(for: .head) {
            let headDescendants = VRMFirstPersonSplitter.collectHeadDescendantNodes(
                headNode: headNode,
                graph: pipeline.nodeGraph
            )
            for ann in document.firstPerson.meshAnnotations where ann.type == .auto {
                if headDescendants.contains(ann.node), nodeEntities[ann.node] != nil {
                    firstPersonHiddenNodeIndices.append(ann.node)
                }
            }
        }

        let runtimeState = VRMRuntimeState(
            ownerEntity: rootEntity,
            document: document,
            pipeline: pipeline,
            nodeEntities: nodeEntities,
            renderMeshEntities: renderMeshEntities,
            firstPersonHiddenNodeIndices: firstPersonHiddenNodeIndices,
            skinnedBindings: skinnedBindings,
            morphBindings: morphBindings,
            materialBindings: materialBindings,
            initialViewMode: configuration.viewMode
        )

        rootEntity.components.set(VRMComponent(document: document, viewMode: configuration.viewMode))
        rootEntity.components.set(VRMExpressionComponent())
        rootEntity.components.set(VRMLookAtComponent())
        rootEntity.components.set(VRMSpringBoneComponent(configuration: configuration.springBone))
        rootEntity.components.set(VRMHumanoidPoseComponent())
        rootEntity.components.set(VRMAnimationComponent())
        rootEntity.components.set(VRMRuntimeComponent(state: runtimeState))

        return rootEntity
    }
}
#endif

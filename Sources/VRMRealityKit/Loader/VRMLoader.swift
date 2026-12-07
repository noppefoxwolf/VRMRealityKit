#if canImport(RealityKit)
import Foundation
import RealityKit
import VRMCore
import VRMGLTF

/// Options configuring how `VRMLoader` builds materials, outlines, and physics for a VRM model.
@MainActor
public struct VRMLoadOptions {
    public var materialStrategy: VRMMaterialStrategy
    public var customMaterialFactory: (any VRMMaterialFactory)?
    public var springBoneConfiguration: VRMSpringBoneConfiguration
    public var initialViewMode: VRMViewMode
    public var enableOutline: Bool
    public var autoRegisterSystem: Bool

    public static var `default`: VRMLoadOptions {
        VRMLoadOptions()
    }

    public init(
        materialStrategy: VRMMaterialStrategy = .automatic,
        customMaterialFactory: (any VRMMaterialFactory)? = nil,
        springBoneConfiguration: VRMSpringBoneConfiguration = VRMSpringBoneConfiguration(),
        initialViewMode: VRMViewMode = .thirdPerson,
        enableOutline: Bool = true,
        autoRegisterSystem: Bool = true
    ) {
        self.materialStrategy = materialStrategy
        self.customMaterialFactory = customMaterialFactory
        self.springBoneConfiguration = springBoneConfiguration
        self.initialViewMode = initialViewMode
        self.enableOutline = enableOutline
        self.autoRegisterSystem = autoRegisterSystem
    }
}

/// Represents a loaded VRM avatar ready to be added to a RealityKit `Scene` or `RealityView`.
@MainActor
public struct VRMModel {
    /// The root RealityKit `Entity` containing the VRM hierarchy and `VRMComponent`.
    public let entity: Entity
    /// High-level controller for expressions, LookAt, humanoid poses, VRMA animations, and SpringBones.
    public let controller: VRMController
    /// Normalized VRM 1.0 document (including metadata, humanoid map, and extensions).
    public let document: VRMDocument

    public var meta: VRMMeta { document.meta }
    public var version: VRMVersion { document.version }
}

/// Entry point for loading `.vrm` files (both VRM 0.x and VRM 1.0) into RealityKit.
public enum VRMLoader {
    /// Loads a `.vrm` file from a local file URL asynchronously.
    @MainActor
    public static func load(
        from url: URL,
        options: VRMLoadOptions = .default
    ) async throws -> VRMModel {
        let data = try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: url)
        }.value
        return try await load(data: data, options: options)
    }

    /// Loads a `.vrm` binary payload asynchronously.
    @MainActor
    public static func load(
        data: Data,
        options: VRMLoadOptions = .default
    ) async throws -> VRMModel {
        let document = try await Task.detached(priority: .userInitiated) {
            try VRMLoaderCore.load(data: data)
        }.value

        return try buildModel(from: document, options: options)
    }

    /// Builds a RealityKit `VRMModel` from an already-parsed `VRMDocument`.
    @MainActor
    public static func buildModel(
        from document: VRMDocument,
        options: VRMLoadOptions = .default
    ) throws -> VRMModel {
        if options.autoRegisterSystem {
            VRMSystem.ensureRegistered()
        }

        let pipeline = try VRMUpdatePipeline(
            document: document,
            springBoneConfiguration: options.springBoneConfiguration
        )

        let textureCache = VRMTextureCache(document: document)
        let factory: any VRMMaterialFactory = options.customMaterialFactory
            ?? VRMDefaultMaterialFactory(strategy: options.materialStrategy)
        let builtMaterials = try document.materials.map {
            try factory.makeMaterial(for: $0, textures: textureCache)
        }

        let rootEntity = Entity()
        rootEntity.name = document.meta.name
        let sortGroup = ModelSortGroup(depthPass: .prePass)

        var nodeEntities: [Int: Entity] = [:]
        var firstPersonHiddenEntities: [Entity] = []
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

                // Apply ModelSortGroupComponent from MToon renderQueueOffsetNumber
                let gltfMesh = document.gltf.meshes[meshIdx]
                let matIndices: [Int] = gltfMesh.primitives.map { $0.material ?? -1 }
                if let maxOrder = matIndices.compactMap({ idx -> Int? in
                    idx >= 0 && idx < builtMaterials.count ? builtMaterials[idx].renderOrderOffset : nil
                }).max(), maxOrder != 0 {
                    modelEntity.components.set(ModelSortGroupComponent(group: sortGroup, order: Int32(maxOrder)))
                }

                materialBindings.append(VRMMaterialSlotBinding(
                    entity: modelEntity,
                    materialIndices: matIndices,
                    baseMaterials: built.materials
                ))

                if let skelID = built.skeletonID {
                    let jointNames = built.jointNodeIndices.enumerated().map { jIdx, nIdx in
                        let base = document.gltf.nodes[nIdx].name ?? "joint_\(jIdx)"
                        return "\(base)_\(nIdx)"
                    }
                    skinnedBindings.append(VRMSkinnedMeshBinding(
                        entity: modelEntity,
                        skeletonID: skelID,
                        jointNodeIndices: built.jointNodeIndices,
                        jointNames: jointNames
                    ))
                }

                if !built.morphTargetNames.isEmpty {
                    let mapping = BlendShapeWeightsMapping(meshResource: built.meshResource)
                    modelEntity.components.set(BlendShapeWeightsComponent(weightsMapping: mapping))
                    morphBindings.append(VRMMorphMeshBinding(
                        nodeIndex: nodeIdx,
                        entity: modelEntity,
                        morphTargetNames: built.morphTargetNames
                    ))
                }

                if options.enableOutline, built.outlineMaterials.contains(where: { $0 != nil }) {
                    let outlineMats: [any Material] = built.outlineMaterials.map {
                        $0 ?? UnlitMaterial(color: .clear)
                    }
                    let outlineEntity = ModelEntity(mesh: built.meshResource, materials: outlineMats)
                    outlineEntity.name = "\(gltfNode.name ?? "mesh_\(nodeIdx)")_outline"
                    modelEntity.addChild(outlineEntity)
                }

                entity = modelEntity
            } else {
                entity = Entity()
            }

            entity.name = gltfNode.name ?? "node_\(nodeIdx)"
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

        // Identify auto-annotated head descendant meshes for first-person hiding
        if let headNode = document.humanoid.nodeIndex(for: .head) {
            let headDescendants = VRMFirstPersonSplitter.collectHeadDescendantNodes(headNode: headNode, graph: pipeline.nodeGraph)
            for ann in document.firstPerson.meshAnnotations where ann.type == .auto {
                if headDescendants.contains(ann.node), let ent = nodeEntities[ann.node] {
                    firstPersonHiddenEntities.append(ent)
                }
            }
        }

        let controller = VRMController(
            document: document,
            rootEntity: rootEntity,
            pipeline: pipeline,
            nodeEntities: nodeEntities,
            firstPersonHiddenEntities: firstPersonHiddenEntities,
            skinnedBindings: skinnedBindings,
            morphBindings: morphBindings,
            materialBindings: materialBindings,
            initialViewMode: options.initialViewMode
        )

        rootEntity.components.set(VRMComponent(controller: controller))
        return VRMModel(entity: rootEntity, controller: controller, document: document)
    }
}
#endif

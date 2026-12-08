#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

/// Internal tag identifying a glTF node entity so `Entity.clone(recursive:)` can rebind runtime state.
struct VRMNodeTagComponent: Component, Sendable {
    let nodeIndex: Int
}

/// Internal tag identifying a detached skinned `ModelEntity` (placed at identity under rootEntity per glTF 2.0)
/// so `Entity.clone(recursive:)` can rebind skinned/morph/material/firstPerson targets.
struct VRMRenderMeshTagComponent: Component, Sendable {
    let nodeIndex: Int
}

/// Internal tag identifying a dedicated outline `ModelEntity` for `Entity.clone(recursive:)` rebinding.
struct VRMOutlineTagComponent: Component, Sendable {
    let nodeIndex: Int
}

/// Internal binding between a skinned `ModelEntity` and its skeleton joint node indices.
@MainActor
struct VRMSkinnedMeshBinding {
    let nodeIndex: Int
    let isOutline: Bool
    let entity: ModelEntity
    let skeletonID: String
    let jointNodeIndices: [Int]
    let jointParentIndices: [Int?]
    let jointNames: [String]
}

/// Internal binding between a morph-capable `ModelEntity` and its glTF node index.
@MainActor
struct VRMMorphMeshBinding {
    let nodeIndex: Int
    let isOutline: Bool
    let entity: ModelEntity
    let morphTargetNames: [String]
}

/// Internal binding mapping a `ModelEntity`'s material slots back to `VRMDocument.materials` indices.
@MainActor
struct VRMMaterialSlotBinding {
    let nodeIndex: Int
    let entity: ModelEntity
    let materialIndices: [Int]
    let baseMaterials: [any Material]
}

/// Internal RealityKit component holding non-serializable runtime simulation bindings for `VRMSystem`.
struct VRMRuntimeComponent: Component, @unchecked Sendable {
    let state: VRMRuntimeState
}

/// Per-entity runtime bridge driven exclusively by `VRMSystem` each frame.
@MainActor
final class VRMRuntimeState {
    weak var ownerEntity: Entity?
    let document: VRMDocument
    var pipeline: VRMUpdatePipeline
    var animationPlayer = VRMAnimationPlayer()

    let nodeEntities: [Int: Entity]
    let renderMeshEntities: [Int: ModelEntity]
    private let firstPersonHiddenNodeIndices: [Int]
    private let skinnedBindings: [VRMSkinnedMeshBinding]
    private let morphBindings: [VRMMorphMeshBinding]
    private let materialBindings: [VRMMaterialSlotBinding]

    private var lastViewMode: VRMComponent.ViewMode?
    private var lastSpringBoneResetCount: UInt64 = 0
    private var lastAnimationRevision: UInt64 = 0
    private var hasActiveMaterialOverrides = false

    init(
        ownerEntity: Entity,
        document: VRMDocument,
        pipeline: VRMUpdatePipeline,
        nodeEntities: [Int: Entity],
        renderMeshEntities: [Int: ModelEntity],
        firstPersonHiddenNodeIndices: [Int],
        skinnedBindings: [VRMSkinnedMeshBinding],
        morphBindings: [VRMMorphMeshBinding],
        materialBindings: [VRMMaterialSlotBinding],
        initialViewMode: VRMComponent.ViewMode
    ) {
        self.ownerEntity = ownerEntity
        self.document = document
        self.pipeline = pipeline
        self.nodeEntities = nodeEntities
        self.renderMeshEntities = renderMeshEntities
        self.firstPersonHiddenNodeIndices = firstPersonHiddenNodeIndices
        self.skinnedBindings = skinnedBindings
        self.morphBindings = morphBindings
        self.materialBindings = materialBindings
        applyFirstPersonVisibility(for: initialViewMode)
    }

    /// Creates an independent runtime state rebound to a cloned entity hierarchy (`Entity.clone(recursive:)`).
    func reboundClone(for clonedRoot: Entity) -> VRMRuntimeState? {
        guard let freshPipeline = try? VRMUpdatePipeline(
            document: document,
            springBoneConfiguration: clonedRoot.components[VRMSpringBoneComponent.self]?.configuration ?? VRMSpringBoneConfiguration()
        ) else {
            return nil
        }

        var clonedNodes: [Int: Entity] = [:]
        var clonedRenderMeshes: [Int: ModelEntity] = [:]
        var clonedOutlines: [Int: ModelEntity] = [:]
        func collect(_ entity: Entity) {
            if let tag = entity.components[VRMNodeTagComponent.self] {
                clonedNodes[tag.nodeIndex] = entity
            }
            if let renderTag = entity.components[VRMRenderMeshTagComponent.self],
               let modelEnt = entity as? ModelEntity {
                clonedRenderMeshes[renderTag.nodeIndex] = modelEnt
            }
            if let outTag = entity.components[VRMOutlineTagComponent.self],
               let modelEnt = entity as? ModelEntity {
                clonedOutlines[outTag.nodeIndex] = modelEnt
            }
            for child in entity.children {
                collect(child)
            }
        }
        collect(clonedRoot)

        func resolvedMeshEntity(for nodeIndex: Int) -> ModelEntity? {
            clonedRenderMeshes[nodeIndex] ?? (clonedNodes[nodeIndex] as? ModelEntity)
        }

        let reboundSkinned: [VRMSkinnedMeshBinding] = skinnedBindings.compactMap { b in
            let target: ModelEntity? = b.isOutline ? clonedOutlines[b.nodeIndex] : resolvedMeshEntity(for: b.nodeIndex)
            guard let target else { return nil }
            return VRMSkinnedMeshBinding(
                nodeIndex: b.nodeIndex,
                isOutline: b.isOutline,
                entity: target,
                skeletonID: b.skeletonID,
                jointNodeIndices: b.jointNodeIndices,
                jointParentIndices: b.jointParentIndices,
                jointNames: b.jointNames
            )
        }
        let reboundMorph: [VRMMorphMeshBinding] = morphBindings.compactMap { b in
            let target: ModelEntity? = b.isOutline ? clonedOutlines[b.nodeIndex] : resolvedMeshEntity(for: b.nodeIndex)
            guard let target else { return nil }
            return VRMMorphMeshBinding(
                nodeIndex: b.nodeIndex,
                isOutline: b.isOutline,
                entity: target,
                morphTargetNames: b.morphTargetNames
            )
        }
        let reboundMaterial: [VRMMaterialSlotBinding] = materialBindings.compactMap { b in
            guard let target = resolvedMeshEntity(for: b.nodeIndex) else { return nil }
            return VRMMaterialSlotBinding(
                nodeIndex: b.nodeIndex,
                entity: target,
                materialIndices: b.materialIndices,
                baseMaterials: b.baseMaterials
            )
        }
        let viewMode = clonedRoot.components[VRMComponent.self]?.viewMode ?? .thirdPerson
        return VRMRuntimeState(
            ownerEntity: clonedRoot,
            document: document,
            pipeline: freshPipeline,
            nodeEntities: clonedNodes,
            renderMeshEntities: clonedRenderMeshes,
            firstPersonHiddenNodeIndices: firstPersonHiddenNodeIndices,
            skinnedBindings: reboundSkinned,
            morphBindings: reboundMorph,
            materialBindings: reboundMaterial,
            initialViewMode: viewMode
        )
    }

    func update(entity: Entity, deltaTime: Float) {
        syncModelRootTransform(for: entity)

        // 1. FirstPerson visibility from VRMComponent
        if let vrm = entity.components[VRMComponent.self], vrm.viewMode != lastViewMode {
            applyFirstPersonVisibility(for: vrm.viewMode)
        }

        // 2. Expressions from VRMExpressionComponent
        pipeline.expressions.reset()
        if let expressions = entity.components[VRMExpressionComponent.self] {
            for (key, weight) in expressions.weights {
                pipeline.expressions.setWeight(weight, for: key)
            }
        }

        // 3. LookAt from VRMLookAtComponent
        if let lookAt = entity.components[VRMLookAtComponent.self] {
            pipeline.lookAt.target = lookAt.isEnabled ? lookAt.target : .none
        } else {
            pipeline.lookAt.target = .none
        }

        // 4. Humanoid pose overrides from VRMHumanoidPoseComponent
        pipeline.clearHumanoidPose()
        pipeline.normalizedRig.clear()
        if let pose = entity.components[VRMHumanoidPoseComponent.self] {
            for (bone, rotation) in pose.normalizedRotations {
                pipeline.normalizedRig.setNormalizedRotation(VRMQuaternion(rotation), for: bone)
            }
            for (bone, rotation) in pose.boneRotations {
                pipeline.setHumanoidBoneRotation(bone, VRMQuaternion(rotation))
            }
            pipeline.hipsTranslationOffset = pose.hipsTranslationOffset
        }

        // 5. SpringBone configuration, dynamic colliders, and reset requests
        if let springBone = entity.components[VRMSpringBoneComponent.self] {
            pipeline.springBone.configuration = springBone.configuration
            pipeline.springBone.clearExternalColliders()
            for collider in springBone.externalColliders.values {
                pipeline.springBone.setExternalCollider(collider)
            }
            if springBone.resetCount != lastSpringBoneResetCount {
                lastSpringBoneResetCount = springBone.resetCount
                pipeline.resetSpringBones()
            }
        }

        // 6. VRMA animation playback (applied on top of static component state)
        if let animation = entity.components[VRMAnimationComponent.self] {
            if animation.playbackRevision != lastAnimationRevision {
                lastAnimationRevision = animation.playbackRevision
                if let clip = animation.clip {
                    animationPlayer.play(clip, fadeDuration: animation.fadeDuration, loop: animation.isLooping)
                } else {
                    animationPlayer.stop()
                }
            }
            animationPlayer.isPlaying = animation.isPlaying
            animationPlayer.isLooping = animation.isLooping
            animationPlayer.speed = animation.speed
            animationPlayer.update(deltaTime: deltaTime, applyingTo: &pipeline)
        }

        // 7. Optionally read external RealityKit bone Entity.transform edits before advancing the pipeline
        let externalTransforms: [Int: VRMTransform]?
        if entity.components[VRMHumanoidPoseComponent.self]?.readsExternalBoneTransforms == true {
            var captured: [Int: VRMTransform] = [:]
            captured.reserveCapacity(nodeEntities.count)
            for (nodeIdx, nodeEntity) in nodeEntities {
                let t = nodeEntity.transform
                captured[nodeIdx] = VRMTransform(
                    translation: t.translation,
                    rotation: VRMQuaternion(t.rotation).normalized,
                    scale: t.scale
                )
            }
            externalTransforms = captured
        } else {
            externalTransforms = nil
        }

        let frame = pipeline.update(deltaTime: deltaTime, externalLocalTransforms: externalTransforms)
        syncNodeTransforms()
        syncSkinnedPoses()
        syncMorphTargets(frame.expressionEvaluation.morphWeights)
        syncExpressionMaterialOverrides(frame.expressionEvaluation)
    }

    // MARK: - RealityKit Synchronization

    private func syncModelRootTransform(for rootEntity: Entity) {
        let matrix = rootEntity.transformMatrix(relativeTo: nil)
        pipeline.nodeGraph.modelRootTransform = VRMMatrix4x4(matrix).decomposedTransform()
    }

    private func syncNodeTransforms() {
        for (nodeIdx, entity) in nodeEntities {
            guard nodeIdx < pipeline.nodeGraph.nodeCount else { continue }
            let local = pipeline.nodeGraph.localTransforms[nodeIdx]
            entity.transform = Transform(
                scale: local.scale,
                rotation: local.rotation.simdQuat,
                translation: local.translation
            )
        }
    }

    private func syncSkinnedPoses() {
        for binding in skinnedBindings {
            if var comp = binding.entity.components[SkeletalPosesComponent.self],
               var defaultPose = comp.poses.default {
                for (jIdx, nodeIdx) in binding.jointNodeIndices.enumerated() {
                    let parentNodeIdx = binding.jointParentIndices[jIdx].map { binding.jointNodeIndices[$0] }
                    let poseTransform = pipeline.nodeGraph.relativeTransform(of: nodeIdx, relativeTo: parentNodeIdx)
                    let transform = Transform(
                        scale: poseTransform.scale,
                        rotation: poseTransform.rotation.simdQuat,
                        translation: poseTransform.translation
                    )
                    let name = binding.jointNames[jIdx]
                    if jIdx < defaultPose.jointNames.count, defaultPose.jointNames[jIdx] == name {
                        defaultPose.jointTransforms[jIdx] = transform
                    } else if let idx = defaultPose.jointNames.firstIndex(of: name) {
                        defaultPose.jointTransforms[idx] = transform
                    }
                }
                comp.poses.default = defaultPose
                binding.entity.components.set(comp)
            } else {
                var pairs: [(String, Transform)] = []
                pairs.reserveCapacity(binding.jointNodeIndices.count)
                for (jIdx, nodeIdx) in binding.jointNodeIndices.enumerated() {
                    let parentNodeIdx = binding.jointParentIndices[jIdx].map { binding.jointNodeIndices[$0] }
                    let poseTransform = pipeline.nodeGraph.relativeTransform(of: nodeIdx, relativeTo: parentNodeIdx)
                    let transform = Transform(
                        scale: poseTransform.scale,
                        rotation: poseTransform.rotation.simdQuat,
                        translation: poseTransform.translation
                    )
                    pairs.append((binding.jointNames[jIdx], transform))
                }
                let pose = SkeletalPose(id: binding.skeletonID, joints: pairs)
                binding.entity.components.set(SkeletalPosesComponent(poses: [pose]))
            }
        }
    }

    private func syncMorphTargets(_ morphWeights: [VRMMorphTargetKey: Float]) {
        for binding in morphBindings {
            guard !binding.morphTargetNames.isEmpty else { continue }
            var nameToWeight: [String: Float] = [:]
            nameToWeight.reserveCapacity(binding.morphTargetNames.count)
            for (idx, name) in binding.morphTargetNames.enumerated() {
                nameToWeight[name] = morphWeights[VRMMorphTargetKey(node: binding.nodeIndex, index: idx)] ?? 0.0
            }

            if var comp = binding.entity.components[BlendShapeWeightsComponent.self] {
                for setIdx in comp.weightSet.indices {
                    let weightNames = comp.weightSet[setIdx].weightNames
                    var weights = comp.weightSet[setIdx].weights
                    for (wIdx, name) in weightNames.enumerated() {
                        weights[wIdx] = nameToWeight[name] ?? 0.0
                    }
                    comp.weightSet[setIdx].weights = weights
                }
                binding.entity.components.set(comp)
            }
        }
    }

    private func syncExpressionMaterialOverrides(_ eval: VRMExpressionEvaluation) {
        let hasOverrides = !eval.materialColorOverrides.isEmpty || !eval.textureTransformOverrides.isEmpty
        if !hasOverrides {
            guard hasActiveMaterialOverrides else { return }
            for binding in materialBindings {
                guard var modelComp = binding.entity.components[ModelComponent.self] else { continue }
                modelComp.materials = binding.baseMaterials
                binding.entity.components.set(modelComp)
            }
            hasActiveMaterialOverrides = false
            return
        }

        for binding in materialBindings {
            guard var modelComp = binding.entity.components[ModelComponent.self] else { continue }
            var updated = binding.baseMaterials
            var changed = false

            for (slotIdx, matIdx) in binding.materialIndices.enumerated() {
                guard matIdx >= 0, matIdx < document.materials.count else { continue }
                let slotOverrides = eval.materialColorOverrides.filter { $0.material == matIdx }
                if !slotOverrides.isEmpty {
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyColorOverrides(
                        slotOverrides,
                        to: updated[slotIdx],
                        baseMaterial: document.materials[matIdx]
                    )
                    changed = true
                }
                if let uvOverride = eval.textureTransformOverrides[matIdx] {
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyTextureTransform(
                        uvOverride,
                        to: updated[slotIdx],
                        baseMaterial: document.materials[matIdx]
                    )
                    changed = true
                }
            }

            if changed {
                modelComp.materials = updated
                binding.entity.components.set(modelComp)
                hasActiveMaterialOverrides = true
            }
        }
    }

    private func applyFirstPersonVisibility(for viewMode: VRMComponent.ViewMode) {
        lastViewMode = viewMode
        for ann in document.firstPerson.meshAnnotations {
            guard let entity = renderMeshEntities[ann.node] ?? nodeEntities[ann.node] else { continue }
            switch (viewMode, ann.type) {
            case (.firstPerson, .thirdPersonOnly):
                entity.isEnabled = false
            case (.thirdPerson, .firstPersonOnly):
                entity.isEnabled = false
            default:
                entity.isEnabled = true
            }
        }
        for headNodeIdx in firstPersonHiddenNodeIndices {
            (renderMeshEntities[headNodeIdx] ?? nodeEntities[headNodeIdx])?.isEnabled = (viewMode != .firstPerson)
        }
    }
}

/// RealityKit `System` that steps every entity with a `VRMComponent` each frame
/// in strict VRM 1.0 order: Humanoid -> Expressions -> LookAt -> NodeConstraints -> SpringBone.
public final class VRMSystem: System {
    private static let query = EntityQuery(where: .has(VRMComponent.self))

    @MainActor
    private static var isRegistered = false

    public required init(scene: Scene) {}

    /// Registers all VRM RealityKit components and `VRMSystem` once.
    ///
    /// Called automatically by `Entity.loadVRM(...)` when
    /// `VRMConfiguration.registersSystemAutomatically` is `true`, or can be called
    /// explicitly during app startup following standard RealityKit ECS conventions.
    @MainActor
    public static func registerAll() {
        guard !isRegistered else { return }
        VRMComponent.registerComponent()
        VRMExpressionComponent.registerComponent()
        VRMLookAtComponent.registerComponent()
        VRMSpringBoneComponent.registerComponent()
        VRMHumanoidPoseComponent.registerComponent()
        VRMAnimationComponent.registerComponent()
        VRMRuntimeComponent.registerComponent()
        VRMNodeTagComponent.registerComponent()
        VRMRenderMeshTagComponent.registerComponent()
        VRMOutlineTagComponent.registerComponent()
        registerSystem()
        isRegistered = true
    }

    public func update(context: SceneUpdateContext) {
        let dt = Float(context.deltaTime)
        for entity in context.entities(matching: Self.query, updatingSystemWhen: .rendering) {
            guard let runtime = entity.components[VRMRuntimeComponent.self] else { continue }
            MainActor.assumeIsolated {
                if runtime.state.ownerEntity !== entity,
                   let rebound = runtime.state.reboundClone(for: entity) {
                    entity.components.set(VRMRuntimeComponent(state: rebound))
                    rebound.update(entity: entity, deltaTime: dt)
                } else {
                    runtime.state.update(entity: entity, deltaTime: dt)
                }
            }
        }
    }
}
#endif

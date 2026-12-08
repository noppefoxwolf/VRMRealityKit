#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

/// Internal tag identifying a glTF node entity so `Entity.clone(recursive:)` can rebind runtime state.
struct VRMNodeTagComponent: Component, Sendable {
    let nodeIndex: Int
}

/// Internal tag identifying a rendered `ModelEntity` (primary body/mesh, outline, or FirstPerson split head)
/// so `Entity.clone(recursive:)` can rebind skinned, morph, material, and FirstPerson targets.
struct VRMRenderMeshTagComponent: Component, Sendable, Hashable {
    enum Role: Hashable, Sendable {
        case primary
        case primaryOutline
        case firstPersonHead
        case firstPersonHeadOutline
    }

    let nodeIndex: Int
    let role: Role
    let bucketIndex: Int

    init(nodeIndex: Int, role: Role, bucketIndex: Int = 0) {
        self.nodeIndex = nodeIndex
        self.role = role
        self.bucketIndex = bucketIndex
    }
}

/// Internal binding between a skinned `ModelEntity` and its skeleton joint node indices.
@MainActor
struct VRMSkinnedMeshBinding {
    let nodeIndex: Int
    let role: VRMRenderMeshTagComponent.Role
    let bucketIndex: Int
    let entity: ModelEntity
    let skeletonID: String
    let jointNodeIndices: [Int]
    let jointParentIndices: [Int?]
    let jointNames: [String]
}

/// Precomputed mapping from a RealityKit `BlendShapeWeightsComponent` slot to a glTF morph target key.
struct VRMMorphWeightSlot: Sendable {
    let key: VRMMorphTargetKey?
    let defaultWeight: Float
}

/// Internal binding between a morph-capable `ModelEntity` and its glTF node index.
@MainActor
struct VRMMorphMeshBinding {
    let nodeIndex: Int
    let role: VRMRenderMeshTagComponent.Role
    let bucketIndex: Int
    let entity: ModelEntity
    let morphTargetNames: [String]
    let defaultWeights: [Float]
    /// Precomputed per-weightSet slot mappings matching `BlendShapeWeightsComponent.weightSet` order.
    let weightSetMappings: [[VRMMorphWeightSlot]]

    static func makeWeightSetMappings(
        nodeIndex: Int,
        morphTargetNames: [String],
        defaultWeights: [Float],
        component: BlendShapeWeightsComponent
    ) -> [[VRMMorphWeightSlot]] {
        var nameToIndex: [String: Int] = [:]
        nameToIndex.reserveCapacity(morphTargetNames.count)
        for (idx, name) in morphTargetNames.enumerated() {
            nameToIndex[name] = idx
        }
        return component.weightSet.map { set in
            set.weightNames.map { name in
                if let morphIdx = nameToIndex[name] {
                    let defaultW = morphIdx < defaultWeights.count ? defaultWeights[morphIdx] : 0.0
                    return VRMMorphWeightSlot(
                        key: VRMMorphTargetKey(node: nodeIndex, index: morphIdx),
                        defaultWeight: defaultW
                    )
                } else {
                    return VRMMorphWeightSlot(key: nil, defaultWeight: 0.0)
                }
            }
        }
    }
}

/// Resolved per-frame key light parameters applied to MToon `CustomMaterial`s.
struct VRMResolvedLighting: Equatable, Sendable {
    let direction: SIMD3<Float>
    let color: SIMD3<Float>
}

/// Internal binding mapping a `ModelEntity`'s material slots back to `VRMDocument.materials` indices.
@MainActor
struct VRMMaterialSlotBinding {
    let nodeIndex: Int
    let role: VRMRenderMeshTagComponent.Role
    let bucketIndex: Int
    let entity: ModelEntity
    let materialIndices: [Int]
    var baseMaterials: [any Material]
}

/// Internal binding controlling non-destructive FirstPerson visibility on a render `ModelEntity`.
@MainActor
struct VRMFirstPersonBinding {
    let nodeIndex: Int
    let role: VRMRenderMeshTagComponent.Role
    let bucketIndex: Int
    let entity: ModelEntity
    let visibility: VRMFirstPersonType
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
    let textures: VRMTextureCache
    var animationPlayer = VRMAnimationPlayer()

    let nodeEntities: [Int: Entity]
    private let nodeEntityPairs: [(nodeIndex: Int, entity: Entity)]
    private let externalReadableNodePairs: [(nodeIndex: Int, entity: Entity)]
    private let humanoidReadableNodePairs: [(nodeIndex: Int, entity: Entity)]
    private var externalTransformBuffer: [(nodeIndex: Int, transform: VRMTransform)] = []
    private var lastSyncedLocalTransforms: [VRMTransform?]
    private let skinnedBindings: [VRMSkinnedMeshBinding]
    private let morphBindings: [VRMMorphMeshBinding]
    private var materialBindings: [VRMMaterialSlotBinding]
    private let firstPersonBindings: [VRMFirstPersonBinding]

    private var lastViewMode: VRMComponent.ViewMode?
    private var lastSpringBoneResetCount: UInt64 = 0
    private var lastAnimationRevision: UInt64 = 0
    private var hasActiveMaterialOverrides = false
    private var lastMaterialColorOverrides: [VRMMaterialColorOverride] = []
    private var lastTextureTransformOverrides: [Int: VRMTextureTransformOverride] = [:]
    private var forceReapplyMaterialOverrides = false
    private var hasSyncedInitialRootTransform = false
    private var lastAppliedLighting: VRMResolvedLighting?
    private var debugRootEntity: Entity?
    private var debugSphereMesh: MeshResource?
    private var debugJointEntities: [ModelEntity] = []
    private var debugColliderEntities: [ModelEntity] = []
    private var debugCapsuleTailEntities: [ModelEntity] = []

    init(
        ownerEntity: Entity,
        document: VRMDocument,
        pipeline: VRMUpdatePipeline,
        textures: VRMTextureCache,
        nodeEntities: [Int: Entity],
        skinnedBindings: [VRMSkinnedMeshBinding],
        morphBindings: [VRMMorphMeshBinding],
        materialBindings: [VRMMaterialSlotBinding],
        firstPersonBindings: [VRMFirstPersonBinding],
        initialViewMode: VRMComponent.ViewMode
    ) {
        self.ownerEntity = ownerEntity
        self.document = document
        self.pipeline = pipeline
        self.textures = textures
        self.nodeEntities = nodeEntities
        let sortedPairs = nodeEntities
            .map { (nodeIndex: $0.key, entity: $0.value) }
            .sorted { $0.nodeIndex < $1.nodeIndex }
        self.nodeEntityPairs = sortedPairs
        let protected = pipeline.protectedRuntimeNodes
        self.externalReadableNodePairs = sortedPairs.filter { !protected.contains($0.nodeIndex) }
        let humanoidNodeSet = Set(document.humanoid.humanBones.values)
        self.humanoidReadableNodePairs = sortedPairs.filter {
            humanoidNodeSet.contains($0.nodeIndex) && !protected.contains($0.nodeIndex)
        }
        self.externalTransformBuffer.reserveCapacity(self.externalReadableNodePairs.count)
        self.lastSyncedLocalTransforms = [VRMTransform?](repeating: nil, count: pipeline.nodeGraph.nodeCount)
        self.skinnedBindings = skinnedBindings
        self.morphBindings = morphBindings
        self.materialBindings = materialBindings
        self.firstPersonBindings = firstPersonBindings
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
        var clonedRenderMeshes: [VRMRenderMeshTagComponent: ModelEntity] = [:]
        var orphanedDebugRoots: [Entity] = []
        func collect(_ entity: Entity) {
            if entity.name == "VRMDebugGizmos" {
                orphanedDebugRoots.append(entity)
                return
            }
            if let tag = entity.components[VRMNodeTagComponent.self] {
                clonedNodes[tag.nodeIndex] = entity
            }
            if let renderTag = entity.components[VRMRenderMeshTagComponent.self],
               let modelEnt = entity as? ModelEntity {
                clonedRenderMeshes[renderTag] = modelEnt
            }
            for child in entity.children {
                collect(child)
            }
        }
        collect(clonedRoot)
        for orphan in orphanedDebugRoots {
            orphan.removeFromParent()
        }

        let reboundSkinned: [VRMSkinnedMeshBinding] = skinnedBindings.compactMap { b in
            let key = VRMRenderMeshTagComponent(nodeIndex: b.nodeIndex, role: b.role, bucketIndex: b.bucketIndex)
            guard let target = clonedRenderMeshes[key] else { return nil }
            return VRMSkinnedMeshBinding(
                nodeIndex: b.nodeIndex,
                role: b.role,
                bucketIndex: b.bucketIndex,
                entity: target,
                skeletonID: b.skeletonID,
                jointNodeIndices: b.jointNodeIndices,
                jointParentIndices: b.jointParentIndices,
                jointNames: b.jointNames
            )
        }
        let reboundMorph: [VRMMorphMeshBinding] = morphBindings.compactMap { b in
            let key = VRMRenderMeshTagComponent(nodeIndex: b.nodeIndex, role: b.role, bucketIndex: b.bucketIndex)
            guard let target = clonedRenderMeshes[key] else { return nil }
            return VRMMorphMeshBinding(
                nodeIndex: b.nodeIndex,
                role: b.role,
                bucketIndex: b.bucketIndex,
                entity: target,
                morphTargetNames: b.morphTargetNames,
                defaultWeights: b.defaultWeights,
                weightSetMappings: b.weightSetMappings
            )
        }
        let reboundMaterial: [VRMMaterialSlotBinding] = materialBindings.compactMap { b in
            let key = VRMRenderMeshTagComponent(nodeIndex: b.nodeIndex, role: b.role, bucketIndex: b.bucketIndex)
            guard let target = clonedRenderMeshes[key] else { return nil }
            return VRMMaterialSlotBinding(
                nodeIndex: b.nodeIndex,
                role: b.role,
                bucketIndex: b.bucketIndex,
                entity: target,
                materialIndices: b.materialIndices,
                baseMaterials: b.baseMaterials
            )
        }
        let reboundFirstPerson: [VRMFirstPersonBinding] = firstPersonBindings.compactMap { b in
            let key = VRMRenderMeshTagComponent(nodeIndex: b.nodeIndex, role: b.role, bucketIndex: b.bucketIndex)
            guard let target = clonedRenderMeshes[key] else { return nil }
            return VRMFirstPersonBinding(
                nodeIndex: b.nodeIndex,
                role: b.role,
                bucketIndex: b.bucketIndex,
                entity: target,
                visibility: b.visibility
            )
        }
        let viewMode = clonedRoot.components[VRMComponent.self]?.viewMode ?? .thirdPerson
        let clonedState = VRMRuntimeState(
            ownerEntity: clonedRoot,
            document: document,
            pipeline: freshPipeline,
            textures: textures,
            nodeEntities: clonedNodes,
            skinnedBindings: reboundSkinned,
            morphBindings: reboundMorph,
            materialBindings: reboundMaterial,
            firstPersonBindings: reboundFirstPerson,
            initialViewMode: viewMode
        )
        clonedState.hasActiveMaterialOverrides = true
        return clonedState
    }

    func update(
        entity: Entity,
        deltaTime: Float,
        sceneDirectionalLight: VRMResolvedLighting?,
        sceneExternalColliders: [VRMExternalSpringBoneCollider]
    ) {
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

        // 3. LookAt from VRMLookAtComponent (supporting live targetEntity tracking)
        if let lookAt = entity.components[VRMLookAtComponent.self], lookAt.isEnabled {
            if let targetEntity = lookAt.targetEntity {
                let worldPos = targetEntity.convert(position: lookAt.targetEntityOffset, to: nil)
                pipeline.lookAt.target = .worldPosition(worldPos)
            } else {
                pipeline.lookAt.target = lookAt.target
            }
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
            for collider in sceneExternalColliders {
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

        // 7. Optionally read external RealityKit bone Entity.transform edits into a reused buffer
        let frame: VRMFrameResult
        if let pose = entity.components[VRMHumanoidPoseComponent.self], pose.readsExternalBoneTransforms {
            externalTransformBuffer.removeAll(keepingCapacity: true)
            switch pose.externalBoneReadScope {
            case .all:
                for (nodeIdx, nodeEntity) in externalReadableNodePairs {
                    let t = nodeEntity.transform
                    let captured = VRMTransform(
                        translation: t.translation,
                        rotation: VRMQuaternion(t.rotation).normalized,
                        scale: t.scale
                    )
                    externalTransformBuffer.append((nodeIdx, captured))
                    if nodeIdx < lastSyncedLocalTransforms.count {
                        lastSyncedLocalTransforms[nodeIdx] = captured
                    }
                }
            case .humanoidOnly:
                for (nodeIdx, nodeEntity) in humanoidReadableNodePairs {
                    let t = nodeEntity.transform
                    let captured = VRMTransform(
                        translation: t.translation,
                        rotation: VRMQuaternion(t.rotation).normalized,
                        scale: t.scale
                    )
                    externalTransformBuffer.append((nodeIdx, captured))
                    if nodeIdx < lastSyncedLocalTransforms.count {
                        lastSyncedLocalTransforms[nodeIdx] = captured
                    }
                }
            case .nodes(let customNodes):
                let protected = pipeline.protectedRuntimeNodes
                for nodeIdx in customNodes where !protected.contains(nodeIdx) {
                    guard let nodeEntity = nodeEntities[nodeIdx] else { continue }
                    let t = nodeEntity.transform
                    let captured = VRMTransform(
                        translation: t.translation,
                        rotation: VRMQuaternion(t.rotation).normalized,
                        scale: t.scale
                    )
                    externalTransformBuffer.append((nodeIdx, captured))
                    if nodeIdx < lastSyncedLocalTransforms.count {
                        lastSyncedLocalTransforms[nodeIdx] = captured
                    }
                }
            }
            frame = pipeline.update(deltaTime: deltaTime, externalLocalTransforms: externalTransformBuffer)
        } else {
            frame = pipeline.update(deltaTime: deltaTime)
        }
        syncNodeTransforms()
        syncSkinnedPoses()
        syncMorphTargets(frame.expressionEvaluation.morphWeights)
        syncLighting(for: entity, sceneDirectionalLight: sceneDirectionalLight)
        syncExpressionMaterialOverrides(frame.expressionEvaluation)
        syncDebugVisualization(for: entity)
    }

    // MARK: - RealityKit Synchronization

    private func syncModelRootTransform(for rootEntity: Entity) {
        let matrix = rootEntity.transformMatrix(relativeTo: nil)
        let rootTransform = VRMMatrix4x4(matrix).decomposedTransform()
        pipeline.nodeGraph.modelRootTransform = rootTransform
        if !hasSyncedInitialRootTransform {
            hasSyncedInitialRootTransform = true
            if simd_length_squared(rootTransform.translation) > 1e-4 {
                pipeline.resetSpringBones()
            }
        }
    }

    private func syncNodeTransforms() {
        let locals = pipeline.nodeGraph.localTransforms
        let count = locals.count
        for (nodeIdx, entity) in nodeEntityPairs {
            guard nodeIdx < count else { continue }
            let local = locals[nodeIdx]
            if nodeIdx < lastSyncedLocalTransforms.count,
               let previous = lastSyncedLocalTransforms[nodeIdx],
               Self.transformsApproximatelyEqual(previous, local) {
                continue
            }
            entity.transform = Transform(
                scale: local.scale,
                rotation: local.rotation.simdQuat,
                translation: local.translation
            )
            if nodeIdx < lastSyncedLocalTransforms.count {
                lastSyncedLocalTransforms[nodeIdx] = local
            }
        }
    }

    private static func transformsApproximatelyEqual(_ a: VRMTransform, _ b: VRMTransform) -> Bool {
        let eps: Float = 1e-6
        let dt = a.translation - b.translation
        if simd_dot(dt, dt) > eps * eps { return false }
        let ds = a.scale - b.scale
        if simd_dot(ds, ds) > eps * eps { return false }
        let qDot = a.rotation.x * b.rotation.x +
            a.rotation.y * b.rotation.y +
            a.rotation.z * b.rotation.z +
            a.rotation.w * b.rotation.w
        let sign: Float = qDot < 0 ? -1.0 : 1.0
        return abs(a.rotation.x - b.rotation.x * sign) <= eps &&
            abs(a.rotation.y - b.rotation.y * sign) <= eps &&
            abs(a.rotation.z - b.rotation.z * sign) <= eps &&
            abs(a.rotation.w - b.rotation.w * sign) <= eps
    }

    private func syncSkinnedPoses() {
        for binding in skinnedBindings {
            if var comp = binding.entity.components[SkeletalPosesComponent.self],
               var defaultPose = comp.poses.default {
                for (jIdx, nodeIdx) in binding.jointNodeIndices.enumerated() {
                    let transform: Transform
                    if nodeIdx < 0 {
                        transform = .identity
                    } else {
                        let rawParentNode = binding.jointParentIndices[jIdx].map { binding.jointNodeIndices[$0] }
                        let parentNodeIdx = (rawParentNode ?? -1) >= 0 ? rawParentNode : nil
                        let poseTransform = pipeline.nodeGraph.relativeTransform(of: nodeIdx, relativeTo: parentNodeIdx)
                        transform = Transform(
                            scale: poseTransform.scale,
                            rotation: poseTransform.rotation.simdQuat,
                            translation: poseTransform.translation
                        )
                    }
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
                    let transform: Transform
                    if nodeIdx < 0 {
                        transform = .identity
                    } else {
                        let rawParentNode = binding.jointParentIndices[jIdx].map { binding.jointNodeIndices[$0] }
                        let parentNodeIdx = (rawParentNode ?? -1) >= 0 ? rawParentNode : nil
                        let poseTransform = pipeline.nodeGraph.relativeTransform(of: nodeIdx, relativeTo: parentNodeIdx)
                        transform = Transform(
                            scale: poseTransform.scale,
                            rotation: poseTransform.rotation.simdQuat,
                            translation: poseTransform.translation
                        )
                    }
                    pairs.append((binding.jointNames[jIdx], transform))
                }
                let pose = SkeletalPose(id: binding.skeletonID, joints: pairs)
                binding.entity.components.set(SkeletalPosesComponent(poses: [pose]))
            }
        }
    }

    private func syncMorphTargets(_ morphWeights: [VRMMorphTargetKey: Float]) {
        for binding in morphBindings {
            guard !binding.weightSetMappings.isEmpty,
                  var comp = binding.entity.components[BlendShapeWeightsComponent.self]
            else { continue }

            var componentChanged = false
            let setCount = min(comp.weightSet.count, binding.weightSetMappings.count)
            for setIdx in 0..<setCount {
                let slots = binding.weightSetMappings[setIdx]
                var weights = comp.weightSet[setIdx].weights
                let count = min(weights.count, slots.count)
                var setChanged = false
                for wIdx in 0..<count {
                    let slot = slots[wIdx]
                    let targetWeight: Float = if let key = slot.key {
                        morphWeights[key] ?? slot.defaultWeight
                    } else {
                        0.0
                    }
                    if abs(weights[wIdx] - targetWeight) > 1e-6 {
                        weights[wIdx] = targetWeight
                        setChanged = true
                    }
                }
                if setChanged {
                    comp.weightSet[setIdx].weights = weights
                    componentChanged = true
                }
            }
            if componentChanged {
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
            lastMaterialColorOverrides = []
            lastTextureTransformOverrides = [:]
            forceReapplyMaterialOverrides = false
            return
        }

        if !forceReapplyMaterialOverrides,
           hasActiveMaterialOverrides,
           eval.materialColorOverrides == lastMaterialColorOverrides,
           eval.textureTransformOverrides == lastTextureTransformOverrides {
            return
        }
        lastMaterialColorOverrides = eval.materialColorOverrides
        lastTextureTransformOverrides = eval.textureTransformOverrides
        forceReapplyMaterialOverrides = false

        let lightDir = lastAppliedLighting?.direction ?? VRMLightingComponent.defaultLightDirection
        let lightCol = lastAppliedLighting?.color ?? SIMD3<Float>(1, 1, 1)

        for binding in materialBindings {
            guard var modelComp = binding.entity.components[ModelComponent.self] else { continue }
            var updated = binding.baseMaterials
            var changed = false

            for (slotIdx, matIdx) in binding.materialIndices.enumerated() {
                guard slotIdx < updated.count, matIdx >= 0, matIdx < document.materials.count else { continue }
                let slotOverrides = eval.materialColorOverrides.filter { $0.material == matIdx }
                if !slotOverrides.isEmpty {
                    let isOutline = (binding.role == .primaryOutline || binding.role == .firstPersonHeadOutline)
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyColorOverrides(
                        slotOverrides,
                        to: updated[slotIdx],
                        baseMaterial: document.materials[matIdx],
                        textures: textures,
                        isOutline: isOutline
                    )
                    changed = true
                }
                if let uvOverride = eval.textureTransformOverrides[matIdx] {
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyTextureTransform(
                        uvOverride,
                        to: updated[slotIdx],
                        baseMaterial: document.materials[matIdx],
                        lightDirection: lightDir,
                        lightColor: lightCol
                    )
                    changed = true
                }
            }

            if changed || hasActiveMaterialOverrides {
                modelComp.materials = updated
                binding.entity.components.set(modelComp)
            }
        }
        hasActiveMaterialOverrides = true
    }

    private func syncLighting(for entity: Entity, sceneDirectionalLight: VRMResolvedLighting?) {
        #if !os(visionOS) && canImport(Metal)
        let resolved: VRMResolvedLighting
        if let comp = entity.components[VRMLightingComponent.self] {
            if comp.tracksSceneDirectionalLight, let sceneLight = sceneDirectionalLight {
                resolved = sceneLight
            } else {
                let len = simd_length(comp.lightDirection)
                let dir = len > 1e-5 ? (comp.lightDirection / len) : VRMLightingComponent.defaultLightDirection
                resolved = VRMResolvedLighting(
                    direction: dir,
                    color: comp.lightColor * comp.lightIntensity
                )
            }
        } else if let sceneLight = sceneDirectionalLight {
            resolved = sceneLight
        } else {
            return
        }

        if let last = lastAppliedLighting,
           simd_length_squared(last.direction - resolved.direction) < 1e-6,
           simd_length_squared(last.color - resolved.color) < 1e-6 {
            return
        }
        lastAppliedLighting = resolved

        for i in materialBindings.indices {
            let role = materialBindings[i].role
            guard role == .primary || role == .firstPersonHead || role == .primaryOutline || role == .firstPersonHeadOutline else { continue }
            var updatedBase = materialBindings[i].baseMaterials
            var changed = false
            for (slotIdx, matIdx) in materialBindings[i].materialIndices.enumerated() {
                guard slotIdx < updatedBase.count,
                      matIdx >= 0, matIdx < document.materials.count,
                      updatedBase[slotIdx] is CustomMaterial
                else { continue }
                updatedBase[slotIdx] = VRMMaterialRuntimeUpdater.applyMToonLighting(
                    direction: resolved.direction,
                    color: resolved.color,
                    baseMaterial: document.materials[matIdx],
                    to: updatedBase[slotIdx]
                )
                changed = true
            }
            if changed {
                materialBindings[i].baseMaterials = updatedBase
                if hasActiveMaterialOverrides {
                    forceReapplyMaterialOverrides = true
                } else if var modelComp = materialBindings[i].entity.components[ModelComponent.self] {
                    modelComp.materials = updatedBase
                    materialBindings[i].entity.components.set(modelComp)
                }
            }
        }
        #endif
    }

    private func syncDebugVisualization(for owner: Entity) {
        guard let debug = owner.components[VRMDebugVisualizationComponent.self], debug.isEnabled else {
            debugRootEntity?.isEnabled = false
            return
        }

        let root: Entity
        if let existing = debugRootEntity {
            root = existing
            root.isEnabled = true
        } else {
            let created = Entity()
            created.name = "VRMDebugGizmos"
            owner.addChild(created)
            debugRootEntity = created
            root = created
        }

        let unitSphere: MeshResource
        if let cached = debugSphereMesh {
            unitSphere = cached
        } else {
            let created = MeshResource.generateSphere(radius: 1.0)
            debugSphereMesh = created
            unitSphere = created
        }

        // 1. SpringBone joints
        if debug.showsSpringBoneJoints {
            var joints: [(node: Int, radius: Float)] = []
            for spring in document.springBone.springs {
                for joint in spring.joints where joint.node >= 0 && joint.node < pipeline.nodeGraph.nodeCount {
                    joints.append((joint.node, max(joint.hitRadius, 0.01)))
                }
            }
            if debugJointEntities.count < joints.count {
                var mat = UnlitMaterial(color: .cyan)
                mat.blending = .transparent(opacity: .init(floatLiteral: 0.45))
                while debugJointEntities.count < joints.count {
                    let e = ModelEntity(mesh: unitSphere, materials: [mat])
                    e.components.set(DynamicLightShadowComponent(castsShadow: false))
                    e.components.set(GroundingShadowComponent(castsShadow: false))
                    root.addChild(e)
                    debugJointEntities.append(e)
                }
            }
            for (idx, ent) in debugJointEntities.enumerated() {
                if idx < joints.count {
                    let j = joints[idx]
                    ent.isEnabled = true
                    let jMat = pipeline.nodeGraph.modelMatrices[j.node]
                    let jScale = jMat.decomposedTransform().scale
                    let maxJScale = max(abs(jScale.x), max(abs(jScale.y), abs(jScale.z)))
                    ent.position = jMat.transformPoint(.zero)
                    ent.scale = SIMD3<Float>(repeating: j.radius * maxJScale)
                } else {
                    ent.isEnabled = false
                }
            }
        } else {
            for ent in debugJointEntities { ent.isEnabled = false }
        }

        // 2. Internal SpringBone colliders
        if debug.showsSpringBoneColliders {
            let colliders = document.springBone.colliders
            if debugColliderEntities.count < colliders.count {
                var mat = UnlitMaterial(color: .orange)
                mat.blending = .transparent(opacity: .init(floatLiteral: 0.3))
                while debugColliderEntities.count < colliders.count {
                    let e = ModelEntity(mesh: unitSphere, materials: [mat])
                    e.components.set(DynamicLightShadowComponent(castsShadow: false))
                    e.components.set(GroundingShadowComponent(castsShadow: false))
                    root.addChild(e)
                    debugColliderEntities.append(e)

                    let tail = ModelEntity(mesh: unitSphere, materials: [mat])
                    tail.components.set(DynamicLightShadowComponent(castsShadow: false))
                    tail.components.set(GroundingShadowComponent(castsShadow: false))
                    root.addChild(tail)
                    debugCapsuleTailEntities.append(tail)
                }
            }
            for (idx, ent) in debugColliderEntities.enumerated() {
                let tailEnt = debugCapsuleTailEntities[idx]
                guard idx < colliders.count else {
                    ent.isEnabled = false
                    tailEnt.isEnabled = false
                    continue
                }
                let col = colliders[idx]
                guard col.node >= 0, col.node < pipeline.nodeGraph.nodeCount else {
                    ent.isEnabled = false
                    tailEnt.isEnabled = false
                    continue
                }
                let nodeMat = pipeline.nodeGraph.modelMatrices[col.node]
                let nodeScale = nodeMat.decomposedTransform().scale
                let maxScale = max(abs(nodeScale.x), max(abs(nodeScale.y), abs(nodeScale.z)))

                switch col.shape {
                case .sphere(let offset, let radius), .sphereInside(let offset, let radius):
                    ent.isEnabled = true
                    ent.position = nodeMat.transformPoint(offset)
                    ent.scale = SIMD3<Float>(repeating: max(radius * maxScale, 0.005))
                    tailEnt.isEnabled = false
                case .capsule(let offset, let radius, let tail), .capsuleInside(let offset, let radius, let tail):
                    let r = max(radius * maxScale, 0.005)
                    ent.isEnabled = true
                    ent.position = nodeMat.transformPoint(offset)
                    ent.scale = SIMD3<Float>(repeating: r)
                    tailEnt.isEnabled = true
                    tailEnt.position = nodeMat.transformPoint(tail)
                    tailEnt.scale = SIMD3<Float>(repeating: r)
                case .plane(let offset, let normal):
                    ent.isEnabled = true
                    ent.position = nodeMat.transformPoint(offset)
                    let modelN = vrmNormalize(nodeMat.transformNormal(normal), fallback: SIMD3<Float>(0, 1, 0))
                    ent.orientation = VRMQuaternion(from: SIMD3<Float>(0, 1, 0), to: modelN).simdQuat
                    ent.scale = SIMD3<Float>(0.15, 0.004, 0.15)
                    tailEnt.isEnabled = false
                }
            }
        } else {
            for ent in debugColliderEntities { ent.isEnabled = false }
            for ent in debugCapsuleTailEntities { ent.isEnabled = false }
        }
    }

    private func applyFirstPersonVisibility(for viewMode: VRMComponent.ViewMode) {
        lastViewMode = viewMode
        for binding in firstPersonBindings {
            switch (viewMode, binding.visibility) {
            case (.firstPerson, .thirdPersonOnly):
                binding.entity.isEnabled = false
            case (.thirdPerson, .firstPersonOnly):
                binding.entity.isEnabled = false
            default:
                binding.entity.isEnabled = true
            }
        }
    }
}

/// RealityKit `System` that steps every entity with a `VRMComponent` each frame
/// in strict VRM 1.0 order: Humanoid -> Expressions -> LookAt -> NodeConstraints -> SpringBone.
public final class VRMSystem: System {
    private static let query = EntityQuery(where: .has(VRMComponent.self))
    private static let directionalLightQuery = EntityQuery(where: .has(DirectionalLightComponent.self))
    private static let colliderEntityQuery = EntityQuery(where: .has(VRMSpringBoneColliderEntityComponent.self))

    @MainActor
    private static var isRegistered = false

    @MainActor
    internal static var lastSceneDirectionalLight: VRMResolvedLighting?

    @MainActor
    internal static var lastSceneExternalColliders: [VRMExternalSpringBoneCollider] = []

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
        VRMLightingComponent.registerComponent()
        VRMSpringBoneColliderEntityComponent.registerComponent()
        VRMDebugVisualizationComponent.registerComponent()
        VRMRuntimeComponent.registerComponent()
        VRMNodeTagComponent.registerComponent()
        VRMRenderMeshTagComponent.registerComponent()
        registerSystem()
        isRegistered = true
    }

    public func update(context: SceneUpdateContext) {
        let dt = Float(context.deltaTime)
        let (sceneLight, sceneColliders): (VRMResolvedLighting?, [VRMExternalSpringBoneCollider]) = MainActor.assumeIsolated {
            let light = Self.resolvePrimaryDirectionalLight(in: context)
            let cols = Self.resolveSceneExternalColliders(in: context)
            Self.lastSceneDirectionalLight = light
            Self.lastSceneExternalColliders = cols
            return (light, cols)
        }
        for entity in context.entities(matching: Self.query, updatingSystemWhen: .rendering) {
            guard let vrmComp = entity.components[VRMComponent.self],
                  vrmComp.updateMode == .automatic,
                  let runtime = entity.components[VRMRuntimeComponent.self]
            else { continue }
            MainActor.assumeIsolated {
                if runtime.state.ownerEntity !== entity,
                   let rebound = runtime.state.reboundClone(for: entity) {
                    entity.components.set(VRMRuntimeComponent(state: rebound))
                    rebound.update(
                        entity: entity,
                        deltaTime: dt,
                        sceneDirectionalLight: sceneLight,
                        sceneExternalColliders: sceneColliders
                    )
                } else {
                    runtime.state.update(
                        entity: entity,
                        deltaTime: dt,
                        sceneDirectionalLight: sceneLight,
                        sceneExternalColliders: sceneColliders
                    )
                }
            }
        }
    }

    @MainActor
    private static func resolvePrimaryDirectionalLight(in context: SceneUpdateContext) -> VRMResolvedLighting? {
        for lightEntity in context.entities(matching: Self.directionalLightQuery, updatingSystemWhen: .rendering) {
            guard lightEntity.isEnabledInHierarchy,
                  let lightComp = lightEntity.components[DirectionalLightComponent.self]
            else { continue }
            // RealityKit DirectionalLight shines along local -Z; key light vector L points toward the light (+Z).
            let worldMatrix = lightEntity.transformMatrix(relativeTo: nil)
            let forwardZ = SIMD3<Float>(worldMatrix.columns.2.x, worldMatrix.columns.2.y, worldMatrix.columns.2.z)
            let len = simd_length(forwardZ)
            let dir = len > 1e-5 ? (forwardZ / len) : VRMLightingComponent.defaultLightDirection

            var rgb = SIMD3<Float>(1, 1, 1)
            let cgColor = lightComp.color.cgColor
            if let comps = cgColor.components {
                if comps.count >= 3 {
                    rgb = SIMD3<Float>(
                        VRMLoaderCore.sRGBToLinear(Float(comps[0])),
                        VRMLoaderCore.sRGBToLinear(Float(comps[1])),
                        VRMLoaderCore.sRGBToLinear(Float(comps[2]))
                    )
                } else if comps.count >= 1 {
                    let g = VRMLoaderCore.sRGBToLinear(Float(comps[0]))
                    rgb = SIMD3<Float>(g, g, g)
                }
            }
            // RealityKit default DirectionalLightComponent.intensity is ~2145.7 lux
            let intensityScale = min(max(lightComp.intensity / 2145.7078, 0.0), 2.0)
            return VRMResolvedLighting(direction: dir, color: rgb * intensityScale)
        }
        return nil
    }

    @MainActor
    private static func resolveSceneExternalColliders(in context: SceneUpdateContext) -> [VRMExternalSpringBoneCollider] {
        var result: [VRMExternalSpringBoneCollider] = []
        for entity in context.entities(matching: Self.colliderEntityQuery, updatingSystemWhen: .rendering) {
            guard entity.isEnabledInHierarchy,
                  let comp = entity.components[VRMSpringBoneColliderEntityComponent.self],
                  comp.isEnabled
            else { continue }

            let worldMat = VRMMatrix4x4(entity.transformMatrix(relativeTo: nil))
            let s = worldMat.decomposedTransform().scale
            let maxScale = max(abs(s.x), max(abs(s.y), abs(s.z)))

            let worldShape: VRMSpringBoneColliderShape
            switch comp.shape {
            case .sphere(let offset, let radius):
                worldShape = .sphere(offset: worldMat.transformPoint(offset), radius: radius * maxScale)
            case .sphereInside(let offset, let radius):
                worldShape = .sphereInside(offset: worldMat.transformPoint(offset), radius: radius * maxScale)
            case .capsule(let offset, let radius, let tail):
                worldShape = .capsule(
                    offset: worldMat.transformPoint(offset),
                    radius: radius * maxScale,
                    tail: worldMat.transformPoint(tail)
                )
            case .capsuleInside(let offset, let radius, let tail):
                worldShape = .capsuleInside(
                    offset: worldMat.transformPoint(offset),
                    radius: radius * maxScale,
                    tail: worldMat.transformPoint(tail)
                )
            case .plane(let offset, let normal):
                worldShape = .plane(
                    offset: worldMat.transformPoint(offset),
                    normal: vrmNormalize(worldMat.transformNormal(normal), fallback: SIMD3<Float>(0, 1, 0))
                )
            }
            result.append(VRMExternalSpringBoneCollider(
                id: "entity_\(comp.id)",
                shape: worldShape,
                targetSpringNames: comp.targetSpringNames,
                targetSpringIndices: comp.targetSpringIndices
            ))
        }
        return result
    }
}
#endif

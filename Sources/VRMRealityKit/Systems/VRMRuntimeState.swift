#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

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
    private var cachedSkinnedJointIndexMaps: [[Int?]?]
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
    private var lastAppliedOpacity: Float = 1.0
    var debugRootEntity: Entity?
    var debugSphereMesh: MeshResource?
    var debugJointEntities: [ModelEntity] = []
    var debugColliderEntities: [ModelEntity] = []
    var debugCapsuleTailEntities: [ModelEntity] = []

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
        self.cachedSkinnedJointIndexMaps = [[Int?]?](repeating: nil, count: skinnedBindings.count)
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

        func rebind<T>(
            _ bindings: [T],
            tag: (T) -> VRMRenderMeshTagComponent,
            rebuild: (T, ModelEntity) -> T
        ) -> [T] {
            bindings.compactMap { binding in
                guard let target = clonedRenderMeshes[tag(binding)] else { return nil }
                return rebuild(binding, target)
            }
        }

        let reboundSkinned = rebind(skinnedBindings, tag: {
            VRMRenderMeshTagComponent(nodeIndex: $0.nodeIndex, role: $0.role, bucketIndex: $0.bucketIndex)
        }) { b, target in
            VRMSkinnedMeshBinding(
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
        let reboundMorph = rebind(morphBindings, tag: {
            VRMRenderMeshTagComponent(nodeIndex: $0.nodeIndex, role: $0.role, bucketIndex: $0.bucketIndex)
        }) { b, target in
            VRMMorphMeshBinding(
                nodeIndex: b.nodeIndex,
                role: b.role,
                bucketIndex: b.bucketIndex,
                entity: target,
                morphTargetNames: b.morphTargetNames,
                defaultWeights: b.defaultWeights,
                weightSetMappings: b.weightSetMappings
            )
        }
        let reboundMaterial = rebind(materialBindings, tag: {
            VRMRenderMeshTagComponent(nodeIndex: $0.nodeIndex, role: $0.role, bucketIndex: $0.bucketIndex)
        }) { b, target in
            VRMMaterialSlotBinding(
                nodeIndex: b.nodeIndex,
                role: b.role,
                bucketIndex: b.bucketIndex,
                entity: target,
                materialIndices: b.materialIndices,
                baseMaterials: b.baseMaterials
            )
        }
        let reboundFirstPerson = rebind(firstPersonBindings, tag: {
            VRMRenderMeshTagComponent(nodeIndex: $0.nodeIndex, role: $0.role, bucketIndex: $0.bucketIndex)
        }) { b, target in
            VRMFirstPersonBinding(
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
            if !pipeline.springBone.externalColliders.isEmpty || !springBone.externalColliders.isEmpty || !sceneExternalColliders.isEmpty {
                pipeline.springBone.clearExternalColliders()
                for collider in springBone.externalColliders.values {
                    pipeline.springBone.setExternalCollider(collider)
                }
                for collider in sceneExternalColliders {
                    pipeline.springBone.setExternalCollider(collider)
                }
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
                    captureExternalTransform(nodeIndex: nodeIdx, entity: nodeEntity)
                }
            case .humanoidOnly:
                for (nodeIdx, nodeEntity) in humanoidReadableNodePairs {
                    captureExternalTransform(nodeIndex: nodeIdx, entity: nodeEntity)
                }
            case .nodes(let customNodes):
                let protected = pipeline.protectedRuntimeNodes
                for nodeIdx in customNodes where !protected.contains(nodeIdx) {
                    guard let nodeEntity = nodeEntities[nodeIdx] else { continue }
                    captureExternalTransform(nodeIndex: nodeIdx, entity: nodeEntity)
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
        syncOpacity(for: entity)
        syncExpressionMaterialOverrides(frame.expressionEvaluation)
        syncDebugVisualization(for: entity)
    }

    // MARK: - RealityKit Synchronization

    private func captureExternalTransform(nodeIndex: Int, entity: Entity) {
        let t = entity.transform
        let captured = VRMTransform(
            translation: t.translation,
            rotation: VRMQuaternion(t.rotation).normalized,
            scale: t.scale
        )
        externalTransformBuffer.append((nodeIndex, captured))
        if nodeIndex < lastSyncedLocalTransforms.count {
            lastSyncedLocalTransforms[nodeIndex] = captured
        }
    }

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

    private func jointPoseTransform(
        for binding: VRMSkinnedMeshBinding,
        jointIndex: Int,
        nodeIndex: Int
    ) -> Transform {
        guard nodeIndex >= 0 else { return .identity }
        let rawParentNode = binding.jointParentIndices[jointIndex].map { binding.jointNodeIndices[$0] }
        let parentNodeIdx = (rawParentNode ?? -1) >= 0 ? rawParentNode : nil
        let poseTransform = pipeline.nodeGraph.relativeTransform(of: nodeIndex, relativeTo: parentNodeIdx)
        return Transform(
            scale: poseTransform.scale,
            rotation: poseTransform.rotation.simdQuat,
            translation: poseTransform.translation
        )
    }

    private static func rkTransformsApproximatelyEqual(_ a: Transform, _ b: Transform) -> Bool {
        let eps: Float = 1e-6
        let dt = a.translation - b.translation
        if simd_dot(dt, dt) > eps * eps { return false }
        let ds = a.scale - b.scale
        if simd_dot(ds, ds) > eps * eps { return false }
        let av = a.rotation.vector
        let bv = b.rotation.vector
        let sign: Float = simd_dot(av, bv) < 0 ? -1.0 : 1.0
        let dq = av - bv * sign
        return simd_dot(dq, dq) <= eps * eps
    }

    private func syncSkinnedPoses() {
        var computedBySkeletonID: [String: [Transform]] = [:]
        computedBySkeletonID.reserveCapacity(skinnedBindings.count)

        for (bindingIdx, binding) in skinnedBindings.enumerated() {
            let jointCount = binding.jointNodeIndices.count
            let computedTransforms: [Transform]
            if let cached = computedBySkeletonID[binding.skeletonID], cached.count == jointCount {
                computedTransforms = cached
            } else {
                var transforms: [Transform] = []
                transforms.reserveCapacity(jointCount)
                for (jIdx, nodeIdx) in binding.jointNodeIndices.enumerated() {
                    transforms.append(jointPoseTransform(for: binding, jointIndex: jIdx, nodeIndex: nodeIdx))
                }
                computedBySkeletonID[binding.skeletonID] = transforms
                computedTransforms = transforms
            }

            if var comp = binding.entity.components[SkeletalPosesComponent.self],
               var defaultPose = comp.poses.default {
                // Resolve joint name -> pose slot index once per binding instead of calling
                // SkeletalPose.jointNames (which bridges all joint names from CoreRE) every frame.
                let indexMap: [Int?]
                if let cachedMap = cachedSkinnedJointIndexMaps[bindingIdx] {
                    indexMap = cachedMap
                } else {
                    let poseJointNames = defaultPose.jointNames
                    var nameToPoseIdx: [String: Int] = [:]
                    nameToPoseIdx.reserveCapacity(poseJointNames.count)
                    for (idx, name) in poseJointNames.enumerated() {
                        nameToPoseIdx[name] = idx
                    }
                    let builtMap = binding.jointNames.map { nameToPoseIdx[$0] }
                    cachedSkinnedJointIndexMaps[bindingIdx] = builtMap
                    indexMap = builtMap
                }

                var jointTransforms = defaultPose.jointTransforms
                let poseTransformCount = jointTransforms.count
                var changed = false
                for jIdx in 0..<jointCount {
                    guard let idx = indexMap[jIdx], idx < poseTransformCount else { continue }
                    let transform = computedTransforms[jIdx]
                    if !Self.rkTransformsApproximatelyEqual(jointTransforms[idx], transform) {
                        jointTransforms[idx] = transform
                        changed = true
                    }
                }
                if changed {
                    defaultPose.jointTransforms = jointTransforms
                    comp.poses.default = defaultPose
                    binding.entity.components.set(comp)
                }
            } else {
                var pairs: [(String, Transform)] = []
                pairs.reserveCapacity(jointCount)
                for jIdx in 0..<jointCount {
                    pairs.append((binding.jointNames[jIdx], computedTransforms[jIdx]))
                }
                let pose = SkeletalPose(id: binding.skeletonID, joints: pairs)
                binding.entity.components.set(SkeletalPosesComponent(poses: [pose]))
                cachedSkinnedJointIndexMaps[bindingIdx] = nil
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
                        isOutline: isOutline,
                        ditherOpacity: lastAppliedOpacity
                    )
                    changed = true
                }
                if let uvOverride = eval.textureTransformOverrides[matIdx] {
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyTextureTransform(
                        uvOverride,
                        to: updated[slotIdx],
                        baseMaterial: document.materials[matIdx],
                        lightDirection: lightDir,
                        lightColor: lightCol,
                        ditherOpacity: lastAppliedOpacity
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
                    ditherOpacity: lastAppliedOpacity,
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

    private func syncOpacity(for entity: Entity) {
        #if !os(visionOS) && canImport(Metal)
        let targetOpacity = min(max(entity.components[VRMOpacityComponent.self]?.opacity ?? 1.0, 0.0), 1.0)
        guard abs(targetOpacity - lastAppliedOpacity) > 1e-4 else { return }
        lastAppliedOpacity = targetOpacity

        let lightDir = lastAppliedLighting?.direction ?? VRMLightingComponent.defaultLightDirection
        let lightCol = lastAppliedLighting?.color ?? SIMD3<Float>(1, 1, 1)

        for i in materialBindings.indices {
            var updatedBase = materialBindings[i].baseMaterials
            let originals = materialBindings[i].originalBaseMaterials
            var changed = false
            for (slotIdx, matIdx) in materialBindings[i].materialIndices.enumerated() {
                guard slotIdx < updatedBase.count,
                      slotIdx < originals.count,
                      matIdx >= 0, matIdx < document.materials.count
                else { continue }
                updatedBase[slotIdx] = VRMMaterialRuntimeUpdater.applyDitherOpacity(
                    targetOpacity,
                    baseMaterial: document.materials[matIdx],
                    originalMaterial: originals[slotIdx],
                    currentMaterial: updatedBase[slotIdx],
                    lightDirection: lightDir,
                    lightColor: lightCol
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
#endif

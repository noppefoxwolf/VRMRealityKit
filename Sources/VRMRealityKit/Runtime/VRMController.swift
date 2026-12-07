#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

/// Camera perspective mode controlling VRM FirstPerson mesh visibility annotations.
public enum VRMViewMode: Sendable, Equatable {
    case thirdPerson
    case firstPerson
}

/// Internal binding between a skinned `ModelEntity` and its skeleton joint node indices.
@MainActor
struct VRMSkinnedMeshBinding {
    let entity: ModelEntity
    let skeletonID: String
    let jointNodeIndices: [Int]
    let jointNames: [String]
}

/// Internal binding between a morph-capable `ModelEntity` and its glTF node index.
@MainActor
struct VRMMorphMeshBinding {
    let nodeIndex: Int
    let entity: ModelEntity
    let morphTargetNames: [String]
}

/// Internal binding mapping a `ModelEntity`'s material slots back to `VRMDocument.materials` indices.
@MainActor
struct VRMMaterialSlotBinding {
    let entity: ModelEntity
    let materialIndices: [Int]
    let baseMaterials: [any Material]
}

/// High-level, `@MainActor`-isolated controller for driving a loaded VRM avatar in RealityKit.
///
/// Controls Expressions (morphs + material colors + UV transforms), LookAt gaze,
/// Normalized T-Pose / Humanoid poses, `.vrma` Animations, SpringBone secondary physics
/// (including dynamic external colliders), and FirstPerson visibility.
@MainActor
public final class VRMController {
    public let document: VRMDocument
    public let rootEntity: Entity
    public private(set) var pipeline: VRMUpdatePipeline
    public var animationPlayer: VRMAnimationPlayer = VRMAnimationPlayer()

    /// Node index -> RealityKit Entity (for hierarchical transforms & FirstPerson visibility).
    public let nodeEntities: [Int: Entity]
    /// Auto-split head-only entities hidden in `.firstPerson` mode.
    private let firstPersonHiddenEntities: [Entity]
    private let skinnedBindings: [VRMSkinnedMeshBinding]
    private let morphBindings: [VRMMorphMeshBinding]
    private let materialBindings: [VRMMaterialSlotBinding]

    public var viewMode: VRMViewMode {
        didSet { applyFirstPersonVisibility() }
    }

    init(
        document: VRMDocument,
        rootEntity: Entity,
        pipeline: VRMUpdatePipeline,
        nodeEntities: [Int: Entity],
        firstPersonHiddenEntities: [Entity],
        skinnedBindings: [VRMSkinnedMeshBinding],
        morphBindings: [VRMMorphMeshBinding],
        materialBindings: [VRMMaterialSlotBinding],
        initialViewMode: VRMViewMode
    ) {
        self.document = document
        self.rootEntity = rootEntity
        self.pipeline = pipeline
        self.nodeEntities = nodeEntities
        self.firstPersonHiddenEntities = firstPersonHiddenEntities
        self.skinnedBindings = skinnedBindings
        self.morphBindings = morphBindings
        self.materialBindings = materialBindings
        self.viewMode = initialViewMode
        applyFirstPersonVisibility()
    }

    // MARK: - VRM Animation (.vrma) API

    public func playAnimation(_ clip: VRMAnimationClip, fadeDuration: Float = 0.2, loop: Bool = true) {
        animationPlayer.play(clip, fadeDuration: fadeDuration, loop: loop)
    }

    public func stopAnimation() {
        animationPlayer.stop()
        pipeline.normalizedRig.clear()
    }

    // MARK: - Expressions API

    public func setExpression(_ preset: VRMExpressionPreset, weight: Float) {
        pipeline.expressions.setWeight(weight, for: .preset(preset))
    }

    public func setExpression(_ key: VRMExpressionKey, weight: Float) {
        pipeline.expressions.setWeight(weight, for: key)
    }

    public func expressionWeight(for preset: VRMExpressionPreset) -> Float {
        pipeline.expressions.weight(for: .preset(preset))
    }

    public func resetExpressions() {
        pipeline.expressions.reset()
    }

    // MARK: - LookAt API

    public var lookAtTarget: VRMLookAtTarget {
        get { pipeline.lookAt.target }
        set { pipeline.lookAt.target = newValue }
    }

    // MARK: - Humanoid & Normalized Rig API

    /// Sets a rotation in VRM 1.0 Normalized T-Pose space (independent of bind-pose bone roll).
    public func setNormalizedBoneRotation(_ bone: VRMHumanoidBone, _ rotation: simd_quatf) {
        pipeline.normalizedRig.setNormalizedRotation(VRMQuaternion(rotation), for: bone)
    }

    /// Sets a raw local rotation offset relative to the model's rest pose.
    public func setBoneRotation(_ bone: VRMHumanoidBone, _ rotation: simd_quatf) {
        pipeline.setHumanoidBoneRotation(bone, VRMQuaternion(rotation))
    }

    public var hipsTranslationOffset: SIMD3<Float> {
        get { pipeline.hipsTranslationOffset }
        set { pipeline.hipsTranslationOffset = newValue }
    }

    public func clearHumanoidPose() {
        pipeline.clearHumanoidPose()
        pipeline.normalizedRig.clear()
    }

    // MARK: - SpringBone & Dynamic External Colliders API

    public var springBoneConfiguration: VRMSpringBoneConfiguration {
        get { pipeline.springBone.configuration }
        set { pipeline.springBone.configuration = newValue }
    }

    public func setExternalCollider(_ collider: VRMExternalSpringBoneCollider) {
        pipeline.springBone.setExternalCollider(collider)
    }

    public func removeExternalCollider(id: String) {
        pipeline.springBone.removeExternalCollider(id: id)
    }

    public func resetSpringBones() {
        syncModelRootTransform()
        pipeline.resetSpringBones()
    }

    // MARK: - Per-Frame Update

    /// Advances VRMA animation & VRM simulation pipeline, then synchronizes transforms,
    /// skeletal poses, blend shape weights, and expression material/UV overrides to RealityKit.
    public func update(deltaTime: Float) {
        syncModelRootTransform()
        animationPlayer.update(deltaTime: deltaTime, applyingTo: &pipeline)
        let frame = pipeline.update(deltaTime: deltaTime)
        syncNodeTransforms()
        syncSkinnedPoses()
        syncMorphTargets(frame.expressionEvaluation.morphWeights)
        syncExpressionMaterialOverrides(frame.expressionEvaluation)
    }

    // MARK: - RealityKit Synchronization

    private func syncModelRootTransform() {
        let m = rootEntity.transformMatrix(relativeTo: nil)
        pipeline.nodeGraph.modelRootTransform = VRMMatrix4x4(m).decomposedTransform()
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
            var pairs: [(String, Transform)] = []
            pairs.reserveCapacity(binding.jointNodeIndices.count)

            for (jIdx, nodeIdx) in binding.jointNodeIndices.enumerated() {
                let local = pipeline.nodeGraph.localTransforms[nodeIdx]
                let t = Transform(
                    scale: local.scale,
                    rotation: local.rotation.simdQuat,
                    translation: local.translation
                )
                pairs.append((binding.jointNames[jIdx], t))
            }

            let pose = SkeletalPose(id: binding.skeletonID, joints: pairs)
            if var comp = binding.entity.components[SkeletalPosesComponent.self] {
                comp.poses[binding.skeletonID] = pose
                binding.entity.components.set(comp)
            } else {
                var poseSet = SkeletalPoseSet()
                poseSet[binding.skeletonID] = pose
                binding.entity.components.set(SkeletalPosesComponent(poses: poseSet))
            }
        }
    }

    private func syncMorphTargets(_ morphWeights: [VRMMorphTargetKey: Float]) {
        for binding in morphBindings {
            guard !binding.morphTargetNames.isEmpty else { continue }
            var pairs: [(String, Float)] = []
            pairs.reserveCapacity(binding.morphTargetNames.count)
            for (idx, name) in binding.morphTargetNames.enumerated() {
                let weight = morphWeights[VRMMorphTargetKey(node: binding.nodeIndex, index: idx)] ?? 0.0
                pairs.append((name, weight))
            }

            let data = BlendShapeWeightsData(id: "vrm_morph_\(binding.nodeIndex)", weights: pairs)
            if var comp = binding.entity.components[BlendShapeWeightsComponent.self] {
                comp.weightSet[data.id] = data
                binding.entity.components.set(comp)
            }
        }
    }

    private func syncExpressionMaterialOverrides(_ eval: VRMExpressionEvaluation) {
        guard !eval.materialColorOverrides.isEmpty || !eval.textureTransformOverrides.isEmpty else { return }
        for binding in materialBindings {
            guard var modelComp = binding.entity.components[ModelComponent.self] else { continue }
            var updated = binding.baseMaterials
            var changed = false

            for (slotIdx, matIdx) in binding.materialIndices.enumerated() {
                guard matIdx >= 0, matIdx < document.materials.count else { continue }
                for colorOverride in eval.materialColorOverrides where colorOverride.material == matIdx {
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyColorOverride(
                        colorOverride,
                        to: updated[slotIdx],
                        baseMaterial: document.materials[matIdx]
                    )
                    changed = true
                }
                if let uvOverride = eval.textureTransformOverrides[matIdx] {
                    updated[slotIdx] = VRMMaterialRuntimeUpdater.applyTextureTransform(
                        uvOverride,
                        to: updated[slotIdx]
                    )
                    changed = true
                }
            }

            if changed {
                modelComp.materials = updated
                binding.entity.components.set(modelComp)
            }
        }
    }

    private func applyFirstPersonVisibility() {
        for ann in document.firstPerson.meshAnnotations {
            guard let entity = nodeEntities[ann.node] else { continue }
            switch (viewMode, ann.type) {
            case (.firstPerson, .thirdPersonOnly):
                entity.isEnabled = false
            case (.thirdPerson, .firstPersonOnly):
                entity.isEnabled = false
            default:
                entity.isEnabled = true
            }
        }
        // Auto-split head triangles are hidden in first-person VR view
        for headEntity in firstPersonHiddenEntities {
            headEntity.isEnabled = (viewMode != .firstPerson)
        }
    }
}
#endif

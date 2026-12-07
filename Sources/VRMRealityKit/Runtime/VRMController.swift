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

/// High-level, `@MainActor`-isolated controller for driving a loaded VRM avatar in RealityKit.
///
/// Controls Expressions, LookAt gaze, Humanoid poses, SpringBone secondary physics,
/// and FirstPerson visibility. Automatically updated each frame when `VRMSystem` is registered.
@MainActor
public final class VRMController {
    public let document: VRMDocument
    public let rootEntity: Entity
    public private(set) var pipeline: VRMUpdatePipeline

    /// Node index -> RealityKit Entity (for hierarchical transforms & FirstPerson visibility).
    public let nodeEntities: [Int: Entity]
    private let skinnedBindings: [VRMSkinnedMeshBinding]
    private let morphBindings: [VRMMorphMeshBinding]

    public var viewMode: VRMViewMode {
        didSet { applyFirstPersonVisibility() }
    }

    init(
        document: VRMDocument,
        rootEntity: Entity,
        pipeline: VRMUpdatePipeline,
        nodeEntities: [Int: Entity],
        skinnedBindings: [VRMSkinnedMeshBinding],
        morphBindings: [VRMMorphMeshBinding],
        initialViewMode: VRMViewMode
    ) {
        self.document = document
        self.rootEntity = rootEntity
        self.pipeline = pipeline
        self.nodeEntities = nodeEntities
        self.skinnedBindings = skinnedBindings
        self.morphBindings = morphBindings
        self.viewMode = initialViewMode
        applyFirstPersonVisibility()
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

    // MARK: - Humanoid Pose API

    public func setBoneRotation(_ bone: VRMHumanoidBone, _ rotation: simd_quatf) {
        pipeline.setHumanoidBoneRotation(bone, VRMQuaternion(rotation))
    }

    public var hipsTranslationOffset: SIMD3<Float> {
        get { pipeline.hipsTranslationOffset }
        set { pipeline.hipsTranslationOffset = newValue }
    }

    public func clearHumanoidPose() {
        pipeline.clearHumanoidPose()
    }

    // MARK: - SpringBone API

    public var springBoneConfiguration: VRMSpringBoneConfiguration {
        get { pipeline.springBone.configuration }
        set { pipeline.springBone.configuration = newValue }
    }

    public func resetSpringBones() {
        syncModelRootTransform()
        pipeline.resetSpringBones()
    }

    // MARK: - Per-Frame Update

    /// Advances VRM simulation (Humanoid -> Expressions -> LookAt -> NodeConstraints -> SpringBone)
    /// and synchronizes transforms, skeletal poses, and blend shape weights to RealityKit entities.
    public func update(deltaTime: Float) {
        syncModelRootTransform()
        let frame = pipeline.update(deltaTime: deltaTime)
        syncNodeTransforms()
        syncSkinnedPoses()
        syncMorphTargets(frame.expressionEvaluation.morphWeights)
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
    }
}
#endif

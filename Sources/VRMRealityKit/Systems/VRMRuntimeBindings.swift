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
    let originalBaseMaterials: [any Material]
    var baseMaterials: [any Material]

    init(
        nodeIndex: Int,
        role: VRMRenderMeshTagComponent.Role,
        bucketIndex: Int,
        entity: ModelEntity,
        materialIndices: [Int],
        baseMaterials: [any Material]
    ) {
        self.nodeIndex = nodeIndex
        self.role = role
        self.bucketIndex = bucketIndex
        self.entity = entity
        self.materialIndices = materialIndices
        self.originalBaseMaterials = baseMaterials
        self.baseMaterials = baseMaterials
    }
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
#endif

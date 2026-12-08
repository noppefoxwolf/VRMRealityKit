#if canImport(RealityKit)
import RealityKit
import VRIKCore

/// Internal RealityKit component holding per-entity cached skeleton bindings and solver state.
struct VRIKRuntimeComponent: Component, @unchecked Sendable {
    let state: VRIKRuntimeState
}

@MainActor
final class VRIKRuntimeState {
    weak var ownerEntity: Entity?
    private var mapping: VRIKRigMapping
    private var nodeEntities: [Entity] = []
    private var drivenNodeIndices: [Int] = []
    private var pose: VRIKSkeletonPose
    private var solver: VRIKSolver
    private var lastResetCount: UInt64 = 0
    private var wasEnabled = false

    init(ownerEntity: Entity, component: VRIKComponent) {
        self.ownerEntity = ownerEntity
        self.mapping = component.mapping
        self.solver = VRIKSolver(configuration: component.configuration)
        let built = Self.buildSkeleton(from: ownerEntity, mapping: component.mapping)
        self.nodeEntities = built.entities
        self.pose = built.pose
        self.drivenNodeIndices = built.drivenIndices
        self.lastResetCount = component.resetCount
    }

    func update(entity: Entity, component: VRIKComponent, deltaTime: Float) {
        if component.mapping != mapping {
            mapping = component.mapping
            let built = Self.buildSkeleton(from: entity, mapping: component.mapping)
            nodeEntities = built.entities
            pose = built.pose
            drivenNodeIndices = built.drivenIndices
            solver.reset()
        }

        solver.configuration = component.configuration

        if component.resetCount != lastResetCount {
            lastResetCount = component.resetCount
            solver.reset()
        }

        guard component.isEnabled else {
            if wasEnabled {
                wasEnabled = false
                pose.resetToRestPose()
                writeDrivenTransforms()
            }
            return
        }

        wasEnabled = true
        solver.solve(
            pose: &pose,
            targets: component.targets,
            deltaTime: deltaTime,
            floorY: component.floorY
        )
        writeDrivenTransforms()
    }

    private func writeDrivenTransforms() {
        for idx in drivenNodeIndices {
            guard idx < nodeEntities.count, idx < pose.nodeCount else { continue }
            let local = pose.localTransforms[idx]
            nodeEntities[idx].transform = Transform(
                scale: local.scale,
                rotation: local.rotation.simdQuat,
                translation: local.translation
            )
        }
    }

    private static func buildSkeleton(
        from root: Entity,
        mapping: VRIKRigMapping
    ) -> (entities: [Entity], pose: VRIKSkeletonPose, drivenIndices: [Int]) {
        var entities: [Entity] = []
        var parents: [Int?] = []
        var restTransforms: [VRIKTransform] = []

        func collect(_ entity: Entity, parentIndex: Int?) {
            let currentIndex = entities.count
            entities.append(entity)
            parents.append(parentIndex)
            let t = entity.transform
            restTransforms.append(
                VRIKTransform(
                    translation: t.translation,
                    rotation: VRIKQuaternion(t.rotation).normalized,
                    scale: t.scale
                )
            )
            for child in entity.children {
                collect(child, parentIndex: currentIndex)
            }
        }

        for child in root.children {
            collect(child, parentIndex: nil)
        }

        let jointIndices: [VRIKJoint: Int]
        switch mapping {
        case .autoDetect:
            jointIndices = VRIKJointMatcher.match(jointNames: entities.map(\.name))
        case .custom(let customMap):
            var nameToIndex: [String: Int] = [:]
            var lowerNameToIndex: [String: Int] = [:]
            for (idx, ent) in entities.enumerated() {
                if nameToIndex[ent.name] == nil {
                    nameToIndex[ent.name] = idx
                }
                let lower = ent.name.lowercased()
                if lowerNameToIndex[lower] == nil {
                    lowerNameToIndex[lower] = idx
                }
            }
            var resolved: [VRIKJoint: Int] = [:]
            for (joint, boneName) in customMap {
                if let idx = nameToIndex[boneName] ?? lowerNameToIndex[boneName.lowercased()] {
                    resolved[joint] = idx
                }
            }
            jointIndices = resolved
        }

        let pose = VRIKSkeletonPose(
            restTransforms: restTransforms,
            parents: parents,
            jointIndices: jointIndices
        )
        let drivenIndices = Array(Set(jointIndices.values)).sorted()
        return (entities, pose, drivenIndices)
    }
}
#endif

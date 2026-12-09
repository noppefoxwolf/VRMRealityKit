#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

extension VRMRuntimeState {
    func syncDebugVisualization(for owner: Entity) {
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
}
#endif

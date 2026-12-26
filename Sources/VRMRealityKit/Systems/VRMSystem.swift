#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import VRMCore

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
        VRMOpacityComponent.registerComponent()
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
                        VRMColorSpace.sRGBToLinear(Float(comps[0])),
                        VRMColorSpace.sRGBToLinear(Float(comps[1])),
                        VRMColorSpace.sRGBToLinear(Float(comps[2]))
                    )
                } else if comps.count >= 1 {
                    let g = VRMColorSpace.sRGBToLinear(Float(comps[0]))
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

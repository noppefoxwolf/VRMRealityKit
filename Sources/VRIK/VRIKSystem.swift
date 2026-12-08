#if canImport(RealityKit)
import RealityKit
import VRIKCore

/// Shared per-frame executor and registration guard used by `VRIKSystem`,
/// `VRIKBeforeSystem`, and `OrderedVRIKSystem`.
enum VRIKSystemExecutor {
    static let query = EntityQuery(where: .has(VRIKComponent.self))

    @MainActor
    private static var registeredSystemIDs: Set<ObjectIdentifier> = []

    @MainActor
    static func registerIfNeeded<S: System>(_ systemType: S.Type) {
        let id = ObjectIdentifier(systemType)
        guard !registeredSystemIDs.contains(id) else { return }
        if registeredSystemIDs.isEmpty {
            VRIKComponent.registerComponent()
            VRIKRuntimeComponent.registerComponent()
        }
        systemType.registerSystem()
        registeredSystemIDs.insert(id)
    }

    static func update(context: SceneUpdateContext) {
        let dt = Float(context.deltaTime)
        for entity in context.entities(matching: query, updatingSystemWhen: .rendering) {
            MainActor.assumeIsolated {
                guard let comp = entity.components[VRIKComponent.self] else { return }
                let state: VRIKRuntimeState
                if let runtime = entity.components[VRIKRuntimeComponent.self],
                   runtime.state.ownerEntity === entity {
                    state = runtime.state
                } else {
                    let created = VRIKRuntimeState(ownerEntity: entity, component: comp)
                    entity.components.set(VRIKRuntimeComponent(state: created))
                    state = created
                }
                state.update(entity: entity, component: comp, deltaTime: dt)
            }
        }
    }
}

/// Standalone RealityKit `System` that evaluates `VRIKComponent` entities each frame.
public final class VRIKSystem: System {
    public required init(scene: Scene) {}

    /// Registers `VRIKComponent` and `VRIKSystem` once.
    @MainActor
    public static func registerAll() {
        VRIKSystemExecutor.registerIfNeeded(Self.self)
    }

    public func update(context: SceneUpdateContext) {
        VRIKSystemExecutor.update(context: context)
    }
}

/// RealityKit `System` that evaluates `VRIKComponent` strictly *before* `Next` (e.g. `VRMSystem`)
/// without requiring `VRIK` to import or depend on `Next`'s module.
public final class VRIKBeforeSystem<Next: System>: System {
    public static var dependencies: [SystemDependency] {
        [.before(Next.self)]
    }

    public required init(scene: Scene) {}

    /// Registers `VRIKComponent` and `VRIKBeforeSystem<Next>` once.
    @MainActor
    public static func registerAll() {
        VRIKSystemExecutor.registerIfNeeded(Self.self)
    }

    public func update(context: SceneUpdateContext) {
        VRIKSystemExecutor.update(context: context)
    }
}

/// RealityKit `System` that evaluates `VRIKComponent` strictly between `After` and `Before`
/// without requiring `VRIK` to depend on either module.
public final class OrderedVRIKSystem<After: System, Before: System>: System {
    public static var dependencies: [SystemDependency] {
        [.after(After.self), .before(Before.self)]
    }

    public required init(scene: Scene) {}

    /// Registers `VRIKComponent` and `OrderedVRIKSystem<After, Before>` once.
    @MainActor
    public static func registerAll() {
        VRIKSystemExecutor.registerIfNeeded(Self.self)
    }

    public func update(context: SceneUpdateContext) {
        VRIKSystemExecutor.update(context: context)
    }
}
#endif

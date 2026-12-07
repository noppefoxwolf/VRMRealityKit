#if canImport(RealityKit)
import Foundation
import RealityKit

/// RealityKit `Component` attached to a loaded VRM root entity so `VRMSystem`
/// automatically updates Expressions, LookAt, Node Constraints, and SpringBones each frame.
public struct VRMComponent: Component, @unchecked Sendable {
    public let controller: VRMController

    public init(controller: VRMController) {
        self.controller = controller
    }
}

/// RealityKit `System` that automatically steps every active `VRMComponent` in the scene.
public final class VRMSystem: System {
    private static let query = EntityQuery(where: .has(VRMComponent.self))
    private nonisolated(unsafe) static var isRegistered = false

    public required init(scene: Scene) {}

    public static func ensureRegistered() {
        guard !isRegistered else { return }
        registerSystem()
        isRegistered = true
    }

    public func update(context: SceneUpdateContext) {
        let dt = Float(context.deltaTime)
        for entity in context.entities(matching: Self.query, updatingSystemWhen: .rendering) {
            guard let comp = entity.components[VRMComponent.self] else { continue }
            MainActor.assumeIsolated {
                comp.controller.update(deltaTime: dt)
            }
        }
    }
}
#endif

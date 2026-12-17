import SwiftUI
import VRMRealityKit

@main
struct VRMExampleApp: App {
    init() {
        // Register VRM ECS components and VRMSystem before RealityView creates its Scene.
        VRMSystem.registerAll()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

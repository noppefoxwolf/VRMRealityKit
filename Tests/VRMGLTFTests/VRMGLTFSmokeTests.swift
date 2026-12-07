import Testing
@testable import VRMGLTF

@Suite("VRMGLTF Smoke")
struct VRMGLTFSmokeTests {
    @Test func moduleLoads() {
        #expect(true)
    }
}

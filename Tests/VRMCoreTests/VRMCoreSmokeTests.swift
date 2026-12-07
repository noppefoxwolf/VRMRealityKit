import Testing
@testable import VRMCore

@Suite("VRMCore Smoke")
struct VRMCoreSmokeTests {
    @Test func moduleLoads() {
        #expect(true)
    }
}

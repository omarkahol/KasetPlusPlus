import Testing
@testable import KasetPlus

struct UITestConfigTests {
    @Test func swiftTestingRunnerIsDetectedAsUnitTests() {
        #expect(UITestConfig.isRunningUnitTests)
    }
}

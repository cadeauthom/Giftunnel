import Testing
@testable import GiftunnelCore

@Suite struct AppVersionTests {
    @Test func theMakefileVersionFirst() {
        let info: [String: Any] = ["GiftunnelVersion": "1.0 main 2026-12-07 17:42 abc1234 dirty", "CFBundleShortVersionString": "0.2"]
        #expect(AppVersion.text(of: info) == "1.0 main 2026-12-07 17:42 abc1234 dirty")
    }

    @Test func elseTheBundleVersion() {
        #expect(AppVersion.text(of: ["CFBundleShortVersionString": "0.2"]) == "0.2")
        #expect(AppVersion.text(of: [:]) == nil)
        #expect(AppVersion.text(of: nil) == nil)
    }
}

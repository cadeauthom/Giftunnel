import Foundation
import Testing
@testable import GiftunnelCore

@Suite struct LaunchAtLoginTests {
    typealias Status = LaunchAtLogin.Status

    /// Not found (3) before the first register(): the toggle must stay usable.
    @Test func fromTheSystemStatus() {
        #expect(Status(serviceStatus: 0) == .disabled)
        #expect(Status(serviceStatus: 1) == .enabled)
        #expect(Status(serviceStatus: 2) == .requiresApproval)
        #expect(Status(serviceStatus: 3) == .disabled)
        #expect(Status(serviceStatus: 3).canChange)
        #expect(Status(serviceStatus: 9) == .unavailable)
    }

    @Test func toggleIsOnOnceRegistered() {
        #expect(Status.enabled.isOn)
        #expect(Status.requiresApproval.isOn)
        #expect(!Status.disabled.isOn)
        #expect(!Status.unavailable.isOn)
    }

    @Test func toggleDisabledOnlyWhenUnavailable() {
        #expect(Status.enabled.canChange)
        #expect(Status.disabled.canChange)
        #expect(Status.requiresApproval.canChange)
        #expect(!Status.unavailable.canChange)
    }

    @Test func noteOnlyWhenTheToggleIsNotEnough() {
        #expect(Status.enabled.note == nil)
        #expect(Status.disabled.note == nil)
        #expect(Status.requiresApproval.note?.contains("Login Items") == true)
        #expect(Status.unavailable.note != nil)
    }
}

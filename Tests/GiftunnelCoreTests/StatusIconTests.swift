import Foundation
import Testing
@testable import GiftunnelCore

@Suite struct StatusIconTests {
    private let running = TunnelState.running(host: "gw", since: Date(timeIntervalSince1970: 0))

    @Test func idleWhenNothingActive() {
        #expect(StatusIconKind.from(states: []) == .idle)
        #expect(StatusIconKind.from(states: [.stopped, .stopped]) == .idle)
    }

    @Test func runningWhenATunnelIsUp() {
        #expect(StatusIconKind.from(states: [.stopped, running]) == .running)
    }

    /// Any start or relaunch in progress shows, even next to a running tunnel.
    @Test func connectingWhileATunnelStarts() {
        #expect(StatusIconKind.from(states: [.starting(host: "gw")]) == .connecting)
        #expect(StatusIconKind.from(states: [.reconnecting(host: "gw")]) == .connecting)
        #expect(StatusIconKind.from(states: [running, .starting(host: "nas"), .stopped]) == .connecting)
        #expect(StatusIconKind.from(states: [.reconnecting(host: "gw"), .failed(reason: "x")]) == .alert)
    }

    @Test func alertHasPriority() {
        #expect(StatusIconKind.from(states: [running, .failed(reason: "x")]) == .alert)
        #expect(StatusIconKind.from(states: [.cut(reason: .networkChange), .stopped]) == .alert)
    }

    @Test func alertClearsWhenTheUserActsOnThePort() {
        let h = Harness()
        h.probe.listening = [8080]
        h.supervisor.start(Harness.frontdoor)
        #expect(StatusIconKind.from(states: [h.state()]) == .alert)
        h.supervisor.stop(port: 8080)
        #expect(StatusIconKind.from(states: [h.state()]) == .idle)
    }

    @Test func fileNames() {
        #expect(StatusIconKind.idle.fileName == "StatusIdle.svg")
        #expect(StatusIconKind.connecting.fileName == "StatusConnecting.svg")
        #expect(StatusIconKind.running.fileName == "StatusRunning.svg")
        #expect(StatusIconKind.alert.fileName == "StatusAlert.svg")
    }

    @Test func everyIconIsShipped() {
        let icons = Repo.root.appendingPathComponent("Resources/Icons")
        for kind in StatusIconKind.allCases {
            let file = icons.appendingPathComponent(kind.fileName)
            #expect(FileManager.default.fileExists(atPath: file.path), "\(file.path)")
        }
    }
}

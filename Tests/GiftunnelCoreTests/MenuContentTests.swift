import Foundation
import Testing
@testable import GiftunnelCore

@Suite struct MenuContentTests {
    private let backup = Config.Profile(name: "backup", port: 8082, candidates: [.init(host: "nas")])

    /// frontdoor without its option, so that the lines show no option symbol.
    private static let plainFrontdoor: Config.Profile = {
        var profile = Harness.frontdoor
        profile.autoRestart = false
        return profile
    }()

    private var config: Config {
        Config(profiles: [Self.plainFrontdoor, Harness.lab, Harness.cluster, backup])
    }

    private func rows(_ h: Harness, config: Config? = nil) -> [MenuProfileRow] {
        MenuContent.rows(
            config: config ?? self.config,
            state: { h.supervisor.state(of: $0) },
            profileInUse: { h.supervisor.profile(on: $0) },
            portBusy: { h.probe.listening.contains($0) },
            knownPorts: h.supervisor.knownPorts
        )
    }

    private func row(_ name: String, _ h: Harness) -> MenuProfileRow {
        rows(h).first { $0.profileName == name }!
    }

    @Test func oneLinePerProfileInConfigOrder() {
        let h = Harness(config: config)
        let r = rows(h)
        #expect(r.map(\.dot) == [.stopped, .stopped, .stopped, .stopped])
        #expect(r.map(\.profileName) == ["frontdoor", "lab", "cluster", "backup"])
        #expect(r[0].tooltip == "8080 · frontdoor — Off")
        #expect(r.allSatisfy { $0.action == .start && $0.alternateAction == nil })
    }

    @Test func connectingThenRunning() {
        let h = Harness(config: config)
        h.supervisor.start(Harness.frontdoor)
        var a = row("frontdoor", h)
        #expect(a.dot == .connecting)
        #expect(a.tooltip == "8080 · frontdoor → gw — Connecting to gw…")
        #expect(a.action == .stop)
        #expect(a.alternateAction == .restart)
        h.becomeReady()
        a = row("frontdoor", h)
        #expect(a.dot == .running)
        #expect(a.tooltip == "8080 · frontdoor → gw — Running")
        #expect(a.action == .stop)
        #expect(a.alternateAction == .restart)
    }

    @Test func otherProfileOnSamePortStaysStopped() {
        let h = Harness(config: config)
        h.supervisor.start(Harness.cluster)
        h.becomeReady()
        #expect(row("cluster", h).dot == .running)
        let a = row("frontdoor", h)
        #expect(a.dot == .stopped)
        #expect(a.action == .start)
    }

    @Test func failedAndCutShowAlert() {
        let h = Harness(config: config)
        h.probe.listening = [8080]
        h.supervisor.start(Harness.frontdoor)
        h.probe.listening = []
        h.supervisor.start(backup)
        h.becomeReady(8082)
        h.supervisor.cutAll(.networkChange)
        h.probe.listening.remove(8082)  // ssh gone: port free
        let a = row("frontdoor", h)
        #expect(a.dot == .alert)
        // The owner has gone since: a plain retry is enough.
        #expect(a.tooltip == "8080 · frontdoor — Failed: Port 8080 already in use\nClick: dismiss · ⌥ click: retry")
        #expect(a.action == .dismiss)
        #expect(a.alternateAction == .retry)
        #expect(row("cluster", h).dot == .stopped)
        let cut = row("backup", h)
        #expect(cut.dot == .cut)
        #expect(cut.dot.isAlert)
        #expect(cut.action == .dismiss)
        #expect(cut.alternateAction == .retry)
        #expect(cut.tooltip == "8082 · backup — Cut: network change\nClick: dismiss · ⌥ click: retry")
        // Something else took the port meanwhile: force start instead.
        h.probe.listening = [8082]
        #expect(row("backup", h).alternateAction == .forceStart)
        #expect(row("backup", h).tooltip == "8082 · backup — Cut: network change\nClick: dismiss · ⌥ click: force start (port in use)")
    }

    @Test func dismissClearsAlert() {
        let h = Harness(config: config)
        h.probe.listening = [8080]
        h.supervisor.start(Harness.frontdoor)
        h.supervisor.dismiss(port: 8080)
        #expect(h.state() == .stopped)
        #expect(row("frontdoor", h).dot == .stopped)
        #expect(StatusIconKind.from(states: [h.state()]) == .idle)
        #expect(h.logger.contains("alert dismissed"))
    }

    @Test func dismissIgnoresOtherStates() {
        let h = Harness(config: config)
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        h.supervisor.dismiss(port: 8081)
        #expect(h.state(8081).isActive)
        h.supervisor.dismiss(port: 9999)
    }

    @Test func profileDeletedWhileRunningStaysVisible() {
        let h = Harness(config: config)
        h.supervisor.start(backup)
        h.becomeReady(8082)
        let r = rows(h, config: Config(profiles: [Harness.frontdoor, Harness.lab]))
        #expect(r.map(\.profileName) == ["frontdoor", "lab", "backup"])
        #expect(!r[2].inConfig)
        #expect(r[2].tooltip == "8082 · backup → nas — Running")
        #expect(r[2].action == .stop)
        #expect(r[2].alternateAction == nil)
    }

    @Test func profileDeletedAndStoppedDisappears() {
        let h = Harness(config: config)
        h.supervisor.start(backup)
        h.becomeReady(8082)
        h.supervisor.stop(port: 8082)
        let r = rows(h, config: Config(profiles: [Harness.frontdoor]))
        #expect(r.map(\.profileName) == ["frontdoor"])
    }

    @Test func profileMovedToAnotherPortWhileRunning() {
        let h = Harness(config: config)
        h.supervisor.start(backup)
        h.becomeReady(8082)
        var moved = backup
        moved.port = 9090
        let r = rows(h, config: Config(profiles: [moved]))
        #expect(r.map(\.port) == [9090, 8082])
        #expect(r[0].dot == .stopped)
        #expect(r[1].dot == .running)
        #expect(!r[1].inConfig)
    }

    @Test func emptyConfigHasNoRow() {
        let h = Harness(config: Config())
        #expect(rows(h, config: Config()).isEmpty)
    }

    // MARK: Port column

    /// One unit per character, a quarter for a hair space.
    private static func measure(_ text: String) -> Double {
        text.reduce(0) { $0 + ($1 == "\u{200A}" ? 0.25 : 1) }
    }

    @Test func portsAlignedInAColumn() {
        let h = Harness(config: config)
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        let lines = MenuContent.lines(rows(h), measure: Self.measure)
        // Symbol slot = 1 (⎇ measures 1 here). Widest head: "⚪   frontdoor" (13)
        // + 6 spaces → port column at 19.
        #expect(lines[0].title == "⚪   frontdoor      8080")
        #expect(lines[1].title == "🟢   lab            8081")
        #expect(lines[1].alternateTitle == "♻️   lab            8081")
        #expect(lines[0].alternateTitle == nil)
        let widths = lines.map { Self.measure($0.title) - Self.measure(String($0.row.port)) }
        #expect(Set(widths) == [19])
    }

    @Test func alertAlternateIsForceStartWhenThePortIsBusy() {
        let h = Harness(config: config)
        h.probe.listening = [8082]
        h.supervisor.start(backup)
        let line = MenuContent.lines(rows(h), measure: Self.measure)[3]
        #expect(line.title == "🔴   backup         8082")
        #expect(line.alternateTitle == "💢   backup         8082")
    }

    @Test func alertAlternateIsRetryWhenThePortIsFree() {
        let h = Harness(config: config)
        h.supervisor.start(backup)
        h.launcher.last?.exit(255)
        let line = MenuContent.lines(rows(h), measure: Self.measure)[3]
        #expect(line.title == "🔴   backup         8082")
        #expect(line.alternateTitle == "💫   backup         8082")
    }

    /// Only alert lines look at the port: a running tunnel listens on its own port.
    @Test func runningLineIgnoresPortBusy() {
        let h = Harness(config: config)
        h.supervisor.start(backup)
        h.becomeReady(8082)
        #expect(!row("backup", h).portBusy)
        #expect(row("backup", h).alternateAction == .restart)
    }

    @Test func profileOptionsAfterTheName() {
        var frontdoor = Harness.frontdoor          // autoRestart
        frontdoor.autoConnect = true
        var lab = Harness.lab
        lab.autoRestart = true
        let config = Config(profiles: [frontdoor, lab, Harness.cluster])
        let r = rows(Harness(config: config), config: config)
        // One symbol: ⏻ includes ↻ (auto connect requires auto restart).
        #expect(r.map(\.optionSymbols) == ["⏻", "↻", ""])
        #expect(r[0].tooltip == "8080 · frontdoor — Off\n⏻ Auto restart, auto connect")
        #expect(r[1].tooltip == "8081 · lab — Off\n↻ Auto restart")
        let lines = MenuContent.lines(r, measure: Self.measure)
        #expect(lines[0].title.hasPrefix("⚪   frontdoor  ⏻ "))
        #expect(lines[1].title.hasPrefix("⚪   lab  ↻ "))
        // Ports still in one column.
        let widths = lines.map { Self.measure($0.title) - Self.measure(String($0.row.port)) }
        #expect(Set(widths).count == 1)
    }

    @Test func paddingUsesHairSpacesForTheRest() {
        #expect(MenuContent.padding(width: 4.5, space: 2, hair: 0.25) == "  " + String(repeating: "\u{200A}", count: 2))
        #expect(MenuContent.padding(width: 0, space: 2, hair: 0.25) == "")
        #expect(MenuContent.padding(width: 3, space: 2, hair: 0) == " ")
    }
}

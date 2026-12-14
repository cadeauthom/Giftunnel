import Foundation
import Testing
@testable import GiftunnelCore

/// Notifications (ARCHITECTURE §8.4): the setting, the rule, and which attempts are
/// attended.
@Suite struct NotificationTests {
    private let on = Config.Notifications(enabled: true)

    private func transition(_ from: TunnelState, _ to: TunnelState, attended: Bool = false) -> TunnelTransition {
        TunnelTransition(profile: "frontdoor", port: 8080, from: from, to: to, attended: attended)
    }

    // MARK: Rule

    @Test func unattendedOutcomesAreNotified() {
        let running = TunnelState.running(host: "gw", since: Date())
        #expect(TunnelNotice.notice(for: transition(.reconnecting(host: "gw"), running), settings: on)
                == TunnelNotice(title: "🟢 frontdoor (8080) connected", body: "Running via gw"))
        #expect(TunnelNotice.notice(for: transition(.reconnecting(host: "gw"), .failed(reason: "restart loop")), settings: on)
                == TunnelNotice(title: "🔴 frontdoor (8080) failed", body: "restart loop"))
        #expect(TunnelNotice.notice(for: transition(running, .cut(reason: .networkChange)), settings: on)
                == TunnelNotice(title: "🟠 frontdoor (8080) cut", body: "Cut: network change"))
    }

    @Test func attendedOutcomesAndOtherStatesAreNot() {
        let running = TunnelState.running(host: "gw", since: Date())
        #expect(TunnelNotice.notice(for: transition(.starting(host: "gw"), running, attended: true), settings: on) == nil)
        #expect(TunnelNotice.notice(for: transition(.starting(host: "gw"), .failed(reason: "x"), attended: true), settings: on) == nil)
        #expect(TunnelNotice.notice(for: transition(.stopped, .starting(host: "gw")), settings: on) == nil)
        #expect(TunnelNotice.notice(for: transition(running, .reconnecting(host: "gw")), settings: on) == nil)
        #expect(TunnelNotice.notice(for: transition(running, .stopped), settings: on) == nil)
    }

    @Test func settingsTurnThemOff() {
        let cut = transition(.running(host: "gw", since: Date()), .cut(reason: .userSwitch))
        let failed = transition(.starting(host: "gw"), .failed(reason: "x"))
        let connected = transition(.starting(host: "gw"), .running(host: "gw", since: Date()))
        #expect(TunnelNotice.notice(for: cut, settings: Config.Notifications()) == nil)  // off by default
        #expect(TunnelNotice.notice(for: cut, settings: Config.Notifications(enabled: true, cut: false)) == nil)
        #expect(TunnelNotice.notice(for: failed, settings: Config.Notifications(enabled: true, failed: false)) == nil)
        #expect(TunnelNotice.notice(for: connected, settings: Config.Notifications(enabled: true, connected: false)) == nil)
        #expect(TunnelNotice.notice(for: cut, settings: Config.Notifications(enabled: true, connected: false, failed: false)) != nil)
    }

    // MARK: Attended attempts (TunnelController)

    private func recording(_ h: Harness) -> () -> [TunnelTransition] {
        var seen: [TunnelTransition] = []
        h.supervisor.onTransition = { seen.append($0) }
        return { seen }
    }

    @Test func aStartAskedBySomeoneIsAttended() {
        let h = Harness()
        let seen = recording(h)
        h.supervisor.start(Harness.lab, from: .menu)
        h.becomeReady(8081)
        h.launcher.last?.exit(255)  // dies on its own, no auto restart: fails
        let transitions = seen()
        #expect(transitions.map(\.attended) == [true, true, false])
        #expect(transitions.last?.to == .failed(reason: "ssh exited (code 255)"))
    }

    @Test func autoConnectStartsAreUnattended() {
        let h = Harness()
        let seen = recording(h)
        h.supervisor.start(Harness.lab, as: .launch)
        h.becomeReady(8081)
        #expect(seen().allSatisfy { !$0.attended })
        #expect(seen().contains { if case .running = $0.to { return true } else { return false } })
    }

    @Test func aRelaunchAndACutAreUnattended() {
        let h = Harness()
        let seen = recording(h)
        h.supervisor.start(Harness.frontdoor, from: .term)
        h.becomeReady()
        h.sshDies()
        h.scheduler.advance(2)
        h.becomeReady()
        let relaunched = seen().last
        #expect(relaunched.map { !$0.attended } == true)
        if case .running = relaunched?.to {} else { Issue.record("running again expected") }
        // A cut is never attended; a new start by someone is attended again.
        h.supervisor.cutAll(.userSwitch)
        #expect(seen().last?.to == .cut(reason: .userSwitch))
        #expect(seen().last?.attended == false)
        h.supervisor.start(Harness.frontdoor, as: .retry, from: .menu)
        #expect(seen().last?.attended == true)
    }

    @Test func aLostNetworkIsNotifiedAsACutOrAFailure() {
        let h = Harness()
        let seen = recording(h)
        h.supervisor.start(Harness.frontdoor, from: .menu)
        h.becomeReady()
        h.supervisor.start(Harness.lab, from: .menu)
        h.becomeReady(8081)
        h.supervisor.suspend(.noNetwork)
        h.sshDies(port: 8081)  // the last launched: lab
        h.sshDies()
        let notices = seen().compactMap { TunnelNotice.notice(for: $0, settings: on) }
        #expect(notices.map(\.title) == ["🔴 lab (8081) failed", "🟠 frontdoor (8080) cut"])
        #expect(notices.last?.body == "Cut: network lost")
    }

    // MARK: Setting

    @Test func settingIsReadWrittenAndChecked() throws {
        let json = #"{"version":1,"notifications":{"enabled":true,"cut":false}}"#
        let config = try Config.parse(Data(json.utf8), as: .general, homeDirectory: "/Users/test")
        #expect(config.notifications == Config.Notifications(enabled: true, cut: false))
        let written = String(decoding: try config.encoded(as: .general), as: UTF8.self)
        #expect(written.contains(#""enabled" : true"#) && written.contains(#""cut" : false"#))
        #expect(!written.contains("connected"))  // defaults are not written
        #expect(!String(decoding: try Config().encoded(as: .general), as: UTF8.self).contains("notifications"))
        #expect(throws: ConfigError.self) {
            try Config.parse(Data(#"{"version":1,"notifications":{"sound":true}}"#.utf8), as: .general, homeDirectory: "/Users/test")
        }
        #expect(throws: ConfigError.self) {
            try Config.parse(Data(#"{"version":1,"profiles":[],"notifications":{}}"#.utf8), as: .profiles, homeDirectory: "/Users/test")
        }
        var c = Config()
        _ = try GeneralSettings.set("notifications.enabled", "on", in: &c)
        #expect(c.notifications.enabled)
        #expect(ConfigDiff.lines(from: Config(), to: c) == ["~ notifications.enabled: false → true"])
    }
}

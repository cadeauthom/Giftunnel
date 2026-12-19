import Foundation
import Testing
@testable import GiftunnelCore

/// `giftunnel diff`: every pending change is listed, in a stable order (user
/// 2026-12-05: bugs of the audit fixed).
@Suite struct ConfigDiffSectionsTests {
    private let router = Config.Network.router("00:00:5e:00:53:01")

    @Test func networksAreListed() {
        let before = Config(networks: ["home": router, "old": .wifi("Old Wi-Fi")])
        var after = before
        after.networks["old"] = nil
        after.networks["cafe"] = .wifi("Cafe Wi-Fi")
        after.networks["home"] = .router("00:00:5e:00:53:02")
        #expect(ConfigDiff.lines(from: before, to: after) == [
            "new          network cafe = Wi-Fi \"Cafe Wi-Fi\", any router",
            "edited       network home = router 00:00:5e:00:53:02  (in use: router 00:00:5e:00:53:01)",
            "deleted      network old",
        ])
    }

    @Test func shortcutIsListed() {
        let before = Config(toggleAutoConnectShortcut: "ctrl+opt+cmd+g")
        var after = before
        after.toggleAutoConnectShortcut = nil
        #expect(ConfigDiff.lines(from: before, to: after) == ["~ toggleAutoConnectShortcut: ctrl+opt+cmd+g → none"])
        #expect(ConfigDiff.lines(from: after, to: before) == ["~ toggleAutoConnectShortcut: none → ctrl+opt+cmd+g"])
    }

    /// An optional is written as its value or `none`, never `Optional(15)`.
    @Test func optionalsAreUnwrapped() {
        var before = Config()
        before.cutOn.sleepLongerThanMinutes = 15
        var after = before
        after.cutOn.sleepLongerThanMinutes = nil
        #expect(ConfigDiff.lines(from: before, to: after) == ["~ cutOn.sleepLongerThanMinutes: 15 → none"])
        #expect(ConfigDiff.lines(from: after, to: before) == ["~ cutOn.sleepLongerThanMinutes: none → 15"])
    }

    /// Fields of a section in declaration order, whatever the dictionary order.
    @Test func sectionFieldsInDeclarationOrder() {
        let before = Config()
        var after = before
        after.defaults.maxRestarts += 1
        after.defaults.sshPath = "/opt/ssh"
        after.logs.maxLines = 3_000
        let lines = ConfigDiff.lines(from: before, to: after)
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("~ defaults.sshPath: "))
        #expect(lines[1].hasPrefix("~ defaults.maxRestarts: "))
        #expect(lines[2] == "~ logs.maxLines: 2000 → 3000")
    }

    @Test func noChangeNoLine() {
        let c = Config(toggleAutoConnectShortcut: "ctrl+opt+cmd+g", networks: ["home": router])
        #expect(ConfigDiff.lines(from: c, to: c).isEmpty)
    }
}

/// Free names for Duplicate and for an import under another name.
@Suite struct ProfileNameTests {
    private func config(_ names: String...) -> Config {
        Config(profiles: names.map { Config.Profile(name: $0, port: 8080, candidates: []) })
    }

    @Test func duplicateNamesAreFree() {
        #expect(config("lab").duplicateName(of: "lab") == "lab-copy")
        #expect(config("lab", "lab-copy").duplicateName(of: "lab") == "lab-copy-2")
        #expect(config("lab", "lab-copy", "lab-copy-2").duplicateName(of: "lab") == "lab-copy-3")
        // An unnamed profile: `-copy` would start with "-" (invalid).
        #expect(config("").duplicateName(of: "") == "copy")
        #expect(config("", "copy").duplicateName(of: "") == "copy-2")
        #expect(ConfigValidation.validateProfileName(config("").duplicateName(of: "")).isEmpty)
    }

    @Test func freeProfileName() {
        #expect(config("lab").freeProfileName("other") == "other")
        #expect(config("lab").freeProfileName("lab") == "lab-2")
        #expect(config("lab", "lab-2").freeProfileName("lab") == "lab-3")
    }
}

/// Command line answers fixed after the tests of 2026-12-02.
@Suite struct CommandOutputFixTests {
    @Test func emptyStatusNamesARealSyntax() {
        #expect(ControlOutput.lines([]) == ["no profile (giftunnel new --name <profile>, or the Settings window)"])
        #expect(ControlArguments.parse(["new", "--name", "lab"]) != .usage(""))
    }

    /// "Connecting to gw…" already names the host: no "via gw" after it.
    @Test func connectingLineNamesTheHostOnce() {
        let connecting = MenuProfileRow(profileName: "lab", port: 8080, state: .starting(host: "gw"), inConfig: true)
        let line = ControlOutput.lines([connecting])[0]
        #expect(line.hasSuffix("Connecting to gw…"))
        let running = MenuProfileRow(profileName: "lab", port: 8080, state: .running(host: "gw", since: Date()),
                                     inConfig: true)
        #expect(ControlOutput.lines([running])[0].hasSuffix("Running via gw"))
        let reconnecting = MenuProfileRow(profileName: "lab", port: 8080, state: .reconnecting(host: "gw"),
                                          inConfig: true)
        #expect(ControlOutput.lines([reconnecting])[0].hasSuffix("Reconnecting… via gw"))
    }

    /// Network names may hold any character: columns padded by characters.
    @Test func networksAlignNonASCIINames() {
        let c = Config(networks: ["café ☕️": .router("00:00:5e:00:53:01"), "ab": .router("00:00:5e:00:53:02")])
        let report = NetworksReport(config: c, wifi: .unknown("Wi-Fi off"), gateway: nil, link: nil, known: [])
        let rows = report.lines.filter { $0.hasPrefix("  [Router] ") && $0.contains("00:00:5e") }
        #expect(rows.count == 2)
        let columns = rows.map { $0.distance(from: $0.startIndex, to: $0.range(of: "00:00:5e")!.lowerBound) }
        #expect(columns[0] == columns[1])
    }

    @Test func useCurrentOnTheCurrentRouterSaysNothingChanged() throws {
        var c = Config(networks: ["home": .router("00:00:5e:00:53:01")])
        let current = CurrentNetwork(gatewayMac: { "00:00:5E:00:53:01" })
        let answer = try ProfileEdit.network(.useCurrent("home", anyRouter: false)).apply(to: &c, current: current)
        #expect(answer == "networks: home is already the current router (00:00:5e:00:53:01): nothing changed")
        #expect(c.networks["home"] == .router("00:00:5e:00:53:01"))
    }
}

/// A switch on a port logs the profile switched out before the new one's start.
@Suite struct SwitchLogTests {
    @Test func switchedOutProfileIsLogged() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.probe.listening.remove(8080)
        h.supervisor.start(Harness.cluster, from: .term)
        let entries = h.logger.entries.map { ($0.tag, $0.message) }
        let stop = entries.firstIndex { $0.1 == "stop: cluster starts on this port" }
        let start = entries.lastIndex { $0.1 == "start requested" }
        #expect(stop != nil && start != nil && stop! < start!)
        #expect(entries[stop!].0 == .profile(name: "frontdoor", port: 8080))
        #expect(entries[start!].0 == .profile(name: "cluster", port: 8080))
    }

    @Test func noSwitchLineForTheSameProfileOrWhenStopped() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.start(Harness.frontdoor)  // a restart of the same profile
        h.supervisor.stop(port: 8080)
        h.supervisor.start(Harness.cluster)    // nothing running any more
        #expect(!h.logger.contains("starts on this port"))
    }
}

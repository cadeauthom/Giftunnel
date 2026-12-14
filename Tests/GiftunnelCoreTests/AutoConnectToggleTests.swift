import Foundation
import Testing
@testable import GiftunnelCore

/// The shortcut format of `toggleAutoConnectShortcut` (D36).
@Suite struct ShortcutTests {
    @Test func parsesAndFormats() throws {
        let s = try #require(Shortcut("ctrl+opt+cmd+g"))
        #expect(s.modifiers == [.control, .option, .command])
        #expect(s.key == "g")
        #expect(s.spec == "ctrl+opt+cmd+g")
        #expect(s.display == "⌃⌥⌘G")
        #expect(Shortcut("cmd+f12")?.display == "⌘F12")
        #expect(Shortcut("ctrl+space")?.display == "⌃Space")
        #expect(Shortcut("shift+cmd+0")?.display == "⇧⌘0")
    }

    @Test func refusesBadSpecs() {
        for spec in ["g", "shift+g", "cmd+ctrl+g", "ctrl+ctrl+g", "Ctrl+g", "ctrl+", "ctrl+f13", "ctrl+é", "", "ctrl+opt+cmd"] {
            #expect(Shortcut(spec) == nil, "\(spec)")
        }
    }

    @Test func carbonCodes() throws {
        let s = try #require(Shortcut("ctrl+opt+cmd+g"))
        #expect(s.keyCode == 0x05)
        #expect(s.carbonModifiers == 0x1900)
        #expect(Shortcut(keyCode: 0x05, carbonModifiers: 0x1900) == s)
        #expect(Shortcut(keyCode: 0x14, carbonModifiers: 0x300)?.spec == "shift+cmd+3")
        #expect(Shortcut(keyCode: 0x7F, carbonModifiers: 0x100) == nil)          // not a shortcut key
        #expect(Shortcut(keyCode: 0x05, carbonModifiers: 0x200)?.isUsable == false)  // ⇧ alone
    }

    /// `CopySymbolicHotKeys` entries: enabled ones on the same keys; other bits ignored.
    @Test func macOSShortcutsAreDetected() throws {
        let screenshot = try #require(Shortcut("shift+cmd+3"))
        #expect(screenshot.isTaken(bySystem: [(keyCode: 0x14, modifiers: 0x300, enabled: true)]))
        #expect(screenshot.isTaken(bySystem: [(keyCode: 0x14, modifiers: 0x20300, enabled: true)]))  // + fn bit
        #expect(!screenshot.isTaken(bySystem: [(keyCode: 0x14, modifiers: 0x300, enabled: false)]))
        #expect(!screenshot.isTaken(bySystem: [(keyCode: 0x14, modifiers: 0x100, enabled: true)]))
        #expect(try #require(Shortcut("ctrl+opt+cmd+g")).isTaken(bySystem: []) == false)
    }

    @Test func storedInConfigJson() throws {
        var config = Config()
        config.toggleAutoConnectShortcut = "ctrl+opt+cmd+g"
        let text = String(decoding: try config.encoded(as: .general), as: UTF8.self)
        #expect(text.contains(#""toggleAutoConnectShortcut" : "ctrl+opt+cmd+g""#))
        #expect(try Config.parse(Data(text.utf8), as: .general).toggleAutoConnectShortcut == "ctrl+opt+cmd+g")
        #expect(!String(decoding: try Config().encoded(as: .general), as: UTF8.self).contains("toggleAutoConnectShortcut"))
        // Not in profiles.json.
        let wrongFile = #"{"version":1,"toggleAutoConnectShortcut":"ctrl+opt+cmd+g","profiles":[]}"#
        #expect(throws: ConfigError.self) { try Config.parse(Data(wrongFile.utf8), as: .profiles) }
        // Null = none.
        #expect(try Config.parse(Data(#"{"version":1,"toggleAutoConnectShortcut":null}"#.utf8), as: .general)
            .toggleAutoConnectShortcut == nil)
    }
}

/// Start all ⏻ / Stop all ⏻ (D36).
@Suite struct AutoConnectToggleTests {
    private static func auto(_ name: String, _ port: Int) -> Config.Profile {
        Config.Profile(name: name, port: port, autoRestart: true, autoConnect: true, interactive: false,
                       candidates: [.init(host: name)])
    }
    private let config = Config(profiles: [auto("a", 8080), Config.Profile(name: "b", port: 8081, candidates: [.init(host: "b")]),
                                           auto("c", 8082)])

    @Test func noAutoConnectProfileDisablesIt() {
        #expect(AutoConnectToggle.plan(Config(profiles: [config.profiles[1]])) { _ in true } == .none)
    }

    @Test func oneNotActiveStartsTheOnesNotActive() {
        #expect(AutoConnectToggle.plan(config) { $0.name == "a" } == .start(["c"]))
        #expect(AutoConnectToggle.plan(config) { _ in false } == .start(["a", "c"]))
        #expect(AutoConnectToggle.title(.start(["c"])) == "Start all ⏻")
    }

    @Test func allActiveStopsThemAll() {
        #expect(AutoConnectToggle.plan(config) { $0.autoConnect } == .stop(["a", "c"]))
        #expect(AutoConnectToggle.title(.stop(["a"])) == "Stop all ⏻")
    }

    /// `giftunnel auto on|off`: the command line says which way (user 2026-11-30).
    @Test func explicitOnAndOff() {
        #expect(AutoConnectToggle.plan(config, on: true) { $0.name == "a" } == .start(["c"]))
        #expect(AutoConnectToggle.plan(config, on: true) { $0.autoConnect } == .start([]))   // already on
        #expect(AutoConnectToggle.plan(config, on: false) { _ in false } == .stop(["a", "c"])) // remembered
        #expect(AutoConnectToggle.plan(config, on: false) { $0.name == "a" } == .stop(["a", "c"]))
        #expect(AutoConnectToggle.plan(Config(profiles: [config.profiles[1]]), on: true) { _ in true } == .none)
    }

    /// Several on one port: the port is on when one of them is active; else one starts,
    /// the last started by hand there or the first (§6.5).
    @Test func oneStartPerPort() {
        let shared = Config(profiles: [Self.auto("a", 8080), Self.auto("a2", 8080), Self.auto("c", 8082)])
        #expect(AutoConnectToggle.plan(shared) { _ in false } == .start(["a", "c"]))
        #expect(AutoConnectToggle.plan(shared, last: [8080: "a2"]) { _ in false } == .start(["a2", "c"]))
        #expect(AutoConnectToggle.plan(shared, last: [8080: "gone"]) { _ in false } == .start(["a", "c"]))
        #expect(AutoConnectToggle.plan(shared) { $0.name == "a2" } == .start(["c"]))
        #expect(AutoConnectToggle.plan(shared) { $0.name != "a" } == .stop(["a", "a2", "c"]))
    }

    /// Alerts and another profile on the port count as not active.
    @Test func activeMeansThisProfileStartingOrRunning() {
        let lab = Self.auto("lab", 8081)
        let h = Harness(config: Config(profiles: [Harness.frontdoor, Harness.cluster, lab]))
        #expect(!h.supervisor.isActive(lab))
        h.supervisor.start(lab)
        #expect(h.supervisor.isActive(lab))                   // starting
        h.supervisor.start(Harness.cluster)                   // 8080: cluster, not frontdoor
        #expect(!h.supervisor.isActive(Harness.frontdoor))
        h.launcher.last?.exit(255)                            // cluster fails
        #expect(!h.supervisor.isActive(Harness.cluster))
    }
}

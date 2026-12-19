import Foundation
import Testing
@testable import GiftunnelCore

/// Config.json part / profiles.json part of a config (D34).
@Suite struct ConfigPartsTests {
    private let general: Config = {
        var c = Config()
        c.defaults.maxRestarts = 9
        c.logs.maxLines = 300
        c.cutOn.screenLock = true
        c.toggleAutoConnectShortcut = "ctrl+opt+cmd+g"
        return c
    }()
    private let profiles = Config(
        profiles: [Config.Profile(name: "frontdoor", port: 8080, candidates: [.init(host: "gw")])],
        networks: ["home": Config.Network(gatewayMac: "00:11:22:33:44:55")]
    )

    @Test func takeGeneralPartLeavesTheProfiles() {
        var c = profiles
        c.takeGeneralPart(of: general)
        #expect(c.defaults == general.defaults)
        #expect(c.logs == general.logs)
        #expect(c.cutOn == general.cutOn)
        #expect(c.toggleAutoConnectShortcut == general.toggleAutoConnectShortcut)
        #expect(c.profiles == profiles.profiles)
        #expect(c.networks == profiles.networks)
    }

    @Test func takeProfilesPartLeavesTheGeneralSettings() {
        var c = general
        c.takeProfilesPart(of: profiles)
        #expect(c.profiles == profiles.profiles)
        #expect(c.networks == profiles.networks)
        #expect(!c.generalPartDiffers(from: general))
    }

    @Test func generalPartDiffersOnEachGeneralSettingOnly() {
        #expect(!general.generalPartDiffers(from: general))
        #expect(!Config().generalPartDiffers(from: profiles))
        var c = general
        c.defaults.sshPath = "/opt/ssh"
        #expect(c.generalPartDiffers(from: general))
        c = general
        c.logs.directory = "/tmp/x"
        #expect(c.generalPartDiffers(from: general))
        c = general
        c.cutOn.sleepLongerThanMinutes = nil
        #expect(c.generalPartDiffers(from: general))
        c = general
        c.toggleAutoConnectShortcut = nil
        #expect(c.generalPartDiffers(from: general))
    }
}

@Suite struct ProfilePortsTests {
    @Test func configProfilesThenDraftOnlyOnes() {
        let config = Config(profiles: [Config.Profile(name: "frontdoor", port: 8080, candidates: [])])
        var draft = config
        draft.profiles[0].port = 9000
        draft.profiles.append(Config.Profile(name: "lab", port: 8081, candidates: []))
        let lines = ControlOutput.profilePorts(config: config, draft: draft)
        #expect(lines == ["frontdoor\t8080", "lab\t8081"])
        let parsed = ControlOutput.parseProfilePorts(lines)
        #expect(parsed.map(\.name) == ["frontdoor", "lab"])
        #expect(parsed.map(\.port) == [8080, 8081])
    }

    @Test func badLinesAreSkipped() {
        let parsed = ControlOutput.parseProfilePorts(
            ["a\t1", "no tab", "b\tx", "c\t2\t3", "\t4", "name with spaces\t5", ""])
        #expect(parsed.map(\.name) == ["a", "", "name with spaces"])
        #expect(parsed.map(\.port) == [1, 4, 5])
    }
}

/// `status --json`: key names are part of the command line interface.
@Suite struct StatusJSONTests {
    @Test func keysAndValues() throws {
        let row = MenuProfileRow(profileName: "frontdoor", port: 8080,
                                 state: .running(host: "gw", since: Date(timeIntervalSince1970: 0)),
                                 inConfig: true, usesFallback: true, autoRestart: true, autoConnect: false)
        let text = ControlOutput.json(ControlOutput.status(row)).joined(separator: "\n")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["name", "port", "state", "detail", "host", "fallback",
                                     "autoRestart", "autoConnect", "inConfig"])
        #expect(object["name"] as? String == "frontdoor")
        #expect(object["port"] as? Int == 8080)
        #expect(object["state"] as? String == "running")
        #expect(object["host"] as? String == "gw")
        #expect(object["fallback"] as? Bool == true)
        #expect(object["autoRestart"] as? Bool == true)
        #expect(object["autoConnect"] as? Bool == false)
        #expect(object["inConfig"] as? Bool == true)
    }

    @Test func stoppedHasNoHost() throws {
        let row = MenuProfileRow(profileName: "lab", port: 8081, state: .stopped, inConfig: false)
        let text = ControlOutput.json([ControlOutput.status(row)]).joined(separator: "\n")
        let array = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(array.count == 1)
        #expect(array[0]["host"] == nil)
        #expect(array[0]["state"] as? String == "off")
        #expect(array[0]["detail"] as? String == "Off")
        #expect(array[0]["inConfig"] as? Bool == false)
    }
}

/// The stop marks of state.json (§6.5), written only on change.
@Suite struct StateStoreStoppedTests {
    private func tempStore() -> StateStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-st-\(UUID().uuidString)")
        return StateStore(fileURL: folder.appendingPathComponent("state.json"))
    }

    private func fileExists(_ store: StateStore) -> Bool {
        FileManager.default.fileExists(atPath: store.fileURL.path)
    }

    @Test func setStoppedSortsAndWritesOnlyOnChange() throws {
        let store = tempStore()
        try store.setStopped("lab", true)
        try store.setStopped("frontdoor", true)
        #expect(store.state.stoppedProfiles == ["frontdoor", "lab"])
        let next = StateStore(fileURL: store.fileURL)
        #expect(next.load() == .loaded)
        #expect(next.state.stoppedProfiles == ["frontdoor", "lab"])

        // No change: the file is not written again.
        try FileManager.default.removeItem(at: store.fileURL)
        try store.setStopped("lab", true)
        try store.setStopped("other", false)
        #expect(!fileExists(store))

        try store.setStopped("lab", false)
        #expect(store.state.stoppedProfiles == ["frontdoor"])
        #expect(fileExists(store))
    }

    @Test func pruneKeepsOnlyProfilesStillThere() throws {
        let store = tempStore()
        try store.setStopped("frontdoor", true)
        try store.setStopped("lab", true)
        try store.setLastAutoConnect("frontdoor", port: 8080)
        try store.setLastAutoConnect("lab", port: 8081)

        try FileManager.default.removeItem(at: store.fileURL)
        try store.pruneStopped(keeping: ["frontdoor", "lab", "new"])
        #expect(!fileExists(store))

        try store.pruneStopped(keeping: ["lab"])
        #expect(store.state.stoppedProfiles == ["lab"])
        #expect(store.state.lastAutoConnect == ["8081": "lab"])
        let next = StateStore(fileURL: store.fileURL)
        #expect(next.load() == .loaded)
        #expect(next.state.stoppedProfiles == ["lab"])
        #expect(next.state.lastAutoConnect == ["8081": "lab"])
    }
}

/// The JSON schemas name exactly the keys the decoder accepts (F-X10).
@Suite struct SchemaKeysTests {
    private func schema(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Repo.root.appendingPathComponent("docs/\(name)"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func properties(_ object: Any?) -> Set<String> {
        Set(((object as? [String: Any])?["properties"] as? [String: Any])?.keys.map { $0 } ?? [])
    }

    private func keys<K: CodingKey & CaseIterable>(_ type: K.Type) -> Set<String> {
        Set(K.allCases.map(\.stringValue))
    }

    /// The `$id` of each schema and the `$schema` of the valid examples are the URL the
    /// app writes in a file it creates.
    @Test func schemaLocations() throws {
        for file in ConfigFile.allCases {
            let name = file == .general ? "config.schema.json" : "profiles.schema.json"
            #expect(try schema(name)["$id"] as? String == file.schemaURL)
        }
        for example in ["config.json", "profiles-full.json", "profiles-minimal.json", "profiles-shared-port.json"] {
            let file: ConfigFile = example == "config.json" ? .general : .profiles
            #expect(Config.schema(in: try Repo.example(example)) == file.schemaURL)
        }
        #expect(ConfigFile.general.schemaURL.hasPrefix("https://raw.githubusercontent.com/cadeauthom/Giftunnel/main/"))
    }

    @Test func configSchema() throws {
        let root = try schema("config.schema.json")
        let props = root["properties"] as? [String: Any]
        let general: Set<String> = ["version", "defaults", "logs", "cutOn", "notifications", "toggleAutoConnectShortcut"]
        #expect(properties(root) == general.union(["$schema"]))
        #expect(general.isSubset(of: keys(Config.CodingKeys.self)))
        #expect(properties(props?["defaults"]) == keys(Config.Defaults.CodingKeys.self))
        #expect(properties(props?["logs"]) == keys(Config.Logs.CodingKeys.self))
        #expect(properties(props?["cutOn"]) == keys(Config.CutOn.CodingKeys.self))
        #expect(properties(props?["notifications"]) == keys(Config.Notifications.CodingKeys.self))
    }

    @Test func profilesSchema() throws {
        let root = try schema("profiles.schema.json")
        let defs = root["$defs"] as? [String: Any]
        let part: Set<String> = ["version", "profiles", "networks"]
        #expect(properties(root) == part.union(["$schema"]))
        #expect(keys(Config.CodingKeys.self) == part.union(["defaults", "logs", "cutOn", "notifications", "toggleAutoConnectShortcut"]))
        #expect(properties(defs?["profile"]) == keys(Config.Profile.CodingKeys.self))
        #expect(properties(defs?["candidate"]) == keys(Config.Candidate.CodingKeys.self))
        #expect(properties(defs?["network"]) == keys(Config.Network.CodingKeys.self))
    }
}

/// Rules shared by the Settings window and the command line (F-D1, F-D2, F-D4, F-D7).
@Suite struct SharedRulesTests {
    @Test func autoConnectNeedsAutoRestartAndNoInteractive() {
        var p = Config.Profile(name: "frontdoor", port: 8080, candidates: [])
        p.autoRestart = true
        p.autoConnect = true
        p.setAutoRestart(true)
        #expect(p.autoConnect)
        p.setInteractive(false)
        #expect(p.autoConnect)
        p.setInteractive(true)
        #expect(p.interactive && !p.autoConnect)
        p.setInteractive(false)
        p.autoConnect = true
        p.setAutoRestart(false)
        #expect(!p.autoRestart && !p.autoConnect)
    }

    @Test func commandLineFollowsTheSameRule() throws {
        var p = Config.Profile(name: "frontdoor", port: 8080, candidates: [.init(host: "gw")])
        p.autoRestart = true
        p.autoConnect = true
        let config = Config(profiles: [p])
        var off = config
        _ = try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(autoRestart: false)).apply(to: &off)
        #expect(!off.profiles[0].autoConnect)
        var interactive = config
        _ = try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(interactive: true)).apply(to: &interactive)
        #expect(!interactive.profiles[0].autoConnect)
    }

    @Test func ssidProblem() {
        #expect(ConfigValidation.ssidProblem("Some Wi-Fi") == nil)
        #expect(ConfigValidation.ssidProblem(String(repeating: "a", count: 32)) == nil)
        #expect(ConfigValidation.ssidProblem("") == "Wi-Fi name must not be empty")
        let long = String(repeating: "é", count: 17)  // 34 bytes
        #expect(ConfigValidation.ssidProblem(long) == "Wi-Fi name \"\(long)\" is longer than 32 bytes")
    }

    @Test func issuesOfOneProfile() {
        let issues = [
            ConfigIssue(path: "profiles[1] › port", kind: .unknownKey),
            ConfigIssue(path: "profiles[10] › name", kind: .unknownKey),
            ConfigIssue(path: "profiles[1] \"lab\"", kind: .unknownKey),
            ConfigIssue(path: "networks › home", kind: .unknownKey),
        ]
        #expect(issues.ofProfile(at: 1).map(\.path) == ["profiles[1] › port", "profiles[1] \"lab\""])
        #expect(issues.ofProfile(at: 0).isEmpty)
    }

    @Test func unknownProfileResponse() {
        let response = ControlResponse.unknownProfile("lab")
        #expect(response.exitCode == ControlExit.usage)
        #expect(response.errors == ["unknown profile \"lab\""])
    }
}

/// Import: the refused name is typed, not guessed (F-D10).
@Suite struct ImportNameProblemTests {
    private let json = #"{"name": "frontdoor", "port": 8080, "candidates": [{"host": "gw"}]}"#

    private func problem(_ edit: ProfileEdit, in config: Config) -> ProfileEditError.NameProblem? {
        var config = config
        do {
            _ = try edit.apply(to: &config)
            return nil
        } catch let error as ProfileEditError {
            return error.name
        } catch {
            return nil
        }
    }

    @Test func takenInvalidOrOther() {
        let config = Config(profiles: [Config.Profile(name: "frontdoor", port: 8080, candidates: [])])
        #expect(problem(.importProfile(json: json, rename: nil), in: config) == .taken("frontdoor"))
        #expect(problem(.importProfile(json: json, rename: "frontdoor"), in: config) == .taken("frontdoor"))
        #expect(problem(.importProfile(json: json, rename: "-bad"), in: config) == .invalid("-bad"))
        #expect(problem(.importProfile(json: "{", rename: nil), in: config) == nil)
        #expect(problem(.importProfile(json: json, rename: "lab"), in: config) == nil)
        #expect(problem(.new(ProfileChanges(rename: "frontdoor")), in: config) == .taken("frontdoor"))
    }
}

@Suite struct StateFileModeTests {
    @Test func stateFileIsOwnerOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-mode-\(UUID().uuidString)")
        let store = StateStore(fileURL: folder.appendingPathComponent("state.json"))
        try store.setStopped("frontdoor", true)
        let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }
}

@Suite struct VersionTests {
    @Test func versionPrintsTheAppVersion() {
        #expect(ControlArguments.parse(["--version"]) == .local(.version))
        guard case .usage = ControlArguments.parse(["--version", "x"]) else { Issue.record("extra argument"); return }
        var out: [String] = []
        var env = CommandLineTool.Environment(
            out: { out.append($0) }, err: { _ in }, readFile: { _ in "" }, readStdin: { "" },
            socketPath: "/nonexistent", configDirectory: URL(fileURLWithPath: "/nonexistent"),
            launchApp: { false }, launchTimeout: 0)
        env.version = "1.2.3"
        #expect(CommandLineTool.run(["--version"], env) == ControlExit.ok)
        #expect(out == ["giftunnel 1.2.3"])
    }
}

/// One set of limits: validation, Settings fields and schemas (Q7).
@Suite struct LimitsTests {
    @Test func validationUsesTheLimits() {
        var c = Config()
        c.defaults.serverAliveInterval = 1000
        c.defaults.serverAliveCountMax = 100
        c.defaults.restartDelaySeconds = 0
        c.logs.maxLines = 1_000_000
        c.cutOn.sleepLongerThanMinutes = 10_000
        let issues = ConfigValidation.validate(c).map { "\($0.path): \($0.message)" }
        #expect(issues.contains("defaults › serverAliveInterval: 1000 is out of range (1–999)"))
        #expect(issues.contains("defaults › serverAliveCountMax: 100 is out of range (1–99)"))
        #expect(issues.contains("logs › maxLines: 1000000 is out of range (100–999999)"))
        #expect(issues.contains("cutOn › sleepLongerThanMinutes: 10000 is out of range (0–9999)"))
        #expect(!issues.contains { $0.hasPrefix("defaults › restartDelaySeconds") })
        c = Config()
        c.defaults.connectTimeoutSeconds = 999
        c.logs.maxLines = 100
        c.cutOn.sleepLongerThanMinutes = 0
        #expect(ConfigValidation.validate(c).isEmpty)
    }

    @Test func schemasHaveTheSameBounds() throws {
        func bounds(_ object: Any?) -> ClosedRange<Int>? {
            guard let o = object as? [String: Any], let lo = o["minimum"] as? Int, let hi = o["maximum"] as? Int
            else { return nil }
            return lo...hi
        }
        let config = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: Repo.root.appendingPathComponent("docs/config.schema.json"))) as? [String: Any])
        let props = try #require(config["properties"] as? [String: Any])
        func sub(_ key: String) -> [String: Any] {
            ((props[key] as? [String: Any])?["properties"] as? [String: Any]) ?? [:]
        }
        typealias L = Config.Limits
        let d = sub("defaults")
        #expect(bounds(d["serverAliveInterval"]) == L.seconds)
        #expect(bounds(d["serverAliveCountMax"]) == L.serverAliveCountMax)
        #expect(bounds(d["connectTimeoutSeconds"]) == L.seconds)
        #expect(bounds(d["restartDelaySeconds"]) == L.restartDelaySeconds)
        #expect(bounds(d["maxRestarts"]) == L.maxRestarts)
        #expect(bounds(d["restartWindowMinutes"]) == L.restartWindowMinutes)
        #expect(bounds(d["stopGraceSeconds"]) == L.seconds)
        #expect(bounds(sub("logs")["maxLines"]) == L.logLines)
        #expect(bounds(sub("cutOn")["sleepLongerThanMinutes"]) == L.sleepMinutes)

        let profiles = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: Repo.root.appendingPathComponent("docs/profiles.schema.json"))) as? [String: Any])
        let defs = try #require(profiles["$defs"] as? [String: Any])
        func defProps(_ key: String) -> [String: Any] {
            ((defs[key] as? [String: Any])?["properties"] as? [String: Any]) ?? [:]
        }
        #expect(bounds(defProps("candidate")["connectTimeoutSeconds"]) == L.seconds)
        #expect(bounds(defProps("profile")["port"]) == Config.Profile.allowedPorts)
    }
}

/// Messages name the window's label and the JSON key (Q6).
@Suite struct ValidationWordingTests {
    @Test func labelsAndKeys() {
        var p = Config.Profile(name: "frontdoor", port: 8080, candidates: [])
        p.autoConnect = true
        p.interactive = true
        let messages = ConfigValidation.validate(Config(profiles: [p])).map(\.message)
        #expect(messages.contains("⏻ Auto connect (autoConnect) needs ↻ Auto restart (autoRestart)"))
        #expect(messages.contains("⏻ Auto connect (autoConnect) needs Interactive off (interactive false)"))
        #expect(messages.contains("at least one host is required (candidates)"))
        let networks = ["cafe": Config.Network(gatewayMac: "*"), "home": Config.Network(gatewayMac: "00:11:22:33:44:55", ssid: "X")]
        let netMessages = ConfigValidation.validate(Config(networks: networks)).map(\.message)
        #expect(netMessages.contains("a Wi-Fi, any router (gatewayMac \"*\") needs its Wi-Fi name (ssid)"))
        #expect(netMessages.contains("a Wi-Fi name (ssid) only goes with any router (gatewayMac \"*\")"))
    }
}

/// One command table for the parser, the help and the completions (Q3, F-D9).
@Suite struct CommandTableTests {
    @Test func everyCommandIsKnownToTheParser() {
        for name in CommandTable.names {
            if case .usage(let message) = ControlArguments.parse([name]), message.contains("unknown command") {
                Issue.record("\(name) is in the table, not in the parser")
            }
        }
        #expect(Set(CommandTable.names).count == CommandTable.names.count)
    }

    @Test func helpFitsIn80Columns() {
        for line in CommandTable.help.split(separator: "\n", omittingEmptySubsequences: false) {
            #expect(line.count <= 80, "\(line)")
        }
        for name in CommandTable.names {
            for line in (CommandTable.help(name) ?? "").split(separator: "\n") {
                #expect(line.count <= 80, "\(name): \(line)")
            }
        }
        for spec in CommandTable.commands {
            for form in spec.forms { #expect(CommandTable.help.contains(form.usage.split(separator: " ")[0])) }
        }
    }

    @Test func perCommandHelp() {
        #expect(ControlArguments.parse(["help", "save"]) == .local(.help("save")))
        #expect(ControlArguments.parse(["save", "--help"]) == .local(.help("save")))
        #expect(ControlArguments.parse(["networks", "-h"]) == .local(.help("networks")))
        #expect(ControlArguments.parse(["help", "nope"]) == .usage("giftunnel help: unknown command \"nope\" (giftunnel help)"))
        let save = CommandTable.help("save") ?? ""
        #expect(save.hasPrefix("giftunnel save — write the pending changes"))
        #expect(save.contains("  save [--overwrite]") && save.hasSuffix("Options: --overwrite --network"))
        #expect(CommandTable.help("nope") == nil)
    }

    @Test func usageLines() {
        #expect(CommandTable.usage("save") == """
            usage: giftunnel save [--overwrite]
                   giftunnel save <profile>… [--network <network>]…
            """)
        #expect(CommandTable.usage("status") == """
            usage: giftunnel status [--active] [--port <port>] [--names | --json]
                   giftunnel status <profile> [--json | --state]
            """)
        #expect(ControlArguments.parse(["show"]) == .usage("usage: giftunnel show <profile> [--json]"))
    }

    @Test func wrapping() {
        let form = CommandSpec.Form(usage: "x", help: String(repeating: "word ", count: 20))
        let lines = CommandTable.formLines(form)
        #expect(lines[0].hasPrefix("  x" + String(repeating: " ", count: 37) + "word"))
        #expect(lines.dropFirst().allSatisfy { $0.hasPrefix(String(repeating: " ", count: 40) + "word") })
        #expect(lines.allSatisfy { $0.count <= 80 })
    }
}

/// Command line parity with the window (Q1).
@Suite struct CommandLineParityTests {
    @Test func parse() {
        func p(_ s: String) -> ControlInvocation { ControlArguments.parse(s.split(separator: " ").map(String.init)) }
        #expect(p("config") == .remote(.config(key: nil, value: nil), launch: true))
        #expect(p("config logs.maxLines") == .remote(.config(key: "logs.maxLines", value: nil), launch: true))
        #expect(p("config logs.maxLines 300") == .remote(.config(key: "logs.maxLines", value: "300"), launch: true))
        #expect(p("launch-at-login") == .remote(.launchAtLogin(nil), launch: true))
        #expect(p("launch-at-login on") == .remote(.launchAtLogin(true), launch: true))
        #expect(p("duplicate lab") == .remote(.edit(.duplicate("lab", rename: nil)), launch: true))
        #expect(p("duplicate lab --name lab2") == .remote(.edit(.duplicate("lab", rename: "lab2")), launch: true))
        #expect(p("update lab --at 1") == .remote(.edit(.set(.profile("lab"), ProfileChanges(at: 1))), launch: true))
        #expect(p("update lab --at 0") == .usage("giftunnel update: --at: not a whole number ≥ 1: 0"))
        for bad in ["config a b c", "launch-at-login maybe", "duplicate", "duplicate a b", "new --at 2"] {
            guard case .usage = p(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
    }

    @Test func generalSettings() throws {
        var c = Config()
        #expect(GeneralSettings.lines(c).count == GeneralSettings.keys.count)
        #expect(try GeneralSettings.value("cutOn.sleepLongerThanMinutes", in: c) == "15")
        #expect(try GeneralSettings.value("toggleAutoConnectShortcut", in: c) == "none")
        #expect(throws: ProfileEditError("unknown setting \"nope\" (giftunnel config lists them)")) {
            try GeneralSettings.value("nope", in: c)
        }
        #expect(try GeneralSettings.set("logs.maxLines", "300", in: &c) == "config: logs.maxLines = 300 (pending; giftunnel save)")
        _ = try GeneralSettings.set("cutOn.screenLock", "on", in: &c)
        _ = try GeneralSettings.set("cutOn.sleepLongerThanMinutes", "never", in: &c)
        _ = try GeneralSettings.set("toggleAutoConnectShortcut", "ctrl+opt+cmd+g", in: &c)
        _ = try GeneralSettings.set("defaults.sshPath", "/opt/ssh", in: &c)
        #expect(c.logs.maxLines == 300 && c.cutOn.screenLock && c.cutOn.sleepLongerThanMinutes == nil)
        #expect(c.toggleAutoConnectShortcut == "ctrl+opt+cmd+g" && c.defaults.sshPath == "/opt/ssh")
        #expect(PendingChanges(Config()).diff.isEmpty)
        let before = c
        #expect(throws: ProfileEditError("logs.maxLines: a whole number 100–999999, not 5")) {
            try GeneralSettings.set("logs.maxLines", "5", in: &c)
        }
        #expect(throws: ProfileEditError("cutOn.screenLock: on or off, not yes")) {
            try GeneralSettings.set("cutOn.screenLock", "yes", in: &c)
        }
        #expect(throws: ProfileEditError("unknown setting \"x\" (giftunnel config lists them)")) {
            try GeneralSettings.set("x", "1", in: &c)
        }
        #expect(throws: ProfileEditError.self) { try GeneralSettings.set("toggleAutoConnectShortcut", "cmd", in: &c) }
        #expect(c == before)
        // Every key is a field of the diff, and the other way round.
        var all = Config()
        for key in GeneralSettings.keys where key != "toggleAutoConnectShortcut" {
            #expect(ConfigDiff.lines(from: Config(), to: { var x = Config(); _ = try? GeneralSettings.set(key, sample(key), in: &x); return x }())
                .contains { $0.hasPrefix("~ \(key):") }, "\(key)")
        }
        _ = try GeneralSettings.set("toggleAutoConnectShortcut", "ctrl+opt+cmd+g", in: &all)
        #expect(ConfigDiff.lines(from: Config(), to: all).contains { $0.hasPrefix("~ toggleAutoConnectShortcut:") })
    }

    private func sample(_ key: String) -> String {
        switch key {
        case "defaults.sshPath": return "/opt/ssh"
        case "logs.directory": return "/tmp/logs"
        case "cutOn.sleepLongerThanMinutes": return "never"
        case "cutOn.screenLock", "cutOn.screensaver": return "on"
        case "cutOn.userSwitch", "cutOn.networkChange": return "off"
        case "notifications.enabled": return "on"
        case "notifications.connected", "notifications.failed", "notifications.cut": return "off"
        case "logs.maxLines": return "300"
        default: return "7"
        }
    }

    @Test func duplicateAndMove() throws {
        var c = Config(profiles: ["a", "b", "c"].map { Config.Profile(name: $0, port: 8080, candidates: [.init(host: "h")]) })
        #expect(try ProfileEdit.duplicate("a", rename: nil).apply(to: &c)
                == "duplicate: a-copy added after a to the pending changes (giftunnel save)")
        #expect(c.profiles.map(\.name) == ["a", "a-copy", "b", "c"])
        _ = try ProfileEdit.duplicate("a", rename: "z").apply(to: &c)
        #expect(c.profiles.map(\.name) == ["a", "z", "a-copy", "b", "c"])
        #expect(throws: ProfileEditError("a profile named \"b\" already exists", name: .taken("b"))) {
            try ProfileEdit.duplicate("a", rename: "b").apply(to: &c)
        }
        #expect(throws: ProfileEditError("unknown profile \"q\"")) { try ProfileEdit.duplicate("q", rename: nil).apply(to: &c) }
        #expect(try ProfileEdit.set(.profile("c"), ProfileChanges(at: 1)).apply(to: &c) == "update: c changed, now at position 1")
        #expect(c.profiles.map(\.name) == ["c", "a", "z", "a-copy", "b"])
        _ = try ProfileEdit.set(.profile("c"), ProfileChanges(at: 99)).apply(to: &c)
        #expect(c.profiles.map(\.name) == ["a", "z", "a-copy", "b", "c"])
    }
}

/// Number fields of the Settings window: over the maximum → the maximum at once, under
/// the minimum → the minimum when the field is left (user 2026-12-07).
@Suite struct NumberFieldRuleTests {
    @Test func typing() {
        let r = Config.Limits.logLines  // 100…999999
        #expect(Config.Limits.typing("", in: r) == nil)
        #expect(Config.Limits.typing("abc", in: r) == nil)
        #expect(Config.Limits.typing("5", in: r) == 5)            // kept while typing
        #expect(Config.Limits.typing("1 500", in: r) == 1500)
        #expect(Config.Limits.typing("1000000", in: r) == 999_999)
        #expect(Config.Limits.typing("99999999999999999999999", in: r) == 999_999)
        #expect(Config.Limits.typing("1234", in: Config.Limits.seconds) == 999)
        #expect(Config.Limits.typing("70000", in: Config.Profile.allowedPorts) == 65535)
    }

    @Test func settled() {
        #expect(Config.Limits.settled(5, in: Config.Limits.logLines) == 100)
        #expect(Config.Limits.settled(0, in: Config.Limits.seconds) == 1)
        #expect(Config.Limits.settled(0, in: Config.Limits.restartDelaySeconds) == 0)
        #expect(Config.Limits.settled(80, in: Config.Profile.allowedPorts) == 1024)
        #expect(Config.Limits.settled(8080, in: Config.Profile.allowedPorts) == 8080)
    }
}

/// Cost 14 (user 2026-12-07): only the default log folder is tightened.
@Suite struct LogFolderModeTests {
    @Test func defaultFolderBecomesOwnerOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("gt-home-\(UUID().uuidString)").path
        let folder = EventLog.defaultDirectory(homeDirectory: home)
        #expect(!EventLog.tightenDefaultFolder(homeDirectory: home))  // missing: nothing to do
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        #expect(EventLog.tightenDefaultFolder(homeDirectory: home))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)
        #expect(!EventLog.tightenDefaultFolder(homeDirectory: home))  // already
    }
}

/// The owner-only rule of the app's files (one helper for all of them).
@Suite struct PrivateFileTests {
    private func mode(_ url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func writeMakesFolderAndFileOwnerOnly() throws {
        let dir = try TempDir()
        let file = dir.file("a/b/state.json")
        try PrivateFile.write(Data("x".utf8), to: file)
        #expect(try mode(dir.file("a")) == 0o700 && mode(dir.file("a/b")) == 0o700)
        #expect(try mode(file) == 0o600)
        #expect(try Data(contentsOf: file) == Data("x".utf8))
        // An existing folder is left as it is; the file is 0600 again after a rewrite.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.file("a/b").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try PrivateFile.write(Data("y".utf8), to: file)
        #expect(try mode(dir.file("a/b")) == 0o755)
        #expect(try mode(file) == 0o600)
    }

    @Test func restrictRemovesGroupAndOther() throws {
        let dir = try TempDir()
        let file = dir.file("f")
        #expect(!PrivateFile.restrict(file.path))  // missing
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o754], ofItemAtPath: file.path)
        #expect(PrivateFile.restrict(file.path))
        #expect(try mode(file) == 0o700)
        #expect(!PrivateFile.restrict(file.path))  // already
    }
}

/// The app's folders, named once (AppFolders).
@Suite struct AppFoldersTests {
    @Test func paths() {
        let home = "/Users/me"
        #expect(SingleInstance.defaultPath(homeDirectory: home) == "/Users/me/Library/Application Support/Giftunnel/app.lock")
        #expect(ControlSocket.defaultPath(homeDirectory: home) == "/Users/me/Library/Application Support/Giftunnel/control.sock")
        #expect(StateStore.defaultFileURL(homeDirectory: home).path == "/Users/me/Library/Application Support/Giftunnel/state.json")
        #expect(SSHConfigFile.defaultDirectory(homeDirectory: home).path == "/Users/me/Library/Caches/Giftunnel/ssh")
        #expect(EventLog.defaultDirectory(homeDirectory: home).path == "/Users/me/Library/Logs/Giftunnel")
        #expect(Config.Logs.defaultDirectory == "~/Library/Logs/Giftunnel")
    }
}

@Suite struct AutoConnectNoteTests {
    @Test func askedButLeftOffIsSaid() throws {
        var p = Config.Profile(name: "lab", port: 8080, candidates: [.init(host: "h")])
        p.autoRestart = true
        var c = Config(profiles: [p])
        let both = try ProfileEdit.set(.profile("lab"), ProfileChanges(autoConnect: true, interactive: true)).apply(to: &c)
        #expect(both == "update: lab changed; ⏻ Auto connect left off: it needs ↻ Auto restart and Interactive off")
        #expect(!c.profiles[0].autoConnect && c.profiles[0].interactive)
        _ = try ProfileEdit.set(.profile("lab"), ProfileChanges(interactive: false)).apply(to: &c)
        #expect(try ProfileEdit.set(.profile("lab"), ProfileChanges(autoConnect: true)).apply(to: &c) == "update: lab changed")
        let new = try ProfileEdit.new(ProfileChanges(rename: "x", autoConnect: true, interactive: true)).apply(to: &c)
        #expect(new.hasSuffix("; ⏻ Auto connect left off: it needs ↻ Auto restart and Interactive off"))
    }
}

@Suite("App logic in the core")
struct AppLogicInCoreTests {
    @Test func startRequestOfMenuActions() {
        #expect(StartRequest(.start) == .start)
        #expect(StartRequest(.forceStart) == .force)
        #expect(StartRequest(.restart) == .restart)
        #expect(StartRequest(.retry) == .retry)
        #expect(StartRequest(.stop) == nil)
        #expect(StartRequest(.dismiss) == nil)
    }

    @Test func networkUseLabel() {
        #expect(NetworkUse(profile: "frontdoor", host: "gw").label == "frontdoor › gw")
    }

    @Test func routerWiFiNameOnlyOverWiFi() {
        let reading = CurrentReading(wifi: "Cafe", gatewayMac: "00:00:5e:00:53:01")
        #expect(NetworkNow(reading: reading, link: NetworkNow.wifiLink).routerWiFiName == "Cafe")
        #expect(NetworkNow(reading: reading, link: "USB 10/100/1000 LAN").routerWiFiName == nil)
        #expect(NetworkNow(reading: reading, link: nil).routerWiFiName == nil)
        #expect(NetworkNow().routerWiFiName == nil)
    }
}

@Suite("Named-network rules shared by Settings and the command line")
struct NetworkRulesTests {
    let mac = "00:00:5E:00:53:01"
    var config: Config {
        var c = Config()
        c.networks["home"] = .router("00:00:5e:00:53:01")
        c.networks["cafe"] = .wifi("example-wifi")
        return c
    }

    @Test func addProblem() {
        #expect(config.networkAddProblem(.router("00:00:5e:00:53:02"), named: "office") == nil)
        #expect(config.networkAddProblem(.router(mac), named: "office")?.contains("already named \"home\"") == true)
        #expect(config.networkAddProblem(.wifi("other"), named: "home")?.contains("already exists") == true)
        #expect(config.networkAddProblem(.wifi("example-wifi"), named: "x")?.contains("already named \"cafe\"") == true)
        #expect(config.networkAddProblem(.wifi(""), named: "x") == ConfigValidation.ssidProblem(""))
    }

    @Test func nameAndUseCurrentRouter() {
        #expect(!config.canNameRouter(nil))
        #expect(!config.canNameRouter(mac))
        #expect(config.canNameRouter("00:00:5e:00:53:02"))
        var c = config
        c.networks["office"] = .router("00:00:5e:00:53:03")
        #expect(c.canUseRouter("00:00:5e:00:53:02", for: "office"))
        #expect(!c.canUseRouter("00:00:5e:00:53:03", for: "office"))  // already its router
        #expect(!c.canUseRouter(mac, for: "office"))                   // named "home"
        #expect(!c.canUseRouter(nil, for: "office"))
    }

    @Test func proposedRenameOnlyForTheCurrentRouterOverWiFi() {
        #expect(config.proposedRename(of: "home", mac: mac, routerWiFiName: "Box") == "Box")
        #expect(config.proposedRename(of: "home", mac: mac, routerWiFiName: nil) == nil)
        #expect(config.proposedRename(of: "home", mac: "00:00:5e:00:53:02", routerWiFiName: "Box") == nil)
        #expect(config.proposedRename(of: "cafe", mac: mac, routerWiFiName: "Box") == nil)
        #expect(config.proposedRename(of: "home", mac: mac, routerWiFiName: "cafe") == "cafe-2")
    }
}

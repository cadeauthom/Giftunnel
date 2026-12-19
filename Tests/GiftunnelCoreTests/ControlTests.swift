import Darwin
import Foundation
import Testing
@testable import GiftunnelCore

@Suite struct ControlArgumentsTests {
    private func parse(_ line: String) -> ControlInvocation {
        ControlArguments.parse(line.split(separator: " ").map(String.init))
    }

    /// Every command of the table has its parser; the parsers add only the help aliases
    /// and the hidden commands.
    @Test func oneParserPerCommand() {
        let parsed = Set(ControlArguments.parsers.keys)
        let listed = Set(CommandTable.names)
        #expect(listed.subtracting(parsed).isEmpty)
        #expect(parsed.subtracting(listed) == ["-h", "--help", "__profiles", "__hosts", "__networks", "__uninstall"])
    }

    @Test func tunnelCommands() {
        #expect(parse("start frontdoor") == .remote(.tunnel(.start, profile: "frontdoor", wait: true, terminal: true), launch: true))
        #expect(parse("start frontdoor --dialog") == .remote(.tunnel(.start, profile: "frontdoor", wait: true), launch: true))
        #expect(parse("restart frontdoor") == .remote(.tunnel(.restart, profile: "frontdoor", wait: true, terminal: true), launch: true))
        #expect(parse("restart frontdoor --dialog") == .remote(.tunnel(.restart, profile: "frontdoor", wait: true), launch: true))
        if case .usage = parse("stop frontdoor --dialog") {} else { Issue.record("stop takes no --dialog") }
        #expect(parse("start frontdoor --no-wait") == .remote(.tunnel(.start, profile: "frontdoor", wait: false), launch: true))
        #expect(parse("stop frontdoor") == .remote(.tunnel(.stop, profile: "frontdoor", wait: false), launch: true))
        // force is an option of start; retry is gone (start does it); clear is dismiss.
        #expect(parse("start lab --force") == .remote(.tunnel(.force, profile: "lab", wait: true, terminal: true), launch: true))
        #expect(parse("dismiss lab") == .remote(.tunnel(.dismiss, profile: "lab", wait: false), launch: true))
        #expect(parse("stop-all") == .remote(.all(.stopAll), launch: true))
        #expect(parse("dismiss-all") == .remote(.all(.dismissAll), launch: true))
        for gone in ["force lab", "retry lab", "clear lab", "clear-all", "list", "stop lab --no-wait"] {
            guard case .usage = parse(gone) else { Issue.record("\(gone) should be a usage error"); continue }
        }
    }

    /// status (with or without filters), wait and quit never launch the app.
    @Test func statusAndQuitDoNotLaunch() {
        #expect(parse("status") == .remote(.list(json: false), launch: false))
        #expect(parse("status --json") == .remote(.list(json: true), launch: false))
        #expect(parse("quit") == .remote(.quit, launch: false))
        #expect(parse("__uninstall") == .remote(.uninstall, launch: false))
    }

    @Test func statusFiltersAndWait() {
        #expect(parse("status --active") == .remote(.listFiltered(active: true, port: nil, names: false, json: false), launch: false))
        #expect(parse("status --port 8080 --active --json")
                == .remote(.listFiltered(active: true, port: 8080, names: false, json: true), launch: false))
        #expect(parse("status --names") == .remote(.listFiltered(active: false, port: nil, names: true, json: false), launch: false))
        #expect(parse("status --port x") == .usage("giftunnel status: --port: not a number: x"))
        if case .usage = parse("status --names --json") {} else { Issue.record("--names with --json") }
        #expect(parse("status lab") == .remote(.status(profile: "lab", json: false), launch: false))
        #expect(parse("status lab --json") == .remote(.status(profile: "lab", json: true), launch: false))
        // The state in one word (user 2026-12-02); only for one profile.
        #expect(parse("status lab --state") == .remote(.state(profile: "lab"), launch: false))
        for bad in ["status --state", "status lab --state --json", "status --active --state"] {
            guard case .usage = parse(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
        #expect(parse("wait lab") == .remote(.wait(profile: "lab", timeout: 30), launch: false))
        #expect(parse("wait lab --timeout 5") == .remote(.wait(profile: "lab", timeout: 5), launch: false))
        if case .usage = parse("wait lab --timeout 0") {} else { Issue.record("timeout 0") }
        if case .usage = parse("status a b") {} else { Issue.record("extra argument") }
    }

    @Test func localCommands() {
        #expect(ControlArguments.parse([]) == .local(.help(nil)))
        #expect(parse("completion zsh") == .local(.completion(shell: "zsh")))
        #expect(parse("completion bash") == .local(.completion(shell: "bash")))
        #expect(parse("completion fish") == .usage("usage: giftunnel completion zsh\n       giftunnel completion bash"))
        #expect(parse("log -f") == .local(.log(follow: true, profile: nil)))
        #expect(parse("log --profile lab") == .local(.log(follow: false, profile: "lab")))
        #expect(parse("port lab") == .local(.port(profile: "lab")))
        #expect(parse("env lab") == .local(.env(profile: "lab")))
        #expect(parse("port") == .usage("usage: giftunnel port <profile>"))
        #expect(parse("__profiles") == .local(.profileNames))
    }

    /// `new [options]`: a profile added to the pending changes (user 2026-12-02).
    @Test func newCommand() {
        #expect(parse("new") == .remote(.edit(.new(ProfileChanges())), launch: true))
        #expect(parse("new --name frontdoor --port 8081 --auto-restart")
            == .remote(.edit(.new(ProfileChanges(port: 8081, rename: "frontdoor", autoRestart: true))), launch: true))
        #expect(parse("new --port x") == .usage("giftunnel new: --port: not a number: x"))
        for bad in ["new x", "new --bogus", "draft new", "draft apply"] {
            guard case .usage = parse(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
    }

    /// `update …`: the pending changes shared with the Settings window.
    @Test func updateCommands() {
        #expect(parse("update frontdoor --port 9000 --no-auto-restart --name office")
            == .remote(.edit(.set(.profile("frontdoor"), ProfileChanges(port: 9000, rename: "office", autoRestart: false))), launch: true))
        #expect(parse("update frontdoor host gw --at 2")
            == .remote(.edit(.host(.profile("frontdoor"), host: "gw", HostChanges(at: 2))), launch: true))
        #expect(parse("update frontdoor host gw --when-network home --timeout 3")
            == .remote(.edit(.host(.profile("frontdoor"), host: "gw", HostChanges(condition: .network("home"), timeout: 3))), launch: true))
        #expect(parse("update frontdoor host gw --config-file ~/t.conf")
            == .remote(.edit(.host(.profile("frontdoor"), host: "gw", HostChanges(configFile: .file("~/t.conf")))), launch: true))
        #expect(parse("update frontdoor host gw --no-config-file")
            == .remote(.edit(.host(.profile("frontdoor"), host: "gw", HostChanges(configFile: .standard))), launch: true))
        #expect(parse("update frontdoor host gw --config-file a --no-config-file")
            == .usage("giftunnel update: one ssh config per host: --config-file or --no-config-file"))
        #expect(parse("update frontdoor host gw --remove --no-config-file") == .usage("giftunnel update: --remove takes no other option"))
        #expect(parse("update frontdoor host gw --remove") == .remote(.edit(.hostRemove(.profile("frontdoor"), host: "gw")), launch: true))
        #expect(parse("update frontdoor --delete") == .remote(.edit(.delete("frontdoor")), launch: true))
        // diff / save are commands of their own (user 2026-12-02): a profile may be named save.
        #expect(parse("diff") == .remote(.diff, launch: true))
        #expect(parse("save") == .remote(.save(overwrite: false), launch: true))
        #expect(parse("save --overwrite") == .remote(.save(overwrite: true), launch: true))
        #expect(parse("save lab --network home frontdoor --network cafe")
                == .remote(.save(overwrite: false, profiles: ["lab", "frontdoor"], networks: ["home", "cafe"]), launch: true))
        #expect(parse("reload") == .remote(.reload(nil), launch: true))
        #expect(parse("reload profiles") == .remote(.reload(.profiles), launch: true))
        #expect(parse("reload general") == .remote(.reload(.general), launch: true))
        #expect(parse("reload profiles lab --network home")
                == .remote(.reload(.profiles, profiles: ["lab"], networks: ["home"]), launch: true))
        for bad in ["reload x", "reload general lab", "reload --network home", "merge", "drop", "save x --overwrite",
                    "reload general --network home"] {
            guard case .usage = parse(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
        #expect(parse("update save --port 8090") == .remote(.edit(.set(.profile("save"), ProfileChanges(port: 8090))), launch: true))
        #expect(parse("save --force") == .usage("giftunnel save: unknown option --force (giftunnel help)"))
        for bad in ["update", "update frontdoor", "update --port 1", "update frontdoor --delete --port 1",
                    "update frontdoor host", "update save", "diff all", "revert", "new a", "set a --port 1",
                    "host add a b", "remove a"] {
            guard case .usage = parse(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
    }

    @Test func otherCommands() {
        #expect(parse("networks --json") == .remote(.networks(json: true), launch: true))
        #expect(parse("status --port") == .usage("giftunnel status: --port: value missing"))
        #expect(parse("log --profile") == .usage("giftunnel log: --profile: value missing"))
        #expect(parse("new --name") == .usage("giftunnel new: --name: value missing"))
        // An option the command does not take is said as such (user 2026-12-02).
        #expect(parse("status lab --name") == .usage("giftunnel status: unknown option --name (giftunnel help)"))
        #expect(parse("stop lab --force") == .usage("giftunnel stop: unknown option --force (giftunnel help)"))
        #expect(parse("status --port") == .usage("giftunnel status: --port: value missing"))
        // Printing a profile is show --json's (user 2026-12-02).
        #expect(parse("export lab --to -") == .usage("giftunnel export: --to -: to print the profile, giftunnel show <profile> --json"))
        // One shape for every error, precise when it can be (audit F-V2).
        #expect(parse("nope") == .usage("giftunnel: unknown command \"nope\" (giftunnel help)"))
        #expect(parse("wait lab --timeout 0") == .usage("giftunnel wait: --timeout: not a whole number ≥ 1: 0"))
        #expect(parse("wait lab --timeout abc") == .usage("giftunnel wait: --timeout: not a whole number ≥ 1: abc"))
        #expect(parse("update lab host h --timeout -3") == .usage("giftunnel update: --timeout: not a whole number ≥ 1: -3"))
        #expect(parse("update lab host h --at abc") == .usage("giftunnel update: --at: not a whole number ≥ 1: abc"))
        #expect(parse("auto on") == .remote(.auto(on: true, wait: true), launch: true))
        #expect(parse("auto off --no-wait") == .remote(.auto(on: false, wait: false), launch: true))
        #expect(parse("auto") == .usage("usage: giftunnel auto on|off [--no-wait]"))
        #expect(parse("auto toggle") == .usage("usage: giftunnel auto on|off [--no-wait]"))
        #expect(parse("toggle-auto") != .remote(.auto(on: true, wait: true), launch: true))
    }

    @Test func badUsage() {
        for line in ["start", "start a b", "nope", "completion", "status extra more"] {
            guard case .usage = parse(line) else {
                Issue.record("\(line) should be a usage error")
                continue
            }
        }
    }
}

@Suite struct ProfileEditTests {
    private var profiles = [
        Config.Profile(name: "frontdoor", port: 8080, autoRestart: true, autoConnect: true, interactive: false,
                       candidates: [.init(host: "gw"), .init(host: "frontdoor")]),
    ]

    /// `new`: added at once, automatic `new-N` name unless `--name` (user 2026-12-02).
    @Test func newAddsAProfile() throws {
        var config = Config(profiles: profiles)
        _ = try ProfileEdit.new(ProfileChanges()).apply(to: &config)
        _ = try ProfileEdit.new(ProfileChanges(port: 8081, autoRestart: true)).apply(to: &config)
        #expect(config.profiles.map(\.name) == ["frontdoor", "new-1", "new-2"])
        #expect(config.profiles[1].automaticName && config.profiles[1].candidates.isEmpty)
        #expect(config.profiles[2].port == 8081 && config.profiles[2].autoRestart)
        _ = try ProfileEdit.new(ProfileChanges(rename: "lab")).apply(to: &config)
        #expect(config.profiles[3].name == "lab" && !config.profiles[3].automaticName)
        #expect(throws: ProfileEditError("a profile named \"lab\" already exists", name: .taken("lab"))) {
            try ProfileEdit.new(ProfileChanges(rename: "lab")).apply(to: &config)
        }
        #expect(throws: ProfileEditError.self) { try ProfileEdit.new(ProfileChanges(rename: "my lab")).apply(to: &config) }
        #expect(config.profiles.count == 4)
    }

    /// The automatic name follows the first host; a name set by hand, even new-N, does not.
    @Test func automaticNameFollowsTheFirstHost() throws {
        var config = Config(profiles: profiles)
        _ = try ProfileEdit.new(ProfileChanges()).apply(to: &config)
        let summary = try ProfileEdit.host(.profile("new-1"), host: "lab-gw", HostChanges()).apply(to: &config)
        #expect(summary.contains("renamed lab-gw"))
        #expect(config.profiles[1].name == "lab-gw" && config.profiles[1].automaticName)
        _ = try ProfileEdit.host(.profile("lab-gw"), host: "lab", HostChanges(at: 1)).apply(to: &config)
        #expect(config.profiles[1].name == "lab")
        // Set by hand to new-3: no longer automatic, stays.
        _ = try ProfileEdit.set(.profile("lab"), ProfileChanges(rename: "new-3")).apply(to: &config)
        _ = try ProfileEdit.host(.profile("new-3"), host: "other", HostChanges(at: 1)).apply(to: &config)
        #expect(config.profiles[1].name == "new-3" && !config.profiles[1].automaticName)
        // Same name given by hand: no longer automatic either.
        _ = try ProfileEdit.new(ProfileChanges()).apply(to: &config)
        _ = try ProfileEdit.set(.profile("new-1"), ProfileChanges(rename: "new-1")).apply(to: &config)
        _ = try ProfileEdit.host(.profile("new-1"), host: "x", HostChanges()).apply(to: &config)
        #expect(config.profiles[2].name == "new-1")
        // A saved profile whose name is not its first host never follows.
        _ = try ProfileEdit.host(.profile("frontdoor"), host: "jump", HostChanges(at: 1)).apply(to: &config)
        #expect(config.profiles[0].name == "frontdoor")
    }

    @Test func profileFromJSON() throws {
        #expect(try ProfileEdit.decodeProfile(json: #"{"name":"lab","port":8082,"candidates":[{"host":"lab-gateway"}]}"#)
                .candidates.map(\.host) == ["lab-gateway"])
        #expect(throws: ProfileEditError.self) { try ProfileEdit.decodeProfile(json: #"{"name":"x"}"#) }
        #expect(throws: ProfileEditError.self) { try ProfileEdit.decodeProfile(json: #"{"name":"x","port":1,"candidates":[],"bad":1}"#) }
    }

    @Test func setAndRename() throws {
        var p = profiles
        _ = try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(port: 9000, rename: "office")).apply(to: &p)
        #expect(p[0].name == "office" && p[0].port == 9000)
        #expect(throws: ProfileEditError.self) { try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(port: 1)).apply(to: &p) }
    }

    @Test func delete() throws {
        var p = profiles
        _ = try ProfileEdit.delete("frontdoor").apply(to: &p)
        #expect(p.isEmpty)
    }

    /// Profile names are checked at once (strict rule), not only at save.
    @Test func invalidNamesAreRefusedAtOnce() {
        var p = profiles
        for bad in ["my lab", "-lab", "lab (old)"] {
            #expect(throws: ProfileEditError.self) {
                try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(rename: bad)).apply(to: &p)
            }
            #expect(throws: ProfileEditError.self) {
                var config = Config(profiles: p)
                _ = try ProfileEdit.new(ProfileChanges(rename: bad)).apply(to: &config)
            }
        }
        #expect(p == profiles)
    }

    /// As in the Settings window: auto connect needs auto restart and no interactive.
    @Test func autoRestartOffOrInteractiveOnClearsAutoConnect() throws {
        var p = profiles
        _ = try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(autoRestart: false)).apply(to: &p)
        #expect(!p[0].autoRestart && !p[0].autoConnect)
        p = profiles
        _ = try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(interactive: true)).apply(to: &p)
        #expect(p[0].interactive && !p[0].autoConnect)
        p = profiles
        _ = try ProfileEdit.set(.profile("frontdoor"), ProfileChanges(interactive: false)).apply(to: &p)
        #expect(p[0].autoConnect)
    }

    /// `host <host>`: added when absent, else changed; `--at` moves it.
    @Test func hostsInTryOrder() throws {
        var p = profiles
        let fd = ProfileTarget.profile("frontdoor")
        _ = try ProfileEdit.host(fd, host: "jump", HostChanges(timeout: 5, at: 1)).apply(to: &p)
        #expect(p[0].candidates.map(\.host) == ["jump", "gw", "frontdoor"])
        _ = try ProfileEdit.host(fd, host: "jump", HostChanges(at: 3)).apply(to: &p)  // move
        #expect(p[0].candidates.map(\.host) == ["gw", "frontdoor", "jump"])
        #expect(p[0].candidates[2].connectTimeoutSeconds == 5)                     // kept
        _ = try ProfileEdit.host(fd, host: "gw", HostChanges(condition: .network("home"))).apply(to: &p, networks: homeNetworks)
        #expect(p[0].candidates[0] == Config.Candidate(host: "gw", whenNetwork: "home"))  // changed in place
        #expect(throws: ProfileEditError("no network named \"office\" (giftunnel networks)")) {
            try ProfileEdit.host(fd, host: "gw", HostChanges(condition: .network("office"))).apply(to: &p, networks: homeNetworks)
        }
        _ = try ProfileEdit.host(fd, host: "gw", HostChanges(condition: .any)).apply(to: &p)
        #expect(p[0].candidates[0] == Config.Candidate(host: "gw"))
        _ = try ProfileEdit.host(fd, host: "gw", HostChanges(configFile: .file("~/t.conf"))).apply(to: &p)
        #expect(p[0].candidates[0] == Config.Candidate(host: "gw", configFile: "~/t.conf"))
        _ = try ProfileEdit.host(fd, host: "gw", HostChanges(timeout: 4)).apply(to: &p)
        #expect(p[0].candidates[0].configFile == "~/t.conf")                         // kept
        _ = try ProfileEdit.host(fd, host: "gw", HostChanges(configFile: .standard)).apply(to: &p)
        #expect(p[0].candidates[0] == Config.Candidate(host: "gw", connectTimeoutSeconds: 4))
        p[0].candidates[0].connectTimeoutSeconds = nil
        _ = try ProfileEdit.hostRemove(fd, host: "gw").apply(to: &p)
        #expect(p[0].candidates.map(\.host) == ["frontdoor", "jump"])
        _ = try ProfileEdit.host(fd, host: "x", HostChanges()).apply(to: &p)
        #expect(p[0].candidates.last?.host == "x")
        #expect(throws: ProfileEditError.self) {
            try ProfileEdit.host(fd, host: "y", HostChanges(at: 9)).apply(to: &p)
        }
        #expect(throws: ProfileEditError.self) { try ProfileEdit.hostRemove(fd, host: "nope").apply(to: &p) }
    }

    @Test func unknownProfileIsAUsageError() {
        var p = profiles
        do {
            _ = try ProfileEdit.delete("nope").apply(to: &p)
            Issue.record("expected an error")
        } catch let error as ProfileEditError {
            #expect(error.exitCode == ControlExit.usage)
            #expect(error.message == #"unknown profile "nope""#)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}

@Suite struct ConfigDiffTests {
    @Test func listsAddedRemovedChangedAndGeneral() {
        let a = Config(profiles: [
            Config.Profile(name: "frontdoor", port: 8080, candidates: [.init(host: "frontdoor")]),
            Config.Profile(name: "lab", port: 8081, candidates: [.init(host: "lab-gateway")]),
        ])
        var b = a
        b.profiles[0].port = 9000
        b.profiles.remove(at: 1)
        b.profiles.append(Config.Profile(name: "new", port: 8082, candidates: []))
        b.logs.maxLines = 300
        let lines = ConfigDiff.lines(from: a, to: b)
        #expect(lines.contains("deleted      lab"))
        #expect(lines.contains("new          new  port 8082, no host"))
        #expect(lines.contains("edited       frontdoor  port 9000, hosts frontdoor  (in use: port 8080, hosts frontdoor)"))
        #expect(lines.contains("~ logs.maxLines: 2000 → 300"))
        #expect(ConfigDiff.lines(from: a, to: a).isEmpty)
    }
}

@Suite struct ControlOutputTests {
    @Test func statusExitCodes() {
        #expect(ControlExit.status(of: .running(host: "h", since: Date())) == 0)
        #expect(ControlExit.status(of: .failed(reason: "x")) == 1)
        #expect(ControlExit.status(of: .stopped) == 4)
        #expect(ControlExit.status(of: .starting(host: "h")) == 5)
        #expect(ControlExit.status(of: .reconnecting(host: "h")) == 5)
        #expect(ControlExit.status(of: .cut(reason: .userSwitch)) == 6)
    }

    @Test func filters() {
        let rows = [
            MenuProfileRow(profileName: "a", port: 8080, state: .running(host: "h", since: Date()), inConfig: true),
            MenuProfileRow(profileName: "b", port: 8080, state: .stopped, inConfig: true),
            MenuProfileRow(profileName: "c", port: 8081, state: .starting(host: "h"), inConfig: true),
            MenuProfileRow(profileName: "d", port: 8081, state: .failed(reason: "x"), inConfig: true),
        ]
        func names(_ r: [MenuProfileRow]) -> [String] { r.map(\.profileName) }
        #expect(names(ControlOutput.filter(rows, active: true, port: nil)) == ["a", "c"])
        #expect(names(ControlOutput.filter(rows, active: false, port: 8080)) == ["a", "b"])
        #expect(names(ControlOutput.filter(rows, active: true, port: 8081)) == ["c"])
        #expect(names(ControlOutput.filter(rows, active: false, port: nil)) == ["a", "b", "c", "d"])
        #expect(ControlOutput.env(port: 8080) == "export ALL_PROXY=socks5h://127.0.0.1:8080")
    }

    @Test func linesAfterAction() {
        let rows = [MenuProfileRow(profileName: "lab", port: 18081, state: .stopped, inConfig: true)]
        #expect(ControlOutput.lines(after: .stop, on: "lab", rows: rows) == ControlOutput.lines(rows))
        // A profile removed from the config leaves the list once stopped or dismissed.
        #expect(ControlOutput.lines(after: .dismiss, on: "old", rows: rows)
                == ["old: alert dismissed (no longer in the config)"])
        #expect(ControlOutput.lines(after: .stop, on: "old", rows: rows) == ["old: stopped (no longer in the config)"])
        #expect(ControlOutput.lines(after: .start, on: "old", rows: []) == ["old: no longer in the config"])
    }

    @Test func listLinesInColumns() {
        let rows = [
            MenuProfileRow(profileName: "frontdoor", port: 8080, state: .running(host: "gw", since: Date()),
                           inConfig: true, autoRestart: true),
            MenuProfileRow(profileName: "lab", port: 18081, state: .stopped, inConfig: true),
        ]
        #expect(ControlOutput.lines(rows) == [
            "🟢 frontdoor ↻  8080   Running via gw",
            "⚪ lab          18081  Off",
        ])
        let status = ControlOutput.status(rows[0])
        #expect(status.state == "running" && status.host == "gw" && status.autoRestart)
    }
}

@Suite struct ControlSocketTests {
    private func socketPath() -> String { shortSocketPath() }

    @Test func roundTrip() throws {
        let path = socketPath()
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { command, reply in
            reply(ControlResponse(output: ["got \(command)"]))
        }
        try server.start()
        defer { server.stop() }
        #expect(try mode(path) == 0o600)
        let response = try ControlSocket.send(.list(json: false), path: path, timeout: 5)
        #expect(response.exitCode == 0)
        #expect(response.output == ["got list(json: false)"])
    }

    @Test func secondServerOnALiveSocketIsRefused() throws {
        let path = socketPath()
        let first = ControlServer(path: path, queue: DispatchQueue(label: "a")) { _, reply in reply(ControlResponse()) }
        try first.start()
        defer { first.stop() }
        let second = ControlServer(path: path, queue: DispatchQueue(label: "b")) { _, reply in reply(ControlResponse()) }
        #expect(throws: ControlSocket.SocketError.inUse) { try second.start() }
    }

    @Test func staleSocketFileIsReplaced() throws {
        let path = socketPath()
        FileManager.default.createFile(atPath: path, contents: Data())
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { _, reply in reply(ControlResponse()) }
        try server.start()
        defer { server.stop() }
        #expect(ControlSocket.isListening(path: path))
    }

    @Test func stopRemovesTheSocketFile() throws {
        let path = socketPath()
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { _, reply in reply(ControlResponse()) }
        try server.start()
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func refusedServerStopLeavesTheLiveSocket() throws {
        let path = socketPath()
        let first = ControlServer(path: path, queue: DispatchQueue(label: "a")) { _, reply in reply(ControlResponse()) }
        try first.start()
        defer { first.stop() }
        let second = ControlServer(path: path, queue: DispatchQueue(label: "b")) { _, reply in reply(ControlResponse()) }
        _ = try? second.start()
        second.stop()
        #expect(ControlSocket.isListening(path: path))
    }

    private func mode(_ path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1
    }
}

@Suite struct CommandLineToolTests {
    private final class Capture: @unchecked Sendable {
        var out: [String] = []
        var err: [String] = []
        var launched = 0
    }

    private func env(_ c: Capture, path: String, launch: @escaping () -> Bool = { false }) -> CommandLineTool.Environment {
        CommandLineTool.Environment(
            out: { c.out.append($0) }, err: { c.err.append($0) },
            readFile: { _ in #"{"name":"lab","port":8082,"candidates":[{"host":"x"}]}"# },
            readStdin: { "" }, socketPath: path,
            configDirectory: URL(fileURLWithPath: "/nonexistent"),
            launchApp: { c.launched += 1; return launch() }, launchTimeout: 0.3
        )
    }

    @Test func appNotRunning() {
        let c = Capture()
        let path = shortSocketPath()
        #expect(CommandLineTool.run(["status"], env(c, path: path)) == ControlExit.unreachable)
        #expect(c.err == ["Giftunnel is not running"] && c.launched == 0)
        #expect(CommandLineTool.run(["quit"], env(c, path: path)) == ControlExit.ok)
        #expect(CommandLineTool.run(["start", "x"], env(c, path: path)) == ControlExit.unreachable)
        #expect(c.launched == 1)
    }

    @Test func sendsToTheAppAndPrintsItsAnswer() throws {
        let path = shortSocketPath()
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { command, reply in
            if case .edit(.new(let changes)) = command {
                reply(ControlResponse(output: [changes.rename ?? "new-1"]))
            } else {
                reply(ControlResponse(exitCode: ControlExit.failed, output: ["out"], errors: ["failed"]))
            }
        }
        try server.start()
        defer { server.stop() }
        let c = Capture()
        #expect(CommandLineTool.run(["start", "frontdoor"], env(c, path: path)) == ControlExit.failed)
        #expect(c.out == ["out"] && c.err == ["failed"])
        #expect(CommandLineTool.run(["new", "--name", "lab"], env(c, path: path)) == ControlExit.ok)
        #expect(c.out.last == "lab")
    }

    @Test func portAndEnvReadProfilesJSONWithoutTheApp() throws {
        let dir = try TempDir()
        try Data(#"{"version":1,"profiles":[{"name":"lab","port":8082,"candidates":[{"host":"x"}]}]}"#.utf8)
            .write(to: dir.file("profiles.json"))
        let c = Capture()
        var e = env(c, path: "/tmp/none.sock")
        e.configDirectory = dir.url
        #expect(CommandLineTool.run(["port", "lab"], e) == ControlExit.ok)
        #expect(CommandLineTool.run(["env", "lab"], e) == ControlExit.ok)
        #expect(c.out == ["8082", "export ALL_PROXY=socks5h://127.0.0.1:8082"])
        #expect(CommandLineTool.run(["port", "nope"], e) == ControlExit.usage)
        #expect(c.err == [#"unknown profile "nope""#] && c.launched == 0)
        // An invalid file is said, not reported as an unknown profile (user 2026-12-01).
        try Data(#"{"version":1,"profiles":[{"name":"lab","port":"x"}]}"#.utf8).write(to: dir.file("profiles.json"))
        #expect(CommandLineTool.run(["port", "lab"], e) == ControlExit.failed)
        #expect(c.err.last?.hasPrefix("profiles.json is invalid") == true)
    }

    /// The app running: its config in use, then the draft (completion, port, env).
    @Test func portAndNamesFromTheRunningApp() throws {
        let path = shortSocketPath()
        let config = Config(profiles: [Config.Profile(name: "lab", port: 8082, candidates: [.init(host: "x")])])
        var draft = config
        draft.profiles.append(Config.Profile(name: "new", port: 8090, candidates: [.init(host: "y")]))
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { command, reply in
            reply(command == .profilePorts
                  ? ControlResponse(output: ControlOutput.profilePorts(config: config, draft: draft))
                  : .failure(ControlExit.failed, "unexpected"))
        }
        try server.start()
        defer { server.stop() }
        let c = Capture()
        #expect(CommandLineTool.run(["__profiles"], env(c, path: path)) == ControlExit.ok)
        #expect(CommandLineTool.run(["port", "new"], env(c, path: path)) == ControlExit.ok)
        #expect(c.out == ["lab", "new", "8090"])
    }

    @Test func logLinesOfOneProfile() {
        let text = """
            2026-11-30T10:00:00.000+01:00 INFO  (menu) [lab:8082] start requested
            2026-11-30T10:00:01.000+01:00 INFO  (menu) [lab-batch:8082] start requested
            2026-11-30T10:00:02.000+01:00 INFO  (term) [system] stop all requested
            2026-11-30T10:00:03.000+01:00 SSH          [lab:8082] ssh: connect to host x
            """
        #expect(CommandLineTool.lastLines(text, profile: "lab").count == 2)
        #expect(CommandLineTool.lastLines(text, profile: "lab-batch").count == 1)
        #expect(CommandLineTool.lastLines(text, profile: nil).count == 4)
        let many = (1...80).map { "x [lab:1] \($0)" }.joined(separator: "\n")
        #expect(CommandLineTool.lastLines(many, profile: "lab").first == "x [lab:1] 31")
    }

    @Test func usageAndHelp() {
        let c = Capture()
        #expect(CommandLineTool.run(["nope"], env(c, path: "/tmp/x.sock")) == ControlExit.usage)
        #expect(CommandLineTool.run([], env(c, path: "/tmp/x.sock")) == ControlExit.ok)
        #expect(c.out.first?.hasPrefix("giftunnel") == true)
        #expect(CommandLineTool.run(["completion", "zsh"], env(c, path: "/tmp/x.sock")) == ControlExit.ok)
        #expect(c.out.last?.contains("compdef _giftunnel giftunnel") == true)
        #expect(CommandLineTool.run(["completion", "bash"], env(c, path: "/tmp/x.sock")) == ControlExit.ok)
        #expect(c.out.last?.contains("complete -o filenames -F _giftunnel giftunnel") == true)
    }

    /// Every command the completions offer is one the command line knows.
    @Test func completionsOfferKnownCommands() throws {
        let script = ControlOutput.bashCompletion
        let start = try #require(script.range(of: "_giftunnel_words status"))
        let end = try #require(script.range(of: "return", range: start.upperBound..<script.endIndex))
        let commands = script[start.lowerBound..<end.lowerBound]
            .replacingOccurrences(of: "\\", with: " ").split(whereSeparator: \.isWhitespace).dropFirst()
        #expect(commands.count == CommandTable.names.count)
        for command in commands {
            if case .usage(let message) = ControlArguments.parse([String(command)]), message.hasPrefix("unknown command") {
                Issue.record("bash completion offers \(command)")
            }
            #expect(ControlOutput.zshCompletion.contains("'\(command):"), "zsh completion lacks \(command)")
        }
    }

    /// The zsh completion offers --help and --version first, without a title, then groups
    /// the commands as the help does, in its order.
    @Test func zshCompletionGroupsTheCommandsAsTheHelp() throws {
        let script = ControlOutput.zshCompletion
        let top = try #require(script.range(of: "_describe -t top-options '' top"))
        let first = try #require(script.range(of: "_describe -t tunnel-commands"))
        #expect(top.upperBound <= first.lowerBound)
        #expect(script[..<top.lowerBound].contains("'--help:") && script[..<top.lowerBound].contains("'--version:"))
        var from = top.upperBound
        for section in CommandSpec.Section.allCases {
            let describe = "'\(section.completionGroup)' group"
            let found = try #require(script.range(of: describe, range: from..<script.endIndex), "\(section)")
            let block = script[from..<found.lowerBound]
            for spec in CommandTable.commands where spec.section == section && spec.names != ["--version"] {
                #expect(block.contains("'\(spec.names[0]):"), "\(spec.names[0]) not in \(section.completionGroup)")
            }
            from = found.upperBound
        }
    }

    /// `log -f` starts with the same 50 lines as `log` (audit F-V10).
    @Test func followShowsFiftyLines() {
        #expect(CommandLineTool.followCommand(file: "/l", profile: nil) == ["/usr/bin/tail", "-F", "-n", "50", "/l"])
        let withProfile = CommandLineTool.followCommand(file: "/l", profile: "lab")
        #expect(withProfile[0] == "/bin/sh" && withProfile[3] == "/l" && withProfile[4] == "[lab:")
        #expect(withProfile[2].contains("tail -n 50") && withProfile[2].contains("tail -F -n 0"))
        #expect(!withProfile[2].contains("lab"))
    }

    /// Every option a command takes is offered by both completions (audit F-C1).
    @Test func completionsOfferEveryOption() {
        for spec in CommandTable.commands {
            let command = spec.names[0]
            for option in spec.options ?? [] {
                #expect(ControlOutput.zshCompletion.contains(option), "zsh: \(command) \(option)")
                #expect(ControlOutput.bashCompletion.contains(option), "bash: \(command) \(option)")
            }
        }
    }

    /// `status <profile> --state`: the words of `status --json`.
    @Test func stateWords() {
        #expect(ControlOutput.kind(.running(host: "gw", since: Date())) == "running")
        #expect(ControlOutput.kind(.stopped) == "off")
    }
}

/// A socket path in a new private folder under /tmp (sockaddr_un holds 104 bytes, so the
/// usual temporary folder is too deep).
func shortSocketPath() -> String {
    let folder = "/tmp/gt-\(UUID().uuidString.prefix(8))"
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    return folder + "/c.sock"
}

@Suite struct SingleInstanceTests {
    @Test func secondAcquireFailsUntilTheFirstIsReleased() throws {
        let path = NSTemporaryDirectory() + "gt-\(UUID().uuidString)/sub/app.lock"
        let first = try #require(try SingleInstance.acquire(path: path))
        #expect(try SingleInstance.acquire(path: path) == nil)
        close(first)
        // Another test may spawn a process at this moment: until its exec, the child holds
        // a copy of the descriptor, and so the lock (seen once in 2026-12). Retry briefly.
        var again = try SingleInstance.acquire(path: path)
        for _ in 0..<50 where again == nil {
            usleep(20_000)
            again = try SingleInstance.acquire(path: path)
        }
        close(try #require(again))
    }
}

@Suite struct CommandLineLinkTests {
    private func folder() -> String {
        let path = NSTemporaryDirectory() + "gt-link-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    @Test func installReportsAndRemoves() throws {
        let base = folder()
        let target = base + "/App/Giftunnel"
        try FileManager.default.createDirectory(atPath: base + "/App", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: target, contents: Data())
        let link = base + "/bin/giftunnel"

        #expect(CommandLineLink.status(at: link, target: target) == .absent)
        try CommandLineLink.install(at: link, target: target)
        #expect(CommandLineLink.status(at: link, target: target) == .installed)
        try CommandLineLink.remove(at: link)
        #expect(CommandLineLink.status(at: link, target: target) == .absent)
    }

    @Test func otherLinkIsReportedAndReplaced() throws {
        let base = folder()
        let target = base + "/App/Giftunnel"  // own folder: the file system ignores case
        try FileManager.default.createDirectory(atPath: base + "/App", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: target, contents: Data())
        let link = base + "/giftunnel"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: base + "/Old/Giftunnel")

        #expect(CommandLineLink.status(at: link, target: target) == .other(destination: base + "/Old/Giftunnel"))
        try CommandLineLink.install(at: link, target: target)
        #expect(CommandLineLink.status(at: link, target: target) == .installed)
    }

    @Test func aRegularFileIsNeverTouched() throws {
        let base = folder()
        let link = base + "/giftunnel"
        FileManager.default.createFile(atPath: link, contents: Data("#!/bin/sh\n".utf8))

        #expect(CommandLineLink.status(at: link, target: base + "/Giftunnel") == .notALink)
        #expect(throws: CommandLineLink.LinkError.notALink(link)) {
            try CommandLineLink.install(at: link, target: base + "/Giftunnel")
        }
        #expect(throws: CommandLineLink.LinkError.notALink(link)) { try CommandLineLink.remove(at: link) }
        #expect(FileManager.default.fileExists(atPath: link))
    }
}

@Suite struct AppBundleTests {
    @Test func bundleIsFoundThroughTheLink() throws {
        let base = NSTemporaryDirectory() + "gt-bundle-\(UUID().uuidString)"
        let macOS = base + "/Copy/Giftunnel.app/Contents/MacOS"
        try FileManager.default.createDirectory(atPath: macOS, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: macOS + "/Giftunnel", contents: Data())
        try FileManager.default.createDirectory(atPath: base + "/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: base + "/bin/giftunnel", withDestinationPath: macOS + "/Giftunnel")

        let found = try #require(CommandLineTool.appBundle(forExecutable: base + "/bin/giftunnel"))
        #expect(found.hasSuffix("/Copy/Giftunnel.app"))
    }

    @Test func executableOutsideABundle() {
        #expect(CommandLineTool.appBundle(forExecutable: "/usr/local/bin/giftunnel") == nil)
        #expect(CommandLineTool.appBundle(forExecutable: "/tmp/Contents/MacOS/Giftunnel") == nil)
    }
}

/// One profile per file: `export` / `import`, Export… / Import… (user 2026-12-02).
@Suite struct ProfileFileTests {
    private let lab = Config.Profile(name: "lab", port: 8082, autoRestart: true,
                                     candidates: [.init(host: "lab-gw", whenNetwork: "home")])

    @Test func fileNamesAreValidProfileNames() {
        let dir = URL(fileURLWithPath: "/cfg")
        #expect(ProfileFiles.file(named: "lab", configDirectory: dir)?.path == "/cfg/profiles/lab.json")
        #expect(ProfileFiles.file(named: "../x", configDirectory: dir) == nil)
        #expect(ProfileFiles.file(named: "", configDirectory: dir) == nil)
    }

    @Test func writeIsPrivateAndAsksBeforeReplacing() throws {
        let dir = try TempDir()
        let url = ProfileFiles.file(named: "lab", configDirectory: dir.url)!
        try ProfileFiles.write(lab, to: url, replace: false)
        #expect(try ProfileEdit.decodeProfile(json: String(contentsOf: url, encoding: .utf8)) == lab)
        let mode = { (path: String) in (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1 }
        #expect(try mode(url.path) == 0o600)
        #expect(try mode(url.deletingLastPathComponent().path) == 0o700)
        #expect(throws: ProfileFiles.ExportError.exists(url.path)) { try ProfileFiles.write(lab, to: url, replace: false) }
        var changed = lab
        changed.port = 9000
        try ProfileFiles.write(changed, to: url, replace: true)
        #expect(try ProfileEdit.decodeProfile(json: String(contentsOf: url, encoding: .utf8)).port == 9000)
    }

    /// An unfinished profile is exported anyway (user 2026-12-02); the mark is not written.
    @Test func unfinishedProfileIsExportedAsIs() throws {
        var unfinished = Config.Profile(name: "new-1", port: 8080, candidates: [])
        unfinished.automaticName = true
        let json = String(decoding: try ProfileFiles.encoded(unfinished), as: UTF8.self)
        #expect(!json.contains("automatic"))
        #expect(try ProfileEdit.decodeProfile(json: json).name == "new-1")
    }

    @Test func importAddsUnderAFreeName() throws {
        let json = String(decoding: try ProfileFiles.encoded(lab), as: UTF8.self)
        var config = Config(profiles: [lab])
        #expect(throws: ProfileEditError("a profile named \"lab\" already exists: import it with --name <name>", name: .taken("lab"))) {
            try ProfileEdit.importProfile(json: json, rename: nil).apply(to: &config)
        }
        #expect(throws: ProfileEditError.self) { try ProfileEdit.importProfile(json: json, rename: "my lab").apply(to: &config) }
        #expect(config.profiles.count == 1)
        // Its network is not in the config: imported, the problem said (Save blocked).
        let summary = try ProfileEdit.importProfile(json: json, rename: "lab2").apply(to: &config)
        #expect(config.profiles.map(\.name) == ["lab", "lab2"] && !config.profiles[1].automaticName)
        #expect(summary.contains("to fix before saving") && summary.contains("home"))
        #expect(throws: ProfileEditError.self) { try ProfileEdit.importProfile(json: "{}", rename: "x").apply(to: &config) }
    }

    @Test func parsing() {
        #expect(ControlArguments.parse(["export", "lab"]) == .remote(.export(profile: "lab", to: nil, replace: false), launch: true))
        #expect(ControlArguments.parse(["export", "lab", "--to", "x.json", "--force"])
                == .remote(.export(profile: "lab", to: "x.json", replace: true), launch: true))
        #expect(ControlArguments.parse(["import", "lab", "--name", "lab2"])
                == .remote(.edit(.importProfile(json: "lab", rename: "lab2")), launch: true))
        for bad in [["export"], ["export", "a", "b"], ["export", "a", "--to", "-"], ["import"], ["import", "--bogus"]] {
            guard case .usage = ControlArguments.parse(bad) else { Issue.record("\(bad) should be a usage error"); continue }
        }
    }

    /// The command line reads the file (a name: one of profiles/) and sends its content;
    /// `--to FILE` is made absolute from its folder.
    @Test func commandLineResolvesTheFiles() throws {
        let path = shortSocketPath()
        final class Box: @unchecked Sendable { var got: [ControlCommand] = []; var read: [String] = [] }
        let box = Box()
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { command, reply in
            box.got.append(command)
            reply(ControlResponse())
        }
        try server.start()
        defer { server.stop() }
        var env = CommandLineTool.Environment(
            out: { _ in }, err: { _ in }, readFile: { box.read.append($0); return "{json}" }, readStdin: { "{stdin}" },
            socketPath: path, configDirectory: URL(fileURLWithPath: "/cfg"),
            launchApp: { false }, launchTimeout: 0.3)
        env.currentDirectory = "/work"
        #expect(CommandLineTool.run(["import", "lab"], env) == ControlExit.ok)
        #expect(CommandLineTool.run(["import", "sub/lab.json", "--name", "x"], env) == ControlExit.ok)
        #expect(CommandLineTool.run(["import", "-"], env) == ControlExit.ok)
        #expect(CommandLineTool.run(["export", "lab", "--to", "out/lab.json"], env) == ControlExit.ok)
        for file in ["ssh/t.conf", "~/t.conf", "/etc/t.conf"] {
            #expect(CommandLineTool.run(["update", "lab", "host", "gw", "--config-file", file], env) == ControlExit.ok)
        }
        #expect(box.read == ["/cfg/profiles/lab.json", "/work/sub/lab.json"])
        #expect(box.got == [
            .edit(.importProfile(json: "{json}", rename: nil)),
            .edit(.importProfile(json: "{json}", rename: "x")),
            .edit(.importProfile(json: "{stdin}", rename: nil)),
            .export(profile: "lab", to: "/work/out/lab.json", replace: false),
            .edit(.host(.profile("lab"), host: "gw", HostChanges(configFile: .file("/work/ssh/t.conf")))),
            .edit(.host(.profile("lab"), host: "gw", HostChanges(configFile: .file("~/t.conf")))),
            .edit(.host(.profile("lab"), host: "gw", HostChanges(configFile: .file("/etc/t.conf")))),
        ])
    }
}

import Foundation
import Testing
@testable import GiftunnelCore

/// Force start (D31) and the record of launched ssh processes (§9).
@Suite struct ForceStartTests {
    private func occupied(_ h: Harness, pid: Int32 = 77) {
        h.probe.listening = [8080]
        h.probe.owners[8080] = [PortOwner(pid: pid, command: "ssh")]
        h.processes.portsByPid[pid] = 8080
    }

    @Test func forceTerminatesOwnerThenStarts() {
        let h = Harness()
        occupied(h)
        h.supervisor.start(Harness.cluster, as: .force)
        #expect(h.processes.terminated == [77])
        #expect(h.state() == .starting(host: "cluster"))
        #expect(h.launcher.launched.isEmpty)
        h.scheduler.advance(0.2)
        #expect(h.launcher.launched.map(\.host) == ["cluster"])
        #expect(h.logger.contains("force: SIGTERM sent to ssh (pid 77)"))
        #expect(h.logger.contains("port 8080 released"))
        h.becomeReady()
        #expect(h.state().isActive)
    }

    @Test func forceTerminatesEveryOwner() {
        let h = Harness()
        h.probe.listening = [8080]
        h.probe.owners[8080] = [PortOwner(pid: 77, command: "server"), PortOwner(pid: 78, command: "server")]
        h.processes.portsByPid[77] = 8080
        h.processes.portsByPid[78] = 8080
        h.supervisor.start(Harness.cluster, as: .force)
        #expect(h.processes.terminated == [77, 78])
        #expect(h.logger.contains("force: SIGTERM sent to server (pid 77), server (pid 78)"))
        h.scheduler.advance(0.2)
        #expect(h.launcher.launched.map(\.host) == ["cluster"])
    }

    @Test func forceFailsIfOwnerIgnoresSigterm() {
        let h = Harness()
        occupied(h)
        h.processes.stubborn = [77]
        h.supervisor.start(Harness.cluster, as: .force)
        h.scheduler.advance(Double(Config.Defaults().stopGraceSeconds) + 0.2)
        #expect(h.state() == .failed(reason: "Port 8080 still in use by ssh (pid 77) after SIGTERM"))
        #expect(h.processes.terminated == [77])
        #expect(h.launcher.launched.isEmpty)
    }

    @Test func forceWithoutKnownOwnerFails() {
        let h = Harness()
        h.probe.listening = [8080]
        h.supervisor.start(Harness.cluster, as: .force)
        #expect(h.state() == .failed(reason: "Port 8080 already in use"))
        #expect(h.processes.terminated.isEmpty)
    }

    @Test func plainStartNeverTerminates() {
        let h = Harness()
        occupied(h)
        h.supervisor.start(Harness.cluster)
        #expect(h.processes.terminated.isEmpty)
        #expect(h.state() == .failed(reason: "Port 8080 already in use by ssh (pid 77)"))
    }

    @Test func stopWhileWaitingForRelease() {
        let h = Harness()
        occupied(h)
        h.processes.stubborn = [77]
        h.supervisor.start(Harness.cluster, as: .force)
        h.supervisor.stop(port: 8080)
        h.scheduler.advance(30)
        #expect(h.state() == .stopped)
        #expect(h.launcher.launched.isEmpty)
    }

    @Test func launchesAndExitsAreRecorded() {
        let h = Harness()
        h.supervisor.start(Harness.cluster)
        let pid = h.launcher.launched[0].pid
        #expect(h.recorder.alive.map(\.pid) == [pid])
        let record = h.recorder.alive[0]
        #expect(record.port == 8080)
        #expect(record.profile == "cluster")
        #expect(record.arguments.first == h.launcher.launched[0].command.executable)
        #expect(record.arguments.last == "cluster")
        h.supervisor.stop(port: 8080)
        #expect(h.recorder.alive.isEmpty)
    }
}

@Suite struct StateStoreTests {
    private let record = TunnelRecord(pid: 4242, port: 8080, profile: "frontdoor",
                                      arguments: ["/usr/bin/ssh", "-N", "--", "frontdoor"])

    @Test func defaultLocation() {
        #expect(StateStore.defaultFileURL(homeDirectory: "/Users/me").path
            == "/Users/me/Library/Application Support/Giftunnel/state.json")
    }

    @Test func addRemoveAndReload() throws {
        let dir = try TempDir()
        let url = dir.file("sub/state.json")
        let store = StateStore(fileURL: url)
        #expect(store.load() == .missing)
        try store.add(record)
        try store.add(TunnelRecord(pid: 5, port: 8081, profile: "lab", arguments: ["/usr/bin/ssh"]))
        let other = StateStore(fileURL: url)
        #expect(other.load() == .loaded)
        #expect(other.state.tunnels.map(\.pid) == [4242, 5])
        try other.remove(pid: 4242)
        let third = StateStore(fileURL: url)
        third.load()
        #expect(third.state.tunnels.map(\.pid) == [5])
    }

    @Test func invalidOrOldFileIsReset() throws {
        let dir = try TempDir()
        let url = dir.file("state.json")
        try Data("{".utf8).write(to: url)
        let store = StateStore(fileURL: url)
        guard case .reset = store.load() else { Issue.record("expected reset"); return }
        try Data(#"{"version":1,"lastProfileByPort":{"8080":"frontdoor"}}"#.utf8).write(to: url)
        #expect(store.load() == .reset("unsupported version 1"))
        #expect(store.state.tunnels.isEmpty)
    }

    @Test func leftoversWithSameCommandLineAreTerminated() throws {
        let dir = try TempDir()
        let store = StateStore(fileURL: dir.file("state.json"))
        try store.add(record)
        try store.add(TunnelRecord(pid: 5, port: 8081, profile: "lab", arguments: ["/usr/bin/ssh", "lab"]))
        try store.add(TunnelRecord(pid: 6, port: 8082, profile: "gone", arguments: ["/usr/bin/ssh", "gone"]))
        let processes = FakeProcessTable()
        processes.argumentsByPid = [4242: record.arguments, 5: ["/Applications/Other.app/other"]]
        let logger = RecordingLogger()
        LeftoverTunnels.terminate(store: store, processes: processes, logger: logger)
        #expect(processes.terminatedGroups == [4242])
        #expect(processes.terminated.isEmpty)
        #expect(logger.contains("ssh left by a previous run (pid 4242) sent SIGTERM"))
        #expect(logger.contains("pid 5 now runs another command, left alone"))
        #expect(store.state.tunnels.isEmpty)
        let reloaded = StateStore(fileURL: dir.file("state.json"))
        reloaded.load()
        #expect(reloaded.state.tunnels.isEmpty)
    }

    @Test func recorderWritesTheStore() throws {
        let dir = try TempDir()
        let store = StateStore(fileURL: dir.file("state.json"))
        let recorder = StateTunnelRecorder(store: store, logger: RecordingLogger())
        recorder.didLaunch(record)
        #expect(store.state.tunnels == [record])
        recorder.didExit(pid: 4242)
        #expect(store.state.tunnels.isEmpty)
    }
}

@Suite struct ProcessTableTests {
    @Test func parseProcArgs() {
        var bytes: [UInt8] = []
        withUnsafeBytes(of: Int32(3)) { bytes += $0 }
        bytes += Array("/usr/bin/ssh".utf8) + [0, 0, 0]
        bytes += Array("/usr/bin/ssh".utf8) + [0] + Array("-N".utf8) + [0] + Array("host".utf8) + [0]
        bytes += Array("HOME=/x".utf8) + [0]
        #expect(SystemProcessTable.parseProcArgs(bytes) == ["/usr/bin/ssh", "-N", "host"])
        #expect(SystemProcessTable.parseProcArgs([1, 0]) == nil)
        #expect(SystemProcessTable.parseProcArgs(bytes.prefix(20).map { $0 }) == nil)
    }

    @Test func argumentsOfOwnProcess() {
        let table = SystemProcessTable()
        #expect(table.arguments(of: getpid()) == CommandLine.arguments)
        #expect(table.arguments(of: Int32.max) == nil)
        #expect(!table.terminate(pid: Int32.max))
    }
}

/// Cancel in an askpass dialog (§5.1) and the fallback marker (§8.2).
@Suite struct CancelAndFallbackTests {
    @Test func cancelAbandonsTheStartWithoutAlert() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)  // gw, then frontdoor
        h.launcher.last?.stderr(h.cancelLine)
        h.launcher.last?.exit(143)
        #expect(h.state() == .stopped)
        #expect(h.launcher.hosts == ["gw"])
        #expect(h.logger.contains("password prompt cancelled by the user, start abandoned"))
        #expect(!h.logger.contains("cancelled by the user ("))
    }

    @Test func cancelLineOfAnotherLaunchIsOnlyLogged() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        // A server banner cannot know the token of this launch.
        let fake = SSHCommandBuilder.cancelLine(token: "guessed")
        h.launcher.last?.stderr(fake)
        h.launcher.last?.exit(255)
        #expect(h.launcher.hosts == ["gw", "frontdoor"])
        #expect(h.state() == .starting(host: "frontdoor"))
        #expect(h.logger.messages.contains(fake))
    }

    @Test func cancelOnSecondCandidate() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.exit(255)  // gw fails
        h.launcher.last?.stderr(h.cancelLine)
        h.launcher.last?.exit(143)
        #expect(h.state() == .stopped)
        #expect(h.launcher.hosts == ["gw", "frontdoor"])
    }

    @Test func cancelFlagDoesNotLeakToTheNextStart() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.stderr(h.cancelLine)
        h.launcher.last?.exit(143)
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.exit(255)
        #expect(h.launcher.hosts == ["gw", "gw", "frontdoor"])
    }

    @Test func fallbackCandidateIsFlagged() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        #expect(!h.supervisor.usesFallback(port: 8080))
        h.launcher.last?.exit(255)  // gw fails
        h.becomeReady()
        #expect(h.state() == .running(host: "frontdoor", since: h.scheduler.now))
        #expect(h.supervisor.usesFallback(port: 8080))
        h.supervisor.stop(port: 8080)
        #expect(!h.supervisor.usesFallback(port: 8080))
    }

    @Test func skippedCandidateIsNotAFallback() {
        let h = Harness()
        h.outside()  // gw skipped (not on its LAN), frontdoor is the first eligible
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        #expect(h.launcher.hosts == ["frontdoor"])
        #expect(!h.supervisor.usesFallback(port: 8080))
    }

    @Test func directAndFallbackSymbols() {
        let direct = MenuProfileRow(profileName: "a", port: 1, state: .running(host: "h", since: Date()), inConfig: true)
        #expect(direct.connectionSymbol == nil)
        let detour = MenuProfileRow(profileName: "a", port: 1, state: .running(host: "h", since: Date()),
                                    inConfig: true, usesFallback: true)
        #expect(detour.connectionSymbol == "⎇")
        let connecting = MenuProfileRow(profileName: "a", port: 1, state: .reconnecting(host: "h"),
                                        inConfig: true, usesFallback: true)
        #expect(connecting.connectionSymbol == nil)
    }

    /// Real widths differ (→ 11.7 pt, ⎇ 12.6 pt): names start at the same x.
    @Test func namesAlignedWhateverTheSymbol() {
        let widths: [Character: Double] = ["→": 11.7, "⎇": 12.6, " ": 3.5, "\u{200A}": 0.5]
        let measure: (String) -> Double = { $0.reduce(0) { $0 + (widths[$1] ?? 8) } }
        let rows = [
            MenuProfileRow(profileName: "a", port: 1, state: .running(host: "h", since: Date()), inConfig: true),
            MenuProfileRow(profileName: "b", port: 2, state: .running(host: "h", since: Date()),
                           inConfig: true, usesFallback: true),
            MenuProfileRow(profileName: "c", port: 3, state: .stopped, inConfig: true),
        ]
        let starts = MenuContent.lines(rows, measure: measure).map { line in
            measure(String(line.title.prefix { $0 != Character(line.row.profileName) }))
        }
        #expect(starts.max()! - starts.min()! <= 0.5)
    }

    /// Names of the ⌥ lines start at the same x as the others, with any symbol set, even
    /// with symbols narrower than the emoji dots (↻ 10.6 pt, ▶ 10.3 pt, emoji 19 pt).
    @Test(arguments: [MenuSymbols(), MenuSymbols(restart: "↻", retry: "↺", forceStart: "▶")])
    func alternateLinesAligned(symbols: MenuSymbols) {
        let widths: [String: Double] = ["↻": 10.6, "▶": 10.3, "→": 11.7, "⎇": 12.6]
        let measure: (String) -> Double = { text in
            text.reduce(0) { sum, c in
                let s = String(c)
                if let w = widths[s] { return sum + w }
                if c == " " { return sum + 3.5 }
                if c == "\u{200A}" { return sum + 0.5 }
                return sum + (c.unicodeScalars.first!.properties.isEmojiPresentation || s.unicodeScalars.count > 1 ? 19 : 8)
            }
        }
        let rows = [
            MenuProfileRow(profileName: "a", port: 1, state: .running(host: "h", since: Date()), inConfig: true),
            MenuProfileRow(profileName: "b", port: 2, state: .failed(reason: "x"), inConfig: true),
            MenuProfileRow(profileName: "c", port: 3, state: .stopped, inConfig: true),
        ]
        let lines = MenuContent.lines(rows, measure: measure, symbols: symbols)
        func start(_ title: String, _ name: String) -> Double {
            measure(String(title.prefix { $0 != Character(name) }))
        }
        var starts = lines.map { start($0.title, $0.row.profileName) }
        starts += lines.compactMap { line in line.alternateTitle.map { start($0, line.row.profileName) } }
        #expect(starts.count == 5)
        #expect(starts.max()! - starts.min()! <= 0.5)
    }

    @Test func fallbackSymbolInLines() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.exit(255)
        h.becomeReady()
        let rows = MenuContent.rows(
            config: Config(profiles: [Harness.frontdoor, Harness.lab]),
            state: { h.supervisor.state(of: $0) },
            profileInUse: { h.supervisor.profile(on: $0) },
            usesFallback: { h.supervisor.usesFallback(port: $0) },
            knownPorts: h.supervisor.knownPorts
        )
        #expect(rows.map(\.usesFallback) == [true, false])
        let lines = MenuContent.lines(rows, measure: { Double($0.count) })
        #expect(lines[0].title.hasPrefix("🟢 ⎇ frontdoor "))
        #expect(lines[0].alternateTitle?.hasPrefix("♻️ ⎇ frontdoor ") == true)
        #expect(lines[1].title.hasPrefix("⚪   lab "))
    }
}

@Suite struct GlobalActionsTests {
    /// 8080 running, 8081 failed (port in use), 8082 stopped.
    private func harness() -> Harness {
        let backup = Config.Profile(name: "backup", port: 8082, candidates: [.init(host: "nas")])
        let h = Harness(config: Config(profiles: [Harness.frontdoor, Harness.lab, backup]))
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.probe.listening.insert(8081)
        h.supervisor.start(Harness.lab)
        h.probe.listening.remove(8081)
        h.supervisor.start(backup)
        h.supervisor.stop(port: 8082)
        return h
    }

    @Test func activeAndAlertPorts() {
        let h = harness()
        #expect(h.supervisor.activePorts == [8080])
        #expect(h.supervisor.alertPorts == [8081])
    }

    @Test func stopActiveLeavesAlerts() {
        let h = harness()
        h.supervisor.stopActive()
        #expect(h.state(8080) == .stopped)
        #expect(h.state(8081) == .failed(reason: "Port 8081 already in use"))
        #expect(h.supervisor.activePorts.isEmpty)
    }

    @Test func dismissAllLeavesActive() {
        let h = harness()
        h.supervisor.dismissAll()
        #expect(h.state(8081) == .stopped)
        #expect(h.state(8080).isActive)
        #expect(h.supervisor.alertPorts.isEmpty)
    }
}

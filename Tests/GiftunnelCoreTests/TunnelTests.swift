import Foundation
import Testing
@testable import GiftunnelCore

/// A supervisor wired to fakes. `gw` is the candidate on the router `home` (unless the
/// config names its own networks),
/// `frontdoor` the public one.
final class Harness {
    let scheduler = FakeScheduler()
    let launcher = FakeLauncher()
    let probe = FakeProbe()
    let network = FakeNetwork()
    let logger = RecordingLogger()
    let processes = FakeProcessTable()
    let recorder = FakeRecorder()
    let sshConfigs = FakeSSHConfigs()
    private(set) var changes: [Int] = []
    let supervisor: Supervisor

    static let frontdoor = Config.Profile(
        name: "frontdoor", port: 8080, autoRestart: true,
        candidates: [
            .init(host: "gw", whenNetwork: "home", connectTimeoutSeconds: 3),
            .init(host: "frontdoor"),
        ]
    )
    static let cluster = Config.Profile(name: "cluster", port: 8080, candidates: [.init(host: "cluster")])
    static let lab = Config.Profile(name: "lab", port: 8081, candidates: [.init(host: "lab-gateway")])

    init(config: Config = Config(profiles: [Harness.frontdoor, Harness.cluster, Harness.lab])) {
        let deps = Supervisor.Dependencies(
            launcher: launcher, probe: probe, network: network, scheduler: scheduler, logger: logger,
            askpassPath: "/askpass", askpassSocket: "/control.sock", baseEnvironment: [:], homeDirectory: "/Users/test",
            processes: processes, recorder: recorder, sshConfigs: sshConfigs
        )
        processes.probe = probe
        var config = config
        if config.networks.isEmpty { config.networks = homeNetworks }
        supervisor = Supervisor(config: config, dependencies: deps)
        supervisor.onChange = { [unowned self] port in self.changes.append(port) }
        supervisor.setPrimaryInterface("en0")
        atHome()
    }

    func atHome() {
        network.currentGateway = Gateway(interface: "en0", ip: "203.0.113.1", mac: homeMac)
    }

    func outside() {
        network.currentGateway = Gateway(interface: "en0", ip: "10.0.0.1", mac: otherMac)
    }

    /// A VPN takes the default route: no MAC.
    func behindVPN() {
        network.currentGateway = Gateway(interface: "utun4", ip: "10.8.0.1", mac: nil)
    }

    func state(_ port: Int = 8080) -> TunnelState {
        supervisor.state(of: port)
    }

    /// The ssh of the current attempt binds the port; the next poll sees it.
    func becomeReady(_ port: Int = 8080) {
        probe.listening.insert(port)
        if let ssh = launcher.alive.last {
            probe.owners[port] = [PortOwner(pid: ssh.pid, command: "ssh")]
        }
        scheduler.advance(0.2)
    }

    /// The current ssh dies on its own (port freed).
    func sshDies(_ code: Int32 = 255, port: Int = 8080) {
        probe.listening.remove(port)
        probe.owners[port] = nil
        launcher.alive.last?.exit(code)
    }

    /// Cancel line of the current ssh (askpass Cancel, §5.1).
    var cancelLine: String {
        launcher.last!.command.environment[SSHCommandBuilder.cancelLineVariable]!
    }

    var isRunning: Bool {
        if case .running = state() { return true }
        return false
    }
}

@Suite struct TunnelStartTests {
    /// Readiness checks every 200 ms for 2 s, then every second (Cost 2).
    @Test func readinessPollSlowsDownAfterTwoSeconds() {
        #expect((0..<10).allSatisfy { TunnelController.pollDelay(beforeCheck: $0) == 0.2 })
        #expect(TunnelController.pollDelay(beforeCheck: 10) == 1)
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        let before = h.probe.checks
        h.scheduler.advance(2.05)
        #expect(h.probe.checks - before == 10)
        h.scheduler.advance(3)
        #expect(h.probe.checks - before == 13)
        #expect(h.state() == .starting(host: "gw"))
        h.probe.listening.insert(8080)
        h.probe.owners[8080] = [PortOwner(pid: h.launcher.alive.last!.pid, command: "ssh")]
        h.scheduler.advance(1)
        #expect(h.state().isActive && h.state() != .starting(host: "gw"))
    }

    @Test func atHomeLANCandidateIsUsed() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        #expect(h.state() == .starting(host: "gw"))
        #expect(h.launcher.hosts == ["gw"])
        #expect(h.launcher.last?.command.arguments.contains("ConnectTimeout=3") == true)
        h.scheduler.advance(1)  // not ready yet: still polling, no timeout
        #expect(h.state() == .starting(host: "gw"))
        h.becomeReady()
        guard case .running(host: "gw", let since) = h.state() else {
            Issue.record("expected running via gw, got \(h.state())")
            return
        }
        #expect(since <= h.scheduler.now && since > h.scheduler.now.addingTimeInterval(-0.25))
        #expect(h.state().menuText == "Running")
        #expect(h.logger.contains("running via gw (en0 gateway 00:00:5e:00:53:01)"))
    }

    @Test func lanCandidateSkippedWhenWhenIpAbsent() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        #expect(h.launcher.hosts == ["frontdoor"])
        #expect(h.logger.contains("candidate gw skipped: not on network \"home\" (router)"))
        h.becomeReady()
        #expect(h.state() == .running(host: "frontdoor", since: h.scheduler.now))
    }

    @Test func lanCandidateFailsThenPublicUsed() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.stderr("ssh: connect to host 203.0.113.35 port 22: Operation timed out")
        h.launcher.last?.exit(255)
        #expect(h.launcher.hosts == ["gw", "frontdoor"])
        #expect(h.state() == .starting(host: "frontdoor"))
        #expect(h.logger.entries.contains(.init(level: .ssh, tag: .profile(name: "frontdoor", port: 8080),
                                                message: "ssh: connect to host 203.0.113.35 port 22: Operation timed out")))
        #expect(h.logger.contains("candidate gw failed: ssh exited (code 255)"))
        h.becomeReady()
        #expect(h.isRunning)
    }

    @Test func allCandidatesFailNoRetry() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.exit(255)
        h.launcher.last?.exit(255)
        #expect(h.state() == .failed(reason: "all candidates failed"))
        #expect(h.state().menuText == "Failed: all candidates failed")
        h.scheduler.advance(3600)
        #expect(h.launcher.launched.count == 2)
    }

    @Test func unlaunchableSshCountsAsFailedCandidate() {
        let h = Harness()
        h.launcher.unlaunchable = ["gw"]
        h.supervisor.start(Harness.frontdoor)
        #expect(h.launcher.hosts == ["frontdoor"])
        #expect(h.logger.contains("cannot run /usr/bin/ssh: launch refused"))
    }

    @Test func unwritableSSHConfigCountsAsFailedCandidate() {
        let h = Harness()
        h.sshConfigs.failing = true
        h.supervisor.start(Harness.frontdoor)
        #expect(h.launcher.launched.isEmpty)
        #expect(h.logger.contains("cannot read the config file"))
        #expect(h.state() == .failed(reason: "all candidates failed"))
    }

    @Test func candidateConfigFileGivesItsOwnFile() {
        let profile = Config.Profile(name: "cluster", port: 8080, candidates: [.init(host: "cluster", configFile: "~/c.conf")])
        let h = Harness(config: Config(profiles: [profile]))
        h.supervisor.start(profile)
        let args = h.launcher.last!.command.arguments
        let file = "/ssh/" + SSHConfigFile.name(configFile: "~/c.conf", homeDirectory: "/Users/test")
        #expect(Array(args.prefix(5)) == ["-D", "127.0.0.1:8080", "-N", "-F", file])
    }

    @Test func portAlreadyInUseFailsWithoutLaunching() {
        let h = Harness()
        h.probe.listening = [8080]
        h.probe.owners[8080] = [PortOwner(pid: 77, command: "python3")]
        h.supervisor.start(Harness.frontdoor)
        #expect(h.launcher.launched.isEmpty)
        #expect(h.state() == .failed(reason: "Port 8080 already in use by python3 (pid 77)"))
    }

    @Test func portInUseWithoutKnownOwner() {
        let h = Harness()
        h.probe.listening = [8080]
        h.supervisor.start(Harness.frontdoor)
        #expect(h.state() == .failed(reason: "Port 8080 already in use"))
    }

    @Test func commandUsesProfileFlags() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        let command = h.launcher.last!.command
        #expect(command.arguments.contains("PreferredAuthentications=publickey"))
        #expect(command.arguments.contains("127.0.0.1:8080"))
        #expect(command.environment["SSH_ASKPASS"] == "/askpass")
    }

    @Test func changesAreNotified() {
        let h = Harness()
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        #expect(h.changes == [8081, 8081])
    }
}

@Suite struct TunnelUnexpectedExitTests {
    private func running(_ profile: Config.Profile = Harness.frontdoor, config: Config? = nil) -> Harness {
        let h = config.map { Harness(config: $0) } ?? Harness()
        h.supervisor.start(profile)
        h.becomeReady(profile.port)
        return h
    }

    @Test func autoRestartOffFails() {
        let h = running(Harness.cluster)
        h.sshDies(255)
        #expect(h.state() == .failed(reason: "ssh exited (code 255)"))
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 1)
    }

    @Test func autoRestartOnSameNetworkRelaunchesFromFirstCandidate() {
        let h = running()
        h.sshDies()
        #expect(h.state() == .reconnecting(host: "gw"))
        #expect(h.state().menuText == "Reconnecting…")
        h.scheduler.advance(1.9)
        #expect(h.launcher.launched.count == 1)  // restart delay (D25) = 2 s
        h.scheduler.advance(0.1)
        #expect(h.launcher.hosts == ["gw", "gw"])
        #expect(h.state() == .reconnecting(host: "gw"))
        h.becomeReady()
        #expect(h.isRunning)
        #expect(h.logger.contains("relaunching in 2 s"))
    }

    @Test func relaunchAfterRunningOnSecondCandidateStartsFromFirst() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.exit(255)  // gw fails
        h.becomeReady()             // frontdoor runs
        h.sshDies()
        h.scheduler.advance(2)
        #expect(h.launcher.hosts == ["gw", "frontdoor", "gw"])
    }

    @Test func relaunchWhereAllCandidatesFailEndsFailed() {
        let h = running()
        h.sshDies()
        h.scheduler.advance(2)
        h.launcher.last?.exit(255)
        h.launcher.last?.exit(255)
        #expect(h.state() == .failed(reason: "all candidates failed"))
        h.scheduler.advance(3600)
        #expect(h.launcher.launched.count == 3)
    }

    @Test func networkChangedCuts() {
        let h = running()
        h.outside()
        h.sshDies()
        #expect(h.state() == .cut(reason: .networkChange))
        #expect(h.state().menuText == "Cut: network change")
        #expect(h.logger.contains("network changed: en0 gateway 00:00:5e:00:53:01 → en0 gateway 00:00:5e:00:53:99"))
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 1)
    }

    @Test func networkChangedWithoutCutRuleRelaunches() {
        var config = Config(profiles: [Harness.frontdoor])
        config.cutOn.networkChange = false
        let h = running(config: config)
        h.outside()
        h.sshDies()
        h.scheduler.advance(2)
        #expect(h.launcher.hosts == ["gw", "frontdoor"])
    }

    @Test func restartLoopGuard() {
        var config = Config(profiles: [Harness.frontdoor])
        config.defaults.maxRestarts = 2
        config.defaults.restartWindowMinutes = 5
        let h = running(config: config)
        for _ in 0..<2 {
            h.sshDies()
            h.scheduler.advance(2)
            h.becomeReady()
            #expect(h.isRunning)
        }
        h.sshDies()
        #expect(h.state() == .failed(reason: "restart loop"))
    }

    @Test func restartGuardWindowSlides() {
        var config = Config(profiles: [Harness.frontdoor])
        config.defaults.maxRestarts = 1
        config.defaults.restartWindowMinutes = 1
        let h = running(config: config)
        h.sshDies()
        h.scheduler.advance(2)
        h.becomeReady()
        h.scheduler.advance(60)  // first relaunch leaves the window
        h.sshDies()
        #expect(h.state() == .reconnecting(host: "gw"))
    }

    @Test func autoRestartToggledWhileRunningAppliesImmediately() {
        let h = running(Harness.cluster)
        var cluster = Harness.cluster
        cluster.autoRestart = true
        h.supervisor.updateConfig(Config(profiles: [Harness.frontdoor, cluster, Harness.lab]))
        h.sshDies()
        #expect(h.state() == .reconnecting(host: "cluster"))
        h.scheduler.advance(2)
        #expect(h.launcher.last?.command.arguments.contains("PreferredAuthentications=publickey") == true)
    }

    @Test func otherChangesApplyAtNextStart() {
        let h = running(Harness.lab)
        var lab = Harness.lab
        lab.candidates = [.init(host: "other")]
        h.supervisor.updateConfig(Config(profiles: [lab]))
        #expect(h.supervisor.profile(on: 8081)?.candidates.first?.host == "lab-gateway")
    }
}

@Suite struct TunnelStopTests {
    @Test func stopTerminatesWithoutRelaunch() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        let ssh = h.launcher.last!
        h.supervisor.stop(port: 8080)
        #expect(ssh.terminated)
        #expect(!ssh.killed)
        #expect(h.state() == .stopped)
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 1)
        #expect(!h.logger.contains("ssh exited"))
    }

    @Test func sigkillAfterGracePeriod() {
        let h = Harness()
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        let ssh = h.launcher.last!
        ssh.exitsOnTerminate = false
        h.supervisor.stop(port: 8081)
        #expect(ssh.terminated && !ssh.killed)
        #expect(h.supervisor.hasProcesses)
        h.scheduler.advance(2.9)
        #expect(!ssh.killed)
        h.scheduler.advance(0.1)  // stopGraceSeconds = 3
        #expect(ssh.killed)
        #expect(!h.supervisor.hasProcesses)
        #expect(h.state(8081) == .stopped)
    }

    @Test func stopDuringRestartDelayCancelsRelaunch() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.sshDies()
        h.supervisor.stop(port: 8080)
        h.scheduler.advance(10)
        #expect(h.launcher.launched.count == 1)
        #expect(h.state() == .stopped)
    }

    @Test func stopWhileConnectingStopsPolling() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.supervisor.stop(port: 8080)
        h.probe.listening.insert(8080)
        h.scheduler.advance(1)
        #expect(h.state() == .stopped)
    }

    @Test func stopAllWaitsForExits() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        h.launcher.launched.forEach { $0.exitsOnTerminate = false }
        var done = false
        h.supervisor.stopAll { done = true }
        #expect(!done)
        h.launcher.launched[0].exit(143)
        #expect(!done)
        h.scheduler.advance(3)  // the other one is killed after the grace period
        #expect(done)
        #expect(h.state(8080) == .stopped && h.state(8081) == .stopped)
    }

    @Test func stopAllGivesUpOnAProcessThatSurvivesSigkill() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        let stuck = h.launcher.launched[0]
        stuck.exitsOnTerminate = false
        stuck.exitsOnKill = false
        var calls = 0
        h.supervisor.stopAll { calls += 1 }
        h.scheduler.advance(3)
        #expect(stuck.killed)
        #expect(calls == 0)
        h.scheduler.advance(3)  // stopGraceSeconds (3) + quitKillWait (3)
        #expect(calls == 1)
        #expect(h.logger.messages.last == "ssh still alive after 6 s (pid \(stuck.pid)), quitting anyway")
        stuck.exit(137)  // dies later: completion not called twice
        #expect(calls == 1)
    }

    @Test func stopAllWithNothingRunningCompletesImmediately() {
        let h = Harness()
        var done = false
        h.supervisor.stopAll { done = true }
        #expect(done)
    }
}

@Suite struct TunnelSwitchTests {
    @Test func switchProfileOnSamePortStopsThenStarts() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        let first = h.launcher.last!
        h.probe.listening.remove(8080)  // freed when the first ssh exits
        h.supervisor.start(Harness.cluster)
        #expect(first.terminated)
        #expect(h.launcher.hosts == ["gw", "cluster"])
        #expect(h.supervisor.profile(on: 8080)?.name == "cluster")
        h.becomeReady()
        #expect(h.state() == .running(host: "cluster", since: h.scheduler.now))
    }

    @Test func switchWaitsForSlowExit() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        let first = h.launcher.last!
        first.exitsOnTerminate = false
        h.supervisor.start(Harness.cluster)
        #expect(h.launcher.launched.count == 1)
        #expect(h.state() == .starting(host: "cluster"))
        h.probe.listening.remove(8080)
        first.exit(143)
        #expect(h.launcher.hosts == ["gw", "cluster"])
    }

    @Test func otherPortsAreIndependent() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        #expect(h.isRunning)
        #expect(h.launcher.launched.allSatisfy { !$0.terminated })
        h.supervisor.stop(port: 8081)
        #expect(h.isRunning)
    }

    @Test func restartIsStartOfSameProfile() {
        let h = Harness()
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        h.probe.listening.remove(8081)
        h.supervisor.start(h.supervisor.profile(on: 8081)!)
        #expect(h.launcher.launched.count == 2)
        #expect(h.launcher.launched[0].terminated)
    }
}

@Suite struct TunnelCutAndSuspensionTests {
    @Test func cutAppliesToActiveTunnelsOnly() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)   // running
        h.becomeReady()
        h.supervisor.start(Harness.lab)         // starting
        h.supervisor.cutAll(.sleep(thresholdMinutes: 15))
        #expect(h.state(8080) == .cut(reason: .sleep(thresholdMinutes: 15)))
        #expect(h.state(8081) == .cut(reason: .sleep(thresholdMinutes: 15)))
        #expect(h.state().menuText == "Cut: sleep > 15 min")
        #expect(h.launcher.launched.allSatisfy { $0.terminated })
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 2)
    }

    @Test func cutDoesNotTouchStoppedOrFailed() {
        let h = Harness()
        h.probe.listening = [8080]
        h.supervisor.start(Harness.frontdoor)   // failed: port in use
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        h.supervisor.stop(port: 8081)           // stopped
        h.supervisor.cutAll(.userSwitch)
        #expect(h.state(8080) == .failed(reason: "Port 8080 already in use"))
        #expect(h.state(8081) == .stopped)
    }

    @Test func cutDuringRestartDelay() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.sshDies()
        h.supervisor.cutAll(.screenLock)
        h.scheduler.advance(10)
        #expect(h.state() == .cut(reason: .screenLock))
        #expect(h.launcher.launched.count == 1)
    }

    @Test func cutIfNetworkChanged() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        #expect(h.supervisor.cutIfNetworkChanged().isEmpty)
        h.behindVPN()
        h.supervisor.setPrimaryInterface("utun4")
        #expect(h.supervisor.cutIfNetworkChanged() == [8080])
        #expect(h.state() == .cut(reason: .networkChange))
        #expect(h.logger.contains("network changed: en0 gateway \(homeMac) → utun4 gateway not identified"))
    }

    /// A new start forgets the network of the previous run: a tunnel starting on another
    /// network is not cut by the next path event (seen 2026-12-03: retry on reconnect,
    /// then "network changed" two seconds later on the new network).
    @Test func newStartIsNotCutWithTheNetworkOfThePreviousRun() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.cutAll(.screenLock)
        h.sshDies(143)
        h.behindVPN()
        h.supervisor.setPrimaryInterface("utun4")
        h.supervisor.start(Harness.frontdoor)
        #expect(h.supervisor.cutIfNetworkChanged().isEmpty)
        #expect(h.state().isActive)
        h.becomeReady()
        #expect(h.supervisor.cutIfNetworkChanged().isEmpty)
        #expect(h.state().isActive)
    }

    @Test func exitsDuringSuspensionAreQueuedAndHandledOnResume() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.suspend()
        h.sshDies()
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 1)
        #expect(h.logger.contains("exit queued until resume"))
        h.supervisor.resume()
        #expect(h.state() == .reconnecting(host: "gw"))
        h.scheduler.advance(2)
        #expect(h.launcher.launched.count == 2)
    }

    @Test func queuedExitWithNetworkChangeIsCutOnResume() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.suspend()
        h.sshDies()
        h.outside()
        h.supervisor.resume()
        #expect(h.state() == .cut(reason: .networkChange))
    }

    @Test func cutDuringSuspensionDropsQueuedExit() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.suspend()
        h.sshDies()
        h.supervisor.cutAll(.sleep(thresholdMinutes: 15))
        h.supervisor.resume()
        h.scheduler.advance(60)
        #expect(h.state() == .cut(reason: .sleep(thresholdMinutes: 15)))
        #expect(h.launcher.launched.count == 1)
    }

    @Test func restartDelayEndingDuringSuspensionWaitsForResume() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.sshDies()
        h.supervisor.suspend()
        h.scheduler.advance(10)
        #expect(h.launcher.launched.count == 1)
        h.supervisor.resume()
        #expect(h.launcher.launched.count == 2)
    }

    @Test func exitWithoutNetworkIsACutRelaunchedWhenItIsBack() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.suspend(.noNetwork)
        h.sshDies()
        #expect(h.state() == .cut(reason: .networkLost))
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 1)
        h.supervisor.resume()
        #expect(h.state() == .reconnecting(host: "gw"))
        h.scheduler.advance(2)
        #expect(h.launcher.launched.count == 2)
    }

    @Test func exitWithoutNetworkFailsAtOnceWithoutAutoRestart() {
        let h = Harness()
        h.supervisor.start(Harness.lab)
        h.becomeReady(8081)
        h.supervisor.suspend(.noNetwork)
        h.launcher.last?.exit(255)
        #expect(h.state(8081) == .failed(reason: "ssh exited (code 255) without network"))
        h.supervisor.resume()
        h.scheduler.advance(60)
        #expect(h.state(8081) == .failed(reason: "ssh exited (code 255) without network"))
    }

    @Test func aCutByALostNetworkIsReplacedOrDismissedWithoutRelaunch() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.suspend(.noNetwork)
        h.sshDies()
        h.supervisor.cutAll(.userSwitch)
        #expect(h.state() == .cut(reason: .userSwitch))
        h.supervisor.resume()
        h.scheduler.advance(60)
        #expect(h.launcher.launched.count == 1)

        let d = Harness()
        d.supervisor.start(Harness.frontdoor)
        d.becomeReady()
        d.supervisor.suspend(.noNetwork)
        d.sshDies()
        d.supervisor.dismiss(port: 8080)
        d.supervisor.resume()
        d.scheduler.advance(60)
        #expect(d.state() == .stopped)
        #expect(d.launcher.launched.count == 1)
    }

    @Test func cutReasonTexts() {
        #expect(CutReason.sleep(thresholdMinutes: 15).description == "sleep > 15 min")
        #expect(CutReason.sleep(thresholdMinutes: 0).description == "sleep")
        #expect(CutReason.screenLock.description == "screen locked")
        #expect(CutReason.screensaver.description == "screensaver")
        #expect(CutReason.userSwitch.description == "user switch")
        #expect(CutReason.networkLost.description == "network lost")
        #expect(TunnelState.stopped.menuText == "Off")
        #expect(TunnelState.starting(host: "gw").menuText == "Connecting to gw…")
    }
}

/// The process answering on the port must be the tunnel's ssh (§4.1, §4.2).
@Suite struct PortOwnerCheckTests {
    @Test func anotherProcessOnThePortFailsTheStart() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        let ssh = h.launcher.last!
        // Another program binds the port while ssh is still authenticating.
        h.probe.listening.insert(8080)
        h.probe.owners[8080] = [PortOwner(pid: 77, command: "python3")]
        h.scheduler.advance(0.2)
        #expect(h.state() == .failed(reason: "Port 8080 already in use by python3 (pid 77)"))
        #expect(ssh.terminated)
        h.scheduler.advance(3600)
        #expect(h.launcher.launched.count == 1)
    }

    @Test func invisibleOwnerFailsTheStart() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        h.probe.listening.insert(8080)
        h.probe.owners[8080] = []  // e.g. a process of another user
        h.scheduler.advance(0.2)
        #expect(h.state() == .failed(reason: "Port 8080 already in use"))
    }

    @Test func failedLookupStillReachesRunning() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        h.probe.listening.insert(8080)  // no owner known: the lookup fails
        h.scheduler.advance(0.2)
        #expect(h.isRunning)
        #expect(h.logger.contains("cannot check which process listens on port 8080"))
    }

    @Test func runningOnlyOnceTheLookupAnswers() {
        let h = Harness()
        h.outside()
        h.probe.deferLookups = true
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        #expect(h.state() == .starting(host: "frontdoor"))
        h.probe.answerLookups()
        #expect(h.isRunning)
    }

    @Test func staleLookupIsIgnored() {
        let h = Harness()
        h.outside()
        h.probe.deferLookups = true
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.stop(port: 8080)
        h.probe.answerLookups()
        #expect(h.state() == .stopped)
    }

    @Test func busyPortLookupIgnoredAfterStop() {
        let h = Harness()
        h.probe.listening = [8080]
        h.probe.owners[8080] = [PortOwner(pid: 77, command: "python3")]
        h.probe.deferLookups = true
        h.supervisor.start(Harness.frontdoor)
        #expect(h.state() == .starting(host: "gw"))
        h.supervisor.stop(port: 8080)
        h.probe.answerLookups()
        #expect(h.state() == .stopped)
        #expect(h.launcher.launched.isEmpty)
    }

    @Test func relaunchFailsWhenThePortWasTaken() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.sshDies()
        #expect(h.state() == .reconnecting(host: "frontdoor"))
        h.probe.listening.insert(8080)
        h.probe.owners[8080] = [PortOwner(pid: 88, command: "ssh")]
        h.scheduler.advance(Double(Config.Defaults().restartDelaySeconds))
        #expect(h.state() == .failed(reason: "Port 8080 already in use by ssh (pid 88)"))
        #expect(h.launcher.launched.count == 1)
    }

    @Test func relaunchWhenThePortIsFree() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.sshDies()
        h.scheduler.advance(Double(Config.Defaults().restartDelaySeconds))
        #expect(h.state() == .reconnecting(host: "frontdoor"))
        #expect(h.launcher.launched.count == 2)
    }
}

@Suite struct StartRequestLogTests {
    /// Each kind of start is named in the log (restart is not a "start").
    @Test(arguments: [
        (StartRequest.start, "start requested"),
        (.restart, "restart requested"),
        (.retry, "retry requested"),
        (.force, "force start requested"),
        (.reconnect, "retry on reconnect"),
        (.launch, "start at launch"),
    ])
    func logLine(request: StartRequest, text: String) {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor, as: request)
        #expect(h.logger.messages.contains(text))
        let others = ["start requested", "restart requested", "retry requested", "force start requested",
                      "retry on reconnect", "start at launch"].filter { $0 != text }
        #expect(h.logger.messages.allSatisfy { !others.contains($0) })
    }
}

/// Who asked for an action: the source of its log line (§10).
@Suite struct LogSourceTests {
    private func source(_ h: Harness, of message: String) -> LogSource?? {
        h.logger.entries.last { $0.message == message }.map(\.source)
    }

    @Test func originIsTheSourceOfTheLine() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor, from: .term)
        #expect(source(h, of: "start requested") == .some(.term))
        h.becomeReady()
        h.supervisor.stop(port: 8080, from: .menu)
        #expect(source(h, of: "stop requested") == .some(.menu))
        h.supervisor.start(Harness.frontdoor, as: .restart, from: .keys)
        #expect(source(h, of: "restart requested") == .some(.keys))
    }

    @Test func allActionsCarryTheOrigin() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
        h.supervisor.stopActive(from: .term)
        #expect(source(h, of: "stop requested") == .some(.term))
        h.probe.listening = [8081]
        h.supervisor.start(Harness.lab)                      // fails: port in use
        h.supervisor.dismissAll(from: .menu)
        #expect(source(h, of: "alert dismissed") == .some(.menu))
    }

    /// Automatic starts are `(auto)`; the lines that follow a request have no source.
    @Test func automaticStartsAndConsequences() {
        let h = Harness()
        h.outside()
        h.supervisor.start(Harness.frontdoor, as: .launch)
        #expect(source(h, of: "start at launch") == .some(.auto))
        #expect(h.logger.entries.filter { $0.message.hasPrefix("starting ssh") }.allSatisfy { $0.source == nil })
        let other = Harness()
        other.supervisor.start(Harness.frontdoor)
        #expect(source(other, of: "start requested") == .some(nil))
    }
}


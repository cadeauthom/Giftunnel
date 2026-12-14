import Foundation
import GiftunnelAskpassKit

/// Everything a `TunnelController` needs from its owner (the `Supervisor`).
protocol TunnelContext: AnyObject {
    var config: Config { get }
    var isSuspended: Bool { get }
    var suspendCause: SuspendCause? { get }
    var launcher: ProcessLauncher { get }
    var probe: PortProbe { get }
    var processes: ProcessTable { get }
    var recorder: TunnelRecorder? { get }
    var selector: CandidateSelector { get }
    var scheduler: Scheduler { get }
    var logger: LogSink { get }
    func makeCommand(profile: Config.Profile, candidate: Config.Candidate) throws -> SSHCommand
    func currentFingerprint() -> NetworkFingerprint
    func controllerDidChange(_ controller: TunnelController, from old: TunnelState)
    func controllerProcessesDidExit(_ controller: TunnelController)
}

/// State machine of the tunnel of one port (ARCHITECTURE §4). Runs at most one
/// profile. All methods and callbacks run on the same serial context.
final class TunnelController {
    static let pollInterval: TimeInterval = 0.2
    /// Port readiness check: every `pollInterval` for the first 2 s of an attempt (a
    /// key-based login is ready by then), then every `slowPollInterval` (a password
    /// dialog or a slow network may last minutes).
    static let slowPollInterval: TimeInterval = 1
    static let fastPolls = 10

    /// Delay before readiness check number `count` (0 for the first) of an attempt.
    static func pollDelay(beforeCheck count: Int) -> TimeInterval {
        count < fastPolls ? pollInterval : slowPollInterval
    }

    let port: Int
    private unowned let context: TunnelContext

    private(set) var state: TunnelState = .stopped {
        didSet { if state != oldValue { context.controllerDidChange(self, from: oldValue) } }
    }

    /// Profile currently (or last) handled on this port.
    private(set) var profile: Config.Profile?

    /// The current attempt was asked by someone (menu, command line, window, shortcut),
    /// who sees its outcome: false for an auto connect start, a relaunch after an
    /// unexpected exit and a cut (notifications, §8.4).
    private(set) var attended = false

    /// ssh of the current attempt (starting, reconnecting or running).
    private var process: TunnelProcess?
    private var candidateIndex = 0
    private var host = ""
    private var isRelaunch = false
    /// The user cancelled an askpass prompt of the current ssh (§5.1): in the dialog
    /// (`.dial`) or in the terminal (`.term`).
    private var cancelledByUser: LogSource?
    /// Cancel line of the current ssh (with its own token).
    private var cancelLine: String?
    /// Askpass token of the current ssh (`GIFTUNNEL_ASKPASS_TOKEN`), when askpass can ask
    /// the app (§5.1).
    private(set) var askpassToken: String?
    /// A candidate of the current start (or relaunch) failed before the one in use.
    private var fellBack = false

    /// Terminated processes not exited yet, with their SIGKILL timers.
    private var dying: [(process: TunnelProcess, killTimer: Cancellable)] = []
    /// Start requested while a previous ssh of this port was still exiting.
    private var pendingStart: (profile: Config.Profile, force: Bool)?

    private var pollTimer: Cancellable?
    /// Readiness checks scheduled for the current attempt.
    private var pollCount = 0
    private var restartTimer: Cancellable?
    /// Force start: waiting for the port owner to exit after SIGTERM.
    private var releaseTimer: Cancellable?
    private var recordedFingerprint: NetworkFingerprint?
    /// Changes whenever pending work becomes stale (new ssh, stop, cut…): a port owner
    /// lookup answering for an older value is ignored.
    private var generation = 0
    private var relaunchDates: [Date] = []

    /// Exit code of an unexpected exit received while suspended (§6.3).
    private var queuedExit: Int32?
    /// The restart delay ended while suspended: relaunch on resume.
    private var relaunchOnResume = false

    init(port: Int, context: TunnelContext) {
        self.port = port
        self.context = context
    }

    /// True while an ssh of this port is alive (current or exiting).
    var hasProcesses: Bool {
        process != nil || !dying.isEmpty
    }

    /// pids of the ssh processes still alive (current and exiting).
    var processIDs: [Int32] {
        (process.map { [$0.pid] } ?? []) + dying.map(\.process.pid)
    }

    /// Active through a candidate tried after another one failed (menu marker, §8.2).
    var usesFallback: Bool {
        state.isActive && fellBack
    }

    var fingerprintAtRunning: NetworkFingerprint? {
        recordedFingerprint
    }

    // MARK: Commands

    /// Starts `profile`, stopping the current one first (D5). With `.force`, a process
    /// already listening on the port gets SIGTERM first (D31). `request` also names
    /// the start in the log.
    func start(_ profile: Config.Profile, request: StartRequest = .start, origin: LogSource? = nil) {
        let force = request.force
        if let previous = self.profile, previous.name != profile.name, state.isActive || hasProcesses {
            // Logged under the profile switched out: the next line is the new one's.
            log(.info, "stop: \(profile.name) starts on this port")
        }
        self.profile = profile
        attended = !request.isAutomatic
        log(.info, request.logText, from: origin ?? (request.isAutomatic ? .auto : nil))
        endActivity()
        relaunchDates = []
        // A new run: the network of the previous one no longer applies (§7).
        recordedFingerprint = nil
        if dying.isEmpty {
            beginStart(force: force)
        } else {
            pendingStart = (profile, force)
            state = .starting(host: profile.candidates.first?.host ?? "")
        }
    }

    /// Stops the tunnel; no relaunch.
    func stop(origin: LogSource? = nil) {
        guard state != .stopped || hasProcesses else { return }
        log(.info, "stop requested", from: origin)
        endActivity()
        state = .stopped
    }

    /// Acknowledges a `failed` or `cut` state: back to `stopped` (D26).
    func dismiss(origin: LogSource? = nil) {
        switch state {
        case .failed, .cut:
            log(.info, "alert dismissed", from: origin)
            queuedExit = nil  // a tunnel cut by a lost network is no longer relaunched
            state = .stopped
        default:
            break
        }
    }

    /// Kills an active tunnel because of a system event; no relaunch (D11). Also
    /// replaces a cut by a lost network that waits for it (§6.3): no relaunch then.
    func cut(_ reason: CutReason) {
        guard state.isActive || queuedExit != nil else { return }
        log(.info, "cut: \(reason)", from: .auto)
        endActivity()
        attended = false
        state = .cut(reason: reason)
    }

    /// End of a suspension: handle what was queued (§6.3).
    func resume() {
        if let code = queuedExit {
            queuedExit = nil
            handleUnexpectedExit(code: code)
        } else if relaunchOnResume {
            relaunchOnResume = false
            relaunch()
        }
    }

    /// The config changed: `autoRestart` of the running profile applies immediately,
    /// everything else at the next start.
    func configDidChange(_ config: Config) {
        guard let current = profile,
              let updated = config.profiles.first(where: { $0.name == current.name && $0.port == port })
        else { return }
        profile?.autoRestart = updated.autoRestart
    }

    // MARK: Start sequence (§4.1)

    private func beginStart(force: Bool) {
        guard profile != nil else { return }
        guard context.probe.isAcceptingConnections(port: port) else {
            tryCandidates(from: 0, relaunch: false)
            return
        }
        state = .starting(host: profile?.candidates.first?.host ?? "")
        lookUpOwners { [weak self] owners in
            self?.portInUse(owners: owners ?? [], force: force)
        }
    }

    /// The port was busy at start: fail, or with `force` SIGTERM its owners (D31).
    private func portInUse(owners: [PortOwner], force: Bool) {
        let reason = portInUseReason(owners)
        guard force, !owners.isEmpty else {
            fail(reason)
            return
        }
        for owner in owners {
            guard context.processes.terminate(pid: owner.pid) else {
                fail("\(reason), cannot send SIGTERM")
                return
            }
        }
        let list = PortOwner.list(owners)
        log(.info, "force: SIGTERM sent to \(list)")
        let deadline = context.scheduler.now
            .addingTimeInterval(TimeInterval(context.config.defaults.stopGraceSeconds))
        waitForRelease(owner: list, deadline: deadline)
    }

    /// `Port 8080 already in use by ssh (pid 42)`.
    private func portInUseReason(_ owners: [PortOwner]?) -> String {
        var reason = "Port \(port) already in use"
        if let owners, !owners.isEmpty { reason += " by \(PortOwner.list(owners))" }
        return reason
    }

    /// Looks up the owners of the port; `completion` is dropped if the work became stale
    /// meanwhile (stop, cut, new start, ssh exited).
    private func lookUpOwners(_ completion: @escaping ([PortOwner]?) -> Void) {
        let expected = generation
        context.probe.owners(port: port) { [weak self] owners in
            guard let self, self.generation == expected else { return }
            completion(owners)
        }
    }

    /// Polls the port until the owner released it, or fails at `deadline` (no SIGKILL).
    private func waitForRelease(owner: String, deadline: Date) {
        releaseTimer = context.scheduler.schedule(after: Self.pollInterval) { [weak self] in
            guard let self else { return }
            self.releaseTimer = nil
            if !self.context.probe.isAcceptingConnections(port: self.port) {
                self.log(.info, "port \(self.port) released")
                self.tryCandidates(from: 0, relaunch: false)
            } else if self.context.scheduler.now >= deadline {
                self.fail("Port \(self.port) still in use by \(owner) after SIGTERM")
            } else {
                self.waitForRelease(owner: owner, deadline: deadline)
            }
        }
    }

    private func tryCandidates(from start: Int, relaunch: Bool) {
        guard let profile else { return }
        if start == 0 { fellBack = false }
        var index = start
        while index < profile.candidates.count {
            let (next, skipped) = context.selector.next(in: profile.candidates, networks: context.config.networks, from: index)
            for s in skipped { log(.info, "candidate \(s.host) skipped: \(s.reason)") }
            guard let found = next else { break }
            let candidate = profile.candidates[found]
            if launch(candidate, index: found, relaunch: relaunch) { return }
            fellBack = true
            index = found + 1
        }
        fail("all candidates failed")
    }

    /// Launches ssh for `candidate`; false if it could not be started at all.
    private func launch(_ candidate: Config.Candidate, index: Int, relaunch: Bool) -> Bool {
        guard let profile else { return false }
        let command: SSHCommand
        let launched: TunnelProcess
        do {
            command = try context.makeCommand(profile: profile, candidate: candidate)
        } catch {
            log(.error, "\(error)")
            return false
        }
        do {
            launched = try context.launcher.launch(
                command,
                onStderrLine: { [weak self] line in self?.stderrLine(line) },
                onExit: { [weak self] process, code in self?.processDidExit(process, code: code) }
            )
        } catch {
            log(.error, "cannot run \(command.executable): \(error.localizedDescription)")
            return false
        }
        process = launched
        generation += 1
        cancelledByUser = nil
        cancelLine = command.environment[SSHCommandBuilder.cancelLineVariable]
        askpassToken = command.environment[AskpassEnvironment.tokenVariable]
        context.recorder?.didLaunch(TunnelRecord(
            pid: launched.pid, port: port, profile: profile.name,
            arguments: [command.executable] + command.arguments
        ))
        candidateIndex = index
        host = candidate.host
        isRelaunch = relaunch
        state = relaunch ? .reconnecting(host: candidate.host) : .starting(host: candidate.host)
        log(.info, "starting ssh to \(candidate.host) (pid \(launched.pid))")
        pollCount = 0
        schedulePoll()
        return true
    }

    private func schedulePoll() {
        let delay = Self.pollDelay(beforeCheck: pollCount)
        pollCount += 1
        pollTimer = context.scheduler.schedule(after: delay) { [weak self] in
            self?.poll()
        }
    }

    private func poll() {
        guard let current = process else { return }
        guard context.probe.isAcceptingConnections(port: port) else {
            schedulePoll()
            return
        }
        pollTimer = nil
        // Something answers: check it is this ssh, not another process that took the
        // port while ssh was authenticating (§4.1).
        lookUpOwners { [weak self] owners in
            self?.portAnswered(owners: owners, ssh: current)
        }
    }

    private func portAnswered(owners: [PortOwner]?, ssh: TunnelProcess) {
        guard process === ssh else { return }
        if let owners, !owners.contains(where: { $0.pid == ssh.pid }) {
            // ssh cannot bind the port (ExitOnForwardFailure): give up this start.
            let reason = portInUseReason(owners.isEmpty ? nil : owners)
            endActivity()
            fail(reason)
            return
        }
        if owners == nil { log(.warn, "cannot check which process listens on port \(port)") }
        recordedFingerprint = context.currentFingerprint()
        state = .running(host: host, since: context.scheduler.now)
        log(.info, "running via \(host) (\(recordedFingerprint!))")
    }

    // MARK: Exits (§4.2, §4.3)

    private func processDidExit(_ exited: TunnelProcess, code: Int32) {
        context.recorder?.didExit(pid: exited.pid)
        if let i = dying.firstIndex(where: { $0.process === exited }) {
            dying[i].killTimer.cancel()
            dying.remove(at: i)
            if dying.isEmpty {
                if let pending = pendingStart {
                    pendingStart = nil
                    profile = pending.profile
                    beginStart(force: pending.force)
                }
                if !hasProcesses { context.controllerProcessesDidExit(self) }
            }
            return
        }
        guard exited === process else { return }
        process = nil
        pollTimer?.cancel()
        pollTimer = nil

        switch state {
        case .starting, .reconnecting:
            if let source = cancelledByUser {
                log(.info, "password prompt cancelled by the user, start abandoned", from: source)
                state = .stopped
                break
            }
            log(.warn, "candidate \(host) failed: ssh exited (code \(code))")
            fellBack = true
            tryCandidates(from: candidateIndex + 1, relaunch: isRelaunch)
        case .running:
            log(.warn, "ssh exited (code \(code))")
            switch context.suspendCause {
            case .noNetwork:
                networkLost(code: code)
            case .sleep:
                queuedExit = code
                log(.info, "exit queued until resume", from: .auto)
            case nil:
                handleUnexpectedExit(code: code)
            }
        case .stopped, .failed, .cut:
            break
        }
        if !hasProcesses { context.controllerProcessesDidExit(self) }
    }

    /// ssh died while there is no network (§6.3): with `autoRestart`, a cut relaunched
    /// when the network is back (the exit is handled then); else a failure at once.
    private func networkLost(code: Int32) {
        attended = false
        guard profile?.autoRestart == true else {
            fail("ssh exited (code \(code)) without network")
            return
        }
        queuedExit = code
        log(.info, "cut: \(CutReason.networkLost), relaunch when the network is back", from: .auto)
        state = .cut(reason: .networkLost)
    }

    private func handleUnexpectedExit(code: Int32) {
        guard let profile else { return }
        // ssh died on its own: what follows (failure, cut, relaunch) happens unattended.
        attended = false
        guard profile.autoRestart else {
            fail("ssh exited (code \(code))")
            return
        }
        let config = context.config
        if config.cutOn.networkChange, let recorded = recordedFingerprint {
            let current = context.currentFingerprint()
            if current != recorded {
                log(.info, "network changed: \(recorded) → \(current)", from: .syst)
                log(.info, "cut: \(CutReason.networkChange)", from: .auto)
                state = .cut(reason: .networkChange)
                return
            }
        }
        let now = context.scheduler.now
        let window = TimeInterval(config.defaults.restartWindowMinutes * 60)
        relaunchDates.removeAll { now.timeIntervalSince($0) >= window }
        guard relaunchDates.count < config.defaults.maxRestarts else {
            fail("restart loop")
            return
        }
        relaunchDates.append(now)
        let delay = TimeInterval(config.defaults.restartDelaySeconds)
        state = .reconnecting(host: host)
        log(.info, "relaunching in \(config.defaults.restartDelaySeconds) s", from: .auto)
        restartTimer = context.scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.restartTimer = nil
            if self.context.isSuspended {
                self.relaunchOnResume = true
            } else {
                self.relaunch()
            }
        }
    }

    /// §4.2 step 5: relaunch from the first candidate, unless another process took the
    /// port meanwhile (that needs a Force start, D31).
    private func relaunch() {
        guard context.probe.isAcceptingConnections(port: port) else {
            tryCandidates(from: 0, relaunch: true)
            return
        }
        lookUpOwners { [weak self] owners in
            guard let self else { return }
            self.fail(self.portInUseReason(owners))
        }
    }

    /// Cancels timers and pending work and terminates the current ssh (expected exit).
    private func endActivity() {
        generation += 1
        pollTimer?.cancel()
        pollTimer = nil
        restartTimer?.cancel()
        restartTimer = nil
        releaseTimer?.cancel()
        releaseTimer = nil
        pendingStart = nil
        queuedExit = nil
        relaunchOnResume = false
        if let current = process {
            process = nil
            terminate(current)
        }
    }

    /// SIGTERM, then SIGKILL after `stopGraceSeconds` if still alive.
    private func terminate(_ target: TunnelProcess) {
        let grace = TimeInterval(context.config.defaults.stopGraceSeconds)
        let timer = context.scheduler.schedule(after: grace) { [weak self, weak target] in
            guard let self, let target, self.dying.contains(where: { $0.process === target }) else { return }
            self.log(.warn, "ssh (pid \(target.pid)) still alive after \(Int(grace)) s, sending SIGKILL")
            target.kill()
        }
        dying.append((target, timer))
        target.terminate()
    }

    private func stderrLine(_ line: String) {
        if let cancelLine, line == cancelLine {
            cancelledByUser = .dial
        } else if let cancelLine, line == cancelLine + AskpassEnvironment.terminalCancelSuffix {
            cancelledByUser = .term
        } else {
            log(.ssh, line)
        }
    }

    private func fail(_ reason: String) {
        log(.error, "failed: \(reason)")
        state = .failed(reason: reason)
    }

    private func log(_ level: LogLevel, _ message: String, from source: LogSource? = nil) {
        context.logger.log(level, .profile(name: profile?.name ?? "?", port: port), message, from: source)
    }
}

/// Why a tunnel is started: written in the log, and `.force` frees the port first (D31).
public enum StartRequest: Equatable, Sendable {
    /// The request of a menu line's action; nil for `stop` and `dismiss`.
    public init?(_ action: MenuProfileRow.Action) {
        switch action {
        case .start: self = .start
        case .forceStart: self = .force
        case .restart: self = .restart
        case .retry: self = .retry
        case .stop, .dismiss: return nil
        }
    }

    /// Menu click on a stopped line, CLI `start`.
    case start
    /// ⌥ click on an active line (♻️), "Restart all".
    case restart
    /// ⌥ click on an alert line whose port is free (💫).
    case retry
    /// ⌥ click on an alert line whose port is in use (💢).
    case force
    /// Auto connect: retry on reconnect (§6.4).
    case reconnect
    /// Auto connect: start when the app launches (§6.5).
    case launch
    /// Auto connect: retry every 10 min while in alert (§6.4).
    case periodic

    var force: Bool { self == .force }

    /// Started by the app on its own (auto connect): logged as `(auto)`.
    var isAutomatic: Bool { self == .reconnect || self == .launch || self == .periodic }

    var logText: String {
        switch self {
        case .start: return "start requested"
        case .restart: return "restart requested"
        case .retry: return "retry requested"
        case .force: return "force start requested"
        case .reconnect: return "retry on reconnect"
        case .launch: return "start at launch"
        case .periodic: return "retry every 10 min"
        }
    }
}

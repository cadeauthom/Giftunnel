import Foundation

/// Owns one `TunnelController` per port and applies global actions: stop all,
/// cuts, suspension (ARCHITECTURE §3, §6.3). All methods must be called on the
/// serial context of the `Scheduler` and `ProcessLauncher` (the main queue in the app).
public final class Supervisor {
    public struct Dependencies {
        public var launcher: ProcessLauncher
        public var probe: PortProbe
        /// Current Wi-Fi name and gateway (conditions, fingerprint).
        public var network: NetworkProvider
        public var scheduler: Scheduler
        public var logger: LogSink
        /// Path of `giftunnel-askpass` (SSH_ASKPASS).
        public var askpassPath: String
        /// The app's control socket, given to askpass (terminal prompts, §5.1); nil: dialogs only.
        public var askpassSocket: String?
        var baseEnvironment: [String: String]
        var homeDirectory: String
        /// Port owners stopped by Force start.
        public var processes: ProcessTable
        /// Launched ssh processes, for the startup cleanup of the next run.
        public var recorder: TunnelRecorder?
        /// The `-F` files (§5).
        public var sshConfigs: SSHConfigProvider

        public init(
            launcher: ProcessLauncher,
            probe: PortProbe,
            network: NetworkProvider,
            scheduler: Scheduler,
            logger: LogSink,
            askpassPath: String,
            askpassSocket: String? = nil,
            baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
            homeDirectory: String = NSHomeDirectory(),
            processes: ProcessTable = SystemProcessTable(),
            recorder: TunnelRecorder? = nil,
            sshConfigs: SSHConfigProvider = SSHConfigDirectory()
        ) {
            self.launcher = launcher
            self.probe = probe
            self.network = network
            self.scheduler = scheduler
            self.logger = logger
            self.askpassPath = askpassPath
            self.askpassSocket = askpassSocket
            self.baseEnvironment = baseEnvironment
            self.homeDirectory = homeDirectory
            self.processes = processes
            self.recorder = recorder
            self.sshConfigs = sshConfigs
        }
    }

    private let deps: Dependencies
    let selector: CandidateSelector
    public private(set) var config: Config
    /// Why the supervisor is suspended (§6.3), nil when it is not.
    public private(set) var suspendCause: SuspendCause?
    public var isSuspended: Bool { suspendCause != nil }
    /// Primary interface of the network path (from `NWPathMonitor`), `nil` if none.
    public private(set) var primaryInterface: String?

    private var controllers: [Int: TunnelController] = [:]
    /// Auto connect at launch (§6.5): profile names waiting for the network.
    public private(set) var pendingAutoConnect: [String] = []
    private var whenAllExited: [() -> Void] = []

    /// Called with the port whose state changed.
    public var onChange: ((Int) -> Void)?
    /// Called with each change of state of a profile's tunnel (notifications, §8.4).
    public var onTransition: ((TunnelTransition) -> Void)?

    public init(config: Config, dependencies: Dependencies) {
        self.config = config
        self.deps = dependencies
        self.selector = CandidateSelector(network: dependencies.network)
    }

    // MARK: Queries

    public func state(of port: Int) -> TunnelState {
        controllers[port]?.state ?? .stopped
    }

    /// Profile currently (or last) handled on `port` since the app started.
    public func profile(on port: Int) -> Config.Profile? {
        controllers[port]?.profile
    }

    /// Ports with a controller, i.e. started at least once since launch.
    public var knownPorts: [Int] {
        controllers.keys.sorted()
    }

    /// True while any ssh process is alive.
    var hasProcesses: Bool {
        controllers.values.contains { $0.hasProcesses }
    }

    /// True if the tunnel of `port` is active through a fallback candidate.
    public func usesFallback(port: Int) -> Bool {
        controllers[port]?.usesFallback ?? false
    }

    func currentFingerprint() -> NetworkFingerprint {
        NetworkFingerprint.make(primaryInterface: primaryInterface,
                                gateway: primaryInterface == nil ? nil : deps.network.gateway())
    }

    /// A gateway IP without its MAC yet (ARP entry missing right after a switch, §7).
    var gatewayAwaitsARP: Bool {
        guard primaryInterface != nil, let gateway = deps.network.gateway() else { return false }
        return gateway.mac == nil && !gateway.interface.hasPrefix("utun")
    }

    // MARK: Commands

    public func updateConfig(_ config: Config) {
        self.config = config
        controllers.values.forEach { $0.configDidChange(config) }
    }

    func setPrimaryInterface(_ name: String?) {
        primaryInterface = name
    }

    /// Starts `profile` on its port; a profile running there is stopped first.
    /// `force`: SIGTERM to a process already listening on the port (D31).
    /// `origin`: who asked (menu, command line…), for the log line.
    public func start(_ profile: Config.Profile, as request: StartRequest = .start, from origin: LogSource? = nil) {
        if request != .launch { dropPendingAutoConnect(port: profile.port) }
        controller(for: profile.port).start(profile, request: request, origin: origin)
    }

    public func stop(port: Int, from origin: LogSource? = nil) {
        dropPendingAutoConnect(port: port)
        controllers[port]?.stop(origin: origin)
    }

    // MARK: Auto connect at launch (§6.5)

    /// Profiles to start once the network is usable (`startPendingAutoConnect`).
    func queueAutoConnect(_ names: [String]) {
        pendingAutoConnect = names
    }

    /// Starts the queued profiles still in the config with `autoConnect`, as they are
    /// now (edits meanwhile apply). Called when the network path is satisfied.
    func startPendingAutoConnect() {
        let names = pendingAutoConnect
        pendingAutoConnect = []
        for name in names {
            guard let profile = config.profiles.first(where: { $0.name == name }), profile.autoConnect else {
                logger.log(.info, .system, "start at launch skipped: \(name) no longer has auto connect", from: .auto)
                continue
            }
            start(profile, as: .launch)
        }
    }

    /// The user started or stopped this port by hand: its start at launch is dropped.
    private func dropPendingAutoConnect(port: Int) {
        pendingAutoConnect.removeAll { name in
            config.profiles.first(where: { $0.name == name })?.port == port
        }
    }

    /// Clears a `failed` / `cut` state of `port` (back to `stopped`); no-op otherwise.
    public func dismiss(port: Int, from origin: LogSource? = nil) {
        controllers[port]?.dismiss(origin: origin)
    }

    /// The tunnel whose current ssh was launched with this askpass token (§5.1).
    public func tunnel(askpassToken token: String) -> (profile: String, port: Int)? {
        guard !token.isEmpty,
              let controller = controllers.values.first(where: { $0.askpassToken == token }),
              let name = controller.profile?.name else { return nil }
        return (name, controller.port)
    }

    /// Ports whose tunnel is `starting`, `running` or `reconnecting`.
    public var activePorts: [Int] {
        knownPorts.filter { state(of: $0).isActive }
    }

    /// Ports in `failed` or `cut`.
    public var alertPorts: [Int] {
        knownPorts.filter {
            switch state(of: $0) {
            case .failed, .cut: return true
            default: return false
            }
        }
    }

    /// Menu "Stop all": stops the active tunnels; alerts are left as they are.
    public func stopActive(from origin: LogSource? = nil) {
        pendingAutoConnect = []
        activePorts.forEach { controllers[$0]?.stop(origin: origin) }
    }

    /// Menu "Dismiss all alerts": every `failed` / `cut` back to `stopped`.
    public func dismissAll(from origin: LogSource? = nil) {
        alertPorts.forEach { controllers[$0]?.dismiss(origin: origin) }
    }

    /// Reconnection (§6.4): starts once every tunnel in alert whose profile is still in
    /// the config, on the same port, with `autoConnect`, and whose port is free (or
    /// held by its own exiting ssh). A profile moved to another port is never retried:
    /// starting it there would stop the profile running on that port (D5).
    /// `.periodic`: the 10 min retry, same rules (the moved profile is not logged again).
    /// Returns the ports retried.
    @discardableResult
    func retryAlerts(as request: StartRequest = .reconnect) -> [Int] {
        var retried: [Int] = []
        for port in alertPorts {
            guard let controller = controllers[port], let used = controller.profile,
                  let profile = config.profiles.first(where: { $0.name == used.name }),
                  profile.autoRestart, profile.autoConnect
            else { continue }
            guard profile.port == port else {
                if request == .periodic { continue }
                logger.log(.info, .profile(name: profile.name, port: port),
                           "no retry on reconnect: profile moved to port \(profile.port)", from: .auto)
                continue
            }
            if !controller.hasProcesses, probe.isAcceptingConnections(port: port) { continue }
            start(profile, as: request)
            retried.append(port)
        }
        return retried
    }

    /// Extra wait after the SIGKILL before Quit gives up on a process (D16).
    static let quitKillWait: TimeInterval = 3

    /// Stops every tunnel; `completion` runs once no ssh process is left, or at the
    /// latest `stopGraceSeconds` + `quitKillWait` later (6 s by default), with a warning
    /// for a process still alive (D16).
    public func stopAll(completion: (() -> Void)? = nil) {
        controllers.values.sorted { $0.port < $1.port }.forEach { $0.stop() }
        guard let completion else { return }
        guard hasProcesses else { return completion() }
        var done = false
        let once = { if !done { done = true; completion() } }
        whenAllExited.append(once)
        let timeout = TimeInterval(config.defaults.stopGraceSeconds) + Self.quitKillWait
        scheduler.schedule(after: timeout) { [weak self] in
            guard let self, !done else { return }
            let pids = self.controllers.values.flatMap(\.processIDs).sorted()
            self.logger.log(.warn, .system,
                            "ssh still alive after \(Int(timeout)) s (pid \(pids.map(String.init).joined(separator: ", "))), quitting anyway")
            self.whenAllExited.removeAll()
            once()
        }
    }

    /// Cuts every active tunnel (`starting`, `running`, `reconnecting`).
    func cutAll(_ reason: CutReason) {
        controllers.values.sorted { $0.port < $1.port }.forEach { $0.cut(reason) }
    }

    /// Network-change rule (`cutOn.networkChange`): cuts the active tunnels whose
    /// network fingerprint at `running` differs from the current one. To be called
    /// only when the network path is satisfied. Returns the ports cut.
    @discardableResult
    func cutIfNetworkChanged() -> [Int] {
        let current = currentFingerprint()
        var cut: [Int] = []
        for controller in controllers.values.sorted(by: { $0.port < $1.port }) where controller.state.isActive {
            let recorded = controller.fingerprintAtRunning
            guard CutPolicy.networkCut(recorded: recorded, current: current, pathSatisfied: true, cutOn: config.cutOn),
                  let recorded else { continue }
            deps.logger.log(.info, .profile(name: controller.profile?.name ?? "?", port: controller.port),
                            "network changed: \(recorded) → \(current)", from: .syst)
            controller.cut(.networkChange)
            cut.append(controller.port)
        }
        return cut
    }

    /// Unexpected ssh exits are queued instead of handled (asleep), or end in a cut or a
    /// failure at once (no network).
    func suspend(_ cause: SuspendCause = .sleep) {
        suspendCause = cause
    }

    /// Ends the suspension and handles the queued exits (§4.2).
    public func resume() {
        guard isSuspended else { return }
        suspendCause = nil
        controllers.values.sorted { $0.port < $1.port }.forEach { $0.resume() }
    }

    // MARK: Private

    private func controller(for port: Int) -> TunnelController {
        if let existing = controllers[port] { return existing }
        let created = TunnelController(port: port, context: self)
        controllers[port] = created
        return created
    }
}

extension Supervisor: TunnelContext {
    var launcher: ProcessLauncher { deps.launcher }
    var probe: PortProbe { deps.probe }
    var processes: ProcessTable { deps.processes }
    var recorder: TunnelRecorder? { deps.recorder }
    var scheduler: Scheduler { deps.scheduler }
    var logger: LogSink { deps.logger }

    func makeCommand(profile: Config.Profile, candidate: Config.Candidate) throws -> SSHCommand {
        SSHCommandBuilder.build(
            profile: profile, candidate: candidate, defaults: config.defaults,
            configPath: try deps.sshConfigs.path(configFile: candidate.configFile, defaults: config.defaults),
            askpassPath: deps.askpassPath, baseEnvironment: deps.baseEnvironment,
            homeDirectory: deps.homeDirectory, askpassSocket: deps.askpassSocket
        )
    }

    func controllerDidChange(_ controller: TunnelController, from old: TunnelState) {
        if let profile = controller.profile {
            onTransition?(TunnelTransition(profile: profile.name, port: controller.port, from: old,
                                           to: controller.state, attended: controller.attended))
        }
        onChange?(controller.port)
    }

    func controllerProcessesDidExit(_ controller: TunnelController) {
        guard !hasProcesses, !whenAllExited.isEmpty else { return }
        let callbacks = whenAllExited
        whenAllExited = []
        callbacks.forEach { $0() }
    }
}

/// Why the supervisor is suspended (§6.3).
public enum SuspendCause: Equatable, Sendable {
    case sleep
    case noNetwork
}

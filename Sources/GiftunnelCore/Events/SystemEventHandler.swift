import Foundation

/// Applies system events to the supervisor: logging, cuts, suspension and the wake
/// sequence (ARCHITECTURE §6.2, §6.3). Runs on the supervisor's serial context.
///
/// - Suspended while asleep (will-sleep → did-wake) and while the network path is
///   unsatisfied: unexpected ssh exits are queued by the supervisor.
/// - On wake: sleep rule first; if not cut, wait for a satisfied path reported
///   *after* the wake (max 30 s; the state from before the sleep is stale), apply the
///   network-change rule, then process the queued exits.
/// - Network path updates are debounced (2 s), except the first one (startup).
/// - A satisfied path whose gateway has no MAC yet (ARP entry missing right after a
///   switch) is applied once the MAC is read, retried every second for 5 s at most (§7).
/// - The tunnels in alert whose profile has `autoConnect` are retried once on each
///   reconnection (§6.4): network back or changed, end of the wake sequence, screen
///   unlocked, switched back to this user. Never on the first path (startup).
///   And every 10 min (`startPeriodicRetry`), while awake, on a satisfied path, screen
///   unlocked, no screensaver, this user active: what cut a tunnel is not undone.
/// - Start at launch (§6.5): the queued `autoConnect` profiles start once a satisfied
///   path is applied (at once if it already is), not while asleep.
public final class SystemEventHandler {
    static let pathDebounce: TimeInterval = 2
    static let wakePathTimeout: TimeInterval = 30
    static let arpRetryInterval: TimeInterval = 1
    static let arpRetryLimit = 5
    static let periodicRetryInterval: TimeInterval = 600

    private let supervisor: Supervisor
    private let scheduler: Scheduler
    private let logger: LogSink

    private var sleepStart: Date?
    private var wakeDate: Date?
    private var pathSatisfied = true
    private var receivedPath = false
    /// A satisfied path was applied (start at launch may go).
    private var pathApplied = false
    private var arpRetries = 0
    private var arpTimer: Cancellable?
    private var waitingForPathAfterWake = false
    private var wakeTimer: Cancellable?
    private var debounceTimer: Cancellable?
    private var lastLoggedNetwork: NetworkFingerprint?
    /// A reconnection happened; the retry runs once the network is usable.
    private var retryPending = false
    private var periodicTimer: Cancellable?
    private var screenLocked = false
    private var screensaverRunning = false
    private var userAway = false

    public init(supervisor: Supervisor, scheduler: Scheduler, logger: LogSink) {
        self.supervisor = supervisor
        self.scheduler = scheduler
        self.logger = logger
    }

    var isAsleep: Bool { sleepStart != nil }

    /// Starts these `autoConnect` profiles at launch, once the network is usable (§6.5).
    public func autoConnectAtLaunch(_ names: [String]) {
        guard !names.isEmpty else { return }
        supervisor.queueAutoConnect(names)
        if pathApplied, pathSatisfied, !isAsleep, !waitingForPathAfterWake {
            supervisor.startPendingAutoConnect()
        } else {
            log("start at launch: waiting for the network (\(names.joined(separator: ", ")))", from: .auto)
        }
    }

    /// Every 10 min, the tunnels in alert whose profile has `autoConnect` are retried
    /// once (§6.4), unless asleep, without network, screen locked, screensaver running
    /// or switched to another user. Called once by the app.
    public func startPeriodicRetry() {
        periodicTimer?.cancel()
        periodicTimer = scheduler.schedule(after: Self.periodicRetryInterval) { [weak self] in
            guard let self else { return }
            if self.pathApplied, self.pathSatisfied, !self.isAsleep, !self.waitingForPathAfterWake,
               !self.screenLocked, !self.screensaverRunning, !self.userAway {
                self.supervisor.retryAlerts(as: .periodic)
            }
            self.startPeriodicRetry()
        }
    }

    public func handle(_ event: SystemEvent) {
        // Unlocking the screen or coming back to this user proves the Mac is awake: if the
        // did-wake notification was missed, run the wake sequence now, else the
        // supervisor would stay suspended (exits queued, no relaunch).
        if isAsleep, event == .screenUnlocked || event == .userSwitchedIn {
            log("\(Self.text(event)) while asleep: did-wake missed, waking now")
            handle(.didWake)
        }
        switch event {
        case .screenLocked: screenLocked = true
        case .screenUnlocked: screenLocked = false
        case .screensaverStarted: screensaverRunning = true
        case .screensaverStopped: screensaverRunning = false
        case .userSwitchedOut: userAway = true
        case .userSwitchedIn: userAway = false
        default: break
        }
        switch event {
        case .willSleep:
            log("will sleep")
            sleepStart = scheduler.now
            cancelWakeWait()
            debounceTimer?.cancel()  // a path update from before the sleep is stale
            debounceTimer = nil
            cancelARPRetry()
            supervisor.suspend()

        case .didWake:
            // A did-wake after a missed one already run (unlock): its wait is replaced.
            cancelWakeWait()
            let duration = sleepStart.map { scheduler.now.timeIntervalSince($0) } ?? 0
            sleepStart = nil
            wakeDate = scheduler.now
            log("did wake after \(Self.minutes(duration))")
            retryPending = true
            if let reason = CutPolicy.sleepCut(duration: duration, cutOn: supervisor.config.cutOn) {
                supervisor.cutAll(reason)
            }
            // Wait for a path update received after the wake.
            waitingForPathAfterWake = true
            wakeTimer = scheduler.schedule(after: Self.wakePathTimeout) { [weak self] in
                guard let self else { return }
                self.wakeTimer = nil
                self.waitingForPathAfterWake = false
                if self.pathSatisfied {
                    self.applyNetworkRuleAndResume()
                } else {
                    self.log("no network \(Int(Self.wakePathTimeout)) s after wake")
                }
            }

        case .screenLocked, .screensaverStarted, .userSwitchedOut:
            log(Self.text(event))
            if let reason = CutPolicy.eventCut(event, cutOn: supervisor.config.cutOn) {
                supervisor.cutAll(reason)
            }

        case .screenUnlocked, .userSwitchedIn:
            log(Self.text(event))
            retryPending = true
            if !isAsleep, pathSatisfied, !waitingForPathAfterWake { retryIfPending() }

        case .screensaverStopped:
            log(Self.text(event))

        case .networkPath(let satisfied, let primary):
            debounceTimer?.cancel()
            cancelARPRetry()
            let receivedAt = scheduler.now
            if !receivedPath {
                receivedPath = true
                applyPath(satisfied: satisfied, primary: primary, receivedAt: receivedAt)
            } else {
                debounceTimer = scheduler.schedule(after: Self.pathDebounce) { [weak self] in
                    self?.debounceTimer = nil
                    self?.applyPath(satisfied: satisfied, primary: primary, receivedAt: receivedAt)
                }
            }
        }
    }

    // MARK: Private

    private func applyPath(satisfied: Bool, primary: String?, receivedAt: Date) {
        supervisor.setPrimaryInterface(satisfied ? primary : nil)
        if satisfied, supervisor.gatewayAwaitsARP, arpRetries < Self.arpRetryLimit {
            arpRetries += 1
            arpTimer = scheduler.schedule(after: Self.arpRetryInterval) { [weak self] in
                self?.arpTimer = nil
                self?.applyPath(satisfied: satisfied, primary: primary, receivedAt: receivedAt)
            }
            return
        }
        arpRetries = 0
        let fingerprint = supervisor.currentFingerprint()
        // Network back, or another network: a reconnection (not the startup path).
        if satisfied, lastLoggedNetwork != nil, !pathSatisfied || fingerprint != lastLoggedNetwork {
            retryPending = true
        }
        if fingerprint != lastLoggedNetwork {
            log(satisfied ? "network: \(fingerprint)" : "network: unavailable")
            lastLoggedNetwork = fingerprint
        }
        guard satisfied else {
            pathSatisfied = false
            supervisor.suspend(isAsleep ? .sleep : .noNetwork)
            return
        }
        pathSatisfied = true
        pathApplied = true
        if isAsleep { return }
        if waitingForPathAfterWake {
            if let wakeDate, receivedAt >= wakeDate { finishWake() }
        } else {
            applyNetworkRuleAndResume()
        }
    }

    private func finishWake() {
        cancelWakeWait()
        applyNetworkRuleAndResume()
    }

    private func applyNetworkRuleAndResume() {
        supervisor.cutIfNetworkChanged()
        supervisor.resume()
        retryIfPending()
        if !supervisor.pendingAutoConnect.isEmpty { supervisor.startPendingAutoConnect() }
    }

    private func retryIfPending() {
        guard retryPending else { return }
        retryPending = false
        supervisor.retryAlerts()
    }

    private func cancelARPRetry() {
        arpTimer?.cancel()
        arpTimer = nil
        arpRetries = 0
    }

    private func cancelWakeWait() {
        wakeTimer?.cancel()
        wakeTimer = nil
        waitingForPathAfterWake = false
    }

    private func log(_ message: String, from source: LogSource = .syst) {
        logger.log(.info, .system, message, from: source)
    }

    static func minutes(_ duration: TimeInterval) -> String {
        let minutes = Int(duration / 60)
        return minutes == 0 ? "\(Int(duration)) s" : "\(minutes) min"
    }

    static func text(_ event: SystemEvent) -> String {
        switch event {
        case .screenLocked: return "screen locked"
        case .screenUnlocked: return "screen unlocked"
        case .screensaverStarted: return "screensaver started"
        case .screensaverStopped: return "screensaver stopped"
        case .userSwitchedOut: return "user switched out"
        case .userSwitchedIn: return "user switched in"
        case .willSleep: return "will sleep"
        case .didWake: return "did wake"
        case .networkPath: return "network path"
        }
    }
}

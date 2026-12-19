import AppKit
import GiftunnelCore
import ServiceManagement

/// Wires the core together for the app: log, config, state, supervisor and system
/// events. Everything runs on the main queue.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let log: EventLog
    let configStore: ConfigStore
    let stateStore: StateStore
    let supervisor: Supervisor
    let menu = MenuState()
    let settings = SettingsDraft()
    private let autoConnect: AutoConnectMemory
    private let probe: TCPPortProbe
    let network = SystemNetwork()
    let globalShortcut = GlobalShortcut()
    private let events: SystemEventHandler
    private let monitor: SystemEventMonitor
    private let notifier: Notifier
    private var started = false
    /// Socket of the `giftunnel` command line.
    var control: ControlServer?
    /// Command line commands waiting for tunnel states.
    let controlWaits = ControlWaits()
    /// ssh's prompts: to the terminal of the waiting command, or the dialog (§5.1).
    private(set) lazy var promptRelay = PromptRelay(logger: log)

    private init() {
        let configStore = ConfigStore()
        self.configStore = configStore
        let outcomes = ConfigFile.allCases.map { ($0, configStore.load($0)) }
        EventLog.tightenDefaultFolder()
        let logFolder = Self.usableLogDirectory(configStore.config.logs.directory)
        log = EventLog(directory: logFolder.url, maxLines: configStore.config.logs.maxLines)
        stateStore = StateStore()
        let stateOutcome = stateStore.load()
        autoConnect = AutoConnectMemory(store: stateStore, logger: log)
        let processes = SystemProcessTable()
        let probe = TCPPortProbe()
        self.probe = probe

        let askpass = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/giftunnel-askpass").path
        let scheduler = DispatchScheduler(queue: .main)
        let log = self.log
        supervisor = Supervisor(
            config: configStore.config,
            dependencies: Supervisor.Dependencies(
                launcher: SystemProcessLauncher(queue: .main),
                probe: probe,
                network: network,
                scheduler: scheduler,
                logger: log,
                askpassPath: askpass,
                askpassSocket: ControlSocket.defaultPath(),
                processes: processes,
                recorder: StateTunnelRecorder(store: stateStore, logger: log)
            )
        )
        events = SystemEventHandler(supervisor: supervisor, scheduler: scheduler, logger: log)
        let events = self.events
        events.startPeriodicRetry()
        monitor = SystemEventMonitor { events.handle($0) }
        let notifier = Notifier(log: log)
        self.notifier = notifier
        supervisor.onChange = { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        let configStoreRef = configStore
        supervisor.onTransition = { transition in
            MainActor.assumeIsolated { notifier.post(transition, settings: configStoreRef.config.notifications) }
        }

        logStartup(outcomes: outcomes)
        if let problem = logFolder.problem {
            log.warn(.system, "log folder \(configStore.config.logs.directory) unusable (\(problem)), using \(logFolder.url.path)")
        }
        if case .reset(let detail) = stateOutcome {
            log.warn(.system, "state file reset: \(detail)")
        }
        LeftoverTunnels.terminate(store: stateStore, processes: processes, logger: log)
        let unused = SSHConfigDirectory().prune(keeping: configStore.config)
        if !unused.isEmpty {
            log.info(.system, "unused ssh config files removed: \(unused.joined(separator: ", "))")
        }
        autoConnect.prune(configStore.config)
        network.onAuthorizationChange = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.log.info(.system, "Location access: \(self.network.locationAccess)", from: .syst)
                    self.refreshWiFiChoices()
                }
            }
        }
        // The draft is shared by the Settings window and the command line (§12).
        settings.load(from: configStore.config)
        refresh()
    }

    /// Starts watching the config file and the system events.
    func start() {
        guard !started else { return }
        started = true
        monitor.start()
        refreshDisk()
        do {
            try configStore.startWatching { [weak self] in
                MainActor.assumeIsolated { self?.configFilesChanged() }
            }
        } catch {
            log.error(.system, "cannot watch the config file: \(error.localizedDescription)")
        }
        startControlServer()
        globalShortcut.onPress = { [weak self] in
            MainActor.assumeIsolated { self?.shortcutPressed() }
        }
        activateShortcut()
        requestLocationIfNeeded(configStore.config)
        notifier.requestIfNeeded(configStore.config)
        autoConnectAtLaunch()
        // Launch at login can change in System Settings: read it again when the menu bar
        // menu opens (the one with the Launch at login item; not yet built: read too),
        // not for the other menus of the app (Settings pickers…).
        refreshLaunchAtLogin()
        NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] note in
            let items = (note.object as? NSMenu)?.items ?? []
            guard items.isEmpty || items.contains(where: { $0.title == MenuView.launchAtLoginTitle }) else { return }
            MainActor.assumeIsolated { self?.refreshLaunchAtLogin() }
        }
    }

    /// At every launch (at login or by hand): the `autoConnect` profiles the user did not
    /// stop last start once the network is up (§6.5). A Quit is not a stop.
    private func autoConnectAtLaunch() {
        let names = autoConnect.profilesAtLaunch(in: configStore.config)
        log.info(.system, "launch, auto connect: \(names.isEmpty ? "none" : names.joined(separator: ", "))", from: .auto)
        events.autoConnectAtLaunch(names)
    }

    /// Stops every tunnel, then calls `completion` (used by Quit).
    func stopAll(completion: @escaping () -> Void) {
        log.info(.system, "quit: stopping all tunnels")
        supervisor.stopAll(completion: completion)
    }

    // MARK: Menu actions

    /// Starts `name` (looked up in the current config, so edits apply).
    func start(profileNamed name: String, as request: StartRequest = .start, from origin: LogSource) {
        guard let profile = configStore.config.profile(named: name) else {
            log.warn(.system, "profile \(name) not found in the config", from: origin)
            return
        }
        // Taking the port from another profile stops that one, for the user (§6.5).
        autoConnect.userStarted(profile, replacing: supervisor.profile(on: profile.port))
        supervisor.start(profile, as: request, from: origin)
        refresh()
    }

    /// Menu "Stop all": stops the active tunnels and clears the alerts.
    func stopAll(from origin: LogSource) {
        log.info(.system, "stop all requested", from: origin)
        for port in supervisor.activePorts {
            if let used = supervisor.profile(on: port) { userStopped(used.name) }
        }
        supervisor.stopActive(from: origin)
        supervisor.dismissAll(from: origin)
        refresh()
    }

    /// Menu "Restart all" (⌥): restarts every active tunnel with the current config.
    func restartAll(from origin: LogSource) {
        log.info(.system, "restart all requested", from: origin)
        for port in supervisor.activePorts {
            guard let profile = supervisor.profile(on: port) else { continue }
            let current = configStore.config.profile(named: profile.name) ?? profile
            autoConnect.userStarted(current)
            supervisor.start(current, as: .restart, from: origin)
        }
        refresh()
    }

    /// Start all ⏻ / Stop all ⏻ now (D36), with the current config.
    var autoConnectPlan: AutoConnectToggle.Plan {
        AutoConnectToggle.plan(configStore.config, last: autoConnect.lastStarted) { supervisor.isActive($0) }
    }

    /// Start all ⏻ / Stop all ⏻ (menu, global shortcut; `on` nil toggles) and
    /// `giftunnel auto on|off`. Returns the plan it ran. A stop is remembered like a
    /// manual Stop (§6.5).
    @discardableResult
    func setAutoConnect(_ on: Bool? = nil, from origin: LogSource) -> AutoConnectToggle.Plan {
        let plan = AutoConnectToggle.plan(configStore.config, on: on, last: autoConnect.lastStarted) { supervisor.isActive($0) }
        switch plan {
        case .none:
            log.info(.system, "start/stop all auto connect: no profile has auto connect", from: origin)
        case .start(let names):
            log.info(.system, "start all auto connect: \(names.isEmpty ? "all already active" : names.joined(separator: ", "))",
                     from: origin)
            names.forEach { start(profileNamed: $0, from: origin) }
        case .stop(let names):
            log.info(.system, "stop all auto connect: \(names.joined(separator: ", "))", from: origin)
            for name in names {
                guard let profile = configStore.config.profile(named: name) else { continue }
                userStopped(name)
                // Never another profile that shares the port.
                if supervisor.profile(on: profile.port)?.name == name { supervisor.stop(port: profile.port, from: origin) }
            }
        }
        refresh()
        return plan
    }

    // MARK: Global shortcut (D36)

    /// Registers the shortcut of the saved config.json; a macOS shortcut on the same keys
    /// is not activated. Logs only changes.
    func activateShortcut() {
        let wanted = configStore.config.toggleAutoConnectShortcut.flatMap(Shortcut.init)
        menu.toggleShortcut = nil
        guard let wanted else {
            if globalShortcut.registered != nil { log.info(.system, "start/stop all shortcut removed") }
            globalShortcut.register(nil)
            return
        }
        if wanted.isTaken(bySystem: GlobalShortcut.systemHotKeys()) {
            globalShortcut.register(nil)
            log.warn(.system, "start/stop all shortcut \(wanted.display) not activated: it is a macOS shortcut")
            return
        }
        guard globalShortcut.registered != wanted else { menu.toggleShortcut = wanted; return }
        let status = globalShortcut.register(wanted)
        if status == noErr {
            menu.toggleShortcut = wanted
            log.info(.system, "start/stop all shortcut \(wanted.display) active")
        } else {
            log.warn(.system, "start/stop all shortcut \(wanted.display) not activated (error \(status))")
        }
    }

    private func shortcutPressed() {
        if settings.recorder.isOpen {
            settings.recorder.tested = true  // test in the Record… sheet: nothing else
        } else {
            setAutoConnect(from: .keys)
        }
    }

    /// Record… sheet: the active shortcut is off while recording.
    func beginRecordingShortcut() {
        globalShortcut.register(nil)
        settings.recorder = ShortcutRecorder(isOpen: true)
    }

    /// A key pressed in the sheet (not taken by a global shortcut of another app).
    func recordShortcut(keyCode: Int, carbonModifiers: Int) {
        globalShortcut.register(nil)
        var recorder = ShortcutRecorder(isOpen: true)
        guard let shortcut = Shortcut(keyCode: keyCode, carbonModifiers: carbonModifiers), shortcut.isUsable else {
            recorder.problem = "Use at least one of ⌃ ⌥ ⌘ with a letter, a digit, F1–F12 or Space."
            settings.recorder = recorder
            return
        }
        recorder.captured = shortcut
        if shortcut.isTaken(bySystem: GlobalShortcut.systemHotKeys()) {
            recorder.problem = "\(shortcut.display) is a macOS shortcut (System Settings › Keyboard › Keyboard Shortcuts). Choose another one."
        } else if globalShortcut.register(shortcut) != noErr {
            recorder.problem = "\(shortcut.display) cannot be registered."
        }
        settings.recorder = recorder
    }

    /// Closes the sheet; `keep`: the captured shortcut goes into the draft (saved with
    /// config.json).
    func endRecordingShortcut(keep: Bool) {
        if keep, let shortcut = settings.recorder.captured, settings.recorder.problem == nil {
            settings.config.toggleAutoConnectShortcut = shortcut.spec
        }
        settings.recorder = ShortcutRecorder()
        globalShortcut.register(nil)
        activateShortcut()
    }

    /// Menu "Dismiss all alerts".
    func dismissAlerts(from origin: LogSource) {
        supervisor.dismissAll(from: origin)
        refresh()
    }

    /// Runs the action of a menu line (§8.2).
    func perform(_ action: MenuProfileRow.Action, on row: MenuProfileRow, from origin: LogSource) {
        switch action {
        case .stop:
            if let used = supervisor.profile(on: row.port) { userStopped(used.name) }
            supervisor.stop(port: row.port, from: origin)
        case .dismiss:
            supervisor.dismiss(port: row.port, from: origin)
        case .start, .forceStart, .restart, .retry:
            guard let request = StartRequest(action) else { break }
            if configStore.config.profile(named: row.profileName) != nil {
                start(profileNamed: row.profileName, as: request, from: origin)
            } else if let profile = supervisor.profile(on: row.port) {
                supervisor.start(profile, as: request, from: origin)
            }
        }
        refresh()
    }

    // MARK: Network conditions (§7, §8.3)

    /// Wi-Fi proposals of the candidate editor.
    func refreshWiFiChoices() {
        settings.wifi = WiFiChoices(access: network.locationAccess, current: network.currentWiFiName,
                                    known: network.knownWiFiNames)
        settings.now = network.now()
    }

    /// Location access is asked only when a Wi-Fi network (any router) exists (§14).
    private func requestLocationIfNeeded(_ config: Config) {
        if config.networks.values.contains(where: \.isWiFi) {
            network.requestLocationAccess()
        }
    }

    /// An explicit stop: remembered for an `autoConnect` profile (§6.5).
    private func userStopped(_ name: String) {
        if let profile = configStore.config.profile(named: name) { autoConnect.userStopped(profile) }
    }

    // MARK: Launch at login (Settings › General, D17)

    func refreshLaunchAtLogin() {
        settings.launchAtLogin = Self.launchAtLoginStatus()
    }

    /// Registers or unregisters the app as a login item; applies at once (no Save).
    func setLaunchAtLogin(_ on: Bool, from source: LogSource) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            settings.launchAtLoginError = nil
            log.info(.system, "launch at login \(on ? "enabled" : "disabled")", from: source)
        } catch {
            settings.launchAtLoginError = error.localizedDescription
            log.warn(.system, "launch at login: \(error.localizedDescription)", from: source)
        }
        refreshLaunchAtLogin()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func launchAtLoginStatus() -> LaunchAtLogin.Status {
        LaunchAtLogin.Status(serviceStatus: SMAppService.mainApp.status.rawValue)
    }

    // MARK: Command line link (Settings › General)

    /// The executable the link points to: this app's own.
    private var commandLineTarget: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    func refreshCommandLineLink() {
        settings.commandLineLink = CommandLineLink.status(at: CommandLineLink.defaultPath(), target: commandLineTarget)
    }

    func installCommandLineLink() {
        changeCommandLineLink("installed") {
            try CommandLineLink.install(at: CommandLineLink.defaultPath(), target: commandLineTarget)
        }
    }

    func removeCommandLineLink() {
        changeCommandLineLink("removed") { try CommandLineLink.remove(at: CommandLineLink.defaultPath()) }
    }

    private func changeCommandLineLink(_ done: String, _ change: () throws -> Void) {
        do {
            try change()
            settings.commandLineError = nil
            log.info(.system, "command line link \(done): \(CommandLineLink.defaultPath())", from: .wind)
        } catch {
            settings.commandLineError = "\(error)"
        }
        refreshCommandLineLink()
    }

    /// Opens `giftunnel.log` in its default app.
    func openLogFile() {
        if FileManager.default.fileExists(atPath: log.currentFile.path) {
            NSWorkspace.shared.open(log.currentFile)
        } else {
            showLogsFolder()
        }
    }

    func showLogsFolder() {
        try? FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(log.directory)
    }

    /// Opens a config file in its default app.
    func openConfigFile(_ file: ConfigFile) {
        NSWorkspace.shared.open(configStore.url(file))
    }

    /// Shows a config file selected in the Finder.
    func showConfigFile(_ file: ConfigFile) {
        NSWorkspace.shared.activateFileViewerSelecting([configStore.url(file)])
    }

    // MARK: Private

    func refresh() {
        let states = supervisor.knownPorts.map { supervisor.state(of: $0) }
        update(menu, \.iconKind, StatusIconKind.from(states: states))
        update(menu, \.lines, MenuContent.lines(currentRows(), measure: StatusIcon.menuTextWidth))
        let invalid = ConfigFile.allCases.first { configStore.error($0) != nil }
        update(menu, \.configErrorFile, invalid)
        update(menu, \.configError, invalid.flatMap { configStore.error($0)?.issues.first?.description })
        let changed = ConfigFile.allCases.filter(configStore.changedOnDisk)
        update(menu, \.changedOnDisk, changed)
        update(settings, \.changedOnDisk, Set(changed))
        update(settings, \.invalidOnDisk, Set(ConfigFile.allCases.filter { configStore.error($0) != nil }))
        update(menu, \.hasActive, !supervisor.activePorts.isEmpty)
        update(menu, \.hasAlerts, !supervisor.alertPorts.isEmpty)
        update(menu, \.autoConnectToggle, autoConnectPlan)
        if !controlWaits.isEmpty { controlWaits.update(rows: currentRows()) }
    }

    /// Assigns only a new value: an `@Observable` property notifies (and redraws the
    /// views reading it) on every assignment, even of the same value.
    private func update<Root: AnyObject, Value: Equatable>(
        _ root: Root, _ property: ReferenceWritableKeyPath<Root, Value>, _ value: Value
    ) {
        if root[keyPath: property] != value { root[keyPath: property] = value }
    }

    /// The profile lines, as in the menu (also `giftunnel status`).
    func currentRows() -> [MenuProfileRow] {
        MenuContent.rows(
            config: configStore.config,
            state: { self.supervisor.state(of: $0) },
            profileInUse: { self.supervisor.profile(on: $0) },
            usesFallback: { self.supervisor.usesFallback(port: $0) },
            portBusy: { self.probe.isAcceptingConnections(port: $0) },
            knownPorts: supervisor.knownPorts
        )
    }

    /// A config file changed on disk (or came back to what was read): only flagged;
    /// the menu and Settings warn, Settings loads it.
    private func configFilesChanged() {
        for file in ConfigFile.allCases where configStore.changedOnDisk(file) && !menu.changedOnDisk.contains(file) {
            log.info(.system, "\(file.fileName) changed on disk, waiting for Settings", from: .syst)
        }
        refreshDisk()
        refresh()
    }

    /// profiles.json as on disk, for the statuses of the Settings window (§8.3).
    func refreshDisk() {
        let disk = configStore.profilesOnDisk()
        if settings.disk != disk { settings.disk = disk }
    }

    /// Reload (Settings for the open tab, `giftunnel reload`): reads one file, its pending
    /// changes are dropped. Valid → applied; invalid → error shown, the previous part
    /// stays active.
    @discardableResult
    func reload(_ file: ConfigFile, caller: ConfigSession.Caller) -> ConfigStore.LoadOutcome {
        let outcome = ConfigSession.reload(file, store: configStore, pending: &settings.pending, caller: caller, log: log)
        settings.saveError = nil
        settings.keepSelection()
        refreshDisk()
        apply(configStore.config)
        return outcome
    }

    /// Saves `file` from the pending changes (Save, Save All / Overwrite in Settings,
    /// `giftunnel save [--overwrite]`): the same checks for both. profiles.json without
    /// `overwrite`: Save All (the file's own changes kept, §8.3). `overwrite`: the pending
    /// changes replace a file changed or invalid on disk. A running profile keeps its
    /// tunnel; changes apply at its next start. Returns why it was not saved, nil when saved.
    @discardableResult
    func save(_ file: ConfigFile, overwrite: Bool = false, caller: ConfigSession.Caller) -> String? {
        let error: String?
        if file == .profiles, !overwrite {
            error = ConfigSession.saveAll(store: configStore, pending: &settings.pending, caller: caller, log: log)
        } else {
            let checks = ConfigSession.GeneralChecks(shortcutConflict: SettingsDraft.shortcutConflict(of:))
            error = ConfigSession.save(file, store: configStore, pending: &settings.pending, overwrite: overwrite,
                                       caller: caller, checks: checks, log: log)
        }
        return applied(error)
    }

    /// Save Profile, or of a network (Settings, `giftunnel save <profile>`).
    @discardableResult
    func save(_ item: ConfigSession.Item, caller: ConfigSession.Caller) -> String? {
        applied(ConfigSession.save(item, store: configStore, pending: &settings.pending, caller: caller, log: log))
    }

    /// Reload Profile, or of a network (Settings, `giftunnel reload profiles <profile>`).
    @discardableResult
    func reload(_ item: ConfigSession.Item, caller: ConfigSession.Caller) -> String? {
        applied(ConfigSession.reload(item, store: configStore, pending: &settings.pending, caller: caller, log: log))
    }

    /// After a save or a reload: the error shown, or the config in use applied.
    private func applied(_ error: String?) -> String? {
        settings.saveError = error
        refreshDisk()
        if error == nil {
            settings.keepSelection()
            apply(configStore.config)
        } else {
            refresh()
        }
        return error
    }

    private func apply(_ config: Config) {
        supervisor.updateConfig(config)
        autoConnect.prune(config)
        requestLocationIfNeeded(config)
        notifier.requestIfNeeded(config)
        if !settings.recorder.isOpen { activateShortcut() }
        log.updateLimit(maxLines: config.logs.maxLines)
        moveLog(to: config.logs.directory)
        refresh()
    }

    /// Follows `logs.directory`: the log files move with it (old ones never deleted).
    private func moveLog(to path: String) {
        let folder = URL(fileURLWithPath: ConfigValidation.expandTilde(path))
        let old = log.directory.path
        switch log.move(to: folder) {
        case .unchanged: break
        case .moved: log.info(.system, "log folder: \(folder.path) (log files moved from \(old))")
        case .keptOldFiles(let reason):
            log.warn(.system, "log folder: \(folder.path); old log files left in \(old) (\(reason))")
        case .failed(let reason): log.error(.system, "log folder unchanged: \(reason)")
        }
    }

    /// The configured log folder, or the default one if it cannot be used.
    private static func usableLogDirectory(_ path: String) -> (url: URL, problem: String?) {
        if let problem = ConfigSession.logFolderProblem(path) {
            return (EventLog.defaultDirectory(), problem)
        }
        return (URL(fileURLWithPath: ConfigValidation.expandTilde(path)), nil)
    }

    private func logStartup(outcomes: [(ConfigFile, ConfigStore.LoadOutcome)]) {
        let version = AppVersion.text(of: Bundle.main.infoDictionary) ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        log.info(.system, "Giftunnel \(version) started (macOS \(os))")
        for (file, outcome) in outcomes { ConfigSession.logLoad(file, outcome, store: configStore, log: log) }
        let sshPath = ConfigValidation.expandTilde(configStore.config.defaults.sshPath)
        // Off the main thread: a hung ssh must not freeze the menu (killed after a timeout).
        // The Settings window reuses the version.
        let log = self.log
        DispatchQueue.global(qos: .utility).async {
            let sshVersion = SSHVersion.query(sshPath: sshPath) ?? "unknown version"
            log.info(.system, "ssh: \(sshPath) (\(sshVersion))")
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.settings.knowVersion(sshVersion, of: sshPath) }
            }
        }
    }
}

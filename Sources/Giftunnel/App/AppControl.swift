import AppKit
import GiftunnelAskpassKit
import GiftunnelCore

/// Commands of the `giftunnel` command line (ARCHITECTURE §12): the same actions as the
/// menu and the Settings window, run on the main queue.
extension AppModel {
    func startControlServer() {
        let server = ControlServer(queue: .main) { [weak self] command, connection in
            MainActor.assumeIsolated {
                guard let self else {
                    return connection.reply(.failure(ControlExit.unreachable, "the app is quitting"))
                }
                self.handle(command, connection: connection)
            }
        }
        do {
            try server.start()
            control = server
        } catch {
            log.error(.system, "command line socket unavailable: \(error)")
        }
    }

    /// One line per command: the answers built from values are in the core
    /// (`ControlReplies`), what acts on the app is below, by group.
    func handle(_ command: ControlCommand, connection: ControlConnection) {
        let reply = connection.reply
        switch command {
        // Tunnels
        case .list(let json): reply(ControlReplies.list(currentRows(), json: json))
        case .listFiltered(let active, let port, let names, let json):
            reply(ControlReplies.listFiltered(currentRows(), active: active, port: port, names: names, json: json))
        case .status(let name, let json): reply(ControlReplies.status(currentRows(), profile: name, json: json))
        case .state(let name): reply(ControlReplies.state(currentRows(), profile: name))
        case .wait(let name, let timeout): wait(for: name, timeout: timeout, reply: reply)
        case .tunnel(let action, let name, let wait, let terminal):
            tunnel(action, name, wait: wait, terminal: terminal ? connection : nil, reply: reply)
        case .all(let action): all(action, reply: reply)
        case .auto(let on, let wait): auto(on, wait: wait, reply: reply)
        case .askpass(let request): askpass(request, reply: reply)
        // Config files
        case .reload(let only, let profiles, let networks):
            if profiles.isEmpty && networks.isEmpty { reload(only, reply: reply) } else {
                reloadItems(profiles: profiles, networks: networks, reply: reply)
            }
        case .save(let overwrite, let profiles, let networks):
            if profiles.isEmpty && networks.isEmpty { save(overwrite: overwrite, reply: reply) } else {
                saveItems(profiles: profiles, networks: networks, reply: reply)
            }
        case .diff:
            reply(ControlReplies.diff(settings.pending.sync(disk: configStore.profilesOnDisk()),
                                      from: settings.original, to: settings.config))
        case .config(let key, let value): reply(ControlReplies.config(key: key, value: value, in: &settings.config))
        case .launchAtLogin(let on): launchAtLogin(on, reply: reply)
        // Profiles and networks
        case .edit(let edit): self.edit(edit, reply: reply)
        case .show(let name, let json): reply(ControlReplies.show(profile: name, json: json, config: settings.config))
        case .export(let name, let to, let replace): export(name, to: to, replace: replace, reply: reply)
        case .networks(let json): networks(json: json, reply: reply)
        case .networkNames: reply(ControlResponse(output: settings.config.networkNames))
        case .profilePorts:
            reply(ControlResponse(output: ControlOutput.profilePorts(config: configStore.config, draft: settings.config)))
        // App
        case .settings: openSettingsWindow(); reply(ControlResponse())
        case .quit: quit(reply: reply)
        case .uninstall: uninstall(reply: reply)
        }
    }

    /// The status line of profile `name` (in the config, or still active after removal).
    private func row(named name: String) -> MenuProfileRow? {
        currentRows().first { $0.profileName == name }
    }

    // MARK: Tunnels

    private func wait(for name: String, timeout: Int, reply: @escaping (ControlResponse) -> Void) {
        guard row(named: name) != nil else { return reply(.unknownProfile(name)) }
        answer(when: .running(name, timeout: timeout), reply: reply)
    }

    private func all(_ action: ControlCommand.GlobalAction, reply: (ControlResponse) -> Void) {
        switch action {
        case .stopAll: stopAll(from: .term)
        case .restartAll: restartAll(from: .term)
        case .dismissAll: dismissAlerts(from: .term)
        }
        reply(ControlReplies.list(currentRows(), json: false))
    }

    private func auto(_ on: Bool, wait: Bool, reply: @escaping (ControlResponse) -> Void) {
        switch setAutoConnect(on, from: .term) {
        case .none: reply(ControlReplies.noAutoConnect)
        case .start(let names) where wait && !names.isEmpty: answer(when: .outcomes(names), reply: reply)
        case .start, .stop: reply(ControlReplies.autoConnectLines(currentRows(), config: configStore.config))
        }
    }

    private func askpass(_ request: AskpassRequest, reply: @escaping (ControlResponse) -> Void) {
        promptRelay.handle(request, tunnel: supervisor.tunnel(askpassToken: request.token)) { answer in
            reply(ControlResponse(output: answer.lines))
        }
    }

    /// `terminal`: the command's connection, where ssh's prompts go while it waits (§5.1).
    private func tunnel(_ action: ControlCommand.TunnelAction, _ name: String, wait: Bool,
                        terminal: ControlConnection?, reply: @escaping (ControlResponse) -> Void) {
        guard let row = row(named: name) else {
            return reply(.unknownProfile(name))
        }
        var reply = reply
        // Attached before the start: the first prompt may come at once.
        if wait, let terminal {
            let id = promptRelay.attach(profile: name) { prompt, outcome in terminal.ask(prompt, outcome: outcome) }
            let final = reply
            reply = { [weak self] response in
                self?.promptRelay.detach(id)
                final(response)
            }
        }
        switch ControlReplies.tunnelStep(action, on: row) {
        case .reply(let response): return reply(response)
        case .perform(let menuAction): perform(menuAction, on: row, from: .term)
        }
        guard wait else {
            return reply(ControlResponse(output: ControlOutput.lines(after: action, on: name, rows: currentRows())))
        }
        answer(when: .outcome(name), reply: reply)
    }

    /// Answers when `goal` is decided: on a change of the profile lines (`refresh`) or
    /// at its deadline (`ControlWaits`); a prompt in the terminal pushes the deadline back.
    private func answer(when goal: ControlWaits.Goal, reply: @escaping (ControlResponse) -> Void) {
        guard let id = controlWaits.add(goal, rows: currentRows(), reply: reply) else { return }
        let seconds = TimeInterval(controlWaits.seconds(of: goal))
        func expire(after delay: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    if case .outcome(let name) = goal,
                       let more = self.promptRelay.extraWait(profile: name, wait: seconds) {
                        return expire(after: more)
                    }
                    self.controlWaits.expire(id, rows: self.currentRows())
                }
            }
        }
        expire(after: seconds)
    }

    // MARK: Config files

    private func reload(_ only: ConfigFile?, reply: (ControlResponse) -> Void) {
        let files = only.map { [$0] } ?? [.profiles, .general]
        reply(ControlReplies.reload(files.map { file in
            let dropped = settings.isDirty(file)
            guard case .invalid(let error) = reload(file, caller: .commandLine) else {
                return ControlReplies.Reloaded(file: file, droppedChanges: dropped, error: nil)
            }
            return ControlReplies.Reloaded(file: file, droppedChanges: dropped,
                                           error: error.issues.first?.description ?? "")
        }))
    }

    private func save(overwrite: Bool, reply: (ControlResponse) -> Void) {
        // Read now: the watcher's check comes after a short delay.
        if configStore.checkForChange() { refresh() }
        let sync = settings.pending.sync(disk: configStore.profilesOnDisk())
        let files = ControlReplies.filesToSave(
            overwrite: overwrite,
            isDirty: { settings.isDirty($0) || ($0 == .profiles && sync.hasStatus) },
            differsOnDisk: { configStore.changedOnDisk($0) || configStore.error($0) != nil })
        reply(ControlReplies.save(files, overwrite: overwrite) { save($0, overwrite: overwrite, caller: .commandLine) })
    }

    private func saveItems(profiles: [String], networks: [String], reply: (ControlResponse) -> Void) {
        let sync = settings.pending.sync(disk: configStore.profilesOnDisk())
        let found = ControlReplies.items(profiles: profiles, networks: networks, in: sync)
        if let unknown = found.unknown { return reply(unknown) }
        reply(ControlReplies.each(found.items, verb: "saved") { save($0, caller: .commandLine) })
    }

    private func reloadItems(profiles: [String], networks: [String], reply: (ControlResponse) -> Void) {
        let sync = settings.pending.sync(disk: configStore.profilesOnDisk())
        let found = ControlReplies.items(profiles: profiles, networks: networks, in: sync)
        if let unknown = found.unknown { return reply(unknown) }
        reply(ControlReplies.each(found.items, verb: "reloaded") { reload($0, caller: .commandLine) })
    }

    private func launchAtLogin(_ on: Bool?, reply: (ControlResponse) -> Void) {
        if let on { setLaunchAtLogin(on, from: .term) } else { refreshLaunchAtLogin() }
        reply(ControlReplies.launchAtLogin(on, status: settings.launchAtLogin, error: settings.launchAtLoginError))
    }

    // MARK: Profiles and networks

    private func edit(_ edit: ProfileEdit, reply: (ControlResponse) -> Void) {
        let current = CurrentNetwork(wifiName: { [network] in network.currentWiFiName },
                                     gatewayMac: { [network] in network.gateway()?.mac },
                                     routerWiFiName: { [network] in network.now().routerWiFiName })
        let response = ControlReplies.outcome { try edit.apply(to: &settings.config, current: current) }
        if response.exitCode == ControlExit.ok { response.output.forEach { log.info(.system, $0, from: .term) } }
        reply(response)
    }

    private func export(_ name: String, to: String?, replace: Bool, reply: (ControlResponse) -> Void) {
        let response = ControlReplies.export(profile: name, to: to, replace: replace, config: settings.config,
                                             configDirectory: configStore.directory)
        if response.exitCode == ControlExit.ok { response.output.forEach { log.info(.system, $0, from: .term) } }
        reply(response)
    }

    private func networks(json: Bool, reply: (ControlResponse) -> Void) {
        // The pending changes: networks of edits not saved yet are listed too. Listing Wi-Fi
        // names is a reason to ask for Location access (once).
        network.requestLocationAccess()
        let known = network.locationAccess == .granted ? network.knownWiFiNames : nil
        let gateway = network.gateway()
        let report = NetworksReport(config: settings.config, wifi: network.wifi(), gateway: gateway,
                                    link: gateway.map { network.linkName(of: $0.interface) }, known: known)
        reply(ControlResponse(output: json ? ControlOutput.json(report) : report.lines))
    }

    // MARK: App

    private func quit(reply: (ControlResponse) -> Void) {
        log.info(.system, "quit requested", from: .term)
        reply(ControlResponse(output: ["quitting (stopping every tunnel)"]))
        GiftunnelApp.quitFromQueueBlock()
    }

    /// `make uninstall`: only the app can remove its login item (SMAppService).
    private func uninstall(reply: (ControlResponse) -> Void) {
        log.info(.system, "uninstall requested: launch at login off, quit", from: .term)
        if settings.launchAtLogin.isOn { setLaunchAtLogin(false, from: .term) }
        reply(ControlResponse(output: ["launch at login off, quitting (stopping every tunnel)"]))
        GiftunnelApp.quitFromQueueBlock()
    }

    // MARK: Settings window

    /// `giftunnel settings`: opens the Settings window in front (the app has no Dock icon
    /// otherwise, see `SettingsWindow`).
    func openSettingsWindow() {
        SettingsWindow.open { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    }
}

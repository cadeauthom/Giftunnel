import Foundation

/// The answers of the app to the command line (ARCHITECTURE §12) that depend only on
/// values: the app gathers the rows, the config and what an action returned, these build
/// the response. What acts on the app (tunnels, files, window) stays in `AppControl`.
public enum ControlReplies {
    // MARK: Tunnels

    /// `status`.
    public static func list(_ rows: [MenuProfileRow], json: Bool) -> ControlResponse {
        ControlResponse(output: json ? ControlOutput.json(rows.map(ControlOutput.status)) : ControlOutput.lines(rows))
    }

    /// `status --active`, `--port <port>`, `--names`.
    public static func listFiltered(_ rows: [MenuProfileRow], active: Bool, port: Int?, names: Bool,
                                    json: Bool) -> ControlResponse {
        let rows = ControlOutput.filter(rows, active: active, port: port)
        if names { return ControlResponse(output: rows.map(\.profileName)) }
        if json { return ControlResponse(output: ControlOutput.json(rows.map(ControlOutput.status))) }
        return ControlResponse(output: rows.isEmpty ? [] : ControlOutput.lines(rows))
    }

    /// `status <profile> [--json]`: exit code from its state.
    public static func status(_ rows: [MenuProfileRow], profile name: String, json: Bool) -> ControlResponse {
        guard let row = rows.first(where: { $0.profileName == name }) else { return .unknownProfile(name) }
        return ControlResponse(exitCode: ControlExit.status(of: row.state),
                               output: json ? ControlOutput.json(ControlOutput.status(row)) : ControlOutput.lines([row]))
    }

    /// `status <profile> --state`: the state in one word.
    public static func state(_ rows: [MenuProfileRow], profile name: String) -> ControlResponse {
        guard let row = rows.first(where: { $0.profileName == name }) else { return .unknownProfile(name) }
        return ControlResponse(exitCode: ControlExit.status(of: row.state), output: [ControlOutput.kind(row.state)])
    }

    /// What `start`, `stop`, `restart`, `dismiss` do on a line: an answer at once (nothing
    /// to do, or refused), or the action of the menu to perform.
    public enum TunnelStep: Equatable, Sendable {
        case reply(ControlResponse)
        case perform(MenuProfileRow.Action)
    }

    public static func tunnelStep(_ action: ControlCommand.TunnelAction, on row: MenuProfileRow) -> TunnelStep {
        let name = row.profileName
        switch action {
        case .stop:
            return row.state.isActive ? .perform(.stop) : .reply(ControlResponse(output: ["\(name) is not running"]))
        case .dismiss:
            return row.dot.isAlert ? .perform(.dismiss) : .reply(ControlResponse(output: ["\(name) has no alert"]))
        case .start:
            if row.state.isActive { return .reply(ControlResponse(output: ControlOutput.lines([row]))) }
            // A profile in alert starts again (like the ⌥-click 💫).
            return .perform(row.dot.isAlert ? .retry : .start)
        case .restart:
            guard row.state.isActive else {
                return .reply(.failure(ControlExit.failed, "\(name) is not running (giftunnel start \(name))"))
            }
            return .perform(.restart)
        case .force:
            return .perform(.forceStart)
        }
    }

    /// `auto on|off` once done (without waiting): the lines of every Auto connect profile.
    public static func autoConnectLines(_ rows: [MenuProfileRow], config: Config) -> ControlResponse {
        let auto = Set(config.profiles.filter(\.autoConnect).map(\.name))
        return ControlResponse(output: ControlOutput.lines(rows.filter { auto.contains($0.profileName) }))
    }

    public static let noAutoConnect = ControlResponse(output: ["no profile has auto connect: nothing to do"])

    // MARK: Config files

    /// One file of `reload`: its pending changes were dropped; `error`: it is invalid.
    public struct Reloaded: Equatable, Sendable {
        public let file: ConfigFile
        public let droppedChanges: Bool
        public let error: String?

        public init(file: ConfigFile, droppedChanges: Bool, error: String?) {
            self.file = file
            self.droppedChanges = droppedChanges
            self.error = error
        }
    }

    /// `reload [file]`: one line per file; failed when one is invalid.
    public static func reload(_ files: [Reloaded]) -> ControlResponse {
        var output: [String] = []
        var errors: [String] = []
        for file in files {
            if let error = file.error {
                errors.append("\(file.file.fileName) is invalid: \(error) (the config in use is kept)")
            } else {
                output.append("\(file.file.fileName) reloaded" + (file.droppedChanges ? "; its pending changes dropped" : ""))
            }
        }
        return ControlResponse(exitCode: errors.isEmpty ? ControlExit.ok : ControlExit.failed, output: output, errors: errors)
    }

    /// `save [--overwrite]`: the files to write, in order. With `overwrite`, a file changed
    /// or invalid on disk is written back too (the window's Overwrite), even without
    /// pending changes.
    public static func filesToSave(overwrite: Bool, isDirty: (ConfigFile) -> Bool,
                                   differsOnDisk: (ConfigFile) -> Bool) -> [ConfigFile] {
        ConfigFile.allCases.filter { isDirty($0) || (overwrite && differsOnDisk($0)) }
    }

    /// `save`: writes `files` with `save` (why it was not saved, nil when saved), stops at
    /// the first refusal.
    public static func save(_ files: [ConfigFile], overwrite: Bool, with save: (ConfigFile) -> String?) -> ControlResponse {
        guard !files.isEmpty else { return ControlResponse(output: ["nothing to save"]) }
        var output: [String] = []
        for file in files {
            if let error = save(file) {
                return ControlResponse(exitCode: ControlExit.failed, output: output, errors: [error])
            }
            output.append("\(file.fileName) \(overwrite ? "written" : "saved")")
        }
        return ControlResponse(output: output)
    }

    /// `diff`: the statuses of profiles.json (`sync`), the pending changes of
    /// config.json, then the problems of the pending changes.
    public static func diff(_ sync: ProfilesSync, from original: Config, to config: Config) -> ControlResponse {
        let lines = ConfigDiff.lines(sync) + ConfigDiff.generalLines(from: original, to: config)
        let issues = ConfigFile.allCases.flatMap { config.issues(of: $0) }
        return ControlResponse(output: lines.isEmpty ? ["no pending change"] : lines, errors: issues.map { "problem: \($0)" })
    }

    /// `save <profile>…` / `reload profiles <profile>…`: the items of `sync` named
    /// (profiles, then networks with `--network`), or the answer to the first unknown name.
    public static func items(profiles: [String], networks: [String], in sync: ProfilesSync)
        -> (items: [(name: String, item: ConfigSession.Item)], unknown: ControlResponse?) {
        var items: [(name: String, item: ConfigSession.Item)] = []
        for name in profiles {
            guard let entry = sync.entry(named: name) else { return ([], .unknownProfile(name)) }
            items.append((name, .profile(key: entry.key)))
        }
        for name in networks {
            guard sync.network(named: name) != nil else {
                return ([], .failure(ControlExit.usage, "no network named \"\(name)\" (giftunnel networks)"))
            }
            items.append(("network " + name, .network(name)))
        }
        return (items, nil)
    }

    /// `save <profile>…` / `reload profiles <profile>…`: `act` (why not, nil when done)
    /// on each item; stops at the first refusal. `verb`: "saved" or "reloaded".
    public static func each(_ items: [(name: String, item: ConfigSession.Item)], verb: String,
                            act: (ConfigSession.Item) -> String?) -> ControlResponse {
        var output: [String] = []
        for (name, item) in items {
            if let error = act(item) { return ControlResponse(exitCode: ControlExit.failed, output: output, errors: [error]) }
            output.append("profiles.json: \(name) \(verb)")
        }
        return ControlResponse(output: output)
    }

    /// `config [<key> [<value>]]` on the pending changes.
    public static func config(key: String?, value: String?, in config: inout Config) -> ControlResponse {
        guard let key else { return ControlResponse(output: GeneralSettings.lines(config)) }
        return outcome {
            try value.map { try GeneralSettings.set(key, $0, in: &config) } ?? GeneralSettings.value(key, in: config)
        }
    }

    /// `launch-at-login [on|off]` once set (`on`) or read again (nil).
    public static func launchAtLogin(_ on: Bool?, status: LaunchAtLogin.Status, error: String?) -> ControlResponse {
        if let error, on != nil { return .failure(ControlExit.failed, "launch at login: \(error)") }
        return ControlResponse(output: ["launch at login: \(status.commandLineText)"])
    }

    // MARK: Profiles

    /// The one line `body` returns, or its error (`ProfileEditError`: its exit code and
    /// message; any other: a usage error).
    public static func outcome(_ body: () throws -> String) -> ControlResponse {
        do {
            return ControlResponse(output: [try body()])
        } catch let error as ProfileEditError {
            return .failure(error.exitCode, error.message)
        } catch {
            return .failure(ControlExit.usage, "\(error)")
        }
    }

    /// `show <profile> [--json]`: its JSON, or its line and its problems.
    public static func show(profile name: String, json: Bool, config: Config) -> ControlResponse {
        guard let index = config.profiles.firstIndex(where: { $0.name == name }) else { return .unknownProfile(name) }
        let profile = config.profiles[index]
        if json { return ControlResponse(output: ControlOutput.json(profile)) }
        let issues = config.issues(of: .profiles).ofProfile(at: index)
        return ControlResponse(output: ["\(profile.name): " + ConfigDiff.describe(profile)],
                               errors: issues.map { "problem: \($0.message)" })
    }

    /// `export <profile> [--to <file>] [--force]`: written to `to`, else to
    /// `<configDirectory>/profiles/<profile>.json`.
    public static func export(profile name: String, to: String?, replace: Bool, config: Config,
                              configDirectory: URL) -> ControlResponse {
        guard let profile = config.profile(named: name) else { return .unknownProfile(name) }
        guard let url = to.map({ URL(fileURLWithPath: $0) })
                ?? ProfileFiles.file(named: name, configDirectory: configDirectory) else {
            return .failure(ControlExit.usage, "\"\(name)\" cannot be a file name: --to <file>")
        }
        do {
            try ProfileFiles.write(profile, to: url, replace: replace)
            return ControlResponse(output: ["\(name) exported to \(url.path)"])
        } catch {
            return .failure(ControlExit.failed, "\(error)")
        }
    }
}

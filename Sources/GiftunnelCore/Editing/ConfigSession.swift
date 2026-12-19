import Foundation

/// The pending changes (ARCHITECTURE §8.3, §12): a copy of the config edited by the
/// Settings window and the command line until saved, and the config it started from.
public struct PendingChanges: Equatable, Sendable {
    public var config: Config
    /// Config the changes started from (last loaded, reloaded or saved).
    public private(set) var original: Config

    public init(_ config: Config = Config()) {
        self.config = config
        original = config
    }

    /// The pending part of `file` differs from the one in use.
    public func isDirty(_ file: ConfigFile) -> Bool {
        switch file {
        case .profiles: return config.profiles != original.profiles || config.networks != original.networks
        case .general: return config.generalPartDiffers(from: original)
        }
    }

    public var hasUnsavedChanges: Bool { ConfigFile.allCases.contains(where: isDirty) }

    /// `giftunnel diff`: the changes, one line each.
    public var diff: [String] { ConfigDiff.lines(from: original, to: config) }

    /// Every pending change dropped: back to `config` (the one in use).
    public mutating func load(_ config: Config) {
        self.config = config
        original = config
    }

    /// After a reload or a save of `file`: its part becomes `config`'s (the other file's
    /// pending changes stay).
    public mutating func take(_ file: ConfigFile, from config: Config) {
        switch file {
        case .profiles:
            self.config.takeProfilesPart(of: config)
            original.takeProfilesPart(of: config)
        case .general:
            self.config.takeGeneralPart(of: config)
            original.takeGeneralPart(of: config)
        }
    }

    /// The three versions of profiles.json (§8.3), with `disk` its content (nil: invalid).
    public func sync(disk: Config?) -> ProfilesSync {
        ProfilesSync(reference: original, mine: config, disk: disk)
    }

    /// After Save Profile: the profiles part in use is `inUse`; the pending changes stay.
    public mutating func takeReference(_ inUse: Config) {
        original.takeProfilesPart(of: inUse)
    }

    /// After Reload Profile: `mine` pending, `inUse` in use (profiles parts).
    public mutating func takeProfiles(mine: Config, inUse: Config) {
        config.takeProfilesPart(of: mine)
        original.takeProfilesPart(of: inUse)
    }

    /// "+": a new profile with an empty host, at the end. Returns its index.
    public mutating func addProfile() -> Int {
        config.profiles.append(config.newProfile(candidates: [.init(host: "")]))
        return config.profiles.count - 1
    }

    /// Duplicate: a copy named `<name>-copy` (or the first free `-copy-N`) after it.
    /// Returns the copy's index, nil for an index out of range.
    public mutating func duplicateProfile(at index: Int) -> Int? {
        guard config.profiles.indices.contains(index) else { return nil }
        var copy = config.profiles[index]
        copy.name = config.duplicateName(of: copy.name)
        copy.automaticName = false
        copy.id = UUID()
        config.profiles.insert(copy, at: index + 1)
        return index + 1
    }

    /// "−": removes the profile. Returns the index to select next (nil: no profile left
    /// or index out of range).
    public mutating func deleteProfile(at index: Int) -> Int? {
        guard config.profiles.indices.contains(index) else { return nil }
        config.profiles.remove(at: index)
        return config.profiles.isEmpty ? nil : min(index, config.profiles.count - 1)
    }
}

/// Reload and Save of the config files (Settings window and command line,
/// ARCHITECTURE §8.3, §12): the store, the pending changes and the log. Applying the
/// config in use (tunnels, shortcut, log folder) stays with the caller.
public enum ConfigSession {
    /// Who asked: errors name the buttons of the window or the commands.
    public enum Caller: Sendable {
        case window, commandLine

        /// Source of its log lines (§10).
        public var logSource: LogSource { self == .window ? .wind : .term }
    }

    /// Checks of `config.json` the core cannot do alone.
    public struct GeneralChecks {
        /// Why the log folder cannot be used, nil if it can.
        public var logFolderProblem: (String) -> String?
        /// Why the shortcut cannot be saved (a macOS shortcut), nil if it can.
        public var shortcutConflict: (Config) -> String?

        public init(logFolderProblem: @escaping (String) -> String? = ConfigSession.logFolderProblem,
                    shortcutConflict: @escaping (Config) -> String? = { _ in nil }) {
            self.logFolderProblem = logFolderProblem
            self.shortcutConflict = shortcutConflict
        }
    }

    /// Why `path` cannot hold the logs, or nil if it can. Creates nothing.
    public static func logFolderProblem(_ path: String) -> String? {
        EventLog.folderProblem(URL(fileURLWithPath: ConfigValidation.expandTilde(path)))
    }

    /// Reload: reads `file` again; its pending changes are dropped. Invalid: the part in
    /// use stays (the outcome says why).
    @discardableResult
    public static func reload(_ file: ConfigFile, store: ConfigStore, pending: inout PendingChanges,
                              caller: Caller, log: LogSink) -> ConfigStore.LoadOutcome {
        let outcome = store.load(file)
        logLoad(file, outcome, store: store, from: caller.logSource, log: log)
        pending.take(file, from: store.config)
        return outcome
    }

    /// One profile or network of profiles.json, for Save / Reload of it alone.
    public enum Item: Equatable, Sendable {
        /// A profile, by its `ProfilesSync` key.
        case profile(key: String)
        case network(String)
    }

    /// Save All of profiles.json (§8.3): read again, the pending version of what changed
    /// here, the file's of what changed there; refused while a conflict is left or the
    /// file is invalid (Overwrite: `save(.profiles, overwrite: true)`). Returns why it
    /// was not saved, nil when saved.
    public static func saveAll(store: ConfigStore, pending: inout PendingChanges, caller: Caller,
                               log: LogSink) -> String? {
        let reference = pending.original, mine = pending.config
        do {
            try store.saveProfiles { disk in
                guard let disk else { throw ConfigStore.SaveError.fileIsInvalid }
                let saved = try ProfilesSync(reference: reference, mine: mine, disk: disk).savingAll()
                return (saved, saved)
            }
        } catch {
            return refused(error, caller: caller, log: log)
        }
        log.log(.info, .system, "profiles.json saved", from: caller.logSource)
        pending.take(.profiles, from: store.config)
        return nil
    }

    /// Save Profile, or of a network: profiles.json read again gets the pending version
    /// of `item` only (with the networks a profile uses); in use: that item only.
    public static func save(_ item: Item, store: ConfigStore, pending: inout PendingChanges, caller: Caller,
                            log: LogSink) -> String? {
        let reference = pending.original, mine = pending.config
        var name = ""
        do {
            try store.saveProfiles { disk in
                guard let disk else { throw ConfigStore.SaveError.fileIsInvalid }
                let sync = ProfilesSync(reference: reference, mine: mine, disk: disk)
                switch item {
                case .profile(let key):
                    name = sync.entry(key: key)?.name ?? ""
                    return try sync.savingProfile(key: key)
                case .network(let network):
                    name = "network " + network
                    return try sync.savingNetwork(network)
                }
            }
        } catch {
            return refused(error, caller: caller, log: log)
        }
        log.log(.info, .system, "profiles.json: \(name) saved", from: caller.logSource)
        pending.takeReference(store.config)
        return nil
    }

    /// Reload Profile, or of a network: the version of profiles.json on disk of `item`
    /// replaces the pending one and the one in use. Returns why not, nil when done.
    public static func reload(_ item: Item, store: ConfigStore, pending: inout PendingChanges, caller: Caller,
                              log: LogSink) -> String? {
        let sync = pending.sync(disk: store.profilesOnDisk())
        let name: String
        let result: (mine: Config, inUse: Config)
        do {
            switch item {
            case .profile(let key):
                name = sync.entry(key: key)?.name ?? ""
                result = try sync.reloadingProfile(key: key)
            case .network(let network):
                name = "network " + network
                result = try sync.reloadingNetwork(network)
            }
        } catch let error as ProfilesSync.Refusal {
            return "Not reloaded: \(error.message)"
        } catch {
            return "Not reloaded: \(error)"
        }
        store.adoptProfiles(result.inUse)
        pending.takeProfiles(mine: result.mine, inUse: store.config)
        log.log(.info, .system, "profiles.json: \(name) reloaded", from: caller.logSource)
        return nil
    }

    private static func refused(_ error: Error, caller: Caller, log: LogSink) -> String {
        let reason = (error as? ProfilesSync.Refusal)?.message ?? describe(error, .profiles, caller: caller)
        log.log(.error, .system, "profiles.json not saved: \(reason)", from: caller.logSource)
        return "Not saved: \(reason)"
    }

    /// Save (`overwrite`: Overwrite, `save --overwrite`): writes `file` from the pending
    /// changes, which become the part in use. Returns why it was not saved ("Not
    /// saved: …"), nil when saved.
    public static func save(_ file: ConfigFile, store: ConfigStore, pending: inout PendingChanges,
                            overwrite: Bool = false, caller: Caller, checks: GeneralChecks = GeneralChecks(),
                            log: LogSink) -> String? {
        let config = pending.config
        if file == .general {
            if let problem = checks.logFolderProblem(config.logs.directory) {
                return "Not saved: log folder unusable (\(problem))"
            }
            if let conflict = checks.shortcutConflict(config) {
                return "Not saved: \(conflict)"
            }
        }
        do {
            try store.save(config, file, overwrite: overwrite)
        } catch {
            let reason = describe(error, file, caller: caller)
            log.log(.error, .system, "\(file.fileName) not saved: \(reason)", from: caller.logSource)
            return "Not saved: \(reason)"
        }
        log.log(.info, .system, "\(file.fileName) \(overwrite ? "overwritten" : "saved")", from: caller.logSource)
        pending.take(file, from: store.config)
        return nil
    }

    /// Why a save failed, with what the caller can do.
    public static func describe(_ error: Error, _ file: ConfigFile, caller: Caller) -> String {
        let cli = caller == .commandLine
        switch error {
        case ConfigStore.SaveError.fileIsInvalid where cli:
            return "\(file.fileName) is invalid on disk: fix it, giftunnel reload, or giftunnel save --overwrite"
        case ConfigStore.SaveError.fileIsInvalid:
            return "\(file.fileName) is invalid on disk: fix it, Reload All, or Overwrite"
        case ConfigStore.SaveError.invalidConfig(let e):
            return e.description
        case ConfigStore.SaveError.fileChangedOnDisk where cli:
            return "\(file.fileName) has just changed on disk: giftunnel save --overwrite (replaces it) "
                + "or giftunnel reload (drops your pending changes of it)"
        case ConfigStore.SaveError.fileChangedOnDisk:
            return "\(file.fileName) has just changed on disk: choose Overwrite or Reload"
        default:
            return error.localizedDescription
        }
    }

    /// One log line per load: created, loaded, or each issue.
    public static func logLoad(_ file: ConfigFile, _ outcome: ConfigStore.LoadOutcome, store: ConfigStore,
                               from source: LogSource? = nil, log: LogSink) {
        let path = store.url(file).path
        switch outcome {
        case .created: log.log(.info, .system, "\(file.fileName) created with defaults: \(path)", from: source)
        case .loaded: log.log(.info, .system, "\(file.fileName) loaded: \(path)", from: source)
        case .invalid(let error):
            for issue in error.issues { log.log(.error, .system, "\(file.fileName) invalid: \(issue)", from: source) }
        }
    }
}

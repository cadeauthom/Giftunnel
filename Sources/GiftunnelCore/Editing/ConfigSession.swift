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

    /// Merge (§8.3): `disk` (profiles.json just read) becomes the part in use, and the
    /// pending changes keep theirs plus the networks and profiles of `disk` that differ
    /// (`Config.mergingProfilesPart`). Returns the number of profiles added.
    @discardableResult
    public mutating func merge(disk: Config) -> Int {
        let mine = config
        take(.profiles, from: disk)
        let merged = mine.mergingProfilesPart(of: disk)  // keeps the automatic names of mine
        config.profiles = merged.profiles
        config.networks = merged.networks
        return config.profiles.count - mine.profiles.count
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

/// Reload, Merge and Save of the config files (Settings window and command line,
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

    /// Merge of profiles.json: read again, the pending changes keep theirs plus what the
    /// file adds. Nothing is written. Returns the profiles added, or why it failed (the
    /// file is invalid: the pending changes are left as they were).
    public static func merge(store: ConfigStore, pending: inout PendingChanges,
                             caller: Caller, log: LogSink) -> Result<Int, MergeError> {
        let outcome = store.load(.profiles)
        logLoad(.profiles, outcome, store: store, from: caller.logSource, log: log)
        if case .invalid(let error) = outcome {
            return .failure(MergeError(message: "profiles.json is invalid on disk (\(error.issues.first?.description ?? ""))"))
        }
        let added = pending.merge(disk: store.config)
        log.log(.info, .system, "profiles.json merged: \(added) profile(s) from the file added, not saved yet",
                from: caller.logSource)
        return .success(added)
    }

    public struct MergeError: Error, Equatable {
        public let message: String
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
            return "\(file.fileName) is invalid on disk: fix it, or giftunnel save --overwrite"
        case ConfigStore.SaveError.fileIsInvalid:
            return "\(file.fileName) is invalid on disk, fix it or Reload first"
        case ConfigStore.SaveError.invalidConfig(let e):
            return e.description
        case ConfigStore.SaveError.fileChangedOnDisk where cli:
            return "\(file.fileName) has just changed on disk: giftunnel save --overwrite (replaces it), "
                + (file == .profiles ? "giftunnel merge (adds its changes to yours) or " : "")
                + "giftunnel reload (drops your pending changes of it)"
        case ConfigStore.SaveError.fileChangedOnDisk:
            return "\(file.fileName) has just changed on disk: choose Overwrite, Reload"
                + (file == .profiles ? " or Merge" : "")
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

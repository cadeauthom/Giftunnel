import Foundation

/// An ssh launched by the app, recorded until it exits (§9).
public struct TunnelRecord: Equatable, Sendable, Codable {
    public var pid: Int32
    public var port: Int
    public var profile: String
    /// `argv` of the process: executable path then arguments.
    public var arguments: [String]

    public init(pid: Int32, port: Int, profile: String, arguments: [String]) {
        self.pid = pid
        self.port = port
        self.profile = profile
        self.arguments = arguments
    }
}

/// App state persisted between launches (not configuration):
/// `~/Library/Application Support/Giftunnel/state.json`.
public struct AppState: Equatable, Sendable, Codable {
    public static let currentVersion = 2

    public var version: Int
    /// ssh processes alive (as far as the app knows), in launch order.
    public var tunnels: [TunnelRecord]
    /// `autoConnect` profiles the user stopped: not started at the next launch (§6.5).
    /// Sorted, optional in the file.
    var stoppedProfiles: [String]
    /// Port (as a string: JSON keys) → the `autoConnect` profile last started by hand on
    /// it: the one that starts at launch when several of that port may (§6.5). Optional.
    var lastAutoConnect: [String: String]

    public init(version: Int = AppState.currentVersion, tunnels: [TunnelRecord] = [],
                stoppedProfiles: [String] = [], lastAutoConnect: [String: String] = [:]) {
        self.version = version
        self.tunnels = tunnels
        self.stoppedProfiles = stoppedProfiles
        self.lastAutoConnect = lastAutoConnect
    }

    enum CodingKeys: String, CodingKey {
        case version, tunnels, stoppedProfiles, lastAutoConnect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        tunnels = try c.decode([TunnelRecord].self, forKey: .tunnels)
        stoppedProfiles = try c.decodeIfPresent([String].self, forKey: .stoppedProfiles) ?? []
        lastAutoConnect = try c.decodeIfPresent([String: String].self, forKey: .lastAutoConnect) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(tunnels, forKey: .tunnels)
        if !stoppedProfiles.isEmpty { try c.encode(stoppedProfiles, forKey: .stoppedProfiles) }
        if !lastAutoConnect.isEmpty { try c.encode(lastAutoConnect, forKey: .lastAutoConnect) }
    }
}

/// Loads and saves `state.json`. A missing or unreadable file never blocks the app:
/// the state is reset to empty and the outcome tells the caller what to log.
public final class StateStore: @unchecked Sendable {
    public enum LoadOutcome: Equatable, Sendable {
        case loaded
        case missing
        /// The file could not be used and was reset; the detail is for the log.
        case reset(String)
    }

    public static func defaultFileURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        AppFolders.url(AppFolders.support, "state.json", homeDirectory: homeDirectory)
    }

    public let fileURL: URL
    private let lock = NSLock()
    private var _state = AppState()

    public init(fileURL: URL = StateStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    public var state: AppState {
        lock.withLock { _state }
    }

    @discardableResult
    public func load() -> LoadOutcome {
        lock.withLock {
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch CocoaError.fileReadNoSuchFile {
                _state = AppState()
                return .missing
            } catch {
                _state = AppState()
                return .reset(error.localizedDescription)
            }
            struct Versioned: Decodable { var version: Int }
            do {
                let version = try JSONDecoder().decode(Versioned.self, from: data).version
                guard version == AppState.currentVersion else {
                    _state = AppState()
                    return .reset("unsupported version \(version)")
                }
                _state = try JSONDecoder().decode(AppState.self, from: data)
                return .loaded
            } catch {
                _state = AppState()
                return .reset("invalid state file: \(error.localizedDescription)")
            }
        }
    }

    public func add(_ record: TunnelRecord) throws {
        try lock.withLock {
            _state.tunnels.removeAll { $0.pid == record.pid }
            _state.tunnels.append(record)
            try write(_state)
        }
    }

    public func remove(pid: Int32) throws {
        try lock.withLock {
            let before = _state.tunnels.count
            _state.tunnels.removeAll { $0.pid == pid }
            if _state.tunnels.count != before { try write(_state) }
        }
    }

    func removeAll() throws {
        try lock.withLock {
            _state.tunnels = []
            try write(_state)
        }
    }

    /// Marks (or unmarks) a profile as stopped by the user (§6.5); written only on change.
    func setStopped(_ profile: String, _ stopped: Bool) throws {
        try lock.withLock {
            var names = Set(_state.stoppedProfiles)
            if stopped { names.insert(profile) } else { names.remove(profile) }
            try updateStopped(names)
        }
    }

    /// Remembers `profile` as the last `autoConnect` profile started by hand on `port`
    /// (§6.5); written only on change.
    func setLastAutoConnect(_ profile: String, port: Int) throws {
        try lock.withLock {
            guard _state.lastAutoConnect[String(port)] != profile else { return }
            _state.lastAutoConnect[String(port)] = profile
            try write(_state)
        }
    }

    /// Drops the marks and the last profiles no longer in the config (removed or renamed).
    func pruneStopped(keeping profiles: Set<String>) throws {
        try lock.withLock {
            let last = _state.lastAutoConnect.filter { profiles.contains($0.value) }
            if last != _state.lastAutoConnect {
                _state.lastAutoConnect = last
                try write(_state)
            }
            try updateStopped(Set(_state.stoppedProfiles).intersection(profiles))
        }
    }

    private func updateStopped(_ names: Set<String>) throws {
        let sorted = names.sorted()
        guard sorted != _state.stoppedProfiles else { return }
        _state.stoppedProfiles = sorted
        try write(_state)
    }

    private func write(_ state: AppState) throws {
        let data = try JSONFile.encode(state)
        // It holds the ssh command lines: owner only, like the config files.
        try PrivateFile.write(data, to: fileURL)
    }
}

/// Receives the launches and exits of ssh processes (the app records them in `StateStore`).
public protocol TunnelRecorder: AnyObject {
    func didLaunch(_ record: TunnelRecord)
    func didExit(pid: Int32)
}

/// Records tunnels in a `StateStore`; write errors are logged.
public final class StateTunnelRecorder: TunnelRecorder {
    private let store: StateStore
    private let logger: LogSink

    public init(store: StateStore, logger: LogSink) {
        self.store = store
        self.logger = logger
    }

    public func didLaunch(_ record: TunnelRecord) {
        save { try store.add(record) }
    }

    public func didExit(pid: Int32) {
        save { try store.remove(pid: pid) }
    }

    private func save(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            logger.log(.warn, .system, "cannot save state: \(error.localizedDescription)")
        }
    }
}

/// Startup cleanup (§9): SIGTERM to every recorded ssh still alive with the same
/// command line (a different command line means the pid was reused), with its process
/// group (its ProxyCommand), then forget them all.
public enum LeftoverTunnels {
    public static func terminate(store: StateStore, processes: ProcessTable, logger: LogSink) {
        let records = store.state.tunnels
        guard !records.isEmpty else { return }
        for record in records {
            let source = LogTag.profile(name: record.profile, port: record.port)
            guard let current = processes.arguments(of: record.pid) else {
                continue
            }
            guard current == record.arguments else {
                logger.log(.info, source, "pid \(record.pid) now runs another command, left alone")
                continue
            }
            if processes.terminateGroup(pid: record.pid) {
                logger.log(.info, source, "ssh left by a previous run (pid \(record.pid)) sent SIGTERM", from: .auto)
            } else {
                logger.log(.warn, source, "cannot send SIGTERM to ssh left by a previous run (pid \(record.pid))")
            }
        }
        do {
            try store.removeAll()
        } catch {
            logger.log(.warn, .system, "cannot save state: \(error.localizedDescription)")
        }
    }
}

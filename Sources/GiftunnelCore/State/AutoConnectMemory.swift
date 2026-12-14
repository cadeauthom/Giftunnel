import Foundation

/// Start at launch (ARCHITECTURE §6.5): which `autoConnect` profiles start, and the user's
/// stops remembered in `state.json`. Write errors are logged, never fatal.
public final class AutoConnectMemory {
    private let store: StateStore
    private let logger: LogSink

    public init(store: StateStore, logger: LogSink) {
        self.store = store
        self.logger = logger
    }

    /// Port → the `autoConnect` profile last started by hand on it.
    public var lastStarted: [Int: String] {
        Dictionary(uniqueKeysWithValues: store.state.lastAutoConnect.compactMap { key, name in
            Int(key).map { ($0, name) }
        })
    }

    /// Profiles to start at launch, in config order: `autoConnect`, one per port
    /// (`onePerPort`), and not stopped by the user last time (then nothing starts on that
    /// port: another profile of it does not take its place).
    public func profilesAtLaunch(in config: Config) -> [String] {
        let stopped = Set(store.state.stoppedProfiles)
        return config.profiles.filter(\.autoConnect).onePerPort(preferring: lastStarted)
            .map(\.name).filter { !stopped.contains($0) }
    }

    /// The user stopped `profile` (menu, command line, Stop all): remembered when it has
    /// `autoConnect`. Quit, logout and system cuts are not user stops.
    public func userStopped(_ profile: Config.Profile) {
        guard profile.autoConnect else { return }
        save { try store.setStopped(profile.name, true) }
    }

    /// The user started `profile` by hand (Start, Restart, Retry, Force start): its mark
    /// is cleared and, with `autoConnect`, it becomes the last one of its port. `replacing`:
    /// the profile it takes the port from, stopped by the user in effect.
    public func userStarted(_ profile: Config.Profile, replacing: Config.Profile? = nil) {
        save { try store.setStopped(profile.name, false) }
        if profile.autoConnect {
            save { try store.setLastAutoConnect(profile.name, port: profile.port) }
        }
        if let replacing, replacing.name != profile.name { userStopped(replacing) }
    }

    /// Drops the marks of profiles no longer in the config (removed or renamed).
    public func prune(_ config: Config) {
        save { try store.pruneStopped(keeping: Set(config.profiles.map(\.name))) }
    }

    private func save(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            logger.log(.warn, .system, "cannot write the state file: \(error.localizedDescription)")
        }
    }
}

extension Array where Element == Config.Profile {
    /// One profile per port, in the original order (§6.5): the one of `preferring[port]`
    /// when it is there, else the first of that port.
    func onePerPort(preferring last: [Int: String]) -> [Config.Profile] {
        let chosen = Dictionary(grouping: self, by: \.port).mapValues { profiles in
            profiles.first { $0.name == last[profiles[0].port] }?.name ?? profiles[0].name
        }
        return filter { chosen[$0.port] == $0.name }
    }
}

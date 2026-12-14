import Foundation

/// "Start all ⏻ / Stop all ⏻" (D36): one action on every profile with Auto connect.
/// The menu and the shortcut toggle; the command line says which way (`auto on|off`).
public enum AutoConnectToggle {
    public enum Plan: Equatable, Sendable {
        /// No profile has Auto connect: the action is disabled.
        case none
        /// Start these (the ones not active; empty for `auto on` when all are active).
        case start([String])
        /// Stop these (every Auto connect profile: remembered like a manual Stop; only a
        /// port that runs that profile is stopped).
        case stop([String])
    }

    /// `on`: nil toggles (start the ones not active if any, else stop them all), true
    /// starts the ones not active, false stops them all. `isActive`: the profile's tunnel
    /// is starting, running or reconnecting (an alert or another profile on its port
    /// counts as not active). Several on one port: the port is on when one of them is
    /// active, else one starts, the last started by hand there (`last`) or the first.
    public static func plan(_ config: Config, on: Bool? = nil, last: [Int: String] = [:],
                            isActive: (Config.Profile) -> Bool) -> Plan {
        let profiles = config.profiles.filter(\.autoConnect)
        guard !profiles.isEmpty else { return .none }
        let activePorts = Set(profiles.filter(isActive).map(\.port))
        let inactive = profiles.filter { !activePorts.contains($0.port) }.onePerPort(preferring: last)
        let start = on ?? !inactive.isEmpty
        return start ? .start(inactive.map(\.name)) : .stop(profiles.map(\.name))
    }

    /// Menu title; the shortcut is shown by the menu item itself.
    public static func title(_ plan: Plan) -> String {
        if case .stop = plan { return "Stop all \(MenuProfileRow.autoConnectSymbol)" }
        return "Start all \(MenuProfileRow.autoConnectSymbol)"
    }
}

extension Supervisor {
    /// The tunnel of `profile` is active: its port runs this profile and is starting,
    /// running or reconnecting.
    public func isActive(_ profile: Config.Profile) -> Bool {
        self.profile(on: profile.port)?.name == profile.name && state(of: profile.port).isActive
    }
}

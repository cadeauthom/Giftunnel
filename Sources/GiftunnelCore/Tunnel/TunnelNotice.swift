import Foundation

/// A change of state of the tunnel of a profile (`Supervisor.onTransition`).
public struct TunnelTransition: Equatable, Sendable {
    public let profile: String
    public let port: Int
    public let from: TunnelState
    public let to: TunnelState
    /// Someone asked for the current attempt and sees its outcome (menu, command line,
    /// window, shortcut); false for auto connect, a relaunch after an unexpected exit,
    /// a cut.
    public let attended: Bool

    public init(profile: String, port: Int, from: TunnelState, to: TunnelState, attended: Bool) {
        self.profile = profile
        self.port = port
        self.from = from
        self.to = to
        self.attended = attended
    }
}

/// A macOS notification about a tunnel (ARCHITECTURE §8.4).
public struct TunnelNotice: Equatable, Sendable {
    public let title: String
    public let body: String

    /// The notification for `transition`, nil when none is due: notifications off, the
    /// outcome of an attempt someone asked for, or a state not notified.
    public static func notice(for transition: TunnelTransition, settings: Config.Notifications) -> TunnelNotice? {
        guard settings.enabled, !transition.attended else { return nil }
        let name = "\(transition.profile) (\(transition.port))"
        switch transition.to {
        case .running(let host, _):
            guard settings.connected, !isRunning(transition.from) else { return nil }
            return TunnelNotice(title: "🟢 \(name) connected", body: "Running via \(host)")
        case .failed(let reason):
            guard settings.failed else { return nil }
            return TunnelNotice(title: "🔴 \(name) failed", body: reason)
        case .cut(let reason):
            guard settings.cut else { return nil }
            return TunnelNotice(title: "🟠 \(name) cut", body: "Cut: \(reason)")
        case .stopped, .starting, .reconnecting:
            return nil
        }
    }

    private static func isRunning(_ state: TunnelState) -> Bool {
        if case .running = state { return true }
        return false
    }
}

import Foundation

/// Why tunnels were cut by a system event (ARCHITECTURE §6.2).
public enum CutReason: Equatable, Sendable, CustomStringConvertible {
    /// Woke up after a sleep longer than the threshold (minutes).
    case sleep(thresholdMinutes: Int)
    case screenLock
    case screensaver
    case userSwitch
    case networkChange
    /// ssh died while there was no network; a profile with `autoRestart` is relaunched
    /// when the network is back (§6.3).
    case networkLost

    public var description: String {
        switch self {
        case .sleep(let minutes): return minutes == 0 ? "sleep" : "sleep > \(minutes) min"
        case .screenLock: return "screen locked"
        case .screensaver: return "screensaver"
        case .userSwitch: return "user switch"
        case .networkChange: return "network change"
        case .networkLost: return "network lost"
        }
    }
}

/// State of the tunnel of one port (ARCHITECTURE §4).
public enum TunnelState: Equatable, Sendable {
    case stopped
    case starting(host: String)
    case running(host: String, since: Date)
    case reconnecting(host: String)
    case failed(reason: String)
    case cut(reason: CutReason)

    /// `starting`, `running` or `reconnecting`: what a cut applies to.
    public var isActive: Bool {
        switch self {
        case .starting, .running, .reconnecting: return true
        case .stopped, .failed, .cut: return false
        }
    }

    /// Text shown in the menu.
    public var menuText: String {
        switch self {
        case .stopped: return "Off"
        case .starting(let host): return "Connecting to \(host)…"
        case .running: return "Running"
        case .reconnecting: return "Reconnecting…"
        case .failed(let reason): return "Failed: \(reason)"
        case .cut(let reason): return "Cut: \(reason)"
        }
    }
}

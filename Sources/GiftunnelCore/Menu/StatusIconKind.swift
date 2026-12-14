import Foundation

/// Which menu bar icon to show (ARCHITECTURE §8.1), in priority order.
public enum StatusIconKind: String, Equatable, Sendable, CaseIterable {
    /// At least one port is `failed` or `cut`. It stays until the user acts on that
    /// port (Start / Stop / Switch), which changes its state (D26).
    case alert
    /// At least one tunnel is `starting` or `reconnecting`.
    case connecting
    /// At least one tunnel is `running`.
    case running
    case idle

    public static func from(states: [TunnelState]) -> StatusIconKind {
        if states.contains(where: {
            if case .failed = $0 { return true }
            if case .cut = $0 { return true }
            return false
        }) {
            return .alert
        }
        if states.contains(where: {
            if case .starting = $0 { return true }
            if case .reconnecting = $0 { return true }
            return false
        }) {
            return .connecting
        }
        return states.contains(where: \.isActive) ? .running : .idle
    }

    /// File name in `Contents/Resources/Icons/`.
    public var fileName: String {
        switch self {
        case .alert: return "StatusAlert.svg"
        case .connecting: return "StatusConnecting.svg"
        case .running: return "StatusRunning.svg"
        case .idle: return "StatusIdle.svg"
        }
    }
}

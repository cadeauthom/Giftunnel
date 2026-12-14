import Foundation

/// System events that matter to the tunnels (ARCHITECTURE §6.1), translated from
/// NSWorkspace / distributed notifications / NWPathMonitor by the app.
public enum SystemEvent: Equatable, Sendable {
    case willSleep
    case didWake
    case screenLocked
    case screenUnlocked
    case screensaverStarted
    case screensaverStopped
    /// Switched to another macOS user (fast user switching).
    case userSwitchedOut
    case userSwitchedIn
    /// Network path update; `primaryInterface` is the first available interface.
    case networkPath(satisfied: Bool, primaryInterface: String?)
}

import Foundation

/// Launch at login (D17), as shown in Settings › General. The app maps the system's
/// login item status (`SMAppService.mainApp.status`) to this; the text lives here so it
/// is tested.
public enum LaunchAtLogin {
    public enum Status: Equatable, Sendable {
        /// Registered and allowed: the app opens at login.
        case enabled
        /// Not registered.
        case disabled
        /// Registered, but the user must allow it in System Settings › General › Login Items.
        case requiresApproval
        /// The system cannot find the app as a login item (e.g. not run from its bundle).
        case unavailable

        /// From `SMAppService.Status.rawValue` (0 not registered, 1 enabled, 2 requires
        /// approval, 3 not found). Not found is also returned before the first
        /// `register()` (seen in /Applications): the toggle stays usable, and a real
        /// failure of `register()` is shown under it.
        public init(serviceStatus rawValue: Int) {
            switch rawValue {
            case 0, 3: self = .disabled
            case 1: self = .enabled
            case 2: self = .requiresApproval
            default: self = .unavailable
            }
        }

        /// State of the toggle: on once registered, even while waiting for approval.
        public var isOn: Bool {
            switch self {
            case .enabled, .requiresApproval: return true
            case .disabled, .unavailable: return false
            }
        }

        /// The toggle can be used.
        public var canChange: Bool { self != .unavailable }

        /// Line shown under the toggle, `nil` when the toggle says it all.
        public var note: String? {
            switch self {
            case .enabled, .disabled:
                return nil
            case .requiresApproval:
                return "Waiting for your approval in System Settings › General › Login Items."
            case .unavailable:
                return "Not available: macOS does not see this app as a login item. Run it from Giftunnel.app."
            }
        }

        /// `giftunnel launch-at-login`: `on`, `off`, or the note.
        public var commandLineText: String {
            switch self {
            case .enabled: return "on"
            case .disabled: return "off"
            case .requiresApproval: return "on, waiting for your approval in System Settings › General › Login Items"
            case .unavailable: return "not available (macOS does not see this app as a login item)"
            }
        }
    }
}

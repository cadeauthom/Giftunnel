import Foundation

/// Environment shared by the app (which sets it in ssh's environment) and
/// `giftunnel-askpass` (which reads it), ARCHITECTURE §5.1.
public enum AskpassEnvironment {
    /// Holds the cancel line of one ssh launch (with its random token): on Cancel,
    /// askpass writes it on stderr, read by the app.
    public static let cancelLineVariable = "GIFTUNNEL_ASKPASS_CANCEL_LINE"
    /// The random token of one ssh launch: askpass names its tunnel with it when it asks
    /// the app where to put the prompt (terminal or dialog).
    public static let tokenVariable = "GIFTUNNEL_ASKPASS_TOKEN"
    /// The app's control socket, where askpass asks.
    public static let socketVariable = "GIFTUNNEL_ASKPASS_SOCKET"
    /// Added to the cancel line when the prompt was cancelled in the terminal (logged
    /// `(term)` instead of `(dial)`).
    public static let terminalCancelSuffix = " in the terminal"
}

/// Kind of dialog `giftunnel-askpass` shows for a prompt from ssh (ARCHITECTURE §5.1).
public enum AskpassMode: String, Codable, Equatable, Sendable {
    /// `SSH_ASKPASS_PROMPT=confirm`: message + OK / Cancel, no text field.
    case confirm
    /// `SSH_ASKPASS_PROMPT=none`: information only, OK.
    case information
    /// A yes/no question (unknown host key): Yes / No, No being the default button.
    case yesNo
    /// Anything else (password, passphrase): secure text field + OK / Cancel.
    case secret

    public init(environment: [String: String], prompt: String) {
        switch environment["SSH_ASKPASS_PROMPT"]?.lowercased() {
        case "confirm": self = .confirm
        case "none": self = .information
        default: self = prompt.lowercased().contains("(yes/no") ? .yesNo : .secret
        }
    }

    /// The prompt shown: the arguments joined, trimmed.
    public static func prompt(arguments: [String]) -> String {
        arguments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the log calls it (never with ssh's text): `password asked`, `password answered`.
    public var logName: String {
        switch self {
        case .secret: return "password"
        case .yesNo: return "yes/no question"
        case .confirm: return "confirmation"
        case .information: return "information"
        }
    }
}

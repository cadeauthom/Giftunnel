import Foundation

/// The settings of `config.json` from the command line (`giftunnel config`, the General
/// tab of the window): named as in `giftunnel diff` (`cutOn.screenLock`), set in the
/// pending changes, written by `save`.
public enum GeneralSettings {
    enum Kind {
        case number(WritableKeyPath<Config, Int>, ClosedRange<Int>)
        case text(WritableKeyPath<Config, String>)
        case flag(WritableKeyPath<Config, Bool>)
        /// `cutOn.sleepLongerThanMinutes`: minutes or `never`.
        case sleep
        /// `toggleAutoConnectShortcut`: a shortcut or `none`.
        case shortcut
    }

    typealias L = Config.Limits

    static let settings: [(key: String, kind: Kind)] = [
        ("defaults.sshPath", .text(\.defaults.sshPath)),
        ("defaults.serverAliveInterval", .number(\.defaults.serverAliveInterval, L.seconds)),
        ("defaults.serverAliveCountMax", .number(\.defaults.serverAliveCountMax, L.serverAliveCountMax)),
        ("defaults.connectTimeoutSeconds", .number(\.defaults.connectTimeoutSeconds, L.seconds)),
        ("defaults.restartDelaySeconds", .number(\.defaults.restartDelaySeconds, L.restartDelaySeconds)),
        ("defaults.maxRestarts", .number(\.defaults.maxRestarts, L.maxRestarts)),
        ("defaults.restartWindowMinutes", .number(\.defaults.restartWindowMinutes, L.restartWindowMinutes)),
        ("defaults.stopGraceSeconds", .number(\.defaults.stopGraceSeconds, L.seconds)),
        ("logs.maxLines", .number(\.logs.maxLines, L.logLines)),
        ("logs.directory", .text(\.logs.directory)),
        ("cutOn.sleepLongerThanMinutes", .sleep),
        ("cutOn.screenLock", .flag(\.cutOn.screenLock)),
        ("cutOn.screensaver", .flag(\.cutOn.screensaver)),
        ("cutOn.userSwitch", .flag(\.cutOn.userSwitch)),
        ("cutOn.networkChange", .flag(\.cutOn.networkChange)),
        ("notifications.enabled", .flag(\.notifications.enabled)),
        ("notifications.connected", .flag(\.notifications.connected)),
        ("notifications.failed", .flag(\.notifications.failed)),
        ("notifications.cut", .flag(\.notifications.cut)),
        ("toggleAutoConnectShortcut", .shortcut),
    ]

    /// Every key, in file order.
    public static var keys: [String] { settings.map(\.key) }

    /// `key = value` for every setting (`giftunnel config`).
    public static func lines(_ config: Config) -> [String] {
        let width = keys.map(\.count).max() ?? 0
        return settings.map { $0.key.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + text($0.kind, config) }
    }

    /// The value of `key` as `giftunnel config <key>` prints it; throws for an unknown key.
    public static func value(_ key: String, in config: Config) throws -> String {
        text(try kind(of: key), config)
    }

    private static func kind(of key: String) throws -> Kind {
        guard let kind = settings.first(where: { $0.key == key })?.kind else {
            throw ProfileEditError("unknown setting \"\(key)\" (giftunnel config lists them)")
        }
        return kind
    }

    static func text(_ kind: Kind, _ config: Config) -> String {
        switch kind {
        case .number(let path, _): return String(config[keyPath: path])
        case .text(let path): return config[keyPath: path]
        case .flag(let path): return config[keyPath: path] ? "on" : "off"
        case .sleep: return config.cutOn.sleepLongerThanMinutes.map(String.init) ?? "never"
        case .shortcut: return config.toggleAutoConnectShortcut ?? "none"
        }
    }

    /// `giftunnel config <key> <value>`: sets it in `config` (the pending changes).
    /// Returns a summary; throws for an unknown key or a value it cannot take (nothing
    /// changed then). Paths are checked at save (they may not exist yet).
    public static func set(_ key: String, _ value: String, in config: inout Config) throws -> String {
        let setting = try kind(of: key)
        switch setting {
        case .number(let path, let range):
            guard let n = Int(value), range.contains(n) else {
                throw ProfileEditError("\(key): a whole number \(ConfigValidation.describe(range)), not \(value)")
            }
            config[keyPath: path] = n
        case .text(let path):
            guard !value.isEmpty else { throw ProfileEditError("\(key): must not be empty") }
            config[keyPath: path] = value
        case .flag(let path):
            guard let on = ["on": true, "off": false, "true": true, "false": false][value] else {
                throw ProfileEditError("\(key): on or off, not \(value)")
            }
            config[keyPath: path] = on
        case .sleep:
            if value == "never" {
                config.cutOn.sleepLongerThanMinutes = nil
            } else {
                guard let n = Int(value), L.sleepMinutes.contains(n) else {
                    throw ProfileEditError("\(key): minutes \(ConfigValidation.describe(L.sleepMinutes)) or never, not \(value)")
                }
                config.cutOn.sleepLongerThanMinutes = n
            }
        case .shortcut:
            if value == "none" {
                config.toggleAutoConnectShortcut = nil
            } else {
                guard Shortcut(value) != nil else {
                    throw ProfileEditError(ConfigIssue(path: key, kind: .invalidShortcut(value)).description)
                }
                config.toggleAutoConnectShortcut = value
            }
        }
        return "config: \(key) = \(text(setting, config)) (pending; giftunnel save)"
    }
}

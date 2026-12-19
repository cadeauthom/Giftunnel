import Foundation
import GiftunnelAskpassKit

/// A command sent by the command line to the running app (ARCHITECTURE §12, D35).
public enum ControlCommand: Codable, Equatable, Sendable {
    /// `status` without filter (kept as is: an older app answers it, see make install).
    case list(json: Bool)
    /// `status` with `--active`, `--port N` or `--names` (filters combine).
    case listFiltered(active: Bool, port: Int?, names: Bool, json: Bool)
    /// `status <profile>`: its line, exit code from its state (`ControlExit.status`).
    case status(profile: String, json: Bool)
    /// `status <profile> --state`: its state in one word (`stopped`, `starting`, `running`,
    /// `reconnecting`, `failed`, `cut`), exit code as `status`.
    case state(profile: String)
    /// `wait <profile>`: until it runs, at most `timeout` seconds; never starts it.
    case wait(profile: String, timeout: Int)
    /// `start [--force]|stop|restart|dismiss <profile>`. `terminal`: ssh's prompts may
    /// come to the command's terminal (it waits, has one, no `--dialog`; §5.1).
    case tunnel(TunnelAction, profile: String, wait: Bool, terminal: Bool = false)
    /// `stop-all`, `restart-all`, `dismiss-all`.
    case all(GlobalAction)
    /// `reload [profiles|general]`: reads the file(s) again (nil: both); their pending
    /// changes are dropped. `reload profiles <profile>… [--network <name>]…`: those only
    /// (Reload Profile).
    case reload(ConfigFile?, profiles: [String] = [], networks: [String] = [])
    case settings
    case quit
    /// `__uninstall` (make uninstall): launch at login off, then quit.
    case uninstall
    /// `new …`, `update …`, `networks …` edits of the pending changes shared with the
    /// Settings window.
    case edit(ProfileEdit)
    case show(profile: String, json: Bool)
    /// `export <profile> [--to <file>] [--force]`: the profile as in the pending changes.
    /// `to`: nil = `profiles/<profile>.json` next to the config files, else an absolute
    /// path (made absolute by the command line).
    case export(profile: String, to: String?, replace: Bool)
    /// `diff`: the statuses of profiles.json (§8.3) and the pending changes of config.json.
    case diff
    /// `save [--overwrite]`: Save All (`overwrite`: also replaces a file changed or
    /// invalid on disk with the pending changes). `save <profile>… [--network <name>]…`:
    /// those only (Save Profile).
    case save(overwrite: Bool, profiles: [String] = [], networks: [String] = [])
    /// `config [<key> [<value>]]`: the settings of config.json in the pending changes
    /// (all, one, or set one).
    case config(key: String?, value: String?)
    /// `launch-at-login [on|off]`: applies at once, like the window's toggle (nil: show).
    case launchAtLogin(Bool?)
    /// `auto on|off`: the Auto connect profiles (D36); `on` waits like `start`.
    case auto(on: Bool, wait: Bool)
    /// `networks`: current network, networks of the config, Wi-Fi known by macOS.
    case networks(json: Bool)
    /// For `port`, `env` and the completion: `name<TAB>port` of the profiles in use,
    /// then those only in the pending changes. Asked only when the app runs.
    case profilePorts
    /// For the completion: names of the networks of the pending changes.
    case networkNames
    /// From `giftunnel-askpass`, not the command line: where a prompt goes, or that its
    /// dialog was answered (§5.1). Encoded by `AskpassRequest.line()`.
    case askpass(request: AskpassRequest)

    public enum TunnelAction: String, Codable, Sendable, CaseIterable {
        /// `force`: `start --force`.
        case start, stop, restart, force, dismiss

        /// Whether the command waits for the outcome by default.
        var startsTunnel: Bool { self == .start || self == .restart || self == .force }
    }

    public enum GlobalAction: String, Codable, Sendable {
        case stopAll = "stop-all"
        case restartAll = "restart-all"
        case dismissAll = "dismiss-all"
    }
}

/// Answer of the app to a `ControlCommand`.
public struct ControlResponse: Codable, Equatable, Sendable {
    /// Process exit code of the command line (`ControlExit`).
    public var exitCode: Int32
    /// Lines for stdout.
    public var output: [String]
    /// Lines for stderr.
    public var errors: [String]

    public init(exitCode: Int32 = ControlExit.ok, output: [String] = [], errors: [String] = []) {
        self.exitCode = exitCode
        self.output = output
        self.errors = errors
    }

    public static func failure(_ code: Int32, _ message: String) -> ControlResponse {
        ControlResponse(exitCode: code, errors: [message])
    }

    /// No profile of that name (usage error).
    public static func unknownProfile(_ name: String) -> ControlResponse {
        failure(ControlExit.usage, "unknown profile \"\(name)\"")
    }
}

/// Exit codes of the command line.
public enum ControlExit {
    public static let ok: Int32 = 0
    /// The tunnel failed, or a save was refused.
    public static let failed: Int32 = 1
    /// Unknown profile, or bad usage.
    public static let usage: Int32 = 2
    /// The app cannot be reached.
    public static let unreachable: Int32 = 3
    /// `status` / `wait`: the tunnel is stopped.
    public static let stopped: Int32 = 4
    /// `status` / `wait`: the tunnel is connecting (starting or reconnecting).
    public static let connecting: Int32 = 5
    /// `status` / `wait`: the tunnel was cut by a system event.
    public static let cut: Int32 = 6

    /// Exit code of `status` for a tunnel state: 0 running, 1 failed, 4 off,
    /// 5 connecting, 6 cut.
    public static func status(of state: TunnelState) -> Int32 {
        switch state {
        case .running: return ok
        case .failed: return failed
        case .stopped: return stopped
        case .starting, .reconnecting: return connecting
        case .cut: return cut
        }
    }
}

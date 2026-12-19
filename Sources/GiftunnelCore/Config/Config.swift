import Foundation

/// Giftunnel configuration, as stored in `~/.config/giftunnel/config.json`.
/// See docs/CONFIG.md. Decoding is strict: unknown keys are rejected at every level,
/// except `$schema` at the top level (ignored, not re-encoded).
/// Encoding writes only values that differ from their default (plus the required
/// `version` and `profiles`), so the file stays short and follows future defaults.
public struct Config: Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var defaults: Defaults
    public var logs: Logs
    public var cutOn: CutOn
    public var notifications: Notifications
    /// Global shortcut of Start all ⏻ / Stop all ⏻ (D36), `Shortcut` format; nil = none.
    public var toggleAutoConnectShortcut: String?
    public var profiles: [Profile]
    /// Named networks of the candidates' `whenNetwork` (ARCHITECTURE §7), by name.
    public var networks: [String: Network]

    public init(
        version: Int = Config.currentVersion,
        defaults: Defaults = Defaults(),
        logs: Logs = Logs(),
        cutOn: CutOn = CutOn(),
        notifications: Notifications = Notifications(),
        toggleAutoConnectShortcut: String? = nil,
        profiles: [Profile] = [],
        networks: [String: Network] = [:]
    ) {
        self.version = version
        self.defaults = defaults
        self.logs = logs
        self.cutOn = cutOn
        self.notifications = notifications
        self.toggleAutoConnectShortcut = toggleAutoConnectShortcut
        self.profiles = profiles
        self.networks = networks
    }

    /// The general part (config.json) of `other` (D34).
    mutating func takeGeneralPart(of other: Config) {
        defaults = other.defaults
        logs = other.logs
        cutOn = other.cutOn
        notifications = other.notifications
        toggleAutoConnectShortcut = other.toggleAutoConnectShortcut
    }

    /// The profiles part (profiles.json) of `other`: profiles and named networks.
    mutating func takeProfilesPart(of other: Config) {
        profiles = other.profiles
        networks = other.networks
    }

    /// Whether the general parts (config.json) differ.
    func generalPartDiffers(from other: Config) -> Bool {
        defaults != other.defaults || logs != other.logs || cutOn != other.cutOn
            || notifications != other.notifications || toggleAutoConnectShortcut != other.toggleAutoConnectShortcut
    }

    public struct Defaults: Equatable, Sendable {
        public var sshPath: String
        public var serverAliveInterval: Int
        public var serverAliveCountMax: Int
        public var connectTimeoutSeconds: Int
        public var restartDelaySeconds: Int
        public var maxRestarts: Int
        public var restartWindowMinutes: Int
        public var stopGraceSeconds: Int

        public init(
            sshPath: String = "/usr/bin/ssh",
            serverAliveInterval: Int = 30,
            serverAliveCountMax: Int = 3,
            connectTimeoutSeconds: Int = 10,
            restartDelaySeconds: Int = 2,
            maxRestarts: Int = 5,
            restartWindowMinutes: Int = 5,
            stopGraceSeconds: Int = 3
        ) {
            self.sshPath = sshPath
            self.serverAliveInterval = serverAliveInterval
            self.serverAliveCountMax = serverAliveCountMax
            self.connectTimeoutSeconds = connectTimeoutSeconds
            self.restartDelaySeconds = restartDelaySeconds
            self.maxRestarts = maxRestarts
            self.restartWindowMinutes = restartWindowMinutes
            self.stopGraceSeconds = stopGraceSeconds
        }
    }

    public struct Logs: Equatable, Sendable {
        /// Folder of `giftunnel.log` / `giftunnel.log.1` (`~` allowed).
        public static let defaultDirectory = "~/" + AppFolders.logs

        /// Max lines of each of the 2 log files (current and previous).
        public var maxLines: Int
        public var directory: String

        public init(maxLines: Int = 2_000, directory: String = Logs.defaultDirectory) {
            self.maxLines = maxLines
            self.directory = directory
        }
    }

    public struct CutOn: Equatable, Sendable {
        /// `nil` = never cut on sleep; `0` = cut after any sleep.
        public var sleepLongerThanMinutes: Int?
        public var screenLock: Bool
        public var screensaver: Bool
        public var userSwitch: Bool
        public var networkChange: Bool

        public init(
            sleepLongerThanMinutes: Int? = 15,
            screenLock: Bool = false,
            screensaver: Bool = false,
            userSwitch: Bool = true,
            networkChange: Bool = true
        ) {
            self.sleepLongerThanMinutes = sleepLongerThanMinutes
            self.screenLock = screenLock
            self.screensaver = screensaver
            self.userSwitch = userSwitch
            self.networkChange = networkChange
        }
    }

    /// macOS notifications (§8.4): only for what happens without the user (auto restart,
    /// auto connect, system events); `enabled` turns them all off.
    public struct Notifications: Equatable, Sendable {
        public var enabled: Bool
        /// A tunnel is running (after a relaunch or an auto connect start).
        public var connected: Bool
        /// A tunnel failed (🔴).
        public var failed: Bool
        /// A tunnel was cut by a system event (🟠).
        public var cut: Bool

        public init(enabled: Bool = false, connected: Bool = true, failed: Bool = true, cut: Bool = true) {
            self.enabled = enabled
            self.connected = connected
            self.failed = failed
            self.cut = cut
        }
    }

    public struct Profile: Equatable, Sendable {
        /// Local ports a profile may use: no system port (< 1024).
        public static let allowedPorts = 1024...65535
        /// Port proposed for a new profile.
        public static let defaultPort = 8080

        public var name: String
        public var port: Int
        public var autoRestart: Bool
        /// Start when the app launches (unless the user stopped it last), and
        /// retry once, while in alert, on each reconnection (ARCHITECTURE §6.4, §6.5).
        /// Requires `autoRestart` and `interactive: false`; several may share a port (§6.5).
        public var autoConnect: Bool
        public var interactive: Bool
        public var candidates: [Candidate]
        /// The name was given automatically (`new-1`…, then the first host it follows)
        /// and not set by hand since. Pending changes only: never written, false once
        /// saved or loaded (ARCHITECTURE §8.3, §12).
        var automaticName = false
        /// Identity in memory only, never written: given at load, kept by the pending
        /// changes (a rename keeps it), so that `ProfilesSync` follows a profile across a
        /// rename. Not compared by `==`.
        public internal(set) var id = UUID()

        public init(
            name: String,
            port: Int,
            autoRestart: Bool = false,
            autoConnect: Bool = false,
            interactive: Bool = false,
            candidates: [Candidate]
        ) {
            self.name = name
            self.port = port
            self.autoRestart = autoRestart
            self.autoConnect = autoConnect
            self.interactive = interactive
            self.candidates = candidates
        }

        /// Every field but `id`.
        public static func == (a: Profile, b: Profile) -> Bool {
            a.name == b.name && a.port == b.port && a.autoRestart == b.autoRestart && a.autoConnect == b.autoConnect
                && a.interactive == b.interactive && a.candidates == b.candidates && a.automaticName == b.automaticName
        }
    }

    public struct Candidate: Equatable, Sendable {
        /// ssh config file read instead of `~/.ssh/config` and `/etc/ssh/ssh_config`, like
        /// `ssh -F` (ARCHITECTURE §5); chosen before the host, whose aliases it declares.
        public var configFile: String?
        public var host: String
        /// Tried only on this network: a name of `Config.networks` (ARCHITECTURE §7).
        public var whenNetwork: String?
        public var connectTimeoutSeconds: Int?

        public init(host: String, whenNetwork: String? = nil, connectTimeoutSeconds: Int? = nil,
                    configFile: String? = nil) {
            self.configFile = configFile
            self.host = host
            self.whenNetwork = whenNetwork
            self.connectTimeoutSeconds = connectTimeoutSeconds
        }
    }

    /// A named network (ARCHITECTURE §7): a router (its gateway MAC, any link), or a
    /// Wi-Fi (`gatewayMac` `*`, any router, matched by `ssid`).
    public struct Network: Equatable, Hashable, Sendable {
        /// `gatewayMac` of a Wi-Fi network: any router.
        static let anyRouter = "*"

        /// `xx:xx:xx:xx:xx:xx` (lowercase), or `*`.
        public var gatewayMac: String
        /// Wi-Fi name; with `*` only.
        public var ssid: String?

        public init(gatewayMac: String, ssid: String? = nil) {
            self.gatewayMac = gatewayMac.lowercased()
            self.ssid = ssid
        }

        /// A router, by its gateway MAC.
        public static func router(_ mac: String) -> Network { Network(gatewayMac: mac) }
        /// A Wi-Fi, any router.
        public static func wifi(_ ssid: String) -> Network { Network(gatewayMac: anyRouter, ssid: ssid) }

        /// Matched by the Wi-Fi name (`*`), not by a router MAC.
        public var isWiFi: Bool { gatewayMac == Self.anyRouter }
    }
}

// MARK: - Limits (validation, Settings fields, schema, CONFIG.md)

extension Config {
    /// Allowed values of the numbers of the config (besides `Profile.allowedPorts`).
    public enum Limits {
        public static let seconds = 1...999
        public static let restartDelaySeconds = 0...999
        public static let serverAliveCountMax = 1...99
        public static let maxRestarts = 1...99
        public static let restartWindowMinutes = 1...999
        public static let logLines = 100...999_999
        public static let sleepMinutes = 0...9999

        /// A number field while typing: its digits (anything else ignored), a value over
        /// `range` becomes its maximum; nil when there is no digit. Under the minimum is
        /// kept, so that it can still be typed (`settled` when the field is left).
        public static func typing(_ text: String, in range: ClosedRange<Int>) -> Int? {
            let digits = text.filter { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty else { return nil }
            guard digits.count <= String(range.upperBound).count, let n = Int(digits) else { return range.upperBound }
            return min(n, range.upperBound)
        }

        /// A number field left (or Return): within `range`, the nearest bound otherwise.
        public static func settled(_ value: Int, in range: ClosedRange<Int>) -> Int {
            Swift.min(Swift.max(value, range.lowerBound), range.upperBound)
        }
    }
}

// MARK: - Options (Settings window, command line)

extension Config.Profile {
    /// Auto connect needs auto restart: turning it off turns auto connect off.
    public mutating func setAutoRestart(_ on: Bool) {
        autoRestart = on
        if !on { autoConnect = false }
    }

    /// Auto connect needs no interactive authentication: turning it on turns auto
    /// connect off.
    public mutating func setInteractive(_ on: Bool) {
        interactive = on
        if on { autoConnect = false }
    }
}

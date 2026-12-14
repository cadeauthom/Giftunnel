import Foundation

// MARK: - Coding

// The JSON of the config files, every section written out (CONFIG.md): a missing key
// takes its default, a default value is not written, an unknown key is refused.

/// Coding key accepting any name, used to detect unknown keys.
struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// Throws `unknownKey` for the first key of the current object not in `allowed`.
func rejectUnknownKeys<K: CodingKey & CaseIterable>(
    _ decoder: Decoder, allowed: K.Type, extra: Set<String> = []
) throws {
    let known = Set(K.allCases.map(\.stringValue)).union(extra)
    let container = try decoder.container(keyedBy: AnyCodingKey.self)
    let unknown = container.allKeys
        .map(\.stringValue)
        .filter { !known.contains($0) }
        .sorted()
    if let key = unknown.first {
        throw ConfigIssue(
            path: ConfigIssue.path(decoder.codingPath + [AnyCodingKey(stringValue: key)]),
            kind: .unknownKey
        )
    }
}

extension Config: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, defaults, logs, cutOn, notifications, toggleAutoConnectShortcut, profiles, networks
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self, extra: ["$schema"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        guard version == Config.currentVersion else {
            throw ConfigIssue(path: "version", kind: .unsupportedVersion(version))
        }
        defaults = try c.decodeIfPresent(Defaults.self, forKey: .defaults) ?? Defaults()
        logs = try c.decodeIfPresent(Logs.self, forKey: .logs) ?? Logs()
        cutOn = try c.decodeIfPresent(CutOn.self, forKey: .cutOn) ?? CutOn()
        notifications = try c.decodeIfPresent(Notifications.self, forKey: .notifications) ?? Notifications()
        toggleAutoConnectShortcut = try c.decodeIfPresent(String.self, forKey: .toggleAutoConnectShortcut)
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        networks = try c.decodeIfPresent([String: Network].self, forKey: .networks) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        if defaults != Defaults() { try c.encode(defaults, forKey: .defaults) }
        if logs != Logs() { try c.encode(logs, forKey: .logs) }
        if cutOn != CutOn() { try c.encode(cutOn, forKey: .cutOn) }
        if notifications != Notifications() { try c.encode(notifications, forKey: .notifications) }
        try c.encodeIfPresent(toggleAutoConnectShortcut, forKey: .toggleAutoConnectShortcut)
        try c.encode(profiles, forKey: .profiles)
        if !networks.isEmpty { try c.encode(networks, forKey: .networks) }
    }
}

extension KeyedEncodingContainer {
    /// Encodes `value` only when it differs from `defaultValue`.
    mutating func encode<T: Encodable & Equatable>(_ value: T, forKey key: Key, unlessEqualTo defaultValue: T) throws {
        if value != defaultValue { try encode(value, forKey: key) }
    }
}

extension Config.Defaults: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case sshPath, serverAliveInterval, serverAliveCountMax, connectTimeoutSeconds
        case restartDelaySeconds, maxRestarts, restartWindowMinutes, stopGraceSeconds
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config.Defaults()
        sshPath = try c.decodeIfPresent(String.self, forKey: .sshPath) ?? d.sshPath
        serverAliveInterval = try c.decodeIfPresent(Int.self, forKey: .serverAliveInterval) ?? d.serverAliveInterval
        serverAliveCountMax = try c.decodeIfPresent(Int.self, forKey: .serverAliveCountMax) ?? d.serverAliveCountMax
        connectTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .connectTimeoutSeconds) ?? d.connectTimeoutSeconds
        restartDelaySeconds = try c.decodeIfPresent(Int.self, forKey: .restartDelaySeconds) ?? d.restartDelaySeconds
        maxRestarts = try c.decodeIfPresent(Int.self, forKey: .maxRestarts) ?? d.maxRestarts
        restartWindowMinutes = try c.decodeIfPresent(Int.self, forKey: .restartWindowMinutes) ?? d.restartWindowMinutes
        stopGraceSeconds = try c.decodeIfPresent(Int.self, forKey: .stopGraceSeconds) ?? d.stopGraceSeconds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let d = Config.Defaults()
        try c.encode(sshPath, forKey: .sshPath, unlessEqualTo: d.sshPath)
        try c.encode(serverAliveInterval, forKey: .serverAliveInterval, unlessEqualTo: d.serverAliveInterval)
        try c.encode(serverAliveCountMax, forKey: .serverAliveCountMax, unlessEqualTo: d.serverAliveCountMax)
        try c.encode(connectTimeoutSeconds, forKey: .connectTimeoutSeconds, unlessEqualTo: d.connectTimeoutSeconds)
        try c.encode(restartDelaySeconds, forKey: .restartDelaySeconds, unlessEqualTo: d.restartDelaySeconds)
        try c.encode(maxRestarts, forKey: .maxRestarts, unlessEqualTo: d.maxRestarts)
        try c.encode(restartWindowMinutes, forKey: .restartWindowMinutes, unlessEqualTo: d.restartWindowMinutes)
        try c.encode(stopGraceSeconds, forKey: .stopGraceSeconds, unlessEqualTo: d.stopGraceSeconds)
    }
}

extension Config.Logs: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case maxLines, directory
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config.Logs()
        maxLines = try c.decodeIfPresent(Int.self, forKey: .maxLines) ?? d.maxLines
        directory = try c.decodeIfPresent(String.self, forKey: .directory) ?? d.directory
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let d = Config.Logs()
        try c.encode(maxLines, forKey: .maxLines, unlessEqualTo: d.maxLines)
        try c.encode(directory, forKey: .directory, unlessEqualTo: d.directory)
    }
}

extension Config.CutOn: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case sleepLongerThanMinutes, screenLock, screensaver, userSwitch, networkChange
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config.CutOn()
        // Missing key = default; explicit null = never.
        if !c.contains(.sleepLongerThanMinutes) {
            sleepLongerThanMinutes = d.sleepLongerThanMinutes
        } else if try c.decodeNil(forKey: .sleepLongerThanMinutes) {
            sleepLongerThanMinutes = nil
        } else {
            sleepLongerThanMinutes = try c.decode(Int.self, forKey: .sleepLongerThanMinutes)
        }
        screenLock = try c.decodeIfPresent(Bool.self, forKey: .screenLock) ?? d.screenLock
        screensaver = try c.decodeIfPresent(Bool.self, forKey: .screensaver) ?? d.screensaver
        userSwitch = try c.decodeIfPresent(Bool.self, forKey: .userSwitch) ?? d.userSwitch
        networkChange = try c.decodeIfPresent(Bool.self, forKey: .networkChange) ?? d.networkChange
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let d = Config.CutOn()
        if sleepLongerThanMinutes != d.sleepLongerThanMinutes {
            if let minutes = sleepLongerThanMinutes {
                try c.encode(minutes, forKey: .sleepLongerThanMinutes)
            } else {
                try c.encodeNil(forKey: .sleepLongerThanMinutes)  // null = never
            }
        }
        try c.encode(screenLock, forKey: .screenLock, unlessEqualTo: d.screenLock)
        try c.encode(screensaver, forKey: .screensaver, unlessEqualTo: d.screensaver)
        try c.encode(userSwitch, forKey: .userSwitch, unlessEqualTo: d.userSwitch)
        try c.encode(networkChange, forKey: .networkChange, unlessEqualTo: d.networkChange)
    }
}

extension Config.Notifications: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, connected, failed, cut
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config.Notifications()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? d.connected
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? d.failed
        cut = try c.decodeIfPresent(Bool.self, forKey: .cut) ?? d.cut
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let d = Config.Notifications()
        try c.encode(enabled, forKey: .enabled, unlessEqualTo: d.enabled)
        try c.encode(connected, forKey: .connected, unlessEqualTo: d.connected)
        try c.encode(failed, forKey: .failed, unlessEqualTo: d.failed)
        try c.encode(cut, forKey: .cut, unlessEqualTo: d.cut)
    }
}

extension Config.Profile: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, port, autoRestart, autoConnect, interactive, candidates
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        port = try c.decode(Int.self, forKey: .port)
        autoRestart = try c.decodeIfPresent(Bool.self, forKey: .autoRestart) ?? false
        autoConnect = try c.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? false
        interactive = try c.decodeIfPresent(Bool.self, forKey: .interactive) ?? false
        candidates = try c.decode([Config.Candidate].self, forKey: .candidates)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(port, forKey: .port)
        try c.encode(autoRestart, forKey: .autoRestart, unlessEqualTo: false)
        try c.encode(autoConnect, forKey: .autoConnect, unlessEqualTo: false)
        try c.encode(interactive, forKey: .interactive, unlessEqualTo: false)
        try c.encode(candidates, forKey: .candidates)
    }
}

extension Config.Candidate: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case configFile, host, whenNetwork, connectTimeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configFile = try c.decodeIfPresent(String.self, forKey: .configFile)
        host = try c.decode(String.self, forKey: .host)
        whenNetwork = try c.decodeIfPresent(String.self, forKey: .whenNetwork)
        connectTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .connectTimeoutSeconds)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(configFile, forKey: .configFile)
        try c.encode(host, forKey: .host)
        try c.encodeIfPresent(whenNetwork, forKey: .whenNetwork)
        try c.encodeIfPresent(connectTimeoutSeconds, forKey: .connectTimeoutSeconds)
    }
}

extension Config.Network: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case gatewayMac, ssid
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(decoder, allowed: CodingKeys.self)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(gatewayMac: try c.decode(String.self, forKey: .gatewayMac),
                  ssid: try c.decodeIfPresent(String.self, forKey: .ssid))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gatewayMac, forKey: .gatewayMac)
        try c.encodeIfPresent(ssid, forKey: .ssid)
    }
}

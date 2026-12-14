import Foundation

/// One problem found in a config file.
public struct ConfigIssue: Error, Equatable, Sendable, CustomStringConvertible {
    public enum HostProblem: Equatable, Sendable {
        case empty, leadingDash, whitespace, controlCharacter
    }

    public enum Kind: Equatable, Sendable {
        case invalidJSON(String)
        case unreadable(String)
        case unsupportedVersion(Int)
        case missingKey
        case wrongType(expected: String)
        case invalidValue(String)
        case unknownKey
        case outOfRange(value: Int, allowed: String)
        case emptyName
        /// A profile name with a character outside `[A-Za-z0-9._-]`, or starting with `-`.
        case profileNameCharacters(String)
        /// A profile name longer than `ConfigValidation.maxProfileNameLength` characters.
        case profileNameTooLong(String)
        case duplicateName(String)
        case noCandidate
        case invalidHost(String, HostProblem)
        case relativeSSHPath(String)
        /// `autoConnect` without `autoRestart` (D32).
        case autoConnectWithoutAutoRestart
        /// `autoConnect` with `interactive` (D32: no password dialog at launch).
        case autoConnectInteractive
        /// `ssid` empty or longer than 32 bytes in UTF-8.
        case invalidSsid(String)
        /// `gatewayMac` neither `xx:xx:xx:xx:xx:xx` nor `*`.
        case invalidMAC(String)
        /// `gatewayMac` `*` without `ssid`.
        case anyRouterWithoutSsid
        /// `ssid` with a router MAC.
        case ssidWithRouter
        /// Two networks with the same MAC, or `*` with the same `ssid`.
        case sameNetwork(String)
        /// A network name longer than 32 bytes in UTF-8 (the Wi-Fi name rule).
        case networkNameTooLong(String)
        /// `whenNetwork` naming no network of `networks`.
        case unknownNetwork(String)
        /// `toggleAutoConnectShortcut` not in the `Shortcut` format.
        case invalidShortcut(String)
        /// A path that must be absolute (after `~` expansion).
        case relativePath(String)
        /// A top-level key of the other config file (D34), e.g. `profiles` in config.json.
        case belongsInOtherFile(String)
        /// A `configFile` with a character that cannot go in an ssh `Include` line.
        case configFileCharacters(String)
    }

    /// Location of the problem, e.g. `profiles[0] "frontdoor" › candidates[1] › host`.
    /// Empty for the whole file.
    public let path: String
    public let kind: Kind

    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }

    public var description: String {
        path.isEmpty ? message : "\(path): \(message)"
    }

    public var message: String {
        switch kind {
        case .invalidJSON(let detail): return "invalid JSON (\(detail))"
        case .unreadable(let detail): return "cannot read the file (\(detail))"
        case .unsupportedVersion(let v): return "unsupported version \(v) (expected \(Config.currentVersion))"
        case .missingKey: return "required key is missing"
        case .wrongType(let expected): return "expected \(expected)"
        case .invalidValue(let detail): return "invalid value (\(detail))"
        case .unknownKey: return "unknown key"
        case .outOfRange(let value, let allowed): return "\(value) is out of range (\(allowed))"
        case .emptyName: return "name must not be empty"
        case .profileNameCharacters(let name):
            return "name \"\(name)\" may only use letters, digits, \".\", \"_\" and \"-\", and must not start with \"-\""
        case .profileNameTooLong(let name):
            return "name \"\(name)\" is longer than \(ConfigValidation.maxProfileNameLength) characters"
        case .duplicateName(let name): return "duplicate profile name \"\(name)\""
        case .noCandidate: return "at least one host is required (candidates)"
        case .invalidHost(let host, let problem):
            switch problem {
            case .empty: return "host must not be empty"
            case .leadingDash: return "host \"\(host)\" must not start with \"-\""
            case .whitespace: return "host \"\(host)\" must not contain whitespace"
            case .controlCharacter: return "host must not contain control characters"
            }
        case .relativeSSHPath(let p): return "\"\(p)\" is not an absolute path"
        case .autoConnectWithoutAutoRestart: return "⏻ Auto connect (autoConnect) needs ↻ Auto restart (autoRestart)"
        case .autoConnectInteractive: return "⏻ Auto connect (autoConnect) needs Interactive off (interactive false)"
        case .invalidSsid(let ssid):
            return ssid.isEmpty ? "Wi-Fi name must not be empty"
                : "Wi-Fi name \"\(ssid)\" is longer than 32 bytes"
        case .invalidMAC(let mac): return "\"\(mac)\" is not a MAC address (xx:xx:xx:xx:xx:xx) or \"*\""
        case .anyRouterWithoutSsid: return "a Wi-Fi, any router (gatewayMac \"*\") needs its Wi-Fi name (ssid)"
        case .ssidWithRouter: return "a Wi-Fi name (ssid) only goes with any router (gatewayMac \"*\")"
        case .networkNameTooLong(let name): return "network name \"\(name)\" is longer than 32 bytes (as a Wi-Fi name)"
        case .sameNetwork(let other): return "same network as \"\(other)\""
        case .unknownNetwork(let name): return "no network named \"\(name)\" in networks"
        case .invalidShortcut(let s):
            return "\"\(s)\" is not a shortcut (e.g. ctrl+opt+cmd+g: ctrl, opt, shift, cmd in that order, at least one of ctrl, opt, cmd, then a-z, 0-9, f1-f12 or space)"
        case .relativePath(let p): return "\"\(p)\" is not an absolute path"
        case .belongsInOtherFile(let file): return "belongs in \(file)"
        case .configFileCharacters(let p):
            return "\"\(p)\" must not contain a double quote, a control character or a wildcard (* ? [)"
        }
    }

    /// Joins coding path components: `profiles[0] › port`.
    static func path(_ codingPath: [CodingKey]) -> String {
        var parts: [String] = []
        for key in codingPath {
            if let index = key.intValue, let last = parts.popLast() {
                parts.append("\(last)[\(index)]")
            } else {
                parts.append(key.stringValue)
            }
        }
        return parts.joined(separator: " › ")
    }

    init(decodingError error: DecodingError) {
        switch error {
        case .typeMismatch(let type, let ctx), .valueNotFound(let type, let ctx):
            self.init(path: Self.path(ctx.codingPath), kind: .wrongType(expected: Self.jsonTypeName(type)))
        case .keyNotFound(let key, let ctx):
            self.init(path: Self.path(ctx.codingPath + [key]), kind: .missingKey)
        case .dataCorrupted(let ctx):
            if ctx.codingPath.isEmpty {
                let detail = (ctx.underlyingError as NSError?)?.localizedDescription ?? ctx.debugDescription
                self.init(path: "", kind: .invalidJSON(detail))
            } else {
                self.init(path: Self.path(ctx.codingPath), kind: .invalidValue(ctx.debugDescription))
            }
        @unknown default:
            self.init(path: "", kind: .invalidJSON(String(describing: error)))
        }
    }

    private static func jsonTypeName(_ type: Any.Type) -> String {
        switch type {
        case is Int.Type: return "an integer"
        case is Bool.Type: return "a boolean"
        case is String.Type: return "a string"
        case is [Any].Type: return "an array"
        default:
            let name = String(describing: type)
            if name.hasPrefix("Array") { return "an array" }
            return "an object"
        }
    }
}

/// All issues of a config file that cannot be used.
public struct ConfigError: Error, Equatable, Sendable, CustomStringConvertible {
    public let issues: [ConfigIssue]

    public init(issues: [ConfigIssue]) {
        self.issues = issues
    }

    public var description: String {
        issues.map(\.description).joined(separator: "\n")
    }
}

/// Validation rules of docs/CONFIG.md that are not enforced by decoding.
public enum ConfigValidation {
    /// Returns every issue found (empty = valid).
    public static func validate(
        _ config: Config,
        homeDirectory: String = NSHomeDirectory()
    ) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []

        func within(_ value: Int, _ range: ClosedRange<Int>, _ path: String) {
            if !range.contains(value) {
                issues.append(ConfigIssue(path: path, kind: .outOfRange(value: value, allowed: describe(range))))
            }
        }
        typealias L = Config.Limits

        if config.version != Config.currentVersion {
            issues.append(ConfigIssue(path: "version", kind: .unsupportedVersion(config.version)))
        }

        let d = config.defaults
        if !expandTilde(d.sshPath, homeDirectory: homeDirectory).hasPrefix("/") {
            issues.append(ConfigIssue(path: "defaults › sshPath", kind: .relativeSSHPath(d.sshPath)))
        }
        within(d.serverAliveInterval, L.seconds, "defaults › serverAliveInterval")
        within(d.serverAliveCountMax, L.serverAliveCountMax, "defaults › serverAliveCountMax")
        within(d.connectTimeoutSeconds, L.seconds, "defaults › connectTimeoutSeconds")
        within(d.restartDelaySeconds, L.restartDelaySeconds, "defaults › restartDelaySeconds")
        within(d.maxRestarts, L.maxRestarts, "defaults › maxRestarts")
        within(d.restartWindowMinutes, L.restartWindowMinutes, "defaults › restartWindowMinutes")
        within(d.stopGraceSeconds, L.seconds, "defaults › stopGraceSeconds")

        within(config.logs.maxLines, L.logLines, "logs › maxLines")
        if !expandTilde(config.logs.directory, homeDirectory: homeDirectory).hasPrefix("/") {
            issues.append(ConfigIssue(path: "logs › directory", kind: .relativePath(config.logs.directory)))
        }

        if let spec = config.toggleAutoConnectShortcut, Shortcut(spec) == nil {
            issues.append(ConfigIssue(path: "toggleAutoConnectShortcut", kind: .invalidShortcut(spec)))
        }

        if let minutes = config.cutOn.sleepLongerThanMinutes {
            within(minutes, L.sleepMinutes, "cutOn › sleepLongerThanMinutes")
        }

        var seenNames: Set<String> = []
        issues += validateNetworks(config.networks)
        for (i, profile) in config.profiles.enumerated() {
            let p = profilePath(i, profile.name)
            issues += validateProfileName(profile.name, path: "\(p) › name")
            if !profile.name.isEmpty {
                if seenNames.contains(profile.name) {
                    issues.append(ConfigIssue(path: "\(p) › name", kind: .duplicateName(profile.name)))
                }
                seenNames.insert(profile.name)
            }
            if !Config.Profile.allowedPorts.contains(profile.port) {
                issues.append(ConfigIssue(path: "\(p) › port", kind: .outOfRange(value: profile.port,
                                                                                allowed: describe(Config.Profile.allowedPorts))))
            }
            if profile.autoConnect {
                if !profile.autoRestart {
                    issues.append(ConfigIssue(path: "\(p) › autoConnect", kind: .autoConnectWithoutAutoRestart))
                }
                if profile.interactive {
                    issues.append(ConfigIssue(path: "\(p) › autoConnect", kind: .autoConnectInteractive))
                }
            }
            if profile.candidates.isEmpty {
                issues.append(ConfigIssue(path: "\(p) › candidates", kind: .noCandidate))
            }
            for (j, candidate) in profile.candidates.enumerated() {
                let c = "\(p) › candidates[\(j)]"
                if let file = candidate.configFile {
                    if let kind = configFileProblem(file, homeDirectory: homeDirectory) {
                        issues.append(ConfigIssue(path: "\(c) › configFile", kind: kind))
                    }
                }
                if let problem = hostProblem(candidate.host) {
                    issues.append(ConfigIssue(path: "\(c) › host", kind: .invalidHost(candidate.host, problem)))
                }
                if let name = candidate.whenNetwork, config.networks[name] == nil {
                    issues.append(ConfigIssue(path: "\(c) › whenNetwork", kind: .unknownNetwork(name)))
                }
                if let timeout = candidate.connectTimeoutSeconds {
                    within(timeout, L.seconds, "\(c) › connectTimeoutSeconds")
                }
            }
        }
        return issues
    }

    /// `1–999`, `1024–65535`.
    public static func describe(_ range: ClosedRange<Int>) -> String {
        "\(range.lowerBound)–\(range.upperBound)"
    }

    /// Rules of `networks` (CONFIG.md): names, MAC or `*` with `ssid`, one network per
    /// test (reported on the later name, in name order).
    static func validateNetworks(_ networks: [String: Config.Network]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        var seen: [Config.Network: String] = [:]
        for name in networks.keys.sorted() {
            let network = networks[name]!
            let n = "networks › \(name)"
            issues += validateNetworkName(name, path: n)
            if network.isWiFi {
                if let ssid = network.ssid {
                    if !isValidSsid(ssid) {
                        issues.append(ConfigIssue(path: "\(n) › ssid", kind: .invalidSsid(ssid)))
                    }
                } else {
                    issues.append(ConfigIssue(path: n, kind: .anyRouterWithoutSsid))
                }
            } else {
                if !MACAddress.isValid(network.gatewayMac) {
                    issues.append(ConfigIssue(path: "\(n) › gatewayMac", kind: .invalidMAC(network.gatewayMac)))
                }
                if network.ssid != nil {
                    issues.append(ConfigIssue(path: "\(n) › ssid", kind: .ssidWithRouter))
                }
            }
            if let other = seen[network] {
                issues.append(ConfigIssue(path: n, kind: .sameNetwork(other)))
            } else {
                seen[network] = name
            }
        }
        return issues
    }

    /// Issues of a network name: the Wi-Fi name rule (user 2026-12-01), 1 to 32 bytes in
    /// UTF-8, any character.
    static func validateNetworkName(_ name: String, path: String = "name") -> [ConfigIssue] {
        if name.isEmpty { return [ConfigIssue(path: path, kind: .emptyName)] }
        if name.utf8.count > 32 { return [ConfigIssue(path: path, kind: .networkNameTooLong(name))] }
        return []
    }

    /// A Wi-Fi name (SSID): 1 to 32 bytes.
    static func isValidSsid(_ ssid: String) -> Bool {
        !ssid.isEmpty && ssid.utf8.count <= 32
    }

    /// Why `ssid` cannot be a Wi-Fi name; nil when it can (load, save, command line, sheet).
    static func ssidProblem(_ ssid: String) -> String? {
        isValidSsid(ssid) ? nil : ConfigIssue(path: "", kind: .invalidSsid(ssid)).message
    }

    /// Characters allowed in a profile name (ASCII letters, digits, `.`, `_`, `-`).
    public static func isProfileNameCharacter(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "." || c == "_" || c == "-")
    }

    /// Longest profile name, in characters (keeps the menu narrow).
    public static let maxProfileNameLength = 24

    /// Issues of a profile name: non-empty, only `[A-Za-z0-9._-]`, not starting with `-`
    /// (so it needs no quoting in a terminal and is never read as an option), at most
    /// `maxProfileNameLength` characters.
    public static func validateProfileName(_ name: String, path: String = "name") -> [ConfigIssue] {
        if name.isEmpty {
            return [ConfigIssue(path: path, kind: .emptyName)]
        }
        if name.hasPrefix("-") || !name.allSatisfy(isProfileNameCharacter) {
            return [ConfigIssue(path: path, kind: .profileNameCharacters(name))]
        }
        if name.count > maxProfileNameLength {
            return [ConfigIssue(path: path, kind: .profileNameTooLong(name))]
        }
        return []
    }

    /// U+0000–U+001F and U+007F: refused in hosts and config file paths (CONFIG.md).
    public static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value <= 0x1F || scalar.value == 0x7F
    }

    /// `nil` if `host` is acceptable as an ssh destination.
    static func hostProblem(_ host: String) -> ConfigIssue.HostProblem? {
        if host.isEmpty { return .empty }
        for scalar in host.unicodeScalars {
            if isControl(scalar) { return .controlCharacter }
            if scalar.properties.isWhitespace { return .whitespace }
        }
        if host.hasPrefix("-") { return .leadingDash }
        return nil
    }

    /// `nil` if `path` can be a `configFile`: absolute after `~` expansion, and fit for
    /// the quoted `Include` line of the generated file (no `"`, no control character, no
    /// wildcard: `Include` expands them, `ssh -F` does not).
    public static func configFileProblem(_ path: String, homeDirectory: String = NSHomeDirectory()) -> ConfigIssue.Kind? {
        for scalar in path.unicodeScalars {
            if isControl(scalar) || "\"*?[".unicodeScalars.contains(scalar) {
                return .configFileCharacters(path)
            }
        }
        if !expandTilde(path, homeDirectory: homeDirectory).hasPrefix("/") {
            return .relativePath(path)
        }
        return nil
    }

    /// Expands a leading `~` or `~/` to the home directory. Other forms are unchanged.
    public static func expandTilde(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        if path == "~" { return homeDirectory }
        if path.hasPrefix("~/") { return homeDirectory + path.dropFirst(1) }
        return path
    }

    static func profilePath(_ index: Int, _ name: String) -> String {
        name.isEmpty ? "profiles[\(index)]" : "profiles[\(index)] \"\(name)\""
    }
}

import Foundation

/// A change made from the command line (ARCHITECTURE §12) to the pending changes shared
/// with the Settings window (`new`, `update`). `save` writes them. Validation
/// happens at `diff` / `save`, as in the Settings window: a profile may be
/// incomplete meanwhile (no host yet).
public enum ProfileEdit: Codable, Equatable, Sendable {
    /// `new [options]`: a profile added at once, like the window's "+" (`rename`: its
    /// name, else an automatic `new-N`).
    case new(ProfileChanges)
    /// `import <file|name> [--name N]`: `json` is the file's content (read by the command
    /// line); the profile joins the pending changes under its name or `rename`.
    case importProfile(json: String, rename: String?)
    /// `--name` (rename), `--port`, `--[no-]auto-restart`…
    case set(ProfileTarget, ProfileChanges)
    /// `update <profile> --delete`.
    case delete(String)
    /// `duplicate <profile> [--name N]`: a copy after it, like the window's Duplicate
    /// (`<name>-copy` without `rename`).
    case duplicate(String, rename: String?)
    /// `host <host> [options]`: added when the profile does not have it, else changed.
    case host(ProfileTarget, host: String, HostChanges)
    /// `host <host> --remove`.
    case hostRemove(ProfileTarget, host: String)
    /// `networks add-current|add|rename|use-current|forget`.
    case network(NetworkEdit)
}

/// The profile an edit acts on.
public enum ProfileTarget: Codable, Equatable, Sendable {
    /// A profile of the pending changes, by name.
    case profile(String)
}

/// Network condition of a host (§12).
public enum HostCondition: Codable, Equatable, Sendable {
    /// `--when-network NAME`: a named network.
    case network(String)
    /// `--any-network`: no condition.
    case any
}

/// ssh config file of a host (§5, §12).
public enum HostConfigFile: Codable, Equatable, Sendable {
    /// `--config-file PATH`: read instead of the standard ssh config files.
    case file(String)
    /// `--no-config-file`: the standard ssh config files.
    case standard
}

/// Options of `host <host>`; `nil` = unchanged (or the default for a new host).
public struct HostChanges: Codable, Equatable, Sendable {
    public var condition: HostCondition?
    public var timeout: Int?
    /// 1-based position in the try order; a new host goes last without it.
    public var at: Int?
    public var configFile: HostConfigFile?

    public init(condition: HostCondition? = nil, timeout: Int? = nil, at: Int? = nil,
                configFile: HostConfigFile? = nil) {
        self.condition = condition
        self.timeout = timeout
        self.at = at
        self.configFile = configFile
    }
}

/// Fields changed by `--name`, `--port`…; `nil` = unchanged.
public struct ProfileChanges: Codable, Equatable, Sendable {
    public var port: Int?
    public var rename: String?
    public var autoRestart: Bool?
    public var autoConnect: Bool?
    public var interactive: Bool?
    /// `update <profile> --at <position>`: its place in the list (1 = first; past the
    /// end: last), as dragging it in the window.
    public var at: Int?

    public init(port: Int? = nil, rename: String? = nil, autoRestart: Bool? = nil,
                autoConnect: Bool? = nil, interactive: Bool? = nil, at: Int? = nil) {
        self.port = port
        self.rename = rename
        self.autoRestart = autoRestart
        self.autoConnect = autoConnect
        self.interactive = interactive
        self.at = at
    }
}

/// Why an edit cannot be applied; nothing is changed then.
public struct ProfileEditError: Error, Equatable, Sendable {
    public let message: String
    /// `ControlExit.usage`: unknown profile or host, bad value.
    public let exitCode: Int32
    /// The profile name refused, when that is the problem (import asks another one).
    public let name: NameProblem?

    public enum NameProblem: Equatable, Sendable {
        case taken(String)
        case invalid(String)
    }

    init(_ message: String, exitCode: Int32 = ControlExit.usage, name: NameProblem? = nil) {
        self.message = message
        self.exitCode = exitCode
        self.name = name
    }
}

extension ProfileEdit {
    /// Applies the edit to `config` (the pending changes). Returns a summary.
    /// `current`: the current network, read only by the network edits that need it.
    public func apply(to config: inout Config, current: CurrentNetwork = CurrentNetwork()) throws -> String {
        if case .network(let edit) = self {
            return try edit.apply(to: &config, current: current)
        }
        if case .new(let changes) = self {
            if let name = changes.rename { try Self.checkFree(name, in: config.profiles) }
            var profile = config.newProfile(name: changes.rename)
            Self.change(&profile, changes)
            config.profiles.append(profile)
            return "new: \(profile.name) added to the pending changes (giftunnel update \(profile.name) host <host>, then giftunnel save)"
                + Self.autoConnectNote(changes, profile)
        }
        if case .duplicate(let name, let rename) = self {
            guard let i = config.profiles.firstIndex(where: { $0.name == name }) else {
                throw ProfileEditError("unknown profile \"\(name)\"")
            }
            if let rename { try Self.checkFree(rename, in: config.profiles) }
            var copy = config.profiles[i]
            copy.name = rename ?? config.duplicateName(of: name)
            copy.automaticName = false
            copy.id = UUID()
            config.profiles.insert(copy, at: i + 1)
            return "duplicate: \(copy.name) added after \(name) to the pending changes (giftunnel save)"
        }
        if case .importProfile(let json, let rename) = self {
            var profile = try Self.decodeProfile(json: json)
            profile.name = rename ?? profile.name
            if config.profiles.contains(where: { $0.name == profile.name }), rename == nil {
                throw ProfileEditError("a profile named \"\(profile.name)\" already exists: import it with --name <name>",
                                       name: .taken(profile.name))
            }
            try Self.checkFree(profile.name, in: config.profiles)
            profile.automaticName = false
            config.profiles.append(profile)
            let index = config.profiles.count - 1
            let problems = config.issues(of: .profiles).ofProfile(at: index)
            var summary = "import: \(profile.name) added to the pending changes (giftunnel save)"
            if !problems.isEmpty {
                summary += "; to fix before saving: " + problems.map(\.message).joined(separator: "; ")
            }
            return summary
        }
        return try apply(toProfiles: &config.profiles, networks: config.networks)
    }

    private func apply(toProfiles profiles: inout [Config.Profile], networks: [String: Config.Network]) throws -> String {
        func index(_ target: ProfileTarget) throws -> Int {
            switch target {
            case .profile(let name):
                guard let i = profiles.firstIndex(where: { $0.name == name }) else {
                    throw ProfileEditError("unknown profile \"\(name)\"")
                }
                return i
            }
        }
        func shown(_ i: Int) -> String { profiles[i].name.isEmpty ? "(no name yet)" : profiles[i].name }
        /// The host edit made, with the name following the first host as in the window.
        func prefill(_ i: Int, from before: Config.Profile, _ summary: String) -> String {
            profiles[i] = profiles[i].prefillingName(from: before)
            guard profiles[i].name != before.name else { return summary }
            return summary + "; renamed \(shown(i)) (follows its first host)"
        }

        switch self {
        case .set(let target, let changes):
            let i = try index(target)
            var profile = profiles[i]
            if let rename = changes.rename {
                if rename != profile.name { try Self.checkFree(rename, in: profiles) }
                profile.name = rename
                profile.automaticName = false  // set by hand, even to new-N
            }
            Self.change(&profile, changes)
            profiles[i] = profile
            let note = Self.autoConnectNote(changes, profile)
            if let at = changes.at {
                let moved = profiles.remove(at: i)
                profiles.insert(moved, at: min(at, profiles.count + 1) - 1)
                return "update: \(moved.name.isEmpty ? "(no name yet)" : moved.name) changed, now at position \(min(at, profiles.count))" + note
            }
            return "update: \(shown(i)) changed" + note

        case .delete(let name):
            profiles.remove(at: try index(.profile(name)))
            return "update: \(name) deleted"

        case .host(let target, let host, let changes):
            let i = try index(target)
            let before = profiles[i]
            let existing = profiles[i].candidates.firstIndex { $0.host == host }
            var candidate = existing.map { profiles[i].candidates[$0] } ?? Config.Candidate(host: host)
            if let timeout = changes.timeout { candidate.connectTimeoutSeconds = timeout }
            switch changes.configFile {
            case nil: break
            case .standard: candidate.configFile = nil
            case .file(let path): candidate.configFile = path
            }
            switch changes.condition {
            case nil: break
            case .any: candidate.whenNetwork = nil
            case .network(let name):
                guard networks[name] != nil else {
                    throw ProfileEditError("no network named \"\(name)\" (giftunnel networks)")
                }
                candidate.whenNetwork = name
            }
            if let j = existing {
                profiles[i].candidates.remove(at: j)
                let at = try changes.at.map { try Self.position($0, count: profiles[i].candidates.count + 1) } ?? j
                profiles[i].candidates.insert(candidate, at: at)
                return prefill(i, from: before, "update: \(shown(i)): host \(host) changed (\(at + 1) in the try order)")
            }
            let count = profiles[i].candidates.count
            let at = try changes.at.map { try Self.position($0, count: count + 1) } ?? count
            profiles[i].candidates.insert(candidate, at: at)
            return prefill(i, from: before, "update: \(shown(i)): host \(host) added at \(at + 1)")

        case .hostRemove(let target, let host):
            let i = try index(target)
            let before = profiles[i]
            guard let j = profiles[i].candidates.firstIndex(where: { $0.host == host }) else {
                throw ProfileEditError("\(shown(i)) has no host \"\(host)\"")
            }
            profiles[i].candidates.remove(at: j)
            return prefill(i, from: before, "update: \(shown(i)): host \(host) removed")

        case .new, .importProfile, .network, .duplicate:
            preconditionFailure("new, import and network edits apply to the config")
        }
    }

    /// `--port`, `--[no-]auto-restart`, `--[no-]auto-connect`, `--[no-]interactive`
    /// (not `--name`).
    private static func change(_ profile: inout Config.Profile, _ changes: ProfileChanges) {
        if let port = changes.port { profile.port = port }
        if let connect = changes.autoConnect { profile.autoConnect = connect }
        if let interactive = changes.interactive { profile.setInteractive(interactive) }
        if let auto = changes.autoRestart { profile.setAutoRestart(auto) }
    }

    /// `--auto-connect` asked but turned off by the rule (`--interactive` or
    /// `--no-auto-restart` in the same command): said, not silent.
    static func autoConnectNote(_ changes: ProfileChanges, _ profile: Config.Profile) -> String {
        guard changes.autoConnect == true, !profile.autoConnect else { return "" }
        return "; ⏻ Auto connect left off: it needs ↻ Auto restart and Interactive off"
    }

    /// A name that can be given to a profile: valid and not taken (refused at once, not
    /// only at save).
    static func checkFree(_ name: String, in profiles: [Config.Profile]) throws {
        if let issue = ConfigValidation.validateProfileName(name).first {
            throw ProfileEditError(issue.message, name: .invalid(name))
        }
        if profiles.contains(where: { $0.name == name }) {
            throw ProfileEditError("a profile named \"\(name)\" already exists", name: .taken(name))
        }
    }

    /// One entry of profiles.json, as JSON.
    static func decodeProfile(json: String) throws -> Config.Profile {
        do {
            return try JSONDecoder().decode(Config.Profile.self, from: Data(json.utf8))
        } catch let issue as ConfigIssue {
            throw ProfileEditError("invalid profile JSON: \(issue)")
        } catch let error as DecodingError {
            throw ProfileEditError("invalid profile JSON: \(ConfigIssue(decodingError: error))")
        } catch {
            throw ProfileEditError("invalid profile JSON: \(error.localizedDescription)")
        }
    }

    /// 0-based index for a 1-based `at` among `count` places (`nil` = last).
    private static func position(_ at: Int?, count: Int) throws -> Int {
        guard let at else { return count - 1 }
        guard (1...max(count, 1)).contains(at) else {
            throw ProfileEditError("--at must be between 1 and \(count)")
        }
        return at - 1
    }
}

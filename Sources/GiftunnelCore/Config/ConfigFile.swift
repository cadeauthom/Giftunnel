import Foundation

/// The two config files (ARCHITECTURE §9, D34): general settings and profiles.
public enum ConfigFile: String, CaseIterable, Codable, Sendable {
    /// `config.json`: `defaults`, `logs`, `cutOn`, `notifications`.
    case general
    /// `profiles.json`: `profiles`.
    case profiles

    public var fileName: String {
        switch self {
        case .general: return "config.json"
        case .profiles: return "profiles.json"
        }
    }

    /// The JSON schema of this file (`docs/<file>.schema.json` of the repository), written
    /// as `$schema` in a file the app creates: editors complete and check it.
    public var schemaURL: String {
        switch self {
        case .general: return "\(Repository.raw)/docs/config.schema.json"
        case .profiles: return "\(Repository.raw)/docs/profiles.schema.json"
        }
    }

    /// Top-level keys that belong to the other file.
    var foreignKeys: [String] {
        switch self {
        case .general: return ["profiles", "networks"]
        case .profiles: return ["defaults", "logs", "cutOn", "notifications", "toggleAutoConnectShortcut"]
        }
    }

    /// Whether a validation issue concerns this file.
    func owns(_ issue: ConfigIssue) -> Bool {
        let isProfile = issue.path.hasPrefix("profiles") || issue.path.hasPrefix("networks")
        switch self {
        case .general: return !isProfile
        case .profiles: return isProfile || issue.path == "version" || issue.path.isEmpty
        }
    }
}

extension Config {
    /// Decodes and validates one of the two files. Throws `ConfigError` listing every
    /// issue (decoding stops at the first structural issue; validation reports them
    /// all). The result holds that file's part; the other part keeps its defaults. A key
    /// of the other file is rejected.
    public static func parse(_ data: Data, as file: ConfigFile, homeDirectory: String = NSHomeDirectory()) throws -> Config {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let foreign = file.foreignKeys.filter { object[$0] != nil }
            if !foreign.isEmpty {
                let other = ConfigFile.allCases.first { $0 != file }!
                throw ConfigError(issues: foreign.map {
                    ConfigIssue(path: $0, kind: .belongsInOtherFile(other.fileName))
                })
            }
        }
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch let issue as ConfigIssue {
            throw ConfigError(issues: [issue])
        } catch let error as DecodingError {
            throw ConfigError(issues: [ConfigIssue(decodingError: error)])
        }
        let issues = ConfigValidation.validate(config, homeDirectory: homeDirectory).filter(file.owns)
        guard issues.isEmpty else { throw ConfigError(issues: issues) }
        return config
    }

    /// The `$schema` value of a file's content, if any.
    static func schema(in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["$schema"] as? String
    }

    /// Content of one of the two files (`JSONFile` format), with
    /// `schema` written as `$schema` when given (kept from the file as it was read).
    func encoded(as file: ConfigFile, schema: String? = nil) throws -> Data {
        var part = Config(version: version)
        switch file {
        case .general:
            part.takeGeneralPart(of: self)
        case .profiles:
            part.profiles = profiles
            part.networks = networks
        }
        // Only values that differ from their default are written (Codable). `profiles`
        // is always written: dropped from the general file.
        let data = try JSONFile.encode(part)
        guard file == .general || schema != nil,
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return data }
        if file == .general { object["profiles"] = nil }
        if let schema { object["$schema"] = schema }
        var rewritten = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        rewritten.append(0x0A)
        return rewritten
    }

    /// Settings "Merge" (§8.3): `mine` (the unsaved profiles of the Settings window)
    /// followed by the profiles of `disk` (the file as edited on disk) that differ:
    /// a profile identical to one of `mine` is left out; a name already used gets the
    /// suffix `-disk` (`-disk-2`… if that is taken too). Names stay unique.
    public static func mergeProfiles(mine: [Profile], disk: [Profile]) -> [Profile] {
        var result = mine
        for profile in disk where !mine.contains(profile) {
            var added = profile
            let names = Set(result.map(\.name))
            if names.contains(added.name) {
                var n = 1
                repeat {
                    added.name = n == 1 ? "\(profile.name)-disk" : "\(profile.name)-disk-\(n)"
                    n += 1
                } while names.contains(added.name)
            }
            result.append(added)
        }
        return result
    }

    /// Issues of this config that concern `file`.
    public func issues(of file: ConfigFile, homeDirectory: String = NSHomeDirectory()) -> [ConfigIssue] {
        ConfigValidation.validate(self, homeDirectory: homeDirectory).filter(file.owns)
    }
}

extension Array where Element == ConfigIssue {
    /// The issues of profile `index` (paths start with `profiles[index]`).
    public func ofProfile(at index: Int) -> [ConfigIssue] {
        filter { $0.path.hasPrefix("profiles[\(index)]") }
    }
}

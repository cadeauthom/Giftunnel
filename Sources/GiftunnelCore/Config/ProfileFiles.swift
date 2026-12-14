import Foundation

/// One profile per file, to keep or pass around (ARCHITECTURE §9, §12): `export` /
/// `import` and the Export… / Import… buttons of the Profiles tab. The file is one entry
/// of `profiles.json`; the named networks its hosts use are not in it (an unknown
/// network is reported by the validation, like any other problem).
public enum ProfileFiles {
    /// Folder of the exported profiles, next to the config files.
    public static func folder(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("profiles", isDirectory: true)
    }

    /// `<folder>/<name>.json`; nil when the name cannot be a file name (only a valid
    /// profile name can: `[A-Za-z0-9._-]`, so no path separator).
    public static func file(named name: String, configDirectory: URL) -> URL? {
        guard ConfigValidation.validateProfileName(name).isEmpty else { return nil }
        return folder(configDirectory: configDirectory).appendingPathComponent("\(name).json")
    }

    enum ExportError: Error, Equatable, CustomStringConvertible {
        /// The file is there and `replace` was not given.
        case exists(String)
        case write(String, String)

        public var description: String {
            switch self {
            case .exists(let path): return "\(path) exists (--force to replace it)"
            case .write(let path, let reason): return "cannot write \(path): \(reason)"
            }
        }
    }

    /// The profile as JSON, as in `profiles.json` (problems included: an unfinished
    /// profile can be kept this way).
    static func encoded(_ profile: Config.Profile) throws -> Data {
        try JSONFile.encode(profile)
    }

    /// Writes `profile` to `url`, private like the config files (folder and file owner
    /// only). An existing file is only replaced with `replace`.
    public static func write(_ profile: Config.Profile, to url: URL, replace: Bool) throws {
        let fm = FileManager.default
        if !replace, fm.fileExists(atPath: url.path) { throw ExportError.exists(url.path) }
        do {
            try PrivateFile.write(encoded(profile), to: url)
        } catch let error as ExportError {
            throw error
        } catch {
            throw ExportError.write(url.path, (error as NSError).localizedDescription)
        }
    }
}

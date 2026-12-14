import Foundation

/// The ssh config files the app writes and passes with `-F` (ARCHITECTURE §5): the
/// generic options of every tunnel, then the standard config files, or the candidate's
/// `configFile` instead of them (like `ssh -F`). One file per include choice:
/// `default.conf`, or `<hash of the configFile path>.conf`.
public enum SSHConfigFile {
    public static let defaultName = "default.conf"

    /// `~/Library/Caches/Giftunnel/ssh`: files made again before each launch. Its path
    /// must have no whitespace: for a `ProxyJump`, ssh runs `ssh -F <file> -W …` through
    /// `sh -c` without quoting the path (`Application Support` would be cut).
    public static func defaultDirectory(homeDirectory: String = NSHomeDirectory()) -> URL {
        AppFolders.url(AppFolders.caches, "ssh", homeDirectory: homeDirectory)
    }

    /// `default.conf`, or the FNV-1a 64-bit hash of the expanded `configFile` path in hex.
    public static func name(configFile: String?, homeDirectory: String = NSHomeDirectory()) -> String {
        guard let configFile else { return defaultName }
        let path = ConfigValidation.expandTilde(configFile, homeDirectory: homeDirectory)
        return String(format: "%016llx.conf", fnv1a64(path))
    }

    /// The file's text. Options before any `Host` line apply to every host, and ssh keeps
    /// the first value it reads: these win over the included files.
    public static func content(configFile: String?, defaults: Config.Defaults,
                               homeDirectory: String = NSHomeDirectory()) -> String {
        var lines = [
            "# Written by Giftunnel for its ssh tunnels (ssh -F); rewritten when needed.",
            "ExitOnForwardFailure yes",
            // Never share or create a multiplexed connection: the app must own the ssh
            // process that serves the port (D2).
            "ControlMaster no",
            "ControlPath none",
            "ServerAliveInterval \(defaults.serverAliveInterval)",
            "ServerAliveCountMax \(defaults.serverAliveCountMax)",
        ]
        if let configFile {
            lines.append("Include \"\(ConfigValidation.expandTilde(configFile, homeDirectory: homeDirectory))\"")
        } else {
            lines += ["Include ~/.ssh/config", "Include /etc/ssh/ssh_config"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// FNV-1a, 64 bits, over the UTF-8 bytes.
    static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

/// Gives the path of the file to pass with `-F`, written first if needed.
public protocol SSHConfigProvider {
    func path(configFile: String?, defaults: Config.Defaults) throws -> String
}

public struct SSHConfigFileError: Error, Equatable, CustomStringConvertible {
    public let description: String
}

/// The files in `directory` (folder 0700, files 0600).
public struct SSHConfigDirectory: SSHConfigProvider {
    public let directory: URL
    let homeDirectory: String

    public init(directory: URL = SSHConfigFile.defaultDirectory(), homeDirectory: String = NSHomeDirectory()) {
        self.directory = directory
        self.homeDirectory = homeDirectory
    }

    /// Writes the file when its content differs. A `configFile` that is not a readable
    /// file is an error, as with `ssh -F` (`Include` would skip it silently).
    public func path(configFile: String?, defaults: Config.Defaults) throws -> String {
        let fm = FileManager.default
        if directory.path.contains(where: \.isWhitespace) {
            throw SSHConfigFileError(description:
                "the ssh config folder \(directory.path) has a space: ssh cuts its path for a ProxyJump")
        }
        if let configFile {
            let expanded = ConfigValidation.expandTilde(configFile, homeDirectory: homeDirectory)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: expanded, isDirectory: &isDirectory), !isDirectory.boolValue,
                  fm.isReadableFile(atPath: expanded) else {
                throw SSHConfigFileError(description: "cannot read the config file \(configFile)")
            }
        }
        let url = directory.appendingPathComponent(SSHConfigFile.name(configFile: configFile, homeDirectory: homeDirectory))
        let content = Data(SSHConfigFile.content(configFile: configFile, defaults: defaults,
                                                 homeDirectory: homeDirectory).utf8)
        do {
            try PrivateFile.createFolder(directory)
            PrivateFile.restrict(directory.path)
            if (try? Data(contentsOf: url)) != content {
                try PrivateFile.write(content, to: url)
            }
        } catch {
            throw SSHConfigFileError(description: "cannot write \(url.path): \(error.localizedDescription)")
        }
        return url.path
    }

    /// Removes the `.conf` files no candidate of `config` uses; returns their names.
    @discardableResult
    public func prune(keeping config: Config) -> [String] {
        let used = Set([SSHConfigFile.defaultName] + config.profiles.flatMap(\.candidates).compactMap {
            $0.configFile.map { SSHConfigFile.name(configFile: $0, homeDirectory: homeDirectory) }
        })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let removed = names.filter { $0.hasSuffix(".conf") && !used.contains($0) }.sorted()
        for name in removed {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        return removed
    }
}

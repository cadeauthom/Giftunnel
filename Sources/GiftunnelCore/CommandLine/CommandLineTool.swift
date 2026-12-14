import Darwin
import Foundation

/// The `giftunnel` command line (ARCHITECTURE §12): runs local commands itself and sends
/// the others to the running app, launching it when needed.
public enum CommandLineTool {
    public struct Environment {
        public var out: (String) -> Void
        public var err: (String) -> Void
        var readFile: (String) throws -> String
        var readStdin: () -> String
        var socketPath: String
        public var configDirectory: URL
        /// Launches the app (`open -b local.giftunnel`); false if it could not.
        var launchApp: () -> Bool
        /// How long to wait for the socket after launching the app.
        var launchTimeout: TimeInterval
        /// Relative paths (`export --to`, `import FILE`) start here.
        var currentDirectory = FileManager.default.currentDirectoryPath
        /// `--version`: the app's (`AppVersion`).
        public var version = CommandLineTool.appVersion()
        /// Reads ssh's prompts in the terminal (nil answer: cancel); nil without a terminal:
        /// the prompts then go to the app's dialog (§5.1).
        var prompt: ((ControlPrompt) -> String?)? = nil

        /// `path` with `~` expanded, made absolute from `currentDirectory`.
        func absolute(_ path: String) -> String {
            let expanded = (path as NSString).expandingTildeInPath
            guard !expanded.hasPrefix("/") else { return expanded }
            return URL(fileURLWithPath: currentDirectory).appendingPathComponent(expanded).standardizedFileURL.path
        }

        public static var standard: Environment {
            Environment(
                out: { print($0) },
                err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
                readFile: { try String(contentsOfFile: ($0 as NSString).expandingTildeInPath, encoding: .utf8) },
                readStdin: { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) },
                socketPath: ControlSocket.defaultPath(),
                configDirectory: ConfigStore.defaultDirectory(),
                launchApp: CommandLineTool.openApp,
                launchTimeout: 10,
                prompt: TerminalPrompt.standard()
            )
        }
    }

    static let bundleIdentifier = "local.giftunnel"

    public static func run(_ arguments: [String], _ env: Environment = .standard) -> Int32 {
        switch ControlArguments.parse(arguments) {
        case .usage(let message):
            env.err(message)
            return ControlExit.usage
        case .local(let command):
            return runLocal(command, env)
        case .remote(var command, let launch):
            switch command {
            case .edit(.importProfile(json: let source, rename: let name)):
                // The file is read here (the command line's folder and permissions).
                let url = source.contains("/") || source.hasSuffix(".json")
                    ? URL(fileURLWithPath: env.absolute(source))
                    : ProfileFiles.file(named: source, configDirectory: env.configDirectory)
                do {
                    guard source == "-" || url != nil else { throw CocoaError(.fileReadInvalidFileName) }
                    let json = source == "-" ? env.readStdin() : try env.readFile(url!.path)
                    command = .edit(.importProfile(json: json, rename: name))
                } catch {
                    env.err("cannot read \(url?.path ?? source): \(error.localizedDescription)")
                    return ControlExit.usage
                }
            case .export(let profile, let to?, let replace):
                command = .export(profile: profile, to: env.absolute(to), replace: replace)
            case .edit(.host(let target, let host, var changes)):
                // A relative --config-file is from the command line's folder; `~` is kept.
                if case .file(let path)? = changes.configFile, !path.hasPrefix("/"), !path.hasPrefix("~") {
                    changes.configFile = .file(env.absolute(path))
                    command = .edit(.host(target, host: host, changes))
                }
            default:
                break
            }
            return runRemote(command, launch: launch, env)
        }
    }

    // MARK: Remote

    private static func runRemote(_ command: ControlCommand, launch: Bool, _ env: Environment) -> Int32 {
        var command = command
        // Prompts come here only with a terminal to read them.
        if case .tunnel(let action, let profile, let wait, true) = command, env.prompt == nil {
            command = .tunnel(action, profile: profile, wait: wait, terminal: false)
        }
        if !ControlSocket.isListening(path: env.socketPath) {
            guard launch else {
                env.err("Giftunnel is not running")
                return command == .quit ? ControlExit.ok : ControlExit.unreachable
            }
            guard env.launchApp(), waitForSocket(env) else {
                env.err("cannot reach the Giftunnel app (is Giftunnel.app installed?)")
                return ControlExit.unreachable
            }
        }
        do {
            // `wait` may last longer than the usual answer delay.
            var timeout: TimeInterval = 40
            if case .wait(_, let seconds) = command { timeout = max(timeout, TimeInterval(seconds) + 10) }
            let response = try ControlSocket.send(command, path: env.socketPath, timeout: timeout, prompt: env.prompt)
            response.output.forEach(env.out)
            response.errors.forEach(env.err)
            return response.exitCode
        } catch {
            env.err("cannot reach the Giftunnel app: \(error)")
            return ControlExit.unreachable
        }
    }

    private static func waitForSocket(_ env: Environment) -> Bool {
        let deadline = Date().addingTimeInterval(env.launchTimeout)
        while Date() < deadline {
            if ControlSocket.isListening(path: env.socketPath) { return true }
            usleep(100_000)
        }
        return false
    }

    /// Launches the app this command belongs to (the bundle around the executable the
    /// link resolves to), or, failing that, the one macOS knows by its identifier.
    static func openApp() -> Bool {
        if let bundle = appBundle(forExecutable: executablePath()), open(["-g", bundle]) {
            return true
        }
        return open(["-g", "-b", bundleIdentifier])  // -g: stay in the background
    }

    /// `AppVersion` of the app around the executable (through the `giftunnel` link:
    /// `Bundle.main` does not follow it).
    static func appVersion() -> String {
        appBundle(forExecutable: executablePath()).flatMap { Bundle(path: $0) }
            .flatMap { AppVersion.text(of: $0.infoDictionary) } ?? "unknown"
    }

    /// `…/Giftunnel.app` for `…/Giftunnel.app/Contents/MacOS/<executable>`, after following
    /// symlinks; nil for an executable outside an app bundle.
    static func appBundle(forExecutable path: String) -> String? {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let macOS = real.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              bundle.pathExtension == "app"
        else { return nil }
        return bundle.path
    }

    /// Path of the running executable as invoked (the link, when called through it).
    private static func executablePath() -> String {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
        return String(cString: buffer)
    }

    private static func open(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: Local

    struct Message: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// Profile names and ports: from the running app (config in use, then the draft),
    /// else from profiles.json (works without the app). Throws when the file cannot be
    /// read or is invalid.
    static func profilePorts(_ env: Environment) throws -> [(name: String, port: Int)] {
        if ControlSocket.isListening(path: env.socketPath),
           let response = try? ControlSocket.send(.profilePorts, path: env.socketPath),
           response.exitCode == ControlExit.ok {
            return ControlOutput.parseProfilePorts(response.output)
        }
        return try loadProfilesFile(env).profiles.map { ($0.name, $0.port) }
    }

    /// profiles.json as on disk (when the app does not run). Throws when the file cannot
    /// be read or is invalid.
    static func loadProfilesFile(_ env: Environment) throws -> Config {
        let url = env.configDirectory.appendingPathComponent(ConfigFile.profiles.fileName)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw Message("cannot read \(url.path): \(error.localizedDescription)")
        }
        do {
            return try Config.parse(data, as: .profiles)
        } catch {
            throw Message("\(ConfigFile.profiles.fileName) is invalid: \(error)")
        }
    }

    private static func runLocal(_ command: ControlInvocation.LocalCommand, _ env: Environment) -> Int32 {
        switch command {
        case .help(let command):
            env.out(command.flatMap(CommandTable.help) ?? ControlArguments.help)
            return ControlExit.ok
        case .version:
            env.out("giftunnel \(env.version)")
            return ControlExit.ok
        case .completion(let shell):
            env.out(shell == "bash" ? ControlOutput.bashCompletion : ControlOutput.zshCompletion)
            return ControlExit.ok
        case .profileNames:
            (try? profilePorts(env))?.forEach { env.out($0.name) }
            return ControlExit.ok
        case .hostNames:
            SSHConfigAliases.load().aliases.forEach(env.out)
            return ControlExit.ok
        case .networkNames:
            if ControlSocket.isListening(path: env.socketPath),
               let response = try? ControlSocket.send(.networkNames, path: env.socketPath),
               response.exitCode == ControlExit.ok {
                response.output.forEach(env.out)
            } else {
                (try? loadProfilesFile(env))?.networkNames.forEach(env.out)
            }
            return ControlExit.ok
        case .port(let name), .env(let name):
            let profiles: [(name: String, port: Int)]
            do {
                profiles = try profilePorts(env)
            } catch {
                env.err("\(error)")
                return ControlExit.failed
            }
            guard let port = profiles.first(where: { $0.name == name })?.port else {
                env.err("unknown profile \"\(name)\"")
                return ControlExit.usage
            }
            env.out(command == .port(profile: name) ? String(port) : ControlOutput.env(port: port))
            return ControlExit.ok
        case .log(let follow, let profile):
            let file = logFile(env)
            guard FileManager.default.fileExists(atPath: file) else {
                env.err("no log file yet: \(file)")
                return ControlExit.failed
            }
            if follow {
                // Replaces this process: Ctrl-C stops tail.
                let argv = followCommand(file: file, profile: profile)
                execv(argv[0], argv.map { strdup($0) } + [nil])
                env.err("cannot run \(argv[0]): \(String(cString: strerror(errno)))")
                return ControlExit.failed
            }
            let text = (try? env.readFile(file)) ?? ""
            lastLines(text, profile: profile).forEach(env.out)
            return ControlExit.ok
        }
    }

    /// Start of the tag of a profile's log lines: `[name:` (names cannot hold `[` or `:`).
    static func logTag(_ profile: String) -> String { "[\(profile):" }

    /// Lines shown by `log`, and first shown by `log -f` (ARCHITECTURE §12).
    static let shownLines = 50

    /// `log` without -f: the last 50 lines (of `profile` only, if given).
    static func lastLines(_ text: String, profile: String?) -> [String] {
        text.split(separator: "\n").map(String.init)
            .filter { line in profile.map { line.contains(logTag($0)) } ?? true }
            .suffix(shownLines).map { $0 }
    }

    /// `log -f`: the last 50 lines (of `profile` only: grep over the whole file), then
    /// the new ones. The name and file are arguments of sh, never part of the script.
    static func followCommand(file: String, profile: String?) -> [String] {
        guard let profile else { return ["/usr/bin/tail", "-F", "-n", "\(shownLines)", file] }
        let script = #"/usr/bin/grep -F -- "$1" "$0" | /usr/bin/tail -n \#(shownLines); "#
            + #"/usr/bin/tail -F -n 0 "$0" | /usr/bin/grep --line-buffered -F -- "$1""#
        return ["/bin/sh", "-c", script, file, logTag(profile)]
    }

    /// Current log file, from `logs.directory` in config.json (default if unreadable).
    static func logFile(_ env: Environment) -> String {
        let data = try? Data(contentsOf: env.configDirectory.appendingPathComponent(ConfigFile.general.fileName))
        let directory = data.flatMap { try? Config.parse($0, as: .general) }?.logs.directory
            ?? Config.Logs.defaultDirectory
        return ConfigValidation.expandTilde(directory) + "/" + LogRotation.currentName
    }
}

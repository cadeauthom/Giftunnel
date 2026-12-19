import Foundation

/// What the command line does with its arguments.
public enum ControlInvocation: Equatable, Sendable {
    /// Handled by the command line alone, without the app.
    case local(LocalCommand)
    /// Sent to the app; `launch`: start the app first if it is not running.
    case remote(ControlCommand, launch: Bool)
    /// Bad usage: message for stderr, exit code `ControlExit.usage`.
    case usage(String)

    public enum LocalCommand: Equatable, Sendable {
        /// `help [<command>]`, `<command> --help`.
        case help(String?)
        /// `--version`.
        case version
        case completion(shell: String)
        /// `log [-f] [--profile <profile>]`: last lines (or follow), only that profile's.
        case log(follow: Bool, profile: String?)
        /// `port <profile>`: its local SOCKS port (the app's config in use, else
        /// profiles.json).
        case port(profile: String)
        /// `env <profile>`: `export ALL_PROXY=socks5h://127.0.0.1:<port>`.
        case env(profile: String)
        /// Profile names (zsh completion): the app's (in use, then pending), else profiles.json.
        case profileNames
        /// Host aliases of ~/.ssh/config (zsh completion).
        case hostNames
        /// Network names (zsh completion): the app's pending changes, else profiles.json.
        case networkNames
    }
}

/// Parses the command line arguments (without the program name).
public enum ControlArguments {
    /// One shape for every error (audit F-V2): `usage: …`, or `giftunnel <command>: <problem>`.
    public static func parse(_ arguments: [String]) -> ControlInvocation {
        let result = parseCommand(arguments)
        guard case .usage(let message) = result, let name = arguments.first,
              !message.hasPrefix("usage:"), !message.hasPrefix("giftunnel") else { return result }
        return .usage("giftunnel \(name): \(message)")
    }

    private static func parseCommand(_ arguments: [String]) -> ControlInvocation {
        guard let name = arguments.first else { return .local(.help(nil)) }
        // `<command> --help` (alone: a network name may be "-h").
        if arguments.count == 2, ["--help", "-h"].contains(arguments[1]), CommandTable.spec(name) != nil {
            return .local(.help(name))
        }
        if let problem = optionProblem(name, Array(arguments.dropFirst())) { return .usage(problem) }
        guard let parser = parsers[name] else {
            return .usage("giftunnel: unknown command \"\(name)\" (giftunnel help)")
        }
        return parser(name, Array(arguments.dropFirst()))
    }

    /// Parses the arguments of one command: its name (for the commands sharing a parser)
    /// and the arguments after it.
    typealias Parser = @Sendable (_ name: String, _ arguments: [String]) -> ControlInvocation

    /// One parser per command name (the names of `CommandTable`, the help aliases and the
    /// hidden commands of the completions and `make uninstall`).
    static let parsers: [String: Parser] = [
        "help": parseHelp, "-h": parseHelp, "--help": parseHelp,
        "--version": parseVersion,
        "completion": parseCompletion,
        "log": parseLog,
        "port": parseProfileLookup, "env": parseProfileLookup,
        "wait": parseWait,
        "__profiles": { _, _ in .local(.profileNames) },
        "__hosts": { _, _ in .local(.hostNames) },
        "__networks": { _, _ in .local(.networkNames) },
        "status": parseStatus,
        "stop-all": parseGlobal, "restart-all": parseGlobal, "dismiss-all": parseGlobal,
        "save": parseSave,
        "diff": parseNoArgument, "settings": parseNoArgument,
        "config": parseConfig,
        "launch-at-login": parseLaunchAtLogin,
        "duplicate": parseDuplicate,
        "reload": parseReload,
        "quit": parseQuit,
        "__uninstall": { _, _ in .remote(.uninstall, launch: false) },
        "auto": parseAuto,
        "networks": { _, arguments in parseNetworks(arguments) },
        "show": parseShow,
        "new": { _, arguments in parseNew(arguments) },
        "export": parseExport,
        "import": parseImport,
        "update": { _, arguments in parseUpdate(arguments) },
        "start": parseStart,
        "stop": parseTunnel, "restart": parseTunnel, "dismiss": parseTunnel,
    ]

    // MARK: Commands

    /// `help [<command>]`.
    @Sendable private static func parseHelp(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard let command = rest.first else { return .local(.help(nil)) }
        guard rest.count == 1, CommandTable.spec(command) != nil else {
            return .usage("giftunnel help: unknown command \"\(rest.joined(separator: " "))\" (giftunnel help)")
        }
        return .local(.help(command))
    }

    @Sendable private static func parseVersion(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.isEmpty else { return .usage(CommandTable.usage(name)) }
        return .local(.version)
    }

    /// `completion zsh|bash`.
    @Sendable private static func parseCompletion(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.count == 1, ["zsh", "bash"].contains(rest[0]) else { return .usage(CommandTable.usage(name)) }
        return .local(.completion(shell: rest[0]))
    }

    /// `log [-f] [--profile <profile>]`.
    @Sendable private static func parseLog(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let follow = take(&rest, "-f") || take(&rest, "--follow")
        let profile = value(&rest, "--profile")
        guard rest.isEmpty else { return .usage(CommandTable.usage(name)) }
        return .local(.log(follow: follow, profile: profile))
    }

    /// `port <profile>`, `env <profile>`.
    @Sendable private static func parseProfileLookup(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.count == 1 else { return .usage(CommandTable.usage(name)) }
        return .local(name == "port" ? .port(profile: rest[0]) : .env(profile: rest[0]))
    }

    /// `wait <profile> [--timeout <seconds>]`.
    @Sendable private static func parseWait(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let timeout = value(&rest, "--timeout")
        if let problem = positive("--timeout", timeout) { return .usage(problem) }
        guard rest.count == 1 else { return .usage(CommandTable.usage(name)) }
        return .remote(.wait(profile: rest[0], timeout: timeout.flatMap { Int($0) } ?? 30), launch: false)
    }

    /// `status [<profile>] [--json | --state] [--active] [--names] [--port <port>]`.
    @Sendable private static func parseStatus(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let json = take(&rest, "--json")
        let active = take(&rest, "--active")
        let names = take(&rest, "--names")
        let state = take(&rest, "--state")
        let portText = value(&rest, "--port")
        let port = portText.flatMap { Int($0) }
        if let portText, port == nil { return .usage("--port: not a number: \(portText)") }
        let usage = CommandTable.usage(name)
        if rest.count == 1, !active, !names, port == nil {
            guard !(state && json) else { return .usage(usage) }
            return .remote(state ? .state(profile: rest[0]) : .status(profile: rest[0], json: json), launch: false)
        }
        guard rest.isEmpty, !(names && json), !state else { return .usage(usage) }
        if !active, !names, port == nil { return .remote(.list(json: json), launch: false) }
        return .remote(.listFiltered(active: active, port: port, names: names, json: json), launch: false)
    }

    /// `stop-all`, `restart-all`, `dismiss-all`.
    @Sendable private static func parseGlobal(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.isEmpty, let action = ControlCommand.GlobalAction(rawValue: name) else {
            return .usage(CommandTable.usage(name))
        }
        return .remote(.all(action), launch: true)
    }

    /// `save [--overwrite]`, `save <profile>… [--network <name>]…`.
    @Sendable private static func parseSave(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let overwrite = take(&rest, "--overwrite")
        let networks = values(&rest, "--network")
        guard !rest.contains(where: { $0.hasPrefix("-") }), !overwrite || (rest.isEmpty && networks.isEmpty) else {
            return .usage(CommandTable.usage(name))
        }
        return .remote(.save(overwrite: overwrite, profiles: rest, networks: networks), launch: true)
    }

    /// `diff`, `settings`.
    @Sendable private static func parseNoArgument(_ name: String, _ rest: [String]) -> ControlInvocation {
        let commands: [String: ControlCommand] = ["diff": .diff, "settings": .settings]
        guard rest.isEmpty, let command = commands[name] else { return .usage(CommandTable.usage(name)) }
        return .remote(command, launch: true)
    }

    /// `config [<key> [<value>]]`.
    @Sendable private static func parseConfig(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.count <= 2 else { return .usage(CommandTable.usage(name)) }
        return .remote(.config(key: rest.first, value: rest.count == 2 ? rest[1] : nil), launch: true)
    }

    /// `launch-at-login [on|off]`.
    @Sendable private static func parseLaunchAtLogin(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.count <= 1 else { return .usage(CommandTable.usage(name)) }
        guard let word = rest.first else { return .remote(.launchAtLogin(nil), launch: true) }
        guard let on = onOff[word] else { return .usage(CommandTable.usage(name)) }
        return .remote(.launchAtLogin(on), launch: true)
    }

    /// `duplicate <profile> [--name <name>]`.
    @Sendable private static func parseDuplicate(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let rename = value(&rest, "--name")
        guard rest.count == 1, !rest[0].hasPrefix("-") else { return .usage(CommandTable.usage(name)) }
        return edit(.duplicate(rest[0], rename: rename))
    }

    /// `reload [profiles [<profile>…] [--network <name>]… | general]`.
    @Sendable private static func parseReload(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let networks = values(&rest, "--network")
        guard let file = rest.first else {
            return networks.isEmpty ? .remote(.reload(nil), launch: true) : .usage(CommandTable.usage(name))
        }
        guard let chosen = ConfigFile(rawValue: file), !rest.dropFirst().contains(where: { $0.hasPrefix("-") }),
              chosen == .profiles || (rest.count == 1 && networks.isEmpty) else {
            return .usage(CommandTable.usage(name))
        }
        return .remote(.reload(chosen, profiles: Array(rest.dropFirst()), networks: networks), launch: true)
    }

    @Sendable private static func parseQuit(_ name: String, _ rest: [String]) -> ControlInvocation {
        guard rest.isEmpty else { return .usage(CommandTable.usage(name)) }
        return .remote(.quit, launch: false)
    }

    /// `auto on|off [--no-wait]`.
    @Sendable private static func parseAuto(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let noWait = take(&rest, "--no-wait")
        guard rest.count == 1, let on = onOff[rest[0]] else { return .usage(CommandTable.usage(name)) }
        return .remote(.auto(on: on, wait: !noWait), launch: true)
    }

    /// `show <profile> [--json]`.
    @Sendable private static func parseShow(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let json = take(&rest, "--json")
        guard rest.count == 1 else { return .usage(CommandTable.usage(name)) }
        return .remote(.show(profile: rest[0], json: json), launch: true)
    }

    /// `export <profile> [--to <file>] [--force]`.
    @Sendable private static func parseExport(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let to = value(&rest, "--to")
        let force = take(&rest, "--force")
        if to == "-" { return .usage("--to -: to print the profile, giftunnel show <profile> --json") }
        guard rest.count == 1, !rest[0].hasPrefix("-") else { return .usage(CommandTable.usage(name)) }
        return .remote(.export(profile: rest[0], to: to, replace: force), launch: true)
    }

    /// `import <file>|- [--name <name>]`.
    @Sendable private static func parseImport(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let rename = value(&rest, "--name")
        guard rest.count == 1, rest[0] == "-" || !rest[0].hasPrefix("-") else {
            return .usage(CommandTable.usage(name))
        }
        // The source; the command line reads it before sending.
        return edit(.importProfile(json: rest[0], rename: rename))
    }

    /// `start <profile> [--no-wait] [--force] [--dialog]`.
    @Sendable private static func parseStart(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let noWait = take(&rest, "--no-wait")
        let force = take(&rest, "--force")
        let dialog = take(&rest, "--dialog")
        guard rest.count == 1 else { return .usage(CommandTable.usage(name)) }
        return .remote(.tunnel(force ? .force : .start, profile: rest[0], wait: !noWait,
                               terminal: !noWait && !dialog), launch: true)
    }

    /// `stop <profile>`, `dismiss <profile>`, `restart <profile> [--no-wait] [--dialog]`.
    @Sendable private static func parseTunnel(_ name: String, _ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        let noWait = take(&rest, "--no-wait")
        let dialog = take(&rest, "--dialog")
        guard let action = ControlCommand.TunnelAction(rawValue: name), rest.count == 1,
              action.startsTunnel || !(noWait || dialog) else {
            return .usage(CommandTable.usage(name))
        }
        let wait = action.startsTunnel && !noWait
        return .remote(.tunnel(action, profile: rest[0], wait: wait, terminal: wait && !dialog), launch: true)
    }

    private static let onOff = ["on": true, "off": false]

    // MARK: Editing

    private static func edit(_ e: ProfileEdit) -> ControlInvocation { .remote(.edit(e), launch: true) }

    static var newUsage: String { CommandTable.usage("new") }

    static var updateUsage: String { CommandTable.usage("update") }

    /// `new [options]`: a profile added to the pending changes, like the window's "+".
    private static func parseNew(_ arguments: [String]) -> ControlInvocation {
        switch parseChanges(arguments) {
        case .failure(let bad): return .usage(bad.message ?? newUsage)
        case .success(let changes): return edit(.new(changes))
        }
    }

    /// `update <profile> --delete`, `update <profile> host …`, `update <profile> [options]`.
    private static func parseUpdate(_ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        guard let first = rest.first, !first.hasPrefix("-") else { return .usage(updateUsage) }
        rest.removeFirst()
        if rest == ["--delete"] { return edit(.delete(first)) }
        if rest.first == "host" {
            rest.removeFirst()
            return parseHost(.profile(first), rest, usage: updateUsage)
        }
        return parseSet(.profile(first), rest, usage: updateUsage)
    }

    /// `[--name <name>] [--port <port>] [--[no-]auto-restart] [--[no-]auto-connect] [--[no-]interactive]`.
    private static func parseSet(_ target: ProfileTarget, _ arguments: [String], usage: String) -> ControlInvocation {
        switch parseChanges(arguments) {
        case .failure(let bad): return .usage(bad.message ?? usage)
        case .success(let changes):
            guard changes != ProfileChanges() else { return .usage(usage) }
            return edit(.set(target, changes))
        }
    }

    /// Bad options: `message` when more precise than the usage.
    private struct BadOptions: Error { var message: String? }

    /// The options of `new` and `update <profile>`; every argument must be one.
    private static func parseChanges(_ arguments: [String]) -> Result<ProfileChanges, BadOptions> {
        var rest = arguments
        var changes = ProfileChanges()
        if let port = value(&rest, "--port") {
            guard let n = Int(port) else { return .failure(BadOptions(message: "--port: not a number: \(port)")) }
            changes.port = n
        }
        changes.rename = value(&rest, "--name")
        changes.autoRestart = flag(&rest, "auto-restart")
        changes.autoConnect = flag(&rest, "auto-connect")
        changes.interactive = flag(&rest, "interactive")
        if let at = value(&rest, "--at") {
            if let problem = positive("--at", at) { return .failure(BadOptions(message: problem)) }
            changes.at = Int(at)
        }
        return rest.isEmpty ? .success(changes) : .failure(BadOptions())
    }

    /// `<host> [--config-file <file> | --no-config-file] [--when-network <network> | --any-network]
    /// [--timeout <seconds>] [--at <position>] [--remove]`.
    private static func parseHost(_ target: ProfileTarget, _ arguments: [String], usage: String) -> ControlInvocation {
        var rest = arguments
        let remove = take(&rest, "--remove")
        let network = value(&rest, "--when-network")
        let any = take(&rest, "--any-network")
        if network != nil, any { return .usage("one network condition per host: --when-network or --any-network") }
        let file = value(&rest, "--config-file")
        let standard = take(&rest, "--no-config-file")
        if file != nil, standard { return .usage("one ssh config per host: --config-file or --no-config-file") }
        let timeout = value(&rest, "--timeout")
        let at = value(&rest, "--at")
        if let problem = positive("--timeout", timeout) ?? positive("--at", at) { return .usage(problem) }
        guard rest.count == 1, !rest[0].hasPrefix("-") else { return .usage(usage) }
        if remove {
            guard network == nil, !any, timeout == nil, at == nil, file == nil, !standard else {
                return .usage("--remove takes no other option")
            }
            return edit(.hostRemove(target, host: rest[0]))
        }
        let condition = network.map { HostCondition.network($0) } ?? (any ? .any : nil)
        let configFile = file.map { HostConfigFile.file($0) } ?? (standard ? .standard : nil)
        return edit(.host(target, host: rest[0], HostChanges(condition: condition, timeout: timeout.flatMap { Int($0) },
                                                              at: at.flatMap { Int($0) }, configFile: configFile)))
    }

    static var networksUsage: String { CommandTable.usage("networks") }

    /// `networks [--json]` and its subcommands (named networks, §7). A network name
    /// follows the Wi-Fi name rule (any character): every argument left once the
    /// options are taken is a name, even one starting with `-`.
    private static func parseNetworks(_ arguments: [String]) -> ControlInvocation {
        var rest = arguments
        guard let sub = rest.first, !sub.hasPrefix("-") else {
            let json = take(&rest, "--json")
            guard rest.isEmpty else { return .usage(networksUsage) }
            return .remote(.networks(json: json), launch: true)
        }
        rest.removeFirst()
        func network(_ e: NetworkEdit) -> ControlInvocation { edit(.network(e)) }
        // The usage line of this subcommand only.
        let usage = networksUsage.split(separator: "\n")
            .first { $0.contains("giftunnel networks \(sub) ") || $0.hasSuffix("giftunnel networks \(sub)") }
            .map { "usage: " + $0.replacingOccurrences(of: "usage: ", with: "").trimmingCharacters(in: .whitespaces) }
            ?? networksUsage
        switch sub {
        case "add-current":
            let router = take(&rest, "--router")
            guard rest.count <= 1 else { return .usage(usage) }
            return network(.addCurrent(name: rest.first, router: router))
        case "add":
            let ssid = value(&rest, "--ssid")
            guard let ssid else { return .usage("giftunnel networks add: --ssid <wifi-name> missing") }
            guard rest.count == 1 else { return .usage(usage) }
            return network(.add(name: rest[0], ssid: ssid))
        case "rename":
            guard (1...2).contains(rest.count) else { return .usage(usage) }
            return network(.rename(rest[0], to: rest.count == 2 ? rest[1] : nil))
        case "use-current":
            let anyRouter = take(&rest, "--any-router")
            guard rest.count == 1 else { return .usage(usage) }
            return network(.useCurrent(rest[0], anyRouter: anyRouter))
        case "forget":
            let yes = take(&rest, "--yes")
            guard rest.count == 1 else { return .usage(usage) }
            return network(.forget(rest[0], confirmed: yes))
        default:
            return .usage(networksUsage)
        }
    }

    /// A problem when `value` is given and is not a whole number ≥ 1.
    private static func positive(_ option: String, _ value: String?) -> String? {
        guard let value, (Int(value) ?? 0) < 1 else { return nil }
        return "\(option): not a whole number ≥ 1: \(value)"
    }

    /// Removes `option` from `arguments`; true if it was there.
    private static func take(_ arguments: inout [String], _ option: String) -> Bool {
        guard let i = arguments.firstIndex(of: option) else { return false }
        arguments.remove(at: i)
        return true
    }

    /// An option the command does not take, or a value missing after one it takes
    /// (`status --port`): said as such rather than with the usage.
    static func optionProblem(_ command: String, _ arguments: [String]) -> String? {
        guard let known = CommandTable.options(command) else { return nil }
        var i = 0
        while i < arguments.count {
            let argument = arguments[i]
            if argument.hasPrefix("-"), argument != "-" {
                guard known.contains(argument) else {
                    return "giftunnel \(command): unknown option \(argument) (giftunnel help)"
                }
                if CommandTable.valueOptions.contains(argument) {
                    guard i + 1 < arguments.count else { return "\(argument): value missing" }
                    i += 1  // the value, even one starting with `-`
                }
            }
            i += 1
        }
        return nil
    }

    /// Removes `option value` from `arguments` and returns the value.
    /// Every value of a repeated option.
    private static func values(_ arguments: inout [String], _ option: String) -> [String] {
        var found: [String] = []
        while let v = value(&arguments, option) { found.append(v) }
        return found
    }

    private static func value(_ arguments: inout [String], _ option: String) -> String? {
        guard let i = arguments.firstIndex(of: option), i + 1 < arguments.count else { return nil }
        let v = arguments[i + 1]
        arguments.removeSubrange(i...(i + 1))
        return v
    }

    /// `--name` → true, `--no-name` → false, absent → nil.
    private static func flag(_ arguments: inout [String], _ name: String) -> Bool? {
        if take(&arguments, "--\(name)") { return true }
        if take(&arguments, "--no-\(name)") { return false }
        return nil
    }

    public static var help: String { CommandTable.help }
}

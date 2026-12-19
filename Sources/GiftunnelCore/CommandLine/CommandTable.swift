import Foundation

/// The commands of `giftunnel`, described once (audit F-D9): the options each takes,
/// the usage lines of the errors, `giftunnel help`, `giftunnel help <command>` /
/// `<command> --help`, and the command lists of the completions. The parser
/// (`ControlArguments`) reads them; it keeps the meaning of the arguments.
struct CommandSpec: Sendable {
    public enum Section: CaseIterable, Sendable {
        case tunnels, profiles, networks, app

        var title: String {
            switch self {
            case .tunnels: return "Tunnels"
            case .profiles: return "Profiles: pending changes, shared with the Settings window"
            case .networks: return "Networks: named networks for --when-network, in the pending changes"
            case .app: return "App"
            }
        }

        /// Group of the zsh completion (shown as a title when the user's zsh groups matches).
        var completionGroup: String {
            switch self {
            case .tunnels: return "tunnel commands"
            case .profiles: return "profile commands"
            case .networks: return "network commands"
            case .app: return "app commands"
            }
        }
    }

    /// One form of the command and what it does ("" for a form explained by the next).
    public struct Form: Sendable {
        public let usage: String
        public let help: String
    }

    /// Names sharing these forms (`stop-all`, `restart-all`, `dismiss-all`).
    public let names: [String]
    public let section: Section
    /// One line, for the completion menus.
    public let summary: String
    let forms: [Form]
    /// The options taken; nil: not checked (a network name may start with `-`).
    let options: [String]?

    init(_ names: [String], _ section: Section, _ summary: String, options: [String]? = [], _ forms: [(String, String)]) {
        self.names = names
        self.section = section
        self.summary = summary
        self.forms = forms.map { Form(usage: $0.0, help: $0.1) }
        self.options = options
    }
}

enum CommandTable {
    static let setOptions = ["--name", "--port", "--auto-restart", "--no-auto-restart", "--auto-connect",
                             "--no-auto-connect", "--interactive", "--no-interactive"]
    static let setUsage = "[--name <name>] [--port <port>] [--[no-]auto-restart] [--[no-]auto-connect] [--[no-]interactive]"
    static let hostOptions = ["--config-file", "--no-config-file", "--when-network", "--any-network", "--timeout",
                              "--at", "--remove"]

    /// Options followed by a value.
    static let valueOptions: Set<String> = ["--profile", "--timeout", "--port", "--name", "--at", "--when-network",
                                            "--ssid", "--to", "--config-file", "--network"]

    public static let commands: [CommandSpec] = [
        CommandSpec(["status"], .tunnels, "profiles, or one profile",
                    options: ["--active", "--port", "--names", "--json", "--state"], [
            ("status [--active] [--port <port>] [--names | --json]",
             "profiles, state and port; --active: starting, running or reconnecting; --names: names only"),
            ("status <profile> [--json | --state]",
             "one profile (exit code from its state, below); --state: the state in one word (running…)"),
        ]),
        CommandSpec(["wait"], .tunnels, "wait until a profile runs", options: ["--timeout"], [
            ("wait <profile> [--timeout <seconds>]", "wait until it runs (30 s by default); never starts it"),
        ]),
        CommandSpec(["port"], .tunnels, "local SOCKS port of a profile", [
            ("port <profile>", "its local SOCKS port"),
        ]),
        CommandSpec(["env"], .tunnels, "ALL_PROXY line for a profile", [
            ("env <profile>", "export ALL_PROXY=socks5h://127.0.0.1:<port> (for curl, git…: eval \"$(giftunnel env <profile>)\")"),
        ]),
        CommandSpec(["start"], .tunnels, "start a profile (--force: free the port first)",
                    options: ["--force", "--no-wait", "--dialog"], [
            ("start <profile> [--force] [--no-wait] [--dialog]",
             "start, or start again after an alert (waits for the outcome, 30 s at most); --force: SIGTERM to the program holding the port first; a password is asked here (--dialog: in the app's window)"),
        ]),
        CommandSpec(["stop"], .tunnels, "stop a profile", [
            ("stop <profile>", "stop"),
        ]),
        CommandSpec(["restart"], .tunnels, "restart a running profile", options: ["--no-wait", "--dialog"], [
            ("restart <profile> [--no-wait] [--dialog]",
             "restart an active tunnel (a stopped one: an error); a password is asked here (--dialog: in the app's window)"),
        ]),
        CommandSpec(["dismiss"], .tunnels, "dismiss an alert", [
            ("dismiss <profile>", "dismiss an alert"),
        ]),
        CommandSpec(["stop-all"], .tunnels, "stop every tunnel", [("stop-all", "stop every tunnel")]),
        CommandSpec(["restart-all"], .tunnels, "restart the active tunnels", [("restart-all", "restart the active tunnels")]),
        CommandSpec(["dismiss-all"], .tunnels, "dismiss every alert", [("dismiss-all", "dismiss every alert")]),
        CommandSpec(["auto"], .tunnels, "start (on) or stop (off) the Auto connect profiles", options: ["--no-wait"], [
            ("auto on|off [--no-wait]", "start / stop the ⏻ Auto connect profiles"),
        ]),

        CommandSpec(["new"], .profiles, "add a profile, then save", options: setOptions, [
            ("new \(setUsage)", "add a profile (port 8080; without --name: new-1…, which follows its first host)"),
        ]),
        CommandSpec(["update"], .profiles, "change a profile, then save",
                    options: setOptions + hostOptions + ["--delete"], [
            ("update <profile> \(setUsage) [--at <position>]", "change it; --at: its place in the list (1: first)"),
            ("update <profile> host <host> [--config-file <file> | --no-config-file] [--when-network <network> | --any-network] [--timeout <seconds>] [--at <position>] [--remove]",
             "add, change or move a host; --config-file: read instead of ~/.ssh/config (ssh -F)"),
            ("update <profile> --delete", "delete it"),
        ]),
        CommandSpec(["duplicate"], .profiles, "copy a profile, then save", options: ["--name"], [
            ("duplicate <profile> [--name <name>]", "add a copy after it (named <profile>-copy without --name)"),
        ]),
        CommandSpec(["export"], .profiles, "write a profile to a file", options: ["--to", "--force"], [
            ("export <profile> [--to <file>] [--force]",
             "write the profile (pending changes included) to <profile>.json in ~/.config/giftunnel/profiles/"),
        ]),
        CommandSpec(["import"], .profiles, "add a profile from a file", options: ["--name"], [
            ("import <file> | <name> | - [--name <name>]",
             "add a profile from a file (a name: one of that folder); its name must be free (--name)"),
        ]),
        CommandSpec(["show"], .profiles, "show a profile", options: ["--json"], [
            ("show <profile> [--json]", "the profile as in the pending changes"),
        ]),
        CommandSpec(["diff"], .profiles, "pending changes, changes on disk, problems", [
            ("diff", "edited, new, deleted (here); disk, disk only, disk deleted (profiles.json); conflict; problems"),
        ]),
        CommandSpec(["save"], .profiles, "write the pending changes", options: ["--overwrite", "--network"], [
            ("save [--overwrite]",
             "yours and the file's changes (refused on a conflict or a problem); --overwrite: yours replace the files"),
            ("save <profile>… [--network <network>]…", "those only, your version (the rest of profiles.json kept)"),
        ]),

        CommandSpec(["networks"], .networks, "named networks (current, add-current, add, rename, use-current, forget)",
                    options: nil, [
            ("networks [--json]", "current network, named networks, Wi-Fi known by macOS"),
            ("networks add-current [<network>] [--router]",
             "name the current Wi-Fi, any router (no <network>: its name); --router: the current router"),
            ("networks add <network> --ssid <wifi-name>", "a Wi-Fi, any router, by its name"),
            ("networks rename <network> [<new-name>]", "rename (hosts follow)"),
            ("networks use-current <network> [--any-router]",
             "make it the current router (a new box, or a Wi-Fi); --any-router: the current Wi-Fi, any router"),
            ("networks forget <network> [--yes]", "without --yes: lists the hosts left to fix"),
        ]),

        CommandSpec(["reload"], .app, "read the config files again", options: ["--network"], [
            ("reload [profiles | general]",
             "read profiles.json and config.json again (or one of them; drops their pending changes)"),
            ("reload profiles <profile>… [--network <network>]…", "those only, the file's version"),
        ]),
        CommandSpec(["config"], .app, "settings of config.json, then save", [
            ("config [<key> [<value>]]",
             "the settings of config.json (General tab) in the pending changes: all, one, or set one (then save); "
                + "on/off, never (cutOn.sleepLongerThanMinutes), none (toggleAutoConnectShortcut)"),
        ]),
        CommandSpec(["launch-at-login"], .app, "launch the app at login (on, off)", [
            ("launch-at-login [on | off]", "show, or change at once (no save)"),
        ]),
        CommandSpec(["settings"], .app, "open the Settings window", [
            ("settings", "open the Settings window"),
        ]),
        CommandSpec(["log"], .app, "show the log", options: ["-f", "--follow", "--profile"], [
            ("log [-f] [--profile <profile>]", "last lines of the log (-f: follow; one profile's only)"),
        ]),
        CommandSpec(["quit"], .app, "quit the app", [
            ("quit", "quit the app (stops every tunnel)"),
        ]),
        CommandSpec(["--version"], .app, "the app version", [
            ("--version", "the app's version"),
        ]),
        CommandSpec(["completion"], .app, "completion script", options: nil, [
            ("completion zsh", "in your zsh startup (~/.zshrc…), after compinit: eval \"$(giftunnel completion zsh)\""),
            ("completion bash", "in ~/.bash_profile (bash 3.2 or later): eval \"$(giftunnel completion bash)\""),
        ]),
        CommandSpec(["help"], .app, "usage, or one command's", [
            ("help [<command>]", "this text, or one command's (also: giftunnel <command> --help)"),
        ]),
    ]

    /// Every command name, in table order.
    public static var names: [String] { commands.flatMap(\.names) }

    public static func spec(_ name: String) -> CommandSpec? {
        commands.first { $0.names.contains(name) }
    }

    /// The options of `name`; nil: not checked.
    static func options(_ name: String) -> Set<String>? {
        guard let spec = spec(name) else { return [] }
        return spec.options.map { Set($0) }
    }

    /// `usage: giftunnel …` with every form of `name`.
    public static func usage(_ name: String) -> String {
        guard let spec = spec(name) else { return "usage: giftunnel help" }
        return spec.forms.map(\.usage).enumerated()
            .map { ($0.offset == 0 ? "usage: " : "       ") + "giftunnel " + $0.element }
            .joined(separator: "\n")
    }

    static let width = 80
    static let column = 40

    /// `giftunnel help`.
    public static var help: String {
        var lines = ["giftunnel — command line of the Giftunnel app (the app runs the tunnels)"]
        for section in CommandSpec.Section.allCases {
            lines += ["", section.title]
            for spec in commands where spec.section == section {
                for form in spec.forms { lines += formLines(form) }
            }
        }
        lines += [""] + exitCodes
        return lines.joined(separator: "\n")
    }

    /// `giftunnel help <command>`, `giftunnel <command> --help`: its forms and options.
    public static func help(_ name: String) -> String? {
        guard let spec = spec(name) else { return nil }
        var lines = wrap("giftunnel \(spec.names.joined(separator: " | ")) — \(spec.summary)",
                         width: width, indent: "  ", first: "") + [""]
        for form in spec.forms { lines += formLines(form) }
        if let options = spec.options, !options.isEmpty {
            lines += [""] + wrap(options.joined(separator: " "), width: width, indent: "         ", first: "Options: ")
        }
        return lines.joined(separator: "\n")
    }

    static let exitCodes = wrap(
        "Exit codes: 0 done, 1 tunnel failed (or not running: restart) or save refused, 2 unknown profile or bad "
            + "usage, 3 app unreachable. status and wait: 0 running, 1 failed, 4 off, 5 connecting, 6 cut.",
        width: width, indent: "", first: "")

    /// `  usage            what it does`, the description in a column, everything within
    /// `width` (a long usage goes on its own lines first).
    static func formLines(_ form: CommandSpec.Form) -> [String] {
        let usage = wrap(form.usage, width: width, indent: "        ", first: "  ")
        guard !form.help.isEmpty else { return usage }
        let pad = String(repeating: " ", count: column)
        if usage.count == 1, usage[0].count <= column - 2 {
            let head = usage[0] + String(repeating: " ", count: column - usage[0].count)
            return wrap(form.help, width: width, indent: pad, first: head)
        }
        return usage + wrap(form.help, width: width, indent: pad, first: pad)
    }

    /// Words of `text` in lines of at most `width` characters (a longer word stands
    /// alone): `first` before the first line, `indent` before the others.
    static func wrap(_ text: String, width: Int, indent: String, first: String) -> [String] {
        var lines: [String] = []
        var line = first
        var empty = true
        for word in text.split(separator: " ") {
            if !empty, line.count + 1 + word.count > width {
                lines.append(line)
                line = indent
                empty = true
            }
            line += (empty ? "" : " ") + word
            empty = false
        }
        lines.append(line)
        return lines
    }

    // MARK: Completions

    /// The zsh completion of the command word: `--help` and `--version` first, without a
    /// title, then one group per section of the help, in its order (`_describe` with a tag and a description, as git does); how groups are shown
    /// is the user's zsh style (`group-name`, `descriptions` format).
    static var zshCommandGroups: String {
        func entry(_ name: String, _ summary: String) -> String {
            "'\(name):\(summary.replacingOccurrences(of: "'", with: "'\\''"))'"
        }
        let help = commands.first { $0.names == ["help"] }?.summary ?? ""
        let version = commands.first { $0.names == ["--version"] }?.summary ?? ""
        // First, without a title: --help and --version.
        let top = ["local -a top", "top=(", "  " + entry("--help", help), "  " + entry("--version", version), ")",
                   "_describe -t top-options '' top && ret=0"]
        return (top + CommandSpec.Section.allCases.enumerated().map { index, section in
            let entries = commands.filter { $0.section == section && $0.names != ["--version"] }.flatMap { spec in
                spec.names.map { entry($0, spec.summary) }
            }
            let name = "group\(index)"
            let tag = section.completionGroup.replacingOccurrences(of: " ", with: "-")
            return ["local -a \(name)", "\(name)=("] + entries.map { "  " + $0 }
                + [")", "_describe -t \(tag) '\(section.completionGroup)' \(name) && ret=0"]
        }
        .flatMap { $0 })
        .joined(separator: "\n    ")
    }

    /// The command words of the bash completion.
    static var bashCommands: String { names.joined(separator: " ") }
}

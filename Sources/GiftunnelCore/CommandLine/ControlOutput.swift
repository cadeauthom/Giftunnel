import Foundation

/// Text of the command line answers (ARCHITECTURE §12).
public enum ControlOutput {
    /// One profile as `giftunnel status --json` writes it.
    public struct ProfileStatus: Codable, Equatable, Sendable {
        public var name: String
        public var port: Int
        /// `stopped`, `starting`, `running`, `reconnecting`, `failed`, `cut`.
        public var state: String
        /// State as in the menu tooltip (`Running`, `Failed: …`).
        public var detail: String
        public var host: String?
        public var fallback: Bool
        public var autoRestart: Bool
        public var autoConnect: Bool
        /// False for a profile removed from the config while its tunnel runs.
        public var inConfig: Bool
    }

    public static func status(_ row: MenuProfileRow) -> ProfileStatus {
        ProfileStatus(
            name: row.profileName, port: row.port, state: kind(row.state), detail: row.state.menuText,
            host: MenuContent.host(of: row.state), fallback: row.usesFallback,
            autoRestart: row.autoRestart, autoConnect: row.autoConnect, inConfig: row.inConfig
        )
    }

    /// The answer of a tunnel command that does not wait: the profile's line, or, when
    /// the action took away a profile removed from the config (stop, dismiss of its
    /// alert), what was done (not the empty list's "no profile").
    public static func lines(after action: ControlCommand.TunnelAction, on name: String,
                             rows: [MenuProfileRow]) -> [String] {
        let found = rows.filter { $0.profileName == name }
        guard found.isEmpty else { return lines(found) }
        switch action {
        case .stop: return ["\(name): stopped (no longer in the config)"]
        case .dismiss: return ["\(name): alert dismissed (no longer in the config)"]
        case .start, .restart, .force: return ["\(name): no longer in the config"]
        }
    }

    /// `🟢 frontdoor ↻   8080  Running via gw` — names and ports in columns (monospaced
    /// terminal: plain spaces).
    public static func lines(_ rows: [MenuProfileRow]) -> [String] {
        guard !rows.isEmpty else { return ["no profile (giftunnel new --name <profile>, or the Settings window)"] }
        let heads = rows.map { row -> String in
            let link = row.connectionSymbol.map { " \($0)" } ?? ""
            let options = row.optionSymbols.isEmpty ? "" : " \(row.optionSymbols)"
            return "\(row.dot.rawValue)\(link) \(row.profileName)\(options)"
        }
        let width = heads.map(\.count).max() ?? 0
        let portWidth = rows.map { String($0.port).count }.max() ?? 0
        return zip(rows, heads).map { row, head in
            var text = pad(head, width)
            text += "  " + pad(String(row.port), portWidth)
            text += "  " + row.state.menuText
            // "Connecting to <host>…" already names it.
            if case .starting = row.state {} else if let host = MenuContent.host(of: row.state) { text += " via \(host)" }
            if !row.inConfig { text += " (removed from the config)" }
            return text
        }
    }

    /// Pads by characters: String.padding counts UTF-16 units and would cut lines with
    /// emoji or other non-ASCII characters.
    static func pad(_ text: String, _ width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }

    /// `status --active` / `--port <port>`: the rows kept, in order.
    public static func filter(_ rows: [MenuProfileRow], active: Bool, port: Int?) -> [MenuProfileRow] {
        rows.filter { row in (!active || row.state.isActive) && (port.map { row.port == $0 } ?? true) }
    }

    /// `profilePorts` answer: `name<TAB>port` lines, profiles of `config` then the ones
    /// only in `draft`.
    public static func profilePorts(config: Config, draft: Config) -> [String] {
        let names = Set(config.profiles.map(\.name))
        return (config.profiles + draft.profiles.filter { !names.contains($0.name) })
            .map { "\($0.name)\t\($0.port)" }
    }

    static func parseProfilePorts(_ lines: [String]) -> [(name: String, port: Int)] {
        lines.compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 2, let port = Int(parts[1]) else { return nil }
            return (String(parts[0]), port)
        }
    }

    /// `env <profile>`: for curl, git, pip… (`socks5h`: names resolved through the tunnel).
    public static func env(port: Int) -> String {
        "export ALL_PROXY=socks5h://127.0.0.1:\(port)"
    }

    public static func json<T: Encodable>(_ value: T) -> [String] {
        guard let data = try? JSONFile.encode(value) else { return [] }
        return String(decoding: data.dropLast(), as: UTF8.self).components(separatedBy: "\n")
    }

    /// The state in one word (`status --json`, `status <profile> --state`).
    public static func kind(_ state: TunnelState) -> String {
        switch state {
        case .stopped: return "off"
        case .starting: return "starting"
        case .running: return "running"
        case .reconnecting: return "reconnecting"
        case .failed: return "failed"
        case .cut: return "cut"
        }
    }
}

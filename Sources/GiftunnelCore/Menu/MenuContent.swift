import Foundation

/// One profile line of the menu (ARCHITECTURE §8.2, D29).
public struct MenuProfileRow: Equatable, Sendable {
    public enum Dot: String, Equatable, Sendable {
        case running = "🟢"
        case connecting = "🟡"
        case stopped = "⚪"
        /// Cut by a system event (D10): not an error.
        case cut = "🟠"
        /// Failed: port in use, connection failure, restart loop.
        case alert = "🔴"

        /// Lines in alert: a click dismisses them, ⌥ click force starts.
        public var isAlert: Bool { self == .cut || self == .alert }
    }

    public enum Action: Equatable, Sendable {
        case start
        /// Start, sending SIGTERM to a process already listening on the port (D31).
        case forceStart
        case stop
        case restart
        /// Start again after a failure or a cut, the port being free.
        case retry
        case dismiss
    }

    public let profileName: String
    public let port: Int
    /// State of the tunnel for this profile: `.stopped` unless the profile is the one
    /// handled on its port.
    public let state: TunnelState
    /// False for a profile no longer in the config (still listed while active or in alert).
    public let inConfig: Bool
    /// Active through a fallback candidate (an earlier candidate failed).
    public var usesFallback: Bool = false
    /// Alert lines: another process listens on the port, so ⌥ offers Force start
    /// instead of Retry (D31).
    public var portBusy: Bool = false
    /// Profile options shown after the name.
    public var autoRestart: Bool = false
    public var autoConnect: Bool = false

    public init(profileName: String, port: Int, state: TunnelState, inConfig: Bool, usesFallback: Bool = false,
                portBusy: Bool = false, autoRestart: Bool = false, autoConnect: Bool = false) {
        self.profileName = profileName
        self.port = port
        self.state = state
        self.inConfig = inConfig
        self.usesFallback = usesFallback
        self.portBusy = portBusy
        self.autoRestart = autoRestart
        self.autoConnect = autoConnect
    }

    /// After the name, one symbol: the profile relaunches ssh when it dies on its own…
    public static let autoRestartSymbol = "↻"
    /// …and also starts at each launch and retries on each reconnection while in alert
    /// (auto connect, §6.4, §6.5; requires autoRestart).
    public static let autoConnectSymbol = "⏻"
    /// What Auto connect does (D32), one sentence for the toggle's help and the note
    /// under it.
    public static let autoConnectBehaviour = "Starts when Giftunnel opens (at login or by hand), unless you stopped "
        + "it last time; while in alert, retries once on each reconnection (network back or changed, wake, unlock, "
        + "back to this user) and every 10 min."

    /// `↻`, `⏻` or empty.
    var optionSymbols: String {
        guard autoRestart else { return "" }
        return autoConnect ? Self.autoConnectSymbol : Self.autoRestartSymbol
    }

    var optionText: String? {
        guard autoRestart else { return nil }
        return autoConnect ? "Auto restart, auto connect" : "Auto restart"
    }

    /// After the dot of a running line reached through a fallback candidate (nothing
    /// when through the first candidate tried).
    public static let fallbackSymbol = "⎇"

    /// Connection symbol, running lines through a fallback only.
    var connectionSymbol: String? {
        guard case .running = state, usesFallback else { return nil }
        return Self.fallbackSymbol
    }

    /// Unique per line (a deleted profile may share its name with a moved one).
    public var id: String { "\(port)/\(profileName)" }

    public var dot: Dot {
        switch state {
        case .running: return .running
        case .starting, .reconnecting: return .connecting
        case .stopped: return .stopped
        case .cut: return .cut
        case .failed: return .alert
        }
    }

    /// `8080 · frontdoor → gw — Running`
    public var tooltip: String {
        var text = "\(port) · \(profileName)"
        if let host = MenuContent.host(of: state) { text += " → \(host)" }
        text += " — \(state.menuText)"
        if let option = optionText { text += "\n\(optionSymbols) \(option)" }
        if dot.isAlert {
            text += "\nClick: dismiss"
            if alternateAction == .forceStart { text += " · ⌥ click: force start (port in use)" }
            if alternateAction == .retry { text += " · ⌥ click: retry" }
        }
        return text
    }

    /// Action of a plain click; `nil` if the line does nothing.
    public var action: Action? {
        switch dot {
        case .running, .connecting: return .stop
        case .stopped: return inConfig ? .start : nil
        case .cut, .alert: return .dismiss
        }
    }

    /// Action of a click with ⌥ held; `nil` if there is no alternate.
    public var alternateAction: Action? {
        guard inConfig else { return nil }
        switch dot {
        case .running, .connecting: return .restart
        case .cut, .alert: return portBusy ? .forceStart : .retry
        case .stopped: return nil
        }
    }

    /// Symbol replacing the dot on the ⌥ line.
    public static func symbol(of action: Action) -> String {
        switch action {
        case .restart: return "♻️"
        case .retry: return "💫"
        case .start, .forceStart: return "💢"
        case .stop, .dismiss: return ""
        }
    }
}

/// Leading symbols of the menu lines: state dots, and the symbols replacing them on the
/// ⌥ lines.
public struct MenuSymbols: Equatable, Sendable {
    public var running: String
    public var connecting: String
    public var stopped: String
    public var cut: String
    public var alert: String
    public var restart: String
    public var retry: String
    public var forceStart: String
    /// After the dot of a running line reached through a fallback candidate.
    public var fallback: String

    public init(
        running: String = MenuProfileRow.Dot.running.rawValue,
        connecting: String = MenuProfileRow.Dot.connecting.rawValue,
        stopped: String = MenuProfileRow.Dot.stopped.rawValue,
        cut: String = MenuProfileRow.Dot.cut.rawValue,
        alert: String = MenuProfileRow.Dot.alert.rawValue,
        restart: String = MenuProfileRow.symbol(of: .restart),
        retry: String = MenuProfileRow.symbol(of: .retry),
        forceStart: String = MenuProfileRow.symbol(of: .forceStart),
        fallback: String = MenuProfileRow.fallbackSymbol
    ) {
        self.running = running
        self.connecting = connecting
        self.stopped = stopped
        self.cut = cut
        self.alert = alert
        self.restart = restart
        self.retry = retry
        self.forceStart = forceStart
        self.fallback = fallback
    }

    public func dot(_ dot: MenuProfileRow.Dot) -> String {
        switch dot {
        case .running: return running
        case .connecting: return connecting
        case .stopped: return stopped
        case .cut: return cut
        case .alert: return alert
        }
    }

    public func symbol(of action: MenuProfileRow.Action) -> String {
        switch action {
        case .restart: return restart
        case .retry: return retry
        case .start, .forceStart: return forceStart
        case .stop, .dismiss: return ""
        }
    }

    /// Every symbol that can lead a line.
    var leading: [String] { [running, connecting, stopped, cut, alert, restart, retry, forceStart] }
}

/// A menu line with its texts, ports aligned in a column (§8.2).
public struct MenuLine: Equatable, Sendable {
    public let row: MenuProfileRow
    /// `🟢 frontdoor      8080`
    public let title: String
    /// `♻️ frontdoor      8080` (⌥ held), if the row has an alternate action.
    public let alternateTitle: String?

    public var id: String { row.id }
}

public enum MenuContent {
    /// Profiles in config order, followed by profiles no longer in the config whose
    /// tunnel is not stopped.
    public static func rows(
        config: Config,
        state: (Int) -> TunnelState,
        profileInUse: (Int) -> Config.Profile?,
        usesFallback: (Int) -> Bool = { _ in false },
        portBusy: (Int) -> Bool = { _ in false },
        knownPorts: [Int]
    ) -> [MenuProfileRow] {
        func busy(_ port: Int, _ state: TunnelState) -> Bool {
            switch state {
            case .failed, .cut: return portBusy(port)
            default: return false
            }
        }
        let configured = config.profiles.map { profile in
            let inUse = profileInUse(profile.port)?.name == profile.name
            return MenuProfileRow(
                profileName: profile.name,
                port: profile.port,
                state: inUse ? state(profile.port) : .stopped,
                inConfig: true,
                usesFallback: inUse && usesFallback(profile.port),
                portBusy: inUse && busy(profile.port, state(profile.port)),
                autoRestart: profile.autoRestart,
                autoConnect: profile.autoConnect
            )
        }
        let orphans: [MenuProfileRow] = knownPorts.compactMap { port in
            let current = state(port)
            guard current != .stopped, let used = profileInUse(port),
                  !config.profiles.contains(where: { $0.name == used.name && $0.port == port })
            else { return nil }
            return MenuProfileRow(profileName: used.name, port: port, state: current, inConfig: false,
                                  usesFallback: usesFallback(port))
        }
        return configured + orphans
    }

    static let hairSpace = "\u{200A}"
    /// Minimum spaces between the widest name and the port column.
    static let columnGap = 6

    /// Lines for `rows`. The menu font is proportional: each title is padded with spaces,
    /// then hair spaces, so that the ports start at the same x. `measure` gives the
    /// width of a text in the menu font.
    public static func lines(
        _ rows: [MenuProfileRow],
        measure: (String) -> Double,
        symbols: MenuSymbols = MenuSymbols()
    ) -> [MenuLine] {
        let space = measure(" ")
        let hair = measure(hairSpace)
        // Symbols may differ in width (an emoji is wider than ⎇): the leading symbol and the
        // connection symbol each take a slot as wide as the widest candidate, so the
        // names stay aligned whatever is shown, ⌥ held or not.
        func fitted(_ text: String, _ slot: Double) -> String {
            text + padding(width: slot - measure(text), space: space, hair: hair)
        }
        let leadSlot = symbols.leading.map(measure).max() ?? 0
        let linkSlot = measure(symbols.fallback)
        let heads = rows.map { row -> (String, String?) in
            let link = row.connectionSymbol == nil ? "" : symbols.fallback
            let options = row.optionSymbols
            let name = fitted(link, linkSlot) + " " + row.profileName + (options.isEmpty ? "" : "  " + options)
            let main = fitted(symbols.dot(row.dot), leadSlot) + " " + name
            let alternate = row.alternateAction.map { fitted(symbols.symbol(of: $0), leadSlot) + " " + name }
            return (main, alternate)
        }
        let widest = heads.flatMap { [$0.0] + ($0.1.map { [$0] } ?? []) }.map(measure).max() ?? 0
        let column = widest + Double(columnGap) * space
        func padded(_ head: String, _ port: Int) -> String {
            head + padding(width: column - measure(head), space: space, hair: hair) + String(port)
        }
        return zip(rows, heads).map { row, head in
            MenuLine(
                row: row,
                title: padded(head.0, row.port),
                alternateTitle: head.1.map { padded($0, row.port) }
            )
        }
    }

    /// Spaces then hair spaces filling `width` as closely as possible.
    static func padding(width: Double, space: Double, hair: Double) -> String {
        guard width > 0, space > 0 else { return "" }
        let spaces = Int(width / space)
        let rest = width - Double(spaces) * space
        let hairs = hair > 0 ? Int((rest / hair).rounded()) : 0
        return String(repeating: " ", count: spaces) + String(repeating: hairSpace, count: hairs)
    }

    static func host(of state: TunnelState) -> String? {
        switch state {
        case .starting(let host), .running(let host, _), .reconnecting(let host): return host
        case .stopped, .failed, .cut: return nil
        }
    }
}

extension Config {
    public func profile(named name: String) -> Profile? {
        profiles.first { $0.name == name }
    }
}

import Foundation

/// Pending changes between the active config and the draft (`giftunnel diff`).
public enum ConfigDiff {
    /// The pending changes (no disk status): `giftunnel diff` without the file.
    public static func lines(from original: Config, to draft: Config) -> [String] {
        lines(ProfilesSync(reference: original, mine: draft, disk: nil)) + generalLines(from: original, to: draft)
    }

    /// The statuses of profiles.json (§8.3), one line each: the status word, the name,
    /// the version that matters (and the one in use).
    public static func lines(_ sync: ProfilesSync) -> [String] {
        var lines: [String] = []
        func word(_ status: ProfilesSync.Status) -> String { ControlOutput.pad(status.rawValue, 12) + " " }
        func inUse(_ p: Config.Profile?) -> String { p.map { "  (in use: " + describe($0) + ")" } ?? "" }
        for entry in sync.profiles {
            guard let status = entry.status else { continue }
            let name = word(status) + entry.name
            switch status {
            case .editedHere: lines.append(name + "  " + describe(entry.mine!) + inUse(entry.reference))
            case .newHere: lines.append(name + "  " + describe(entry.mine!))
            case .deletedHere, .deletedOnDisk: lines.append(name)
            case .changedOnDisk:
                let renamed = entry.disk!.name != entry.name ? " (named \(entry.disk!.name) in the file)" : ""
                lines.append(name + renamed + "  " + describe(entry.disk!) + inUse(entry.reference))
            case .onlyOnDisk: lines.append(name + "  " + describe(entry.disk!))
            case .conflict:
                lines.append(name + "  here: " + (entry.mine.map(describe) ?? "deleted")
                             + "  disk: " + (entry.disk.map(describe) ?? "deleted"))
            }
        }
        if sync.orderChanged {
            lines.append(ControlOutput.pad("order", 12) + " " + sync.mine.profiles.map(\.name).joined(separator: ", "))
        }
        for entry in sync.networks {
            guard let status = entry.status else { continue }
            let name = word(status) + "network " + entry.name
            let shown: Config.Network? = status.isOnDisk ? entry.disk : entry.mine
            switch status {
            case .conflict:
                lines.append(name + "  here: " + (entry.mine.map(describe) ?? "deleted")
                             + "  disk: " + (entry.disk.map(describe) ?? "deleted"))
            default:
                lines.append(name + (shown.map { " = " + describe($0) } ?? "")
                             + (status == .editedHere || status == .changedOnDisk
                                ? "  (in use: " + describe(entry.reference!) + ")" : ""))
            }
        }
        return lines
    }

    /// The pending changes of config.json.
    public static func generalLines(from original: Config, to draft: Config) -> [String] {
        var lines: [String] = []
        for (section, a, b) in [("defaults", fields(original.defaults), fields(draft.defaults)),
                                ("logs", fields(original.logs), fields(draft.logs)),
                                ("cutOn", fields(original.cutOn), fields(draft.cutOn)),
                                ("notifications", fields(original.notifications), fields(draft.notifications))] {
            for (i, field) in b.enumerated() where a[i].value != field.value {
                lines.append("~ \(section).\(field.key): \(a[i].value) → \(field.value)")
            }
        }
        if original.toggleAutoConnectShortcut != draft.toggleAutoConnectShortcut {
            lines.append("~ toggleAutoConnectShortcut: \(original.toggleAutoConnectShortcut ?? "none")"
                         + " → \(draft.toggleAutoConnectShortcut ?? "none")")
        }
        return lines
    }

    /// `router 00:00:5e:00:53:01` or `Wi-Fi "Cafe", any router`.
    public static func describe(_ network: Config.Network) -> String {
        network.isWiFi ? "Wi-Fi \"\(network.ssid ?? "")\", any router" : "router \(network.gatewayMac)"
    }

    /// `port 8080, hosts gw (-F ~/x.conf, on home, 3 s) → frontdoor, auto restart`.
    public static func describe(_ p: Config.Profile) -> String {
        var parts = ["port \(p.port)"]
        let hosts = p.candidates.map { c -> String in
            var conditions: [String] = []
            if let file = c.configFile { conditions.append("-F \(file)") }
            if let network = c.whenNetwork { conditions.append("on \(network)") }
            if let t = c.connectTimeoutSeconds { conditions.append("\(t) s") }
            return conditions.isEmpty ? c.host : "\(c.host) (\(conditions.joined(separator: ", ")))"
        }
        parts.append(hosts.isEmpty ? "no host" : "hosts " + hosts.joined(separator: " → "))
        if p.autoRestart { parts.append(p.autoConnect ? "auto restart + auto connect" : "auto restart") }
        if p.interactive { parts.append("interactive") }
        return parts.joined(separator: ", ")
    }

    /// The stored properties of a section, in declaration order; an optional is written
    /// as its value, or `none`.
    private static func fields(_ value: Any) -> [(key: String, value: String)] {
        Mirror(reflecting: value).children.compactMap { child in
            child.label.map { ($0, text(child.value)) }
        }
    }

    private static func text(_ value: Any) -> String {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return "\(value)" }
        return mirror.children.first.map { text($0.value) } ?? "none"
    }
}

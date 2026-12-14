import Foundation

/// Pending changes between the active config and the draft (`giftunnel diff`).
public enum ConfigDiff {
    public static func lines(from original: Config, to draft: Config) -> [String] {
        var lines: [String] = []
        let names = Set(original.profiles.map(\.name))
        let draftNames = Set(draft.profiles.map(\.name))
        for profile in original.profiles where !draftNames.contains(profile.name) {
            lines.append("- \(profile.name)")
        }
        for profile in draft.profiles {
            guard names.contains(profile.name) else {
                lines.append("+ \(profile.name) " + describe(profile))
                continue
            }
            let before = original.profiles.first { $0.name == profile.name }!
            if before != profile {
                lines.append("~ \(profile.name) " + describe(profile) + "  (was " + describe(before) + ")")
            }
        }
        if draft.profiles.map(\.name) != original.profiles.map(\.name).filter(draftNames.contains),
           names == draftNames {
            lines.append("~ profile order: " + draft.profiles.map(\.name).joined(separator: ", "))
        }
        for name in original.networkNames where draft.networks[name] == nil {
            lines.append("- network \(name)")
        }
        for name in draft.networkNames {
            let network = draft.networks[name]!
            guard let before = original.networks[name] else {
                lines.append("+ network \(name) = " + describe(network))
                continue
            }
            if before != network {
                lines.append("~ network \(name) = " + describe(network) + "  (was " + describe(before) + ")")
            }
        }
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

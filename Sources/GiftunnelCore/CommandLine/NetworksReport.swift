import Foundation

/// What `giftunnel networks` shows: the current network, the named networks (pending
/// changes), and the Wi-Fi known by macOS (the same choices as the Settings window).
public struct NetworksReport: Codable, Equatable, Sendable {
    public struct Current: Codable, Equatable, Sendable {
        /// Nil when unknown (see `wifiProblem`).
        public var wifi: String?
        var wifiProblem: String?
        public var interface: String?
        /// How the router is reached: `NetworkNow.wifiLink` or the interface's name.
        public var link: String?
        /// Nil when not identified.
        public var gatewayMac: String?
        /// Named networks matching now.
        public var networks: [String]
    }

    public struct Network: Codable, Equatable, Sendable {
        /// `router` or `wifi`.
        public var kind: String
        public var name: String
        /// Router only.
        public var gatewayMac: String?
        /// Wi-Fi only.
        public var ssid: String?
        public var current: Bool
        /// `profile › host`.
        var usedBy: [String]
        /// Wi-Fi only: known by macOS (nil when the list cannot be read).
        var knownByMacOS: Bool?
    }

    public var current: Current
    public var networks: [Network]
    /// Nil without Location access.
    var knownByMacOS: [String]?

    public init(config: Config, wifi: WiFiReading, gateway: Gateway?, link: String?, known: [String]?) {
        let wifiName: String?
        let problem: String?
        switch wifi {
        case .name(let data):
            wifiName = String(data: data, encoding: .utf8)
            problem = wifiName == nil ? "Wi-Fi name is not UTF-8" : nil
        case .unknown(let reason):
            wifiName = nil
            problem = reason
        }
        let reading = CurrentReading(wifi: wifiName, gatewayMac: gateway?.mac)
        let matching = config.matchingNetworks(reading)
        current = Current(wifi: wifiName, wifiProblem: problem, interface: gateway?.interface,
                          link: gateway?.mac == nil ? nil : link, gatewayMac: reading.gatewayMac, networks: matching)
        networks = config.networkNames.map { name in
            let network = config.networks[name]!
            let usedBy = config.uses(of: name).map(\.label)
            return Network(kind: network.isWiFi ? "wifi" : "router", name: name,
                           gatewayMac: network.isWiFi ? nil : network.gatewayMac, ssid: network.ssid,
                           current: matching.contains(name), usedBy: usedBy,
                           knownByMacOS: network.isWiFi ? known.map { $0.contains(network.ssid ?? "") } : nil)
        }
        knownByMacOS = known
    }

    public var lines: [String] {
        // Words, not emoji: terminals disagree on the width of 🛜 (user 2026-12-01).
        func kind(_ wifi: Bool) -> String { wifi ? "[Wi-Fi] " : "[Router]" }
        var out = ["Current network"]
        let wifiNamed = networks.first { $0.kind == "wifi" && $0.current }?.name
        out.append("  \(kind(true)) " + (current.wifi.map { "\"\($0)\"" + (wifiNamed.map { "  = \($0)" } ?? "  (no name yet: giftunnel networks add-current [<network>])") }
                                         ?? "unknown (\(current.wifiProblem ?? "?"))"))
        if let mac = current.gatewayMac {
            let named = networks.first { $0.kind == "router" && $0.current }?.name
            out.append("  \(kind(false)) \(mac) via \(current.link ?? current.interface ?? "?")"
                       + (named.map { "  = \($0)" } ?? "  (no name yet: giftunnel networks add-current [<network>] --router)"))
        } else {
            out.append("  \(kind(false)) not identified" + (current.interface.map { " (\($0))" } ?? ""))
        }
        out.append("Named networks")
        if networks.isEmpty { out.append("  none") }
        let width = networks.map(\.name.count).max() ?? 0
        for network in networks {
            let test = network.kind == "wifi" ? "Wi-Fi \"\(network.ssid ?? "")\", any router" : network.gatewayMac ?? ""
            var line = "  \(kind(network.kind == "wifi")) " + ControlOutput.pad(network.name, width)
                + "  \(test)"
            if network.current { line += "  (current)" }
            if network.knownByMacOS == false { line += "  (not known by macOS)" }
            out.append(line + "  — " + (network.usedBy.isEmpty ? "unused" : network.usedBy.joined(separator: ", ")))
        }
        out.append("Wi-Fi known by macOS")
        if let known = knownByMacOS {
            out += known.isEmpty ? ["  none"] : known.map { "  \(kind(true)) \"\($0)\"" }
        } else {
            out.append("  unavailable without Location access")
        }
        return out
    }
}

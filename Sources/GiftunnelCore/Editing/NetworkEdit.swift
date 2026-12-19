import Foundation

/// `giftunnel networks …` edits of the named networks (ARCHITECTURE §7, §12).
public enum NetworkEdit: Codable, Equatable, Sendable {
    /// `networks add-current [<network>] [--router]`: the current Wi-Fi name, any router
    /// (or, with `router`, the current router). Nil name: the proposed one.
    case addCurrent(name: String?, router: Bool)
    /// `networks add <NAME> --ssid <WIFI>`.
    case add(name: String, ssid: String)
    /// `networks rename <NAME> [NEW]`; nil: the proposed name.
    case rename(String, to: String?)
    /// `networks use-current <NAME> [--any-router]`: the current router (a new box, or a
    /// Wi-Fi network made a router); with `anyRouter`, the current Wi-Fi name, any router.
    case useCurrent(String, anyRouter: Bool)
    /// `networks forget <NAME> [--yes]`: without `confirmed`, only lists what goes.
    case forget(String, confirmed: Bool)
}

/// The current network, read only when an edit needs it.
public struct CurrentNetwork {
    public var wifiName: () -> String?
    public var gatewayMac: () -> String?
    /// The Wi-Fi name when the default route goes through the Wi-Fi (the current router
    /// is seen over Wi-Fi), else nil: the source of a proposed router name.
    public var routerWiFiName: () -> String?

    public init(wifiName: @escaping () -> String? = { nil }, gatewayMac: @escaping () -> String? = { nil },
                routerWiFiName: @escaping () -> String? = { nil }) {
        self.wifiName = wifiName
        self.gatewayMac = gatewayMac
        self.routerWiFiName = routerWiFiName
    }
}

extension NetworkEdit {
    /// Applies a `networks …` edit to the pending changes. Returns a summary.
    func apply(to config: inout Config, current: CurrentNetwork) throws -> String {
        func existing(_ name: String) throws -> Config.Network {
            guard let network = config.networks[name] else {
                throw ProfileEditError("no network named \"\(name)\" (giftunnel networks)")
            }
            return network
        }
        func currentMac() throws -> String {
            guard let mac = current.gatewayMac() else {
                throw ProfileEditError("the current router is not identified (no gateway MAC: VPN, no network)",
                                       exitCode: ControlExit.failed)
            }
            return mac
        }
        func checkName(_ name: String, renaming: String? = nil) throws {
            if let problem = config.networkNameProblem(name, renaming: renaming) { throw ProfileEditError(problem) }
        }
        func add(_ network: Config.Network, named name: String?, proposedFrom wifi: String?) throws -> String {
            if let problem = config.networkTestProblem(network) { throw ProfileEditError(problem) }
            guard let name = name ?? config.proposedNetworkName(fromWiFi: wifi) else {
                throw ProfileEditError("no name to propose (not on a Wi-Fi): giftunnel networks add-current <network> --router")
            }
            if let problem = config.networkAddProblem(network, named: name) { throw ProfileEditError(problem) }
            config.networks[name] = network
            return name
        }

        switch self {
        case .addCurrent(let name, let router):
            if !router {
                guard let ssid = current.wifiName() else {
                    throw ProfileEditError("the current Wi-Fi name is unknown (not on a Wi-Fi, or no Location access); the current router: giftunnel networks add-current <network> --router",
                                           exitCode: ControlExit.failed)
                }
                let added = try add(.wifi(ssid), named: name, proposedFrom: ssid)
                return "networks: \(added) = Wi-Fi \"\(ssid)\", any router"
            }
            let mac = try currentMac()
            let added = try add(.router(mac), named: name, proposedFrom: current.routerWiFiName())
            return "networks: \(added) = router \(mac.lowercased())"

        case .add(let name, let ssid):
            _ = try add(.wifi(ssid), named: name, proposedFrom: nil)
            return "networks: \(name) = Wi-Fi \"\(ssid)\", any router"

        case .rename(let name, let newName):
            _ = try existing(name)
            let target: String
            if let newName {
                target = newName
            } else {
                guard let proposed = config.proposedRename(of: name, mac: current.gatewayMac(),
                                                           routerWiFiName: current.routerWiFiName())
                else {
                    throw ProfileEditError("no name to propose (only for the current router seen over Wi-Fi): giftunnel networks rename \(name) <new-name>")
                }
                target = proposed
            }
            try checkName(target, renaming: name)
            config.renameNetwork(name, to: target)
            return "networks: \(name) renamed \(target)"

        case .useCurrent(let name, let anyRouter):
            _ = try existing(name)
            let network: Config.Network
            if anyRouter {
                guard let ssid = current.wifiName() else {
                    throw ProfileEditError("the current Wi-Fi name is unknown (not on a Wi-Fi, or no Location access)",
                                           exitCode: ControlExit.failed)
                }
                network = .wifi(ssid)
            } else {
                network = .router(try currentMac())
            }
            let text = network.isWiFi ? "Wi-Fi \"\(network.ssid ?? "")\", any router" : "router \(network.gatewayMac)"
            if config.networks[name] == network {
                let value = network.isWiFi ? "Wi-Fi \"\(network.ssid ?? "")\"" : "router (\(network.gatewayMac))"
                return "networks: \(name) is already the current \(value): nothing changed"
            }
            if let problem = config.networkTestProblem(network, except: name) { throw ProfileEditError(problem) }
            config.networks[name] = network
            return "networks: \(name) = \(text)"

        case .forget(let name, let confirmed):
            _ = try existing(name)
            let uses = config.uses(of: name).map(\.label)
            guard confirmed else {
                return "networks: forget \(name): "
                    + (uses.isEmpty ? "no host uses it" : "these hosts then need another network before save: "
                        + uses.joined(separator: ", "))
                    + " (giftunnel networks forget \(name) --yes)"
            }
            config.forgetNetwork(name)
            var text = "networks: \(name) forgotten"
            if !uses.isEmpty {
                text += "; to fix before save (giftunnel update <profile> host <host> --when-network <network> | --any-network): "
                    + uses.joined(separator: ", ")
            }
            return text
        }
    }
}

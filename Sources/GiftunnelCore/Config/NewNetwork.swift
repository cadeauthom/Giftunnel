import Foundation

/// The network being added in Settings (one sheet, ARCHITECTURE §8.3): a Wi-Fi name, a
/// name and, when the current router can be named instead, the choice between matching
/// by the Wi-Fi name (any router, the default) or by the router's MAC.
public struct NewNetwork: Equatable, Sendable {
    /// Wi-Fi name (typed or picked); also proposes the name.
    public private(set) var ssid: String
    public var name: String
    /// Match by the current router's MAC instead of the Wi-Fi name (when `canMatchRouter`).
    public var byRouter: Bool
    /// The current network when the sheet opened.
    public let now: NetworkNow

    /// `ssid`: the Wi-Fi proposed (the current one when not named yet), or "". Matching
    /// by the router is the default only on cable (the router is not reached over Wi-Fi).
    public init(ssid: String, now: NetworkNow, in config: Config) {
        self.ssid = ssid
        self.now = now
        name = config.proposedNetworkName(fromWiFi: ssid) ?? ""
        byRouter = now.reading.gatewayMac != nil && now.routerWiFiName == nil
    }

    /// The current router can be chosen: it is identified and the Wi-Fi name is empty,
    /// or the one it is reached over, or it is reached over cable.
    public var canMatchRouter: Bool {
        guard now.reading.gatewayMac != nil else { return false }
        return ssid.isEmpty || now.routerWiFiName == nil || ssid == now.routerWiFiName
    }

    /// The test the network gets.
    public var network: Config.Network {
        if byRouter, canMatchRouter, let mac = now.reading.gatewayMac { return .router(mac) }
        return .wifi(ssid)
    }

    /// Changes the Wi-Fi name; the name follows it until it is edited.
    public mutating func setSSID(_ newSSID: String, in config: Config) {
        if name == (config.proposedNetworkName(fromWiFi: ssid) ?? "") {
            name = config.proposedNetworkName(fromWiFi: newSSID) ?? ""
        }
        ssid = newSSID
    }
}

extension Config {
    /// Why `new` cannot be added (OK disabled); nil when it can.
    public func problem(adding new: NewNetwork) -> String? {
        networkAddProblem(new.network, named: new.name)
    }

    /// The place `new` names is already named the other way: adding the Wi-Fi the
    /// current router is reached over while that router is named, or that router while
    /// its Wi-Fi is named (any router). Both would match here; allowed, only reported.
    public func samePlaceNote(adding new: NewNetwork) -> String? {
        guard let mac = new.now.reading.gatewayMac, let wifi = new.now.routerWiFiName else { return nil }
        let network = new.network
        if network.isWiFi {
            guard network.ssid == wifi, let other = networkName(of: .router(mac)) else { return nil }
            return "this router is already named \"\(other)\" (router): both will match here"
        }
        guard network.gatewayMac == mac, let other = networkName(of: .wifi(wifi)) else { return nil }
        return "the Wi-Fi \"\(wifi)\" is already named \"\(other)\" (any router): both will match here"
    }
}

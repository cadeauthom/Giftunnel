import Foundation

/// The network being added or edited in Settings (one sheet, ARCHITECTURE §8.3): a Wi-Fi
/// name, a name and, when a router can be chosen instead, the choice between matching by
/// the Wi-Fi name (any router, the default) or by the router's MAC.
public struct NewNetwork: Equatable, Sendable {
    /// Wi-Fi name (typed or picked); also proposes the name.
    public private(set) var ssid: String
    public var name: String
    /// Match by the current router's MAC instead of the Wi-Fi name (when `canMatchRouter`).
    public var byRouter: Bool
    /// The current network when the sheet opened.
    public let now: NetworkNow
    /// The network edited (its name before the sheet); nil when adding.
    public let editing: String?
    /// The MAC of the router network edited, kept when it stays a router.
    private let keptMac: String?

    /// `ssid`: the Wi-Fi proposed (the current one when not named yet), or "". Matching
    /// by the router is the default only on cable (the router is not reached over Wi-Fi).
    public init(ssid: String, now: NetworkNow, in config: Config) {
        self.ssid = ssid
        self.now = now
        editing = nil
        keptMac = nil
        name = config.proposedNetworkName(fromWiFi: ssid) ?? ""
        byRouter = now.reading.gatewayMac != nil && now.routerWiFiName == nil
    }

    /// Edits the network `name`: a Wi-Fi keeps its Wi-Fi name and can become the current
    /// router; a router keeps its MAC and can become a Wi-Fi (the one the current router
    /// is reached over is proposed when it is this router). The name proposed is the one
    /// of a rename (`proposedRename`), else unchanged.
    public init(editing name: String, now: NetworkNow, in config: Config) {
        let network = config.networks[name] ?? .wifi("")
        self.now = now
        editing = name
        self.name = config.proposedRename(of: name, mac: now.reading.gatewayMac, routerWiFiName: now.routerWiFiName) ?? name
        if network.isWiFi {
            ssid = network.ssid ?? ""
            byRouter = false
            keptMac = nil
        } else {
            ssid = (network.gatewayMac == now.reading.gatewayMac ? now.routerWiFiName : nil) ?? ""
            byRouter = true
            keptMac = network.gatewayMac
        }
    }

    /// The router offered: the edited router's, else the current one (nil: not identified).
    public var routerMac: String? { keptMac ?? now.reading.gatewayMac }

    /// A router can be chosen: the edited router's MAC; or the current router, identified,
    /// with a Wi-Fi name empty, or the one it is reached over, or reached over cable.
    public var canMatchRouter: Bool {
        if keptMac != nil { return true }
        guard now.reading.gatewayMac != nil else { return false }
        return ssid.isEmpty || now.routerWiFiName == nil || ssid == now.routerWiFiName
    }

    /// The test the network gets.
    public var network: Config.Network {
        if byRouter, canMatchRouter, let mac = routerMac { return .router(mac) }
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
    /// Why `new` cannot be added, or the edited network changed (OK disabled); nil when it can.
    public func problem(adding new: NewNetwork) -> String? {
        let network = new.network
        if network.isWiFi, let problem = ConfigValidation.ssidProblem(network.ssid ?? "") { return problem }
        return networkTestProblem(network, except: new.editing) ?? networkNameProblem(new.name, renaming: new.editing)
    }

    /// Applies the sheet: adds the network, or renames and changes the edited one (its
    /// hosts follow). The caller checks `problem(adding:)` first.
    public mutating func apply(_ new: NewNetwork) {
        if let old = new.editing { renameNetwork(old, to: new.name) }
        networks[new.name] = new.network
    }

    /// The place `new` names is already named the other way: adding the Wi-Fi the
    /// current router is reached over while that router is named, or that router while
    /// its Wi-Fi is named (any router). Both would match here; allowed, only reported.
    public func samePlaceNote(adding new: NewNetwork) -> String? {
        guard let mac = new.now.reading.gatewayMac, let wifi = new.now.routerWiFiName else { return nil }
        let network = new.network
        if network.isWiFi {
            guard network.ssid == wifi, let other = networkName(of: .router(mac)), other != new.editing else { return nil }
            return "this router is already named \"\(other)\" (router): both will match here"
        }
        guard network.gatewayMac == mac, let other = networkName(of: .wifi(wifi)), other != new.editing else { return nil }
        return "the Wi-Fi \"\(wifi)\" is already named \"\(other)\" (any router): both will match here"
    }
}

import Foundation

/// A candidate using a network: profile name and host.
public struct NetworkUse: Equatable, Sendable {
    public var profile: String
    public var host: String

    public init(profile: String, host: String) {
        self.profile = profile
        self.host = host
    }

    /// `profile › host`, as Settings and `giftunnel networks` list it.
    public var label: String { "\(profile) › \(host)" }
}

/// The current network, read when Settings or `giftunnel networks` need it.
public struct NetworkNow: Equatable, Sendable {
    /// The `link` of a router reached over Wi-Fi.
    public static let wifiLink = "Wi-Fi"

    public var reading: CurrentReading
    /// How the router is reached (`wifiLink`, "USB 10/100/1000 LAN"…); nil when not identified.
    public var link: String?

    public init(reading: CurrentReading = CurrentReading(), link: String? = nil) {
        self.reading = reading
        self.link = link
    }

    /// The Wi-Fi name when the router is reached over Wi-Fi: the proposed router name.
    public var routerWiFiName: String? { link == Self.wifiLink ? reading.wifi : nil }
}

/// The current network as the named networks see it (ARCHITECTURE §7).
public struct CurrentReading: Equatable, Sendable {
    /// Current Wi-Fi name; nil when unknown.
    public var wifi: String?
    /// Gateway MAC of the default route; nil when not identified.
    public var gatewayMac: String?

    public init(wifi: String? = nil, gatewayMac: String? = nil) {
        self.wifi = wifi
        self.gatewayMac = gatewayMac?.lowercased()
    }
}

extension Config.Network {
    /// Whether the network matches now (an unknown value never matches).
    public func matches(_ current: CurrentReading) -> Bool {
        isWiFi ? (ssid != nil && current.wifi == ssid) : current.gatewayMac == gatewayMac
    }
}

extension Config {
    /// Network names, sorted.
    public var networkNames: [String] { networks.keys.sorted() }

    /// Candidates whose condition is the network `name`.
    public func uses(of name: String) -> [NetworkUse] {
        profiles.flatMap { profile in
            profile.candidates.filter { $0.whenNetwork == name }
                .map { NetworkUse(profile: profile.name, host: $0.host) }
        }
    }

    /// Name of the network with exactly this test, if any.
    public func networkName(of network: Network) -> String? {
        networks.first { $0.value == network }?.key
    }

    /// Names of the networks matching now, sorted.
    func matchingNetworks(_ current: CurrentReading) -> [String] {
        networks.filter { $0.value.matches(current) }.map(\.key).sorted()
    }

    /// Renames a network; every candidate using it follows. The caller checks the new
    /// name first (`networkNameProblem`).
    public mutating func renameNetwork(_ name: String, to newName: String) {
        guard name != newName, let network = networks.removeValue(forKey: name) else { return }
        networks[newName] = network
        for i in profiles.indices {
            for j in profiles[i].candidates.indices where profiles[i].candidates[j].whenNetwork == name {
                profiles[i].candidates[j].whenNetwork = newName
            }
        }
    }

    /// Forgets a network: removes it. The candidates using it keep its name, so they
    /// are invalid (`unknownNetwork`, save refused) until given another network (the
    /// caller confirms first, listing `uses(of:)`). Returns them.
    @discardableResult
    public mutating func forgetNetwork(_ name: String) -> [NetworkUse] {
        let used = uses(of: name)
        networks[name] = nil
        return used
    }

    /// Why `name` cannot be given to a new network (or as a new name of `renaming`):
    /// invalid, or taken. Nil when it can.
    public func networkNameProblem(_ name: String, renaming: String? = nil) -> String? {
        if let issue = ConfigValidation.validateNetworkName(name).first { return issue.message }
        if name != renaming, networks[name] != nil { return "a network named \"\(name)\" already exists" }
        return nil
    }

    /// Why `network` cannot be added (or given to `except`): its router or Wi-Fi name is
    /// already named (by another network than `except`).
    func networkTestProblem(_ network: Network, except: String? = nil) -> String? {
        guard let existing = networks.filter({ $0.value == network && $0.key != except }).keys.min() else { return nil }
        return network.isWiFi
            ? "the Wi-Fi \"\(network.ssid ?? "")\" (any router) is already named \"\(existing)\""
            : "the router \(network.gatewayMac) is already named \"\(existing)\""
    }

    /// Why `network` cannot be added as `name` (Settings sheet, `giftunnel networks add…`):
    /// bad Wi-Fi name, router or Wi-Fi already named, bad or taken name. Nil when it can.
    public func networkAddProblem(_ network: Network, named name: String) -> String? {
        if network.isWiFi, let problem = ConfigValidation.ssidProblem(network.ssid ?? "") { return problem }
        return networkTestProblem(network) ?? networkNameProblem(name)
    }

    /// The current router (`mac`; nil: not identified) can be named: it has no name yet.
    public func canNameRouter(_ mac: String?) -> Bool {
        guard let mac else { return false }
        return networkName(of: .router(mac)) == nil
    }

    /// "Use current router" for network `name`: the router (`mac`) is identified, is not
    /// already `name`'s, and has no other name.
    public func canUseRouter(_ mac: String?, for name: String) -> Bool {
        guard let mac, networks[name] != .router(mac) else { return false }
        return networkName(of: .router(mac)) == nil
    }

    /// Name proposed to rename `name`: for the current router (`mac`) seen over Wi-Fi,
    /// the Wi-Fi name (`routerWiFiName`, see `proposedNetworkName`); else nil.
    public func proposedRename(of name: String, mac: String?, routerWiFiName: String?) -> String? {
        guard let network = networks[name], !network.isWiFi, let mac,
              network.gatewayMac == mac.lowercased() else { return nil }
        return proposedNetworkName(fromWiFi: routerWiFiName, except: name)
    }

    /// Name proposed for a new network (§7): the Wi-Fi name as it is, then `-2`, `-3`…
    /// while taken (the name cut so that it stays within 32 bytes). `except` is free:
    /// the network being renamed. Nil without Wi-Fi name.
    public func proposedNetworkName(fromWiFi wifi: String?, except: String? = nil) -> String? {
        guard let wifi, !wifi.isEmpty else { return nil }
        var name = wifi
        var n = 2
        while name != except, networks[name] != nil {
            let suffix = "-\(n)"
            var base = wifi
            while base.utf8.count + suffix.utf8.count > 32 { base.removeLast() }
            name = base + suffix
            n += 1
        }
        return name
    }

    /// Settings "Merge" (§8.3) for `profiles.json`: `self` (the unsaved changes) with
    /// the networks and profiles of `disk` that differ. A disk network with the same
    /// test as one of ours becomes ours; a name already used gets `-disk` (`-disk-2`…);
    /// the disk profiles follow the new names, then `mergeProfiles` adds them.
    func mergingProfilesPart(of disk: Config) -> Config {
        var result = self
        var renamed: [String: String] = [:]
        for name in disk.networks.keys.sorted() {
            let network = disk.networks[name]!
            if let mine = result.networkName(of: network) {
                renamed[name] = mine
            } else if result.networks[name] == nil {
                result.networks[name] = network
            } else {
                var n = 1
                var added: String
                repeat {
                    added = n == 1 ? "\(name)-disk" : "\(name)-disk-\(n)"
                    n += 1
                } while result.networks[added] != nil || disk.networks[added] != nil
                result.networks[added] = network
                renamed[name] = added
            }
        }
        let diskProfiles = disk.profiles.map { profile -> Profile in
            var profile = profile
            for j in profile.candidates.indices {
                if let name = profile.candidates[j].whenNetwork, let new = renamed[name] {
                    profile.candidates[j].whenNetwork = new
                }
            }
            return profile
        }
        result.profiles = Config.mergeProfiles(mine: profiles, disk: diskProfiles)
        return result
    }
}

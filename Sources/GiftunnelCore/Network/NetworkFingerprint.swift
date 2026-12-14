import Foundation

/// Identity of the current network (ARCHITECTURE §7): the gateway MAC of the default
/// route. Two fingerprints are equal when their MAC is (both not identified included);
/// the interface is for the log only (Ethernet and Wi-Fi on the same box are equal).
struct NetworkFingerprint: Sendable, CustomStringConvertible {
    /// Primary interface; nil when there is no usable network path.
    public var interface: String?
    /// nil when not identified.
    public var gatewayMac: String?

    public init(interface: String?, gatewayMac: String?) {
        self.interface = interface
        self.gatewayMac = gatewayMac
    }

    /// From the primary interface of the network path (nil when unsatisfied) and the
    /// gateway read at the same time.
    public static func make(primaryInterface: String?, gateway: Gateway?) -> NetworkFingerprint {
        guard let primaryInterface else { return NetworkFingerprint(interface: nil, gatewayMac: nil) }
        return NetworkFingerprint(interface: gateway?.interface ?? primaryInterface, gatewayMac: gateway?.mac)
    }

    /// For logs: `en0 gateway 00:00:5e:00:53:01`, `utun4 gateway not identified`, `none`.
    public var description: String {
        guard let interface else { return "none" }
        return "\(interface) gateway \(gatewayMac ?? "not identified")"
    }
}

extension NetworkFingerprint: Equatable {
    public static func == (a: NetworkFingerprint, b: NetworkFingerprint) -> Bool {
        a.gatewayMac == b.gatewayMac
    }
}

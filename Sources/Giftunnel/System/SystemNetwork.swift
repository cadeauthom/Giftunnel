import AppKit
import CoreLocation
import CoreWLAN
import GiftunnelCore
import SystemConfiguration

/// The current network for the core (ARCHITECTURE §7, §14): Wi-Fi name through
/// CoreWLAN, which macOS only gives with Location access; gateway through
/// SystemConfiguration and the ARP table (`SystemGateway`). Used on the main queue.
final class SystemNetwork: NSObject, NetworkProvider, CLLocationManagerDelegate {
    private let location = CLLocationManager()
    /// Location access granted or refused: Settings refreshes its Wi-Fi proposals.
    var onAuthorizationChange: (() -> Void)?

    override init() {
        super.init()
        location.delegate = self
    }

    enum Access { case notAsked, granted, refused }

    var locationAccess: Access {
        switch location.authorizationStatus {
        case .notDetermined: return .notAsked
        case .authorizedAlways: return .granted
        default: return .refused
        }
    }

    /// Asks for Location access once (macOS shows its prompt); only for Wi-Fi names.
    func requestLocationAccess() {
        if location.authorizationStatus == .notDetermined {
            location.requestWhenInUseAuthorization()
        }
    }

    /// macOS never asks again once refused: System Settings › Privacy & Security ›
    /// Location Services is the only way back.
    static func openLocationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        else { return }
        NSWorkspace.shared.open(url)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChange?()
    }

    // MARK: NetworkProvider

    func wifi() -> WiFiReading {
        switch locationAccess {
        case .notAsked: return .unknown("Location access not given yet")
        case .refused: return .unknown("Location access refused")
        case .granted: break
        }
        guard let interface = CWWiFiClient.shared().interface() else { return .unknown("no Wi-Fi interface") }
        guard interface.powerOn() else { return .unknown("Wi-Fi off") }
        guard let ssid = interface.ssidData(), !ssid.isEmpty else { return .unknown("not on a Wi-Fi") }
        return .name(ssid)
    }

    func gateway() -> Gateway? {
        SystemGateway.current()
    }

    // MARK: Settings proposals

    /// Current Wi-Fi name, when readable as UTF-8.
    var currentWiFiName: String? {
        if case .name(let data) = wifi() { return String(data: data, encoding: .utf8) }
        return nil
    }

    /// The current network as Settings and `giftunnel networks` show it.
    func now() -> NetworkNow {
        let gateway = gateway()
        let wifiName = currentWiFiName
        let link = gateway?.mac == nil ? nil : gateway.map { linkName(of: $0.interface) }
        return NetworkNow(reading: CurrentReading(wifi: wifiName, gatewayMac: gateway?.mac), link: link)
    }

    /// `NetworkNow.wifiLink` for the Wi-Fi interface, else the interface's name as System Settings
    /// shows it ("USB 10/100/1000 LAN"…), else its BSD name.
    func linkName(of interface: String) -> String {
        if interface == CWWiFiClient.shared().interface()?.interfaceName { return NetworkNow.wifiLink }
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        if let found = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == interface }),
           let name = SCNetworkInterfaceGetLocalizedDisplayName(found) as String? {
            return name
        }
        return interface
    }

    /// Wi-Fi networks known by macOS (Location access needed), sorted.
    var knownWiFiNames: [String] {
        guard locationAccess == .granted,
              let profiles = CWWiFiClient.shared().interface()?.configuration()?.networkProfiles.array as? [CWNetworkProfile]
        else { return [] }
        return Array(Set(profiles.compactMap { $0.ssidData.flatMap { String(data: $0, encoding: .utf8) } })).sorted()
    }
}

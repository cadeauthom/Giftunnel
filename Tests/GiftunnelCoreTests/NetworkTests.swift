import Darwin
import Foundation
import Testing
@testable import GiftunnelCore

/// Current network for the tests: Wi-Fi name and gateway (ARCHITECTURE §7).
final class FakeNetwork: NetworkProvider {
    var wifiReading: WiFiReading = .unknown("Wi-Fi off")
    var currentGateway: Gateway?

    func wifi() -> WiFiReading { wifiReading }
    func gateway() -> Gateway? { currentGateway }
}

/// Documentation MACs (RFC 7042).
let homeMac = "00:00:5e:00:53:01"
let otherMac = "00:00:5e:00:53:99"
/// The router `home` of most tests.
let homeNetworks: [String: Config.Network] = ["home": .router(homeMac)]

/// Builds an ARP table as `sysctl` returns it: one routing message per entry.
private func arpTable(_ entries: [(ip: String, mac: [UInt8]?)]) -> [UInt8] {
    var table: [UInt8] = []
    for entry in entries {
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        inet_pton(AF_INET, entry.ip, &sin.sin_addr)
        var sdl = sockaddr_dl()
        sdl.sdl_len = UInt8(MemoryLayout<sockaddr_dl>.size)
        sdl.sdl_family = sa_family_t(AF_LINK)
        let name = Array("en0".utf8)
        sdl.sdl_nlen = UInt8(name.count)
        sdl.sdl_alen = UInt8(entry.mac?.count ?? 0)
        withUnsafeMutableBytes(of: &sdl.sdl_data) { data in
            for (i, byte) in (name + (entry.mac ?? [])).enumerated() { data[i] = byte }
        }
        var header = rt_msghdr()
        let length = MemoryLayout<rt_msghdr>.size + MemoryLayout<sockaddr_in>.size + MemoryLayout<sockaddr_dl>.size
        header.rtm_msglen = UInt16(length)
        withUnsafeBytes(of: header) { table += $0 }
        withUnsafeBytes(of: sin) { table += $0 }
        withUnsafeBytes(of: sdl) { table += $0 }
    }
    return table
}

@Suite struct ARPTableTests {
    @Test func macOfTheGateway() {
        let table = arpTable([
            ("203.0.113.7", [0x00, 0x00, 0x5e, 0x00, 0x53, 0x07]),
            ("203.0.113.1", [0x00, 0x00, 0x5E, 0x00, 0x53, 0x01]),
        ])
        #expect(ARPTable.mac(of: "203.0.113.1", in: table) == homeMac)
    }

    @Test func absentOrIncompleteEntry() {
        let table = arpTable([("203.0.113.1", nil)])
        #expect(ARPTable.mac(of: "203.0.113.1", in: table) == nil)    // no MAC yet
        #expect(ARPTable.mac(of: "203.0.113.9", in: table) == nil)    // no entry
        #expect(ARPTable.mac(of: "not an ip", in: table) == nil)
        #expect(ARPTable.mac(of: "203.0.113.1", in: []) == nil)
        #expect(ARPTable.mac(of: "203.0.113.1", in: Array(table.prefix(10))) == nil)  // truncated
    }

    /// The real table can be read (no permission needed); its content depends on the Mac.
    @Test func systemTableIsReadable() {
        _ = ARPTable.read()
    }

    @Test func macFormat() {
        #expect(MACAddress.isValid(homeMac))
        #expect(MACAddress.isValid("00:00:5E:00:53:01"))
        #expect(!MACAddress.isValid("00:00:5e:00:53"))
        #expect(!MACAddress.isValid("00:00:5e:00:53:0g"))
        #expect(!MACAddress.isValid("0:0:5e:0:53:1"))
        #expect(Config.Network(gatewayMac: "00:00:5E:00:53:01").gatewayMac == homeMac)
    }
}

@Suite struct NetworkFingerprintTests {
    private func fp(_ interface: String?, _ mac: String?) -> NetworkFingerprint {
        NetworkFingerprint(interface: interface, gatewayMac: mac)
    }

    @Test func ethernetAndWifiOnTheSameBoxAreEqual() {
        #expect(fp("en0", homeMac) == fp("en7", homeMac))
    }

    @Test func anotherBoxIsAChange() {
        #expect(fp("en0", homeMac) != fp("en0", otherMac))
    }

    @Test func identifiedAndNotIdentifiedDiffer() {
        #expect(fp("en0", homeMac) != fp("utun4", nil))
        #expect(fp("utun4", nil) != fp("en0", homeMac))
    }

    @Test func notIdentifiedTwiceIsNoChange() {
        #expect(fp("utun4", nil) == fp("utun5", nil))
    }

    @Test func madeFromThePathAndTheGateway() {
        let gateway = Gateway(interface: "en0", ip: "203.0.113.1", mac: homeMac)
        #expect(NetworkFingerprint.make(primaryInterface: "en0", gateway: gateway).description
                == "en0 gateway \(homeMac)")
        #expect(NetworkFingerprint.make(primaryInterface: "utun4", gateway: nil).description
                == "utun4 gateway not identified")
        #expect(NetworkFingerprint.make(primaryInterface: nil, gateway: gateway).description == "none")
    }
}

@Suite struct CandidateConditionTests {
    private let network = FakeNetwork()
    private var selector: CandidateSelector { CandidateSelector(network: network) }
    private let networks: [String: Config.Network] = ["home": .router(homeMac), "campus": .wifi("example-wifi")]

    private func reason(_ candidate: Config.Candidate) -> String? {
        selector.skipReason(candidate, networks: networks)
    }

    @Test func noConditionIsAlwaysTried() {
        #expect(reason(.init(host: "x")) == nil)
    }

    @Test func wifiAnyRouterByExactBytes() {
        let candidate = Config.Candidate(host: "gw", whenNetwork: "campus")
        network.currentGateway = Gateway(interface: "en0", ip: "10.0.0.1", mac: otherMac)  // any router
        network.wifiReading = .name(Data("example-wifi".utf8))
        #expect(reason(candidate) == nil)
        network.wifiReading = .name(Data("Example-WiFi".utf8))   // case-sensitive
        #expect(reason(candidate) == "not on network \"campus\" (Wi-Fi)")
        network.wifiReading = .name(Data("example-wifi ".utf8))  // no trimming
        #expect(reason(candidate) == "not on network \"campus\" (Wi-Fi)")
        network.wifiReading = .unknown("Location access refused")
        #expect(reason(candidate) == "Wi-Fi name unknown (Location access refused)")
    }

    @Test func routerByGatewayMacWhateverTheLink() {
        let candidate = Config.Candidate(host: "gw", whenNetwork: "home")
        network.currentGateway = Gateway(interface: "en0", ip: "203.0.113.1", mac: homeMac)
        #expect(reason(candidate) == nil)
        network.currentGateway = Gateway(interface: "en7", ip: "203.0.113.1", mac: homeMac)  // cable, same box
        #expect(reason(candidate) == nil)
        network.currentGateway = Gateway(interface: "en0", ip: "10.0.0.1", mac: otherMac)
        #expect(reason(candidate) == "not on network \"home\" (router)")
        network.currentGateway = Gateway(interface: "utun4", ip: "10.8.0.1", mac: nil)
        #expect(reason(candidate) == "gateway not identified")
        network.currentGateway = nil
        #expect(reason(candidate) == "gateway not identified")
    }

    @Test func unknownNetworkIsSkipped() {
        #expect(reason(.init(host: "x", whenNetwork: "nope")) == "no network named \"nope\"")
    }
}

import Darwin
import Foundation
import SystemConfiguration

/// The Wi-Fi name as macOS gives it (ARCHITECTURE §7).
public enum WiFiReading: Equatable, Sendable {
    /// SSID bytes of the current Wi-Fi.
    case name(Data)
    /// Not available, with the reason for the log (Location access refused, Wi-Fi off…).
    case unknown(String)
}

/// Gateway of the default route (IPv4).
public struct Gateway: Equatable, Sendable {
    /// Primary interface (`en0`, `utun4`).
    public var interface: String
    var ip: String
    /// `xx:xx:xx:xx:xx:xx` lowercase; nil when not identified (no ARP entry, VPN).
    public var mac: String?

    public init(interface: String, ip: String, mac: String?) {
        self.interface = interface
        self.ip = ip
        self.mac = mac
    }
}

/// Current network, read when needed (faked in tests).
public protocol NetworkProvider: AnyObject {
    func wifi() -> WiFiReading
    /// nil when there is no IPv4 default route.
    func gateway() -> Gateway?
}

/// Gateway part of the real provider: SystemConfiguration for the router and primary
/// interface, the ARP table (sysctl) for its MAC. No subprocess.
public enum SystemGateway {
    /// One session for the app's life (a session per read cost 2–3 per network event).
    /// Read on the main queue only (`SystemNetwork`).
    nonisolated(unsafe) private static var session: SCDynamicStore?

    public static func current() -> Gateway? {
        if session == nil { session = SCDynamicStoreCreate(nil, "giftunnel" as CFString, nil, nil) }
        guard let store = session,
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let router = value["Router"] as? String,
              let interface = value["PrimaryInterface"] as? String
        else { return nil }
        return Gateway(interface: interface, ip: router, mac: ARPTable.mac(of: router, in: ARPTable.read()))
    }
}

/// The ARP table (`sysctl` `NET_RT_FLAGS` / `RTF_LLINFO`), and the lookup of an IPv4
/// address in it.
enum ARPTable {
    /// Raw routing messages; empty on error.
    public static func read() -> [UInt8] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return [] }
        return Array(buffer.prefix(size))
    }

    /// MAC of `ip` in `table` (a sequence of `rt_msghdr`, each followed by the
    /// destination `sockaddr_in` and the link-level `sockaddr_dl`), lowercase; nil when
    /// absent or incomplete.
    public static func mac(of ip: String, in table: [UInt8]) -> String? {
        var target = in_addr()
        guard inet_pton(AF_INET, ip, &target) == 1 else { return nil }
        return table.withUnsafeBytes { raw -> String? in
            var offset = 0
            let header = MemoryLayout<rt_msghdr>.size
            while offset + header <= raw.count {
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self).rtm_msglen)
                guard length >= header, offset + length <= raw.count else { return nil }
                defer { offset += length }
                let sinOffset = offset + header
                guard sinOffset + MemoryLayout<sockaddr_in>.size <= offset + length else { continue }
                let sin = raw.loadUnaligned(fromByteOffset: sinOffset, as: sockaddr_in.self)
                guard sin.sin_family == sa_family_t(AF_INET), sin.sin_addr.s_addr == target.s_addr else { continue }
                // Socket addresses are padded to a multiple of 4 bytes.
                let sdlOffset = sinOffset + ((max(Int(sin.sin_len), 1) + 3) & ~3)
                guard sdlOffset + MemoryLayout<sockaddr_dl>.size <= offset + length else { return nil }
                let sdl = raw.loadUnaligned(fromByteOffset: sdlOffset, as: sockaddr_dl.self)
                guard sdl.sdl_family == sa_family_t(AF_LINK), sdl.sdl_alen == 6 else { return nil }
                let data = sdlOffset + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int(sdl.sdl_nlen)
                guard data + 6 <= offset + length else { return nil }
                return (0..<6).map { String(format: "%02x", raw[data + $0]) }.joined(separator: ":")
            }
            return nil
        }
    }
}

/// `xx:xx:xx:xx:xx:xx`, hexadecimal (lowercase once normalised).
enum MACAddress {
    static func isValid(_ mac: String) -> Bool {
        let parts = mac.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 6 && parts.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isHexDigit) }
    }
}

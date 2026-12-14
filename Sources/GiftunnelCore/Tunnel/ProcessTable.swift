import Darwin
import Foundation

/// Processes not launched by this run of the app: leftover tunnels of a previous run
/// (§9) and port owners stopped by Force start (D31).
public protocol ProcessTable: AnyObject {
    /// Executable path followed by the arguments (`argv`) of `pid`; nil if the process
    /// does not exist or cannot be inspected.
    func arguments(of pid: Int32) -> [String]?
    /// Sends SIGTERM; false if the signal could not be sent.
    func terminate(pid: Int32) -> Bool
    /// Sends SIGTERM to the process group of `pid` when `pid` leads it (an ssh started
    /// by the app, with its ProxyCommand), else to `pid` alone.
    func terminateGroup(pid: Int32) -> Bool
}

/// `sysctl(KERN_PROCARGS2)` and `kill(2)`.
public final class SystemProcessTable: ProcessTable {
    public init() {}

    public func arguments(of pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return Self.parseProcArgs(Array(buffer.prefix(size)))
    }

    public func terminate(pid: Int32) -> Bool {
        kill(pid, SIGTERM) == 0
    }

    public func terminateGroup(pid: Int32) -> Bool {
        getpgid(pid) == pid ? kill(-pid, SIGTERM) == 0 : kill(pid, SIGTERM) == 0
    }

    /// `KERN_PROCARGS2` layout: `argc` (Int32), executable path, NUL padding, then
    /// `argc` NUL-terminated arguments (followed by the environment, ignored).
    /// Returns `argv`.
    static func parseProcArgs(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count >= 4 else { return nil }
        let argc = Int(bytes[0..<4].withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0 else { return nil }
        var index = 4
        // Skip the executable path and the padding.
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, index < bytes.count {
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            arguments.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments.count == argc ? arguments : nil
    }
}

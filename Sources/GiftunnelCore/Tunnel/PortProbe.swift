import Darwin
import Foundation

/// Process listening on a port.
public struct PortOwner: Equatable, Sendable, CustomStringConvertible {
    public let pid: Int32
    public let command: String?

    public init(pid: Int32, command: String?) {
        self.pid = pid
        self.command = command
    }

    /// `ssh (pid 4242)`, or `pid 4242` when the command is unknown.
    public var description: String {
        command.map { "\($0) (pid \(pid))" } ?? "pid \(pid)"
    }
}

extension PortOwner {
    /// `ssh (pid 1), python3 (pid 2)`.
    public static func list(_ owners: [PortOwner]) -> String {
        owners.map(\.description).joined(separator: ", ")
    }
}

/// Checks the local SOCKS port: readiness of ssh, and "port already in use".
public protocol PortProbe: AnyObject {
    /// True if something accepts TCP connections on `127.0.0.1:port`.
    func isAcceptingConnections(port: Int) -> Bool
    /// Processes listening on `127.0.0.1:port` (or on every address), looked up off the
    /// caller's thread. `completion` runs on the tunnel logic's serial context with
    /// `nil` when the lookup failed, `[]` when no visible process listens (a process of
    /// another user is not visible).
    func owners(port: Int, completion: @escaping ([PortOwner]?) -> Void)
}

/// TCP connect to `127.0.0.1:port`; owners from `lsof`, run on a background queue.
public final class TCPPortProbe: PortProbe {
    private let runner: CommandRunner
    private let queue: DispatchQueue

    /// - Parameter queue: serial queue receiving the `owners` completions (main in the app).
    public init(runner: CommandRunner = SystemCommandRunner(), queue: DispatchQueue = .main) {
        self.runner = runner
        self.queue = queue
    }

    public func isAcceptingConnections(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(truncatingIfNeeded: port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { return false }
        // With nothing listening, the kernel may pick the target port itself as the
        // ephemeral source port: TCP simultaneous open then "connects" the socket to
        // itself. That is not a listener.
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return !(named == 0 && local.sin_port == address.sin_port)
    }

    public func owners(port: Int, completion: @escaping ([PortOwner]?) -> Void) {
        let runner = self.runner
        let queue = self.queue
        DispatchQueue.global(qos: .userInitiated).async {
            let owners = Self.owners(port: port, runner: runner)
            queue.async { completion(owners) }
        }
    }

    /// Synchronous lookup (blocks up to the runner's timeout).
    static func owners(port: Int, runner: CommandRunner) -> [PortOwner]? {
        guard let result = try? runner.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpcn"])
        else { return nil }
        switch result.status {
        case 0: return parseLsof(result.stdout)
        // lsof exits with 1 when nothing matches.
        case 1 where result.stdout.isEmpty: return []
        default: return nil
        }
    }

    /// `lsof -F pcn` output: per process a `p<pid>` line, a `c<command>` line, then per
    /// socket `f<fd>` and `n<address>:<port>` lines. Keeps the processes with a socket
    /// that receives connections to `127.0.0.1` (bound to it, or to every address `*`),
    /// in order, once each.
    static func parseLsof(_ output: String) -> [PortOwner] {
        var owners: [PortOwner] = []
        var pid: Int32?
        var command: String?
        var matches = false

        func flush() {
            if let pid, matches, !owners.contains(where: { $0.pid == pid }) {
                owners.append(PortOwner(pid: pid, command: command))
            }
        }

        for line in output.split(whereSeparator: \.isNewline) {
            let value = String(line.dropFirst())
            switch line.first {
            case "p":
                flush()
                pid = Int32(value)
                command = nil
                matches = false
            case "c":
                command = value
            case "n":
                if receivesLoopback(value) { matches = true }
            default:
                break
            }
        }
        flush()
        return owners
    }

    /// `127.0.0.1:8080`, `*:8080`, `[::ffff:127.0.0.1]:8080` → true; `[::1]:8080`,
    /// `203.0.113.2:8080` → false.
    static func receivesLoopback(_ address: String) -> Bool {
        guard let colon = address.lastIndex(of: ":") else { return false }
        let host = address[..<colon]
        return host == "127.0.0.1" || host == "*" || host == "[::ffff:127.0.0.1]"
    }
}

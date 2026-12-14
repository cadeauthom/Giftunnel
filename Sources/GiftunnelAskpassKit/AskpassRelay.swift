import Darwin
import Foundation

/// What `giftunnel-askpass` tells the app over its control socket (ARCHITECTURE §5.1):
/// a prompt of ssh, to put in the terminal of the waiting command or in the dialog, or
/// that the dialog was answered (for the log).
public struct AskpassRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Where should this prompt go? The app answers with an `AskpassReply`.
        case ask
        /// The dialog was answered (OK, Yes or No): logged, never the answer.
        case answered
    }

    public var kind: Kind
    /// `GIFTUNNEL_ASKPASS_TOKEN`: names the tunnel.
    public var token: String
    public var mode: AskpassMode
    /// ssh's text, shown in the terminal; never logged.
    public var prompt: String

    public init(kind: Kind, token: String, mode: AskpassMode, prompt: String) {
        self.kind = kind
        self.token = token
        self.mode = mode
        self.prompt = prompt
    }

    /// The request line, as the app decodes it: the `askpass(request:)` case of its
    /// command enum (`{"askpass":{"request":{…}}}`).
    public func line() throws -> Data {
        struct Wrapper: Encodable {
            struct Payload: Encodable { let request: AskpassRequest }
            let askpass: Payload
        }
        return try JSONEncoder().encode(Wrapper(askpass: .init(request: self)))
    }
}

/// The app's answer to an `ask`.
public enum AskpassReply: Equatable, Sendable {
    /// No terminal waits for this tunnel: askpass shows its dialog.
    case dialog
    /// Answered in the terminal: askpass prints it.
    case answer(String)
    /// Cancelled in the terminal (Ctrl-C, closed): askpass abandons the start.
    case cancel

    /// The output lines of the app's response carrying it.
    public var lines: [String] {
        switch self {
        case .dialog: return ["dialog"]
        case .answer(let text): return ["answer", text]
        case .cancel: return ["cancel"]
        }
    }

    public init?(lines: [String]) {
        switch lines.first {
        case "dialog": self = .dialog
        case "answer" where lines.count == 2: self = .answer(lines[1])
        case "cancel": self = .cancel
        default: return nil
        }
    }

    /// Decodes the app's response line (`{"exitCode":…,"output":[…],"errors":[…]}`).
    public init?(responseLine: Data) {
        struct Response: Decodable { let output: [String] }
        guard let response = try? JSONDecoder().decode(Response.self, from: responseLine) else { return nil }
        self.init(lines: response.output)
    }
}

/// The askpass side of the socket: one request line, one answer line.
public enum AskpassRelayClient {
    /// Sends `request` to the app at `socketPath` and returns its reply; `.dialog` when
    /// the app cannot be reached or answers something else. `timeout` 0: wait as long as
    /// the user types.
    public static func send(_ request: AskpassRequest, socketPath: String, timeout: Int = 0) -> AskpassReply {
        guard let fd = connect(socketPath) else { return .dialog }
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        if timeout > 0 {
            var limit = timeval(tv_sec: timeout, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        guard var data = try? request.line() else { return .dialog }
        data.append(0x0A)
        let written = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 { if errno == EINTR { continue }; return false }
                offset += n
            }
            return true
        }
        guard written else { return .dialog }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while answer.count < 1 << 20 {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue }; break }
            if n == 0 { break }
            if let newline = buffer[0..<n].firstIndex(of: 0x0A) {
                answer.append(contentsOf: buffer[0..<newline])
                break
            }
            answer.append(contentsOf: buffer[0..<n])
        }
        return AskpassReply(responseLine: answer) ?? .dialog
    }

    private static func connect(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }
}

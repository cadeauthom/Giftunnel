import Darwin
import Foundation

/// Unix domain socket between the command line and the app (ARCHITECTURE §12, D35):
/// one JSON request line, one JSON answer line, then the connection closes. A start-like
/// command with a terminal may get prompt lines before the answer, and replies to each
/// (`ControlPrompt`, `ControlReply`, §5.1).
public enum ControlSocket {
    public static func defaultPath(homeDirectory: String = NSHomeDirectory()) -> String {
        AppFolders.url(AppFolders.support, "control.sock", homeDirectory: homeDirectory).path
    }

    /// Largest request or answer accepted.
    static let maxMessage = 1 << 20

    enum SocketError: Error, Equatable, CustomStringConvertible {
        case pathTooLong(String)
        case system(String, Int32)
        /// Another app instance answers on this socket.
        case inUse
        case badMessage
        case timeout

        public var description: String {
            switch self {
            case .pathTooLong(let path): return "socket path too long: \(path)"
            case .system(let call, let code): return "\(call): \(String(cString: strerror(code)))"
            case .inUse: return "another Giftunnel app is already running"
            case .badMessage: return "malformed message"
            case .timeout: return "no answer from the app"
            }
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    static func connect(_ path: String) throws -> Int32 {
        var address = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("connect", code)
        }
        return fd
    }

    /// Lines of a socket, keeping what was read past a newline for the next one.
    final class LineReader {
        let fd: Int32
        private var buffer = Data()

        init(_ fd: Int32) { self.fd = fd }

        /// The next line without its newline (the rest at EOF).
        func next() throws -> Data {
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                if let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    return Data(line)
                }
                guard buffer.count < maxMessage else { throw SocketError.badMessage }
                let n = read(fd, &chunk, chunk.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw errno == EAGAIN ? SocketError.timeout : SocketError.system("read", errno)
                }
                if n == 0 {
                    guard !buffer.isEmpty else { throw SocketError.badMessage }
                    defer { buffer = Data() }
                    return buffer
                }
                buffer.append(contentsOf: chunk[0..<n])
            }
        }
    }

    /// Reads up to the first newline (or EOF).
    static func readLine(_ fd: Int32) throws -> Data {
        try LineReader(fd).next()
    }

    static func writeLine(_ fd: Int32, _ data: Data) throws {
        var message = data
        message.append(0x0A)
        try message.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.system("write", errno)
                }
                offset += n
            }
        }
    }

    /// Sends `command` to the app listening on `path` and waits for its answer. Prompts
    /// sent meanwhile go to `prompt` (nil answer: cancel); without it, they are cancelled.
    static func send(_ command: ControlCommand, path: String = defaultPath(),
                     timeout: TimeInterval = 40, prompt: ((ControlPrompt) -> String?)? = nil) throws -> ControlResponse {
        let fd = try connect(path)
        defer { close(fd) }
        var limit = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        try writeLine(fd, try JSONEncoder().encode(command))
        let reader = LineReader(fd)
        while true {
            let line = try reader.next()
            if let asked = try? JSONDecoder().decode(ControlPrompt.Line.self, from: line) {
                let reply = ControlReply(id: asked.prompt.id, answer: prompt?(asked.prompt))
                try writeLine(fd, try JSONEncoder().encode(ControlReply.Line(reply: reply)))
                continue
            }
            do {
                return try JSONDecoder().decode(ControlResponse.self, from: line)
            } catch {
                throw SocketError.badMessage
            }
        }
    }

    /// Whether an app answers on `path` (a connection succeeds).
    static func isListening(path: String = defaultPath()) -> Bool {
        guard let fd = try? connect(path) else { return false }
        close(fd)
        return true
    }
}

/// The app side: accepts connections, decodes one command each, and passes it to
/// `handler` on `queue` with its `ControlConnection`; the handler answers once through
/// it (maybe later: start-like commands wait for the tunnel), and may send prompts first.
public final class ControlServer: @unchecked Sendable {
    public typealias Handler = (ControlCommand, @escaping (ControlResponse) -> Void) -> Void
    public typealias ConnectionHandler = (ControlCommand, ControlConnection) -> Void

    public let path: String
    private let queue: DispatchQueue
    private let handler: ConnectionHandler
    private let io = DispatchQueue(label: "giftunnel.control", attributes: .concurrent)
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?

    public convenience init(path: String = ControlSocket.defaultPath(), queue: DispatchQueue = .main,
                            handler: @escaping Handler) {
        self.init(path: path, queue: queue, connectionHandler: { command, connection in
            handler(command, connection.reply)
        })
    }

    public init(path: String = ControlSocket.defaultPath(), queue: DispatchQueue = .main,
                connectionHandler: @escaping ConnectionHandler) {
        self.path = path
        self.queue = queue
        self.handler = connectionHandler
    }

    deinit {
        stop()
    }

    /// Creates the socket (folder 0700, socket 0600) and starts accepting. A stale socket
    /// file is replaced; a live one (another app instance) is not.
    public func start() throws {
        // A client that goes away before the answer must not kill the app (SIGPIPE on
        // write). Children launched through Foundation get the default handling back.
        signal(SIGPIPE, SIG_IGN)
        let folder = (path as NSString).deletingLastPathComponent
        try PrivateFile.createFolder(URL(fileURLWithPath: folder))
        // Only the owner can reach the socket: its folder is private (no process-wide
        // umask change, other threads create files meanwhile).
        chmod(folder, 0o700)
        if FileManager.default.fileExists(atPath: path) {
            if ControlSocket.isListening(path: path) { throw ControlSocket.SocketError.inUse }
            unlink(path)
        }
        var address = try ControlSocket.address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlSocket.SocketError.system("socket", errno) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            throw ControlSocket.SocketError.system("bind", code)
        }
        chmod(path, 0o600)
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: io)
        source.setEventHandler { [weak self] in self?.accept() }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    public func stop() {
        source?.cancel()
        source = nil
        if listener >= 0 { unlink(path) }
        listener = -1
    }

    private func accept() {
        let client = Darwin.accept(listener, nil, nil)
        guard client >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        io.async { [weak self] in
            guard let self else { close(client); return }
            let reader = ControlSocket.LineReader(client)
            let command: ControlCommand
            do {
                command = try JSONDecoder().decode(ControlCommand.self, from: reader.next())
            } catch {
                Self.answer(client, .failure(ControlExit.usage, "malformed request"))
                return
            }
            let connection = ControlConnection(reader: reader, io: self.io, queue: self.queue)
            self.queue.async { self.handler(command, connection) }
        }
    }

    static func answer(_ fd: Int32, _ response: ControlResponse) {
        if let data = try? JSONEncoder().encode(response) {
            try? ControlSocket.writeLine(fd, data)
        }
        close(fd)
    }
}

/// One command's connection, app side: the final answer (`reply`, once), and prompts to
/// the command before it (`ask`). Used on the server's queue.
public final class ControlConnection: @unchecked Sendable {
    private let reader: ControlSocket.LineReader
    /// Reading (blocking, may run as long as the command waits).
    private let io: DispatchQueue
    /// Writing: one line at a time, in the order of the calls, so a prompt and the final
    /// answer never interleave on the socket.
    private let writer = DispatchQueue(label: "giftunnel.control.write")
    private let queue: DispatchQueue
    private var fd: Int32 { reader.fd }
    private var answered = false
    /// The command went away (end of its connection seen).
    private var gone = false
    private var reading = false
    private var nextID = 0
    private var pending: [Int: (PromptOutcome) -> Void] = [:]
    /// Users of the descriptor: the writer, plus the reader while it runs; closed at 0.
    private let lock = NSLock()
    private var users = 1

    init(reader: ControlSocket.LineReader, io: DispatchQueue, queue: DispatchQueue) {
        self.reader = reader
        self.io = io
        self.queue = queue
    }

    /// The final answer; the connection then closes. Later calls do nothing.
    public func reply(_ response: ControlResponse) {
        guard !answered else { return }
        answered = true
        writer.async {
            if let data = try? JSONEncoder().encode(response) { try? ControlSocket.writeLine(self.fd, data) }
            shutdown(self.fd, SHUT_RDWR)  // wakes the reader
            self.release()
        }
    }

    /// Sends `prompt` to the command; `outcome` runs on the queue with what was typed,
    /// `.cancel` when the command goes away meanwhile, `.unreachable` when it already had.
    public func ask(_ prompt: ControlPrompt, outcome: @escaping (PromptOutcome) -> Void) {
        guard !answered, !gone else { return outcome(.unreachable) }
        nextID += 1
        var sent = prompt
        sent.id = nextID
        pending[nextID] = outcome
        startReading()
        writer.async {
            let written = (try? JSONEncoder().encode(ControlPrompt.Line(prompt: sent)))
                .map { (try? ControlSocket.writeLine(self.fd, $0)) != nil } ?? false
            if !written {
                self.queue.async { self.pending.removeValue(forKey: sent.id)?(.unreachable) }
            }
        }
    }

    private func startReading() {
        guard !reading else { return }
        reading = true
        lock.withLock { users += 1 }
        var noLimit = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &noLimit, socklen_t(MemoryLayout<timeval>.size))
        io.async {
            while let line = try? self.reader.next() {
                guard let reply = try? JSONDecoder().decode(ControlReply.Line.self, from: line).reply else { continue }
                self.queue.async {
                    self.pending.removeValue(forKey: reply.id)?(reply.answer.map(PromptOutcome.answer) ?? .cancel)
                }
            }
            self.queue.async {
                self.gone = true
                let left = self.pending
                self.pending = [:]
                left.keys.sorted().forEach { left[$0]?(.cancel) }
            }
            self.release()
        }
    }

    private func release() {
        let last = lock.withLock { () -> Bool in
            users -= 1
            return users == 0
        }
        if last { close(fd) }
    }
}

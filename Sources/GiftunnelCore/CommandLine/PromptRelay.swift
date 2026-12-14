import Darwin
import Foundation
import GiftunnelAskpassKit

/// A prompt of ssh sent by the app to the waiting command (ARCHITECTURE §5.1, §12):
/// `{"prompt":{…}}` on the control socket, between the command and the final answer.
public struct ControlPrompt: Codable, Equatable, Sendable {
    public var id: Int
    public var profile: String
    public var mode: AskpassMode
    /// ssh's text.
    public var text: String

    public init(id: Int, profile: String, mode: AskpassMode, text: String) {
        self.id = id
        self.profile = profile
        self.mode = mode
        self.text = text
    }

    struct Line: Codable { let prompt: ControlPrompt }
}

/// The command's answer to a `ControlPrompt`: `{"reply":{"id":…,"answer":…}}`; no
/// answer = cancel.
public struct ControlReply: Codable, Equatable, Sendable {
    public var id: Int
    public var answer: String?

    public init(id: Int, answer: String?) {
        self.id = id
        self.answer = answer
    }

    struct Line: Codable { let reply: ControlReply }
}

/// How a prompt sent to a terminal ended.
public enum PromptOutcome: Equatable, Sendable {
    case answer(String)
    /// Ctrl-C, or the command went away while the prompt was shown.
    case cancel
    /// The command was already gone: the prompt never reached it (the dialog takes it).
    case unreachable
}

/// Where the prompts of askpass go (ARCHITECTURE §5.1): the terminal of a start-like
/// command waiting for that tunnel, else the dialog. Logs each prompt with its place,
/// never the answer nor ssh's text. Used on the app's main queue.
public final class PromptRelay {
    public typealias Ask = (ControlPrompt, @escaping (PromptOutcome) -> Void) -> Void

    private struct Terminal {
        let id: Int
        let ask: Ask
    }

    private let logger: LogSink
    private let now: () -> Date
    /// Terminals by profile name: the last command attached wins.
    private var terminals: [String: Terminal] = [:]
    private var nextID = 0
    /// Prompts shown in a terminal and not answered yet, by profile.
    private var pending: [String: Int] = [:]
    /// Last answer typed in a terminal, by profile.
    private var lastAnswer: [String: Date] = [:]

    public init(logger: LogSink, now: @escaping () -> Date = Date.init) {
        self.logger = logger
        self.now = now
    }

    /// A start-like command with a terminal waits for `profile`: its prompts go there
    /// until `detach`.
    public func attach(profile: String, ask: @escaping Ask) -> Int {
        nextID += 1
        terminals[profile] = Terminal(id: nextID, ask: ask)
        return nextID
    }

    public func detach(_ id: Int) {
        terminals = terminals.filter { $0.value.id != id }
    }

    /// The command's wait for `profile` reached its deadline (`wait` seconds after it
    /// began): nil to answer now, else how long to wait more. A prompt shown in the
    /// terminal suspends the deadline; after an answer, the tunnel gets `wait` seconds again.
    public func extraWait(profile: String, wait: TimeInterval) -> TimeInterval? {
        if pending[profile, default: 0] > 0 { return 1 }
        guard let last = lastAnswer[profile] else { return nil }
        let left = last.addingTimeInterval(wait).timeIntervalSince(now())
        return left > 0 ? left : nil
    }

    /// A request of askpass, from the tunnel its token names (nil: unknown, the dialog).
    public func handle(_ request: AskpassRequest, tunnel: (profile: String, port: Int)?,
                       reply: @escaping (AskpassReply) -> Void) {
        guard let tunnel else { return reply(.dialog) }
        let tag = LogTag.profile(name: tunnel.profile, port: tunnel.port)
        let name = request.mode.logName
        switch request.kind {
        case .answered:
            if request.mode != .information { logger.log(.info, tag, "\(name) answered", from: .dial) }
            reply(.dialog)
        case .ask:
            let asked = request.mode == .information ? "information shown" : "\(name) asked"
            guard let terminal = terminals[tunnel.profile] else {
                logger.log(.info, tag, asked, from: .dial)
                return reply(.dialog)
            }
            pending[tunnel.profile, default: 0] += 1
            logger.log(.info, tag, asked, from: .term)
            let prompt = ControlPrompt(id: 0, profile: tunnel.profile, mode: request.mode, text: request.prompt)
            terminal.ask(prompt) { [weak self] outcome in
                guard let self else { return reply(.dialog) }
                self.pending[tunnel.profile, default: 1] -= 1
                switch outcome {
                case .answer(let text):
                    self.lastAnswer[tunnel.profile] = self.now()
                    if request.mode != .information { self.logger.log(.info, tag, "\(name) answered", from: .term) }
                    reply(.answer(text))
                case .cancel:
                    // The cancel itself is logged by the tunnel (askpass's cancel line).
                    reply(.cancel)
                case .unreachable:
                    // The command left before the prompt: the dialog takes it.
                    self.terminals[tunnel.profile] = nil
                    self.logger.log(.info, tag, asked, from: .dial)
                    reply(.dialog)
                }
            }
        }
    }
}

/// Prompts read in the terminal of the command (`/dev/tty`, so pipes still work):
/// `[profile] ` before ssh's text; a password without echo.
public enum TerminalPrompt {
    /// The answer sent for what was typed (nil: end of input), by mode: a password as
    /// typed; yes/no: empty or `n` = `no`, `y` = `yes`, else as typed (a fingerprint);
    /// a confirmation: `y` / `yes` = OK (empty answer), anything else cancels; an
    /// information needs no input.
    static func answer(for mode: AskpassMode, typed: String?) -> String? {
        if mode == .information { return "" }
        guard let typed else { return nil }
        let word = typed.trimmingCharacters(in: .whitespaces).lowercased()
        switch mode {
        case .secret: return typed
        case .yesNo: return word.isEmpty || word == "n" ? "no" : word == "y" ? "yes" : typed.trimmingCharacters(in: .whitespaces)
        case .confirm: return word == "y" || word == "yes" ? "" : nil
        case .information: return ""
        }
    }

    /// What is written before reading.
    static func question(_ prompt: ControlPrompt) -> String {
        let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch prompt.mode {
        case .information: return "[\(prompt.profile)] \(text)\n"
        case .confirm: return "[\(prompt.profile)] \(text) [y/N] "
        case .yesNo, .secret: return "[\(prompt.profile)] \(text) "
        }
    }

    /// The prompt function of the command line: nil without a terminal (stdin is not a
    /// tty, or `/dev/tty` cannot be opened). Returns nil for cancel.
    static func standard() -> ((ControlPrompt) -> String?)? {
        guard isatty(STDIN_FILENO) != 0 else { return nil }
        let fd = open("/dev/tty", O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        return { prompt in ask(prompt, fd: fd) }
    }

    private static func ask(_ prompt: ControlPrompt, fd: Int32) -> String? {
        if prompt.mode == .secret { return answer(for: .secret, typed: readPassword(question(prompt))) }
        write(fd, question(prompt))
        if prompt.mode == .information { return "" }
        return answer(for: prompt.mode, typed: readLine(fd))
    }

    /// Longest password read, in bytes (the rest of the line is dropped).
    static let passwordBufferSize = 1024

    /// A password without echo, by `readpassphrase(3)` on `/dev/tty`: it prints the
    /// question, puts the terminal back and resends the signal on INT, HUP, QUIT, TERM
    /// (the command dies of it, the app sees it gone: the prompt is cancelled) and TSTP,
    /// TTIN, TTOU (after `fg`: echo off again, the question again), and ends the line.
    /// nil if it fails. Ctrl-D gives an empty password (as an empty line).
    private static func readPassword(_ question: String) -> String? {
        var buffer = [CChar](repeating: 0, count: passwordBufferSize)
        defer { _ = memset_s(&buffer, buffer.count, 0, buffer.count) }
        guard readpassphrase(question, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else { return nil }
        return String(cString: buffer)
    }

    private static func write(_ fd: Int32, _ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    /// One line without its newline; nil at end of input.
    private static func readLine(_ fd: Int32) -> String? {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while true {
            let n = read(fd, &byte, 1)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self) }
            if byte == 0x0A { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(byte)
        }
    }
}

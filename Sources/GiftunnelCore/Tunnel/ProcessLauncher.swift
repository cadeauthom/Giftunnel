import Darwin
import Foundation

/// A launched ssh process.
public protocol TunnelProcess: AnyObject {
    var pid: Int32 { get }
    /// SIGTERM.
    func terminate()
    /// SIGKILL.
    func kill()
}

/// Starts ssh. Callbacks are delivered on the tunnel logic's serial context.
public protocol ProcessLauncher: AnyObject {
    /// - Parameters:
    ///   - onStderrLine: each line written by ssh on stderr.
    ///   - onExit: exit code (or signal number for a signal), after the last stderr line.
    func launch(
        _ command: SSHCommand,
        onStderrLine: @escaping (String) -> Void,
        onExit: @escaping (TunnelProcess, Int32) -> Void
    ) throws -> TunnelProcess
}

/// Foundation `Process`: stdin `/dev/null`, stdout discarded, stderr read line by line.
public final class SystemProcessLauncher: ProcessLauncher {
    private let queue: DispatchQueue
    /// Longest wait for stderr EOF once the process exited.
    static let stderrGrace: TimeInterval = 1

    /// - Parameter queue: serial queue receiving the callbacks (main in the app).
    public init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    public func launch(
        _ command: SSHCommand,
        onStderrLine: @escaping (String) -> Void,
        onExit: @escaping (TunnelProcess, Int32) -> Void
    ) throws -> TunnelProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderr = Pipe()
        process.standardError = stderr

        let handle = SystemTunnelProcess(process)
        let queue = self.queue
        // The exit is reported after stderr reached EOF, so ssh's last error line is
        // logged before the exit; but at most `stderrGrace` after the process exited:
        // a descendant (ProxyCommand, askpass) may keep stderr open long after ssh died.
        let splitter = LineSplitter()
        let reporter = ExitReporter()
        let reading = stderr.fileHandleForReading
        let report = {
            guard reporter.claim() else { return }
            reading.readabilityHandler = nil
            let rest = splitter.finish()
            queue.async {
                rest.forEach(onStderrLine)
                onExit(handle, process.terminationStatus)
            }
        }
        reading.readabilityHandler = { file in
            let data = file.availableData
            if data.isEmpty {
                file.readabilityHandler = nil
                if reporter.reachedEOF() { report() }
            } else {
                let lines = splitter.append(data)
                if !lines.isEmpty { queue.async { lines.forEach(onStderrLine) } }
            }
        }
        process.terminationHandler = { _ in
            if reporter.exited() {
                report()
            } else {
                DispatchQueue.global().asyncAfter(deadline: .now() + SystemProcessLauncher.stderrGrace) { report() }
            }
        }

        do {
            try process.run()
        } catch {
            stderr.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        return handle
    }
}

final class SystemTunnelProcess: TunnelProcess {
    private let process: Process

    init(_ process: Process) {
        self.process = process
    }

    var pid: Int32 { process.processIdentifier }

    /// SIGTERM to ssh's process group: ssh, its ProxyCommand and an open askpass dialog.
    /// ssh killed by SIGTERM during authentication does not stop its ProxyCommand.
    func terminate() {
        if process.isRunning { signalGroup(SIGTERM) }
    }

    func kill() {
        if process.isRunning { signalGroup(SIGKILL) }
    }

    /// `Process` starts the child in its own process group; signal the single process
    /// otherwise.
    private func signalGroup(_ signal: Int32) {
        let pid = process.processIdentifier
        if getpgid(pid) == pid {
            Darwin.kill(-pid, signal)
        } else {
            Darwin.kill(pid, signal)
        }
    }
}

/// Exit reporting state of one launched process: report once, when the process exited
/// and stderr reached EOF (or the grace delay elapsed).
final class ExitReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var eof = false
    private var exit = false
    private var done = false

    /// Records EOF; true if the process already exited.
    func reachedEOF() -> Bool { lock.withLock { eof = true; return exit } }
    /// Records the exit; true if stderr already reached EOF.
    func exited() -> Bool { lock.withLock { exit = true; return eof } }
    /// True the first time only.
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// Splits a byte stream into lines (`\n`, `\r\n`), keeping the incomplete tail.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    func append(_ data: Data) -> [String] {
        lock.withLock {
            buffer.append(data)
            var lines: [String] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(Self.text(buffer[buffer.startIndex..<newline]))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
    }

    func finish() -> [String] {
        lock.withLock {
            defer { buffer.removeAll() }
            return buffer.isEmpty ? [] : [Self.text(buffer)]
        }
    }

    private static func text(_ data: Data) -> String {
        var s = String(decoding: data, as: UTF8.self)
        if s.hasSuffix("\r") { s.removeLast() }
        return s
    }
}

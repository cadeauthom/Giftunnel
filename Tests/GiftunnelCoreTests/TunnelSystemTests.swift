import Darwin
import Foundation
import Testing
@testable import GiftunnelCore

/// A TCP listener on 127.0.0.1 with a free port chosen by the system.
private final class Listener {
    let fd: Int32
    let port: Int

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Bool in
                bind(fd, pointer, length) == 0 && listen(fd, 4) == 0 && getsockname(fd, pointer, &length) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRINUSE) }
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    func close() { Darwin.close(fd) }
}


@Suite struct TCPPortProbeTests {
    @Test func detectsListeningPort() async throws {
        let listener = try Listener()
        let probe = TCPPortProbe()
        #expect(probe.isAcceptingConnections(port: listener.port))
        listener.close()
        // A process spawned at that moment by another test briefly holds a copy of every
        // descriptor (until its exec): the socket can outlive close() for a few ms.
        #expect(await waitUntil(timeout: 1) { !probe.isAcceptingConnections(port: listener.port) })
    }

    @Test func ownerOfOwnListener() throws {
        let listener = try Listener()
        defer { listener.close() }
        let owners = TCPPortProbe.owners(port: listener.port, runner: SystemCommandRunner())
        #expect(owners?.map(\.pid) == [getpid()])
    }

    @Test func ownersAreDeliveredOnTheGivenQueue() async throws {
        let listener = try Listener()
        defer { listener.close() }
        let queue = DispatchQueue(label: "test.owners")
        let key = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: key, value: true)
        let (owners, onQueue) = await withCheckedContinuation { continuation in
            TCPPortProbe(queue: queue).owners(port: listener.port) { owners in
                continuation.resume(returning: (owners, DispatchQueue.getSpecific(key: key) == true))
            }
        }
        #expect(owners?.map(\.pid) == [getpid()])
        #expect(onQueue)
    }

    @Test func noOwnerWhenNothingListens() {
        // lsof exits with 1 and prints nothing when no process matches.
        let runner = FakeCommandRunner(CommandResult(status: 1, stdout: "", stderr: ""))
        #expect(TCPPortProbe.owners(port: 8080, runner: runner) == [])
    }

    @Test func lookupFailureIsNil() {
        let failing = FakeCommandRunner(CommandResult(status: 9, stdout: "", stderr: ""))
        #expect(TCPPortProbe.owners(port: 8080, runner: failing) == nil)
    }

    @Test func parseLsof() {
        #expect(TCPPortProbe.parseLsof("p4242\ncssh\nf3\nn127.0.0.1:8080\n") == [PortOwner(pid: 4242, command: "ssh")])
        #expect(PortOwner.list(TCPPortProbe.parseLsof("p4242\ncssh\nf3\nn127.0.0.1:8080\n")) == "ssh (pid 4242)")
        #expect(TCPPortProbe.parseLsof("p7\nf3\nn*:8080\n").map(\.description) == ["pid 7"])
        #expect(TCPPortProbe.parseLsof("") == [])
        #expect(TCPPortProbe.parseLsof("pxx\nf3\nn127.0.0.1:8080\n") == [])
    }

    /// Only the listeners reached by a connection to 127.0.0.1 are owners (D31).
    @Test func parseLsofKeepsLoopbackListenersOnly() {
        let output = """
        p1
        cweb
        f5
        n203.0.113.2:8080
        p2
        cssh
        f3
        n127.0.0.1:8080
        f4
        n[::1]:8080
        p3
        cv6only
        f3
        n[::1]:8080
        p4
        cserver
        f6
        n*:8080
        p5
        cmapped
        f6
        n[::ffff:127.0.0.1]:8080
        """
        #expect(TCPPortProbe.parseLsof(output).map(\.pid) == [2, 4, 5])
    }
}

@Suite struct LineSplitterTests {
    @Test func splitsAcrossChunks() {
        let splitter = LineSplitter()
        #expect(splitter.append(Data("first li".utf8)) == [])
        #expect(splitter.append(Data("ne\r\nsecond\nthi".utf8)) == ["first line", "second"])
        #expect(splitter.finish() == ["thi"])
        #expect(splitter.finish() == [])
    }

    @Test func emptyLinesAreKept() {
        #expect(LineSplitter().append(Data("a\n\nb\n".utf8)) == ["a", "", "b"])
    }
}

/// Collects launcher callbacks delivered on a private queue.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []
    private var _exit: Int32?
    func add(_ line: String) { lock.withLock { _lines.append(line) } }
    func exited(_ code: Int32) { lock.withLock { _exit = code } }
    var lines: [String] { lock.withLock { _lines } }
    var exit: Int32? { lock.withLock { _exit } }
    /// Lines received before the exit callback.
    private var _linesAtExit: [String]?
    func markExit(_ code: Int32) { lock.withLock { _exit = code; _linesAtExit = _lines } }
    var linesAtExit: [String]? { lock.withLock { _linesAtExit } }
}

@Suite struct SystemProcessLauncherTests {
    private func command(_ script: String) -> SSHCommand {
        SSHCommand(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/bin:/usr/bin", "X": "42"])
    }

    @Test func stderrLinesThenExitCode() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        _ = try launcher.launch(
            command("echo ignored; echo \"one $X\" >&2; printf 'two\\nlast' >&2; exit 7"),
            onStderrLine: { got.add($0) },
            onExit: { _, code in got.markExit(code) }
        )
        #expect(await waitUntil { got.exit != nil })
        #expect(got.exit == 7)
        #expect(got.linesAtExit == ["one 42", "two", "last"])
    }

    /// The app keeps no write end of the stderr pipe: EOF comes when ssh exits, so the
    /// exit is reported at once, not after `stderrGrace`.
    @Test func exitIsReportedWithoutTheGrace() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        let start = Date()
        _ = try launcher.launch(command("exit 0"), onStderrLine: { got.add($0) },
                                onExit: { _, code in got.markExit(code) })
        #expect(await waitUntil { got.exit != nil })
        #expect(Date().timeIntervalSince(start) < SystemProcessLauncher.stderrGrace * 0.8)
    }

    @Test func terminateSendsSigterm() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        let script = "trap 'echo got-term >&2; exit 143' TERM; while :; do sleep 0.05; done"
        let process = try launcher.launch(
            command(script),
            onStderrLine: { got.add($0) },
            onExit: { _, code in got.markExit(code) }
        )
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(process.pid > 0)
        // argv as recorded in state.json (§9): executable path, then the arguments.
        #expect(SystemProcessTable().arguments(of: process.pid) == ["/bin/sh", "-c", script])
        process.terminate()
        #expect(await waitUntil { got.exit != nil })
        #expect(got.exit == 143)
        // sh may also report its interrupted `sleep` ("Terminated: 15").
        #expect(got.linesAtExit?.last == "got-term")
    }

    @Test func killSendsSigkill() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        let process = try launcher.launch(
            command("trap '' TERM; while :; do sleep 0.05; done"),
            onStderrLine: { got.add($0) },
            onExit: { _, code in got.markExit(code) }
        )
        try await Task.sleep(nanoseconds: 300_000_000)
        process.terminate()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(got.exit == nil)
        process.kill()
        #expect(await waitUntil { got.exit != nil })
        #expect(got.exit == SIGKILL)
    }

    @Test func missingExecutableThrows() {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        #expect(throws: (any Error).self) {
            _ = try launcher.launch(
                SSHCommand(executable: "/nonexistent/ssh", arguments: [], environment: [:]),
                onStderrLine: { _ in }, onExit: { _, _ in }
            )
        }
    }
}

@Suite struct DispatchSchedulerTests {
    @Test func runsAfterDelayAndCancels() async {
        let scheduler = DispatchScheduler(queue: DispatchQueue(label: "test"))
        let ran = Counter()
        let cancelled = Counter()
        scheduler.schedule(after: 0.05) { ran.increment() }
        scheduler.schedule(after: 0.05) { cancelled.increment() }.cancel()
        #expect(await waitUntil { ran.value == 1 })
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(cancelled.value == 0)
    }
}

@Suite struct ProcessGroupTests {
    private func command(_ script: String) -> SSHCommand {
        SSHCommand(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/bin:/usr/bin"])
    }

    /// Like ssh with a ProxyCommand: a child keeps stderr open after the parent died.
    @Test func exitIsReportedEvenIfADescendantHoldsStderr() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        _ = try launcher.launch(
            command("sleep 5 & echo child $! >&2; exit 3"),
            onStderrLine: { got.add($0) },
            onExit: { _, code in got.markExit(code) }
        )
        let start = Date()
        #expect(await waitUntil(timeout: 3) { got.exit != nil })
        #expect(got.exit == 3)
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(got.linesAtExit?.first?.hasPrefix("child ") == true)
        if let pid = got.lines.first.flatMap({ Int32($0.dropFirst(6)) }) { kill(pid, SIGKILL) }
    }

    @Test func terminateStopsTheWholeGroup() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        let process = try launcher.launch(
            command("sleep 30 & echo child $! >&2; wait"),
            onStderrLine: { got.add($0) },
            onExit: { _, code in got.markExit(code) }
        )
        #expect(await waitUntil { !got.lines.isEmpty })
        let child = try #require(got.lines.first.flatMap { Int32($0.dropFirst(6)) })
        #expect(getpgid(process.pid) == process.pid)
        #expect(getpgid(child) == process.pid)
        process.terminate()
        #expect(await waitUntil { got.exit != nil })
        #expect(await waitUntil { kill(child, 0) != 0 })
    }

    /// Leftover of a previous run (§9): its ProxyCommand goes with it.
    @Test func terminateGroupStopsALeftoverAndItsChild() async throws {
        let launcher = SystemProcessLauncher(queue: DispatchQueue(label: "test"))
        let got = Collected()
        let process = try launcher.launch(
            command("sleep 30 & echo child $! >&2; wait"),
            onStderrLine: { got.add($0) },
            onExit: { _, code in got.markExit(code) }
        )
        #expect(await waitUntil { !got.lines.isEmpty })
        let child = try #require(got.lines.first.flatMap { Int32($0.dropFirst(6)) })
        #expect(SystemProcessTable().terminateGroup(pid: process.pid))
        #expect(await waitUntil { got.exit != nil })
        #expect(await waitUntil { kill(child, 0) != 0 })
    }
}

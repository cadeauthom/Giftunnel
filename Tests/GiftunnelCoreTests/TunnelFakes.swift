import Foundation
@testable import GiftunnelCore

/// Manual clock: actions run when `advance` moves time past their deadline.
final class FakeScheduler: Scheduler {
    private final class Item: Cancellable {
        let due: Date
        let order: Int
        let action: () -> Void
        var cancelled = false
        init(due: Date, order: Int, action: @escaping () -> Void) {
            self.due = due
            self.order = order
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    private(set) var now: Date
    private var items: [Item] = []
    private var counter = 0

    init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = now
    }

    @discardableResult
    func schedule(after seconds: TimeInterval, _ action: @escaping () -> Void) -> Cancellable {
        counter += 1
        let item = Item(due: now.addingTimeInterval(seconds), order: counter, action: action)
        items.append(item)
        return item
    }

    var pendingCount: Int {
        items.filter { !$0.cancelled }.count
    }

    /// Moves time forward, running due actions in time order (including actions
    /// scheduled by those actions, if due within the interval).
    func advance(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = items
            .filter({ !$0.cancelled && $0.due <= end })
            .min(by: { ($0.due, $0.order) < ($1.due, $1.order) }) {
            items.removeAll { $0 === next }
            now = max(now, next.due)
            next.action()
        }
        items.removeAll { $0.cancelled }
        now = end
    }
}

final class FakeProcess: TunnelProcess {
    let pid: Int32
    let command: SSHCommand
    var onExit: ((TunnelProcess, Int32) -> Void)?
    var onStderrLine: ((String) -> Void)?
    private(set) var terminated = false
    private(set) var killed = false
    private(set) var exited = false
    /// Exit right away when SIGTERM is received (like a well-behaved ssh).
    var exitsOnTerminate = true
    /// Survives even SIGKILL (process stuck in the kernel).
    var exitsOnKill = true

    init(pid: Int32, command: SSHCommand) {
        self.pid = pid
        self.command = command
    }

    var host: String { command.arguments.last ?? "" }

    func terminate() {
        terminated = true
        if exitsOnTerminate { exit(143) }
    }

    func kill() {
        killed = true
        if exitsOnKill { exit(137) }
    }

    func exit(_ code: Int32) {
        guard !exited else { return }
        exited = true
        onExit?(self, code)
    }

    func stderr(_ line: String) {
        onStderrLine?(line)
    }
}

/// Records launches. Launches of hosts in `unlaunchable` throw.
final class FakeLauncher: ProcessLauncher {
    private(set) var launched: [FakeProcess] = []
    var unlaunchable: Set<String> = []
    private var nextPid: Int32 = 1000

    struct LaunchError: Error, LocalizedError {
        var errorDescription: String? { "launch refused" }
    }

    func launch(
        _ command: SSHCommand,
        onStderrLine: @escaping (String) -> Void,
        onExit: @escaping (TunnelProcess, Int32) -> Void
    ) throws -> TunnelProcess {
        if unlaunchable.contains(command.arguments.last ?? "") { throw LaunchError() }
        nextPid += 1
        let process = FakeProcess(pid: nextPid, command: command)
        process.onExit = onExit
        process.onStderrLine = onStderrLine
        launched.append(process)
        return process
    }

    var hosts: [String] { launched.map(\.host) }
    var last: FakeProcess? { launched.last }
    var alive: [FakeProcess] { launched.filter { !$0.exited } }
}

final class FakeProbe: PortProbe {
    var listening: Set<Int> = []
    /// Owners per port; a port missing here means the lookup fails (`nil`).
    var owners: [Int: [PortOwner]] = [:]
    private(set) var checks = 0
    /// Holds the owner lookups until `answerLookups()` (default: answered at once).
    var deferLookups = false
    private var pending: [() -> Void] = []

    func isAcceptingConnections(port: Int) -> Bool {
        checks += 1
        return listening.contains(port)
    }

    func owners(port: Int, completion: @escaping ([PortOwner]?) -> Void) {
        if deferLookups {
            pending.append { [unowned self] in completion(self.owners[port]) }
        } else {
            completion(owners[port])
        }
    }

    var pendingLookups: Int { pending.count }

    func answerLookups() {
        let calls = pending
        pending = []
        calls.forEach { $0() }
    }
}

final class RecordingLogger: LogSink {
    struct Entry: Equatable {
        let level: LogLevel
        let tag: LogTag
        let message: String
        var source: LogSource? = nil
    }

    private(set) var entries: [Entry] = []

    func log(_ level: LogLevel, _ tag: LogTag, _ message: String, from source: LogSource?) {
        entries.append(Entry(level: level, tag: tag, message: message, source: source))
    }

    var messages: [String] { entries.map(\.message) }

    func contains(_ fragment: String) -> Bool {
        messages.contains { $0.contains(fragment) }
    }
}

/// Processes of the system, as seen by `ProcessTable`. A SIGTERM to a pid in
/// `portsByPid` frees that port in `probe` (like a well-behaved listener).
final class FakeProcessTable: ProcessTable {
    var argumentsByPid: [Int32: [String]] = [:]
    var portsByPid: [Int32: Int] = [:]
    weak var probe: FakeProbe?
    /// Pids that ignore SIGTERM.
    var stubborn: Set<Int32> = []
    private(set) var terminated: [Int32] = []
    /// Pids whose process group got SIGTERM.
    private(set) var terminatedGroups: [Int32] = []

    func arguments(of pid: Int32) -> [String]? { argumentsByPid[pid] }

    func terminateGroup(pid: Int32) -> Bool {
        terminatedGroups.append(pid)
        argumentsByPid[pid] = nil
        return true
    }

    func terminate(pid: Int32) -> Bool {
        terminated.append(pid)
        guard !stubborn.contains(pid) else { return true }
        argumentsByPid[pid] = nil
        if let port = portsByPid.removeValue(forKey: pid) {
            probe?.owners[port]?.removeAll { $0.pid == pid }
            if probe?.owners[port]?.isEmpty ?? true {
                probe?.listening.remove(port)
                probe?.owners[port] = nil
            }
        }
        return true
    }
}

/// Records what the supervisor reports, keeping the alive pids.
/// Gives `/ssh/<name>`; `failing` makes it throw.
final class FakeSSHConfigs: SSHConfigProvider {
    var failing = false

    func path(configFile: String?, defaults: Config.Defaults) throws -> String {
        if failing { throw SSHConfigFileError(description: "cannot read the config file \(configFile ?? "")") }
        return "/ssh/" + SSHConfigFile.name(configFile: configFile, homeDirectory: "/Users/test")
    }
}

final class FakeRecorder: TunnelRecorder {
    private(set) var alive: [TunnelRecord] = []

    func didLaunch(_ record: TunnelRecord) { alive.append(record) }
    func didExit(pid: Int32) { alive.removeAll { $0.pid == pid } }
}

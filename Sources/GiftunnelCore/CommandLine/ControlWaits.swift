import Foundation

/// Command line commands waiting for tunnel states (`start`, `restart`, `force-start`
/// without `--no-wait`, `wait`, `auto on --wait`). Nothing polls: the app calls `update`
/// when the profile lines change and `expire` at each wait's deadline.
public final class ControlWaits {
    public enum Goal: Equatable, Sendable {
        /// A start-like command: until the tunnel runs (exit 0), stops or fails (exit 1),
        /// at most `startWait` seconds.
        case outcome(String)
        /// `wait`: until the tunnel runs (exit 0), whatever its state meanwhile (someone
        /// else may start it); at the deadline, the exit code of its state, as `status`.
        case running(String, timeout: Int)
        /// `auto on --wait`: until none is connecting; exit 0 when all run.
        case outcomes([String])
    }

    private struct Waiter {
        let goal: Goal
        let reply: (ControlResponse) -> Void
    }

    /// Longest wait of a start-like command for the outcome.
    let startWait: Int
    private var waiters: [Int: Waiter] = [:]
    private var nextID = 0

    public init(startWait: Int = 30) {
        self.startWait = startWait
    }

    public var isEmpty: Bool { waiters.isEmpty }

    /// Seconds until the deadline of `goal`.
    public func seconds(of goal: Goal) -> Int {
        if case .running(_, let timeout) = goal { return timeout }
        return startWait
    }

    /// Answers at once when `rows` already decide; else keeps the wait and returns its
    /// id, to pass to `expire` after `seconds(of:)`.
    public func add(_ goal: Goal, rows: [MenuProfileRow], reply: @escaping (ControlResponse) -> Void) -> Int? {
        if let response = Self.verdict(goal, rows: rows, timedOut: false, startWait: startWait) {
            reply(response)
            return nil
        }
        nextID += 1
        waiters[nextID] = Waiter(goal: goal, reply: reply)
        return nextID
    }

    /// The profile lines changed: answers the waits they decide.
    public func update(rows: [MenuProfileRow]) {
        for (id, waiter) in waiters.sorted(by: { $0.key < $1.key }) {
            if let response = Self.verdict(waiter.goal, rows: rows, timedOut: false, startWait: startWait) {
                waiters[id] = nil
                waiter.reply(response)
            }
        }
    }

    /// The deadline of wait `id` passed: answers it (nothing if already answered).
    public func expire(_ id: Int, rows: [MenuProfileRow]) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.reply(Self.verdict(waiter.goal, rows: rows, timedOut: true, startWait: startWait)
                     ?? ControlResponse(exitCode: ControlExit.failed))
    }

    /// The answer for `goal` given `rows`, nil while it must wait. `timedOut`: always an answer.
    static func verdict(_ goal: Goal, rows: [MenuProfileRow], timedOut: Bool, startWait: Int) -> ControlResponse? {
        switch goal {
        case .outcome(let name):
            let row = rows.first { $0.profileName == name }
            let line = row.map { ControlOutput.lines([$0]) } ?? []
            switch row?.state {
            case .running:
                return ControlResponse(output: line)
            case .failed, .cut, .stopped, nil:
                return ControlResponse(exitCode: ControlExit.failed, output: line)
            case .starting, .reconnecting:
                return timedOut ? ControlResponse(exitCode: ControlExit.failed, output: line,
                                                  errors: ["still connecting after \(startWait) s"]) : nil
            }

        case .running(let name, let timeout):
            guard let row = rows.first(where: { $0.profileName == name }) else {
                return .unknownProfile(name)
            }
            if case .running = row.state { return ControlResponse(output: ControlOutput.lines([row])) }
            return timedOut ? ControlResponse(exitCode: ControlExit.status(of: row.state), output: ControlOutput.lines([row]),
                                              errors: ["not running after \(timeout) s"]) : nil

        case .outcomes(let names):
            let found = rows.filter { names.contains($0.profileName) }
            let pending = found.contains {
                switch $0.state {
                case .starting, .reconnecting: return true
                default: return false
                }
            }
            if pending && !timedOut { return nil }
            let allRunning = found.count == names.count && found.allSatisfy {
                if case .running = $0.state { return true }
                return false
            }
            return ControlResponse(exitCode: allRunning ? ControlExit.ok : ControlExit.failed,
                                   output: ControlOutput.lines(found),
                                   errors: pending ? ["still connecting after \(startWait) s"] : [])
        }
    }
}

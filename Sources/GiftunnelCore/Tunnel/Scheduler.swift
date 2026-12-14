import Foundation

public protocol Cancellable: AnyObject {
    func cancel()
}

/// Time source and delayed actions for the tunnel logic. Every action runs on the
/// same serial context as the callers (the main queue in the app), so the state
/// machine needs no locking. Faked in tests to control time.
public protocol Scheduler: AnyObject {
    var now: Date { get }
    @discardableResult
    func schedule(after seconds: TimeInterval, _ action: @escaping () -> Void) -> Cancellable
}

/// `DispatchQueue.asyncAfter` on a serial queue.
public final class DispatchScheduler: Scheduler {
    public let queue: DispatchQueue

    public init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    public var now: Date { Date() }

    @discardableResult
    public func schedule(after seconds: TimeInterval, _ action: @escaping () -> Void) -> Cancellable {
        let item = DispatchWorkItem(block: action)
        queue.asyncAfter(deadline: .now() + max(seconds, 0), execute: item)
        return DispatchCancellable(item)
    }

    private final class DispatchCancellable: Cancellable {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }
}

/// Destination of log lines (`EventLog` in the app, a recorder in tests).
public protocol LogSink: AnyObject {
    /// `source`: who or what the line comes from (§10); nil for a consequence of the line
    /// above or a note of the app.
    func log(_ level: LogLevel, _ tag: LogTag, _ message: String, from source: LogSource?)
}

extension LogSink {
    /// A line without a source.
    func log(_ level: LogLevel, _ tag: LogTag, _ message: String) {
        log(level, tag, message, from: nil)
    }
}

extension EventLog: LogSink {}

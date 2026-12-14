import Foundation

public enum LogLevel: String, Sendable, CaseIterable {
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
    /// A line read from ssh's stderr.
    case ssh = "SSH"

    /// Level name padded to the width of the longest one.
    var padded: String {
        rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)
    }
}

/// Who or what a log line comes from (ARCHITECTURE §10): written between the level and
/// the tag, `(menu)`; a line without a source (a consequence of the line above, or a
/// note of the app) has spaces there, so the tags stay aligned.
public enum LogSource: String, Equatable, Sendable, CaseIterable {
    /// The menu bar menu.
    case menu
    /// The `giftunnel` command (and a prompt answered in its terminal).
    case term
    /// The global start/stop all shortcut (D36).
    case keys
    /// The Settings window.
    case wind
    /// The askpass dialog.
    case dial
    /// What the app does on its own: start at launch, retry, relaunch, cut.
    case auto
    /// A system event observed: sleep and wake, network, lock, user switch, a file changed.
    case syst

    /// `(menu)`, or as many spaces for no source.
    static func column(_ source: LogSource?) -> String {
        source.map { "(\($0.rawValue))" } ?? "      "
    }
}

/// What a log line is about: a profile on its port, or the app/system.
public enum LogTag: Equatable, Sendable {
    case system
    case profile(name: String, port: Int)

    var text: String {
        switch self {
        case .system: return "[system]"
        case .profile(let name, let port): return "[\(name):\(port)]"
        }
    }
}

/// Appends log lines to `giftunnel.log` in `directory`, rotating to
/// `giftunnel.log.1` when the file reaches `maxLines` lines (`LogRotation`). Thread-safe.
public final class EventLog: @unchecked Sendable {
    public static func defaultDirectory(homeDirectory: String = NSHomeDirectory()) -> URL {
        AppFolders.url(AppFolders.logs, homeDirectory: homeDirectory)
    }

    /// Result of `move(to:)`.
    public enum MoveOutcome: Equatable, Sendable {
        /// Same folder: nothing done.
        case unchanged
        /// `giftunnel.log` and `giftunnel.log.1` moved to the new folder.
        case moved
        /// Logging goes on in the new folder; the old files stay where they were.
        case keptOldFiles(String)
        /// The new folder cannot be used: logging stays in the old one.
        case failed(String)
    }

    private var _directory: URL
    private let now: () -> Date
    private let timestampFormatter: DateFormatter
    private let lock = NSLock()
    private var maxLines: Int
    /// Lines in the current file.
    private var lineCount: Int
    private var handle: FileHandle?

    public init(
        directory: URL = EventLog.defaultDirectory(),
        maxLines: Int,
        timeZone: TimeZone = .current,
        now: @escaping () -> Date = Date.init
    ) {
        _directory = directory
        self.maxLines = maxLines
        self.now = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        timestampFormatter = Self.makeFormatter("yyyy-MM-dd'T'HH:mm:ss.SSSxxxxx", calendar: calendar)
        lineCount = LogRotation.lineCount(of: directory.appendingPathComponent(LogRotation.currentName))
    }

    deinit {
        try? handle?.close()
    }

    /// Folder of the log files.
    public var directory: URL {
        lock.withLock { _directory }
    }

    public var currentFile: URL {
        directory.appendingPathComponent(LogRotation.currentName)
    }

    /// Why `folder` cannot hold the log files, or `nil` if it can. Nothing is created:
    /// a missing folder is fine when its nearest existing parent is a writable folder.
    /// A symbolic link named like a log file is refused (another user could point it at
    /// one of this user's files in a shared folder).
    static func folderProblem(_ folder: URL) -> String? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return "\(folder.path) is not a folder" }
            guard fm.isWritableFile(atPath: folder.path) else { return "\(folder.path) is not writable" }
            for name in [LogRotation.currentName, LogRotation.previousName] {
                let path = folder.appendingPathComponent(name).path
                if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                    return "\(path) is a symbolic link"
                }
            }
            return nil
        }
        var parent = folder.deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path, isDirectory: &isDirectory), parent.path != "/" {
            parent = parent.deletingLastPathComponent()
        }
        guard isDirectory.boolValue, fm.isWritableFile(atPath: parent.path) else {
            return "\(folder.path) cannot be created (\(parent.path) is not writable)"
        }
        return nil
    }

    /// Logs into `newDirectory` from now on, taking `giftunnel.log` and `giftunnel.log.1`
    /// along. Old files are never deleted: if the new folder already holds log files,
    /// or a move fails, they stay in the old folder.
    @discardableResult
    public func move(to newDirectory: URL) -> MoveOutcome {
        lock.withLock {
            let old = _directory
            guard newDirectory.standardizedFileURL.path != old.standardizedFileURL.path else { return .unchanged }
            let fm = FileManager.default
            if let problem = Self.folderProblem(newDirectory) { return .failed(problem) }
            do {
                try Self.createFolder(newDirectory)
            } catch {
                return .failed("cannot create \(newDirectory.path): \(error.localizedDescription)")
            }
            closeHandle()
            let names = [LogRotation.currentName, LogRotation.previousName]
            let existing = names.filter { fm.fileExists(atPath: old.appendingPathComponent($0).path) }
            var outcome = MoveOutcome.moved
            if names.contains(where: { fm.fileExists(atPath: newDirectory.appendingPathComponent($0).path) }) {
                outcome = .keptOldFiles("the new folder already holds log files")
            } else {
                for name in existing {
                    do {
                        try fm.moveItem(at: old.appendingPathComponent(name), to: newDirectory.appendingPathComponent(name))
                    } catch {
                        outcome = .keptOldFiles("cannot move \(name): \(error.localizedDescription)")
                        break
                    }
                }
            }
            _directory = newDirectory
            lineCount = LogRotation.lineCount(of: newDirectory.appendingPathComponent(LogRotation.currentName))
            return outcome
        }
    }

    public func info(_ tag: LogTag, _ message: String, from source: LogSource? = nil) {
        log(.info, tag, message, from: source)
    }
    public func warn(_ tag: LogTag, _ message: String, from source: LogSource? = nil) {
        log(.warn, tag, message, from: source)
    }
    public func error(_ tag: LogTag, _ message: String, from source: LogSource? = nil) {
        log(.error, tag, message, from: source)
    }

    public func log(_ level: LogLevel, _ tag: LogTag, _ message: String, from source: LogSource?) {
        lock.withLock {
            let line = Self.format(date: now(), level: level, source: source, tag: tag, message: message,
                                   formatter: timestampFormatter)
            if lineCount >= maxLines {
                closeHandle()
                LogRotation.rotate(directory: _directory, maxLines: maxLines)
                lineCount = 0
            }
            append(line + "\n")
            lineCount += 1
        }
    }

    /// New limit (from the config); a current file already over it rotates at the next line.
    public func updateLimit(maxLines: Int) {
        lock.withLock { self.maxLines = maxLines }
    }

    /// `2026-11-17T18:14:03.512+01:00 INFO  (term) [frontdoor:8080] message`.
    /// Line breaks in `message` are replaced by spaces: one event = one line.
    static func format(date: Date, level: LogLevel, source: LogSource?, tag: LogTag, message: String,
                       formatter: DateFormatter) -> String {
        let flat = message
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return "\(formatter.string(from: date)) \(level.padded) \(LogSource.column(source)) \(tag.text) \(flat)"
    }

    static func makeFormatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    // MARK: Private (lock held)

    private func append(_ text: String) {
        if handle == nil {
            try? Self.createFolder(_directory)
            handle = Self.openForAppending(_directory.appendingPathComponent(LogRotation.currentName))
        }
        try? handle?.write(contentsOf: Data(text.utf8))
    }

    /// Creates a missing folder (and missing parents) for the owner only.
    /// The default log folder for its owner only (0700): older versions made it 0755.
    /// A folder chosen in `logs.directory` is left as it is (it may be shared).
    /// Returns true when it was tightened.
    @discardableResult
    public static func tightenDefaultFolder(homeDirectory: String = NSHomeDirectory()) -> Bool {
        PrivateFile.restrict(defaultDirectory(homeDirectory: homeDirectory).path)
    }

    static func createFolder(_ folder: URL) throws {
        try PrivateFile.createFolder(folder)
    }

    /// Opens (or creates) a log file for appending, readable by its owner only. A
    /// symbolic link is never followed: the file is not opened and lines are dropped.
    static func openForAppending(_ file: URL) -> FileHandle? {
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        fchmod(fd, 0o600)  // files written by older versions were 0644
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func closeHandle() {
        try? handle?.close()
        handle = nil
    }
}

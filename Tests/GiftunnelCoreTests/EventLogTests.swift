import Foundation
import Testing
@testable import GiftunnelCore

/// A settable clock shared with the code under test.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ date: Date) { _now = date }
    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

private let paris = TimeZone(identifier: "Europe/Paris")!

/// 2026-11-17 18:14:03.512 in Paris (UTC+1).
private func parisDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0, _ s: Int = 0, ms: Int = 0) -> Date {
    var c = DateComponents()
    (c.year, c.month, c.day, c.hour, c.minute, c.second) = (y, mo, d, h, mi, s)
    c.nanosecond = ms * 1_000_000
    c.timeZone = paris
    return Calendar(identifier: .gregorian).date(from: c)!
}

private func lines(_ url: URL) -> [String] {
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
}

private func logFiles(_ dir: TempDir) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.url.path)) ?? []).sorted()
}

private func writeLog(_ dir: TempDir, _ name: String, lines count: Int, prefix: String = "old") throws {
    let text = (0..<count).map { "\(prefix) \($0)\n" }.joined()
    try Data(text.utf8).write(to: dir.file(name))
}

@Suite struct EventLogFormatTests {
    private let formatter: DateFormatter = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return EventLog.makeFormatter("yyyy-MM-dd'T'HH:mm:ss.SSSxxxxx", calendar: calendar)
    }()

    private func line(_ level: LogLevel, _ tag: LogTag, _ message: String, from source: LogSource? = nil) -> String {
        EventLog.format(date: parisDate(2026, 11, 17, 18, 14, 3, ms: 512), level: level, source: source, tag: tag,
                        message: message, formatter: formatter)
    }

    @Test func eachLevelWithProfileTag() {
        let tag = LogTag.profile(name: "frontdoor", port: 8080)
        #expect(line(.info, tag, "starting ssh to frontdoor (pid 4242)")
            == "2026-11-17T18:14:03.512+01:00 INFO         [frontdoor:8080] starting ssh to frontdoor (pid 4242)")
        #expect(line(.warn, tag, "ssh exited (code 255)")
            == "2026-11-17T18:14:03.512+01:00 WARN         [frontdoor:8080] ssh exited (code 255)")
        #expect(line(.error, tag, "all candidates failed")
            == "2026-11-17T18:14:03.512+01:00 ERROR        [frontdoor:8080] all candidates failed")
        #expect(line(.ssh, tag, "Timeout, server frontdoor not responding.")
            == "2026-11-17T18:14:03.512+01:00 SSH          [frontdoor:8080] Timeout, server frontdoor not responding.")
    }

    /// The source column (§10): 6 characters, spaces without a source.
    @Test func sourceColumn() {
        let tag = LogTag.profile(name: "frontdoor", port: 8080)
        #expect(line(.info, tag, "start requested", from: .term)
            == "2026-11-17T18:14:03.512+01:00 INFO  (term) [frontdoor:8080] start requested")
        #expect(line(.info, .system, "did wake after 42 min", from: .syst)
            == "2026-11-17T18:14:03.512+01:00 INFO  (syst) [system] did wake after 42 min")
        #expect(LogSource.allCases.allSatisfy { LogSource.column($0).count == 6 })
        #expect(LogSource.column(nil) == "      ")
    }

    @Test func systemTag() {
        #expect(line(.info, .system, "did wake after 42 min")
            == "2026-11-17T18:14:03.512+01:00 INFO         [system] did wake after 42 min")
    }

    @Test func summerTimeOffsetAndPositiveUTC() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let f = EventLog.makeFormatter("yyyy-MM-dd'T'HH:mm:ss.SSSxxxxx", calendar: utc)
        #expect(EventLog.format(date: parisDate(2026, 7, 1, 12), level: .info, source: nil, tag: .system, message: "x", formatter: f)
            == "2026-07-01T10:00:00.000+00:00 INFO         [system] x")
        #expect(EventLog.format(date: parisDate(2026, 7, 1, 12), level: .info, source: nil, tag: .system, message: "x", formatter: formatter)
            == "2026-07-01T12:00:00.000+02:00 INFO         [system] x")
    }

    @Test func messageIsKeptOnOneLine() {
        #expect(line(.ssh, .system, "a\nb\r\nc\rd") == "2026-11-17T18:14:03.512+01:00 SSH          [system] a b c d")
    }
}

@Suite struct EventLogFileTests {
    private func log(_ dir: TempDir, maxLines: Int = 1000, clock: TestClock = TestClock(parisDate(2026, 11, 17, 18))) -> EventLog {
        EventLog(directory: dir.url, maxLines: maxLines, timeZone: paris, now: { clock.now })
    }

    @Test func defaultDirectory() {
        #expect(EventLog.defaultDirectory(homeDirectory: "/Users/me").path == "/Users/me/Library/Logs/Giftunnel")
    }

    @Test func appendsToCurrentFile() throws {
        let dir = try TempDir()
        let clock = TestClock(parisDate(2026, 11, 17, 18))
        let log = log(dir, clock: clock)
        log.info(.system, "one")
        clock.advance(1)
        log.warn(.profile(name: "a", port: 1), "two")
        #expect(logFiles(dir) == ["giftunnel.log"])
        #expect(lines(dir.file("giftunnel.log")) == [
            "2026-11-17T18:00:00.000+01:00 INFO         [system] one",
            "2026-11-17T18:00:01.000+01:00 WARN         [a:1] two",
        ])
    }

    @Test func appendsToExistingFileAcrossLaunches() throws {
        let dir = try TempDir()
        try writeLog(dir, "giftunnel.log", lines: 2)
        log(dir).info(.system, "next")
        #expect(lines(dir.file("giftunnel.log")).count == 3)
    }

    @Test func dayChangeKeepsTheSameFile() throws {
        let dir = try TempDir()
        let clock = TestClock(parisDate(2026, 11, 17, 23, 59, 59))
        let log = log(dir, clock: clock)
        log.info(.system, "before midnight")
        clock.advance(1)
        log.info(.system, "after midnight")
        #expect(logFiles(dir) == ["giftunnel.log"])
        #expect(lines(dir.file("giftunnel.log")).last == "2026-11-18T00:00:00.000+01:00 INFO         [system] after midnight")
    }

    @Test func createsMissingDirectory() throws {
        let dir = try TempDir()
        let sub = dir.url.appendingPathComponent("Logs/Giftunnel")
        let log = EventLog(directory: sub, maxLines: 100, timeZone: paris, now: { parisDate(2026, 1, 2) })
        log.info(.system, "x")
        #expect(FileManager.default.fileExists(atPath: sub.appendingPathComponent("giftunnel.log").path))
        #expect(log.currentFile == sub.appendingPathComponent("giftunnel.log"))
    }

    @Test func fullFileBecomesPrevious() throws {
        let dir = try TempDir()
        let log = log(dir, maxLines: 3)
        for i in 1...3 { log.info(.system, "line \(i)") }
        #expect(logFiles(dir) == ["giftunnel.log"])
        log.info(.system, "line 4")
        #expect(logFiles(dir) == ["giftunnel.log", "giftunnel.log.1"])
        #expect(lines(dir.file("giftunnel.log.1")).map { $0.hasSuffix("line 3") } == [false, false, true])
        #expect(lines(dir.file("giftunnel.log")).count == 1)
        #expect(lines(dir.file("giftunnel.log")).first?.hasSuffix("line 4") == true)
    }

    @Test func atMostTwoFilesOldPreviousIsDeleted() throws {
        let dir = try TempDir()
        let log = log(dir, maxLines: 2)
        for i in 1...7 { log.info(.system, "line \(i)") }
        #expect(logFiles(dir) == ["giftunnel.log", "giftunnel.log.1"])
        #expect(lines(dir.file("giftunnel.log.1")).map { String($0.suffix(6)) } == ["line 5", "line 6"])
        #expect(lines(dir.file("giftunnel.log")).map { String($0.suffix(6)) } == ["line 7"])
    }

    @Test func existingFullFileRotatesAtFirstLine() throws {
        let dir = try TempDir()
        try writeLog(dir, "giftunnel.log", lines: 5, prefix: "current")
        try writeLog(dir, "giftunnel.log.1", lines: 5, prefix: "previous")
        log(dir, maxLines: 5).info(.system, "new")
        #expect(lines(dir.file("giftunnel.log.1")).first == "current 0")
        #expect(lines(dir.file("giftunnel.log")).count == 1)
    }

    @Test func lowerLimitTrimsPreviousToLastLines() throws {
        let dir = try TempDir()
        let log = log(dir, maxLines: 100)
        for i in 1...10 { log.info(.system, "line \(i)") }
        log.updateLimit(maxLines: 4)
        log.info(.system, "line 11")
        let previous = lines(dir.file("giftunnel.log.1"))
        #expect(previous.count == 4)
        #expect(previous.first?.hasSuffix("line 7") == true)
        #expect(previous.last?.hasSuffix("line 10") == true)
        #expect(lines(dir.file("giftunnel.log")).count == 1)
    }

    @Test func otherFilesAreLeftAlone() throws {
        let dir = try TempDir()
        try writeLog(dir, "notes.txt", lines: 3)
        try writeLog(dir, "giftunnel-2026-11-17.log", lines: 3)
        let log = log(dir, maxLines: 1)
        for i in 1...3 { log.info(.system, "line \(i)") }
        #expect(logFiles(dir) == ["giftunnel-2026-11-17.log", "giftunnel.log", "giftunnel.log.1", "notes.txt"])
    }

    @Test func concurrentWritesAreNotInterleaved() async throws {
        let dir = try TempDir()
        let log = EventLog(directory: dir.url, maxLines: 100_000, timeZone: paris, now: { parisDate(2026, 1, 2) })
        await withTaskGroup(of: Void.self) { group in
            for t in 0..<8 {
                group.addTask {
                    for i in 0..<100 { log.info(.system, "task \(t) line \(i)") }
                }
            }
        }
        let all = lines(dir.file("giftunnel.log"))
        #expect(all.count == 800)
        #expect(all.allSatisfy { $0.hasPrefix("2026-01-02T12:00:00.000+01:00 INFO         [system] task ") })
    }

    @Test func concurrentWritesWithRotationLoseNothing() async throws {
        let dir = try TempDir()
        let log = EventLog(directory: dir.url, maxLines: 500, timeZone: paris, now: { parisDate(2026, 1, 2) })
        await withTaskGroup(of: Void.self) { group in
            for t in 0..<4 {
                group.addTask { for i in 0..<200 { log.info(.system, "t\(t) \(i)") } }
            }
        }
        // 800 lines with a limit of 500: previous has 500, current 300.
        #expect(lines(dir.file("giftunnel.log.1")).count == 500)
        #expect(lines(dir.file("giftunnel.log")).count == 300)
    }
}

@Suite struct EventLogMoveTests {
    private func makeLog(_ dir: URL) -> EventLog {
        EventLog(directory: dir, maxLines: 100, timeZone: paris, now: { parisDate(2026, 1, 2) })
    }

    private func lines(_ url: URL) -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    @Test func bothFilesMoveAndLoggingGoesOn() throws {
        let dir = try TempDir()
        let old = dir.file("old"), new = dir.file("new/logs")
        let log = makeLog(old)
        log.info(.system, "one")
        try Data("previous\n".utf8).write(to: old.appendingPathComponent(LogRotation.previousName))
        #expect(log.move(to: new) == .moved)
        log.info(.system, "two")
        #expect(log.directory == new)
        #expect(lines(new.appendingPathComponent(LogRotation.currentName)).count == 2)
        #expect(lines(new.appendingPathComponent(LogRotation.previousName)) == ["previous"])
        #expect(!FileManager.default.fileExists(atPath: old.appendingPathComponent(LogRotation.currentName).path))
    }

    @Test func existingLogsInTheNewFolderKeepTheOldFiles() throws {
        let dir = try TempDir()
        let old = dir.file("old"), new = dir.file("new")
        let log = makeLog(old)
        log.info(.system, "one")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("there\n".utf8).write(to: new.appendingPathComponent(LogRotation.currentName))
        guard case .keptOldFiles = log.move(to: new) else {
            Issue.record("expected keptOldFiles")
            return
        }
        log.info(.system, "two")
        #expect(lines(old.appendingPathComponent(LogRotation.currentName)).count == 1)  // never deleted
        #expect(lines(new.appendingPathComponent(LogRotation.currentName)).count == 2)  // appended
    }

    @Test func sameFolderIsUnchanged() throws {
        let dir = try TempDir()
        let log = makeLog(dir.url)
        #expect(log.move(to: dir.url) == .unchanged)
    }

    @Test func unusableFolderKeepsTheOldOne() throws {
        let dir = try TempDir()
        let blocker = dir.file("file")
        try Data("x".utf8).write(to: blocker)
        let log = makeLog(dir.file("old"))
        guard case .failed = log.move(to: blocker.appendingPathComponent("sub")) else {
            Issue.record("expected failed")
            return
        }
        #expect(log.directory == dir.file("old"))
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test func logFilesAndCreatedFoldersArePrivate() throws {
        let dir = try TempDir()
        let folder = dir.file("a/b")
        let log = makeLog(folder)
        log.info(.system, "one")
        #expect(try mode(folder.appendingPathComponent(LogRotation.currentName)) == 0o600)
        #expect(try mode(folder) == 0o700)
        #expect(try mode(dir.file("a")) == 0o700)
    }

    @Test func existingReadableLogIsTightened() throws {
        let dir = try TempDir()
        let file = dir.file(LogRotation.currentName)
        try Data("old\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        makeLog(dir.url).info(.system, "new")
        #expect(try mode(file) == 0o600)
        #expect(lines(file).count == 2)
    }

    @Test func trimmedPreviousFileStaysPrivate() throws {
        let dir = try TempDir()
        let previous = dir.file(LogRotation.previousName)
        try Data(String(repeating: "x\n", count: 300).utf8).write(to: dir.file(LogRotation.currentName))
        LogRotation.rotate(directory: dir.url, maxLines: 100)
        #expect(lines(previous).count == 100)
        #expect(try mode(previous) == 0o600)
    }

    /// A link planted in a shared folder must not make the app write into its target.
    @Test func symbolicLinkIsNeverFollowed() throws {
        let dir = try TempDir()
        let target = dir.file("victim.txt")
        try Data("keep\n".utf8).write(to: target)
        let folder = dir.file("shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent(LogRotation.currentName), withDestinationURL: target
        )
        makeLog(folder).info(.system, "line")
        #expect(lines(target) == ["keep"])
        #expect(EventLog.folderProblem(folder)?.hasSuffix("is a symbolic link") == true)
        let log = makeLog(dir.file("old"))
        guard case .failed = log.move(to: folder) else {
            Issue.record("expected failed")
            return
        }
    }

    @Test func folderProblemCreatesNothing() throws {
        let dir = try TempDir()
        let missing = dir.file("x/y")
        #expect(EventLog.folderProblem(missing) == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.file("x").path))
        let blocker = dir.file("file")
        try Data("x".utf8).write(to: blocker)
        #expect(EventLog.folderProblem(blocker) != nil)
        #expect(EventLog.folderProblem(blocker.appendingPathComponent("sub")) != nil)
        #expect(EventLog.folderProblem(dir.url) == nil)
        #expect(EventLog.folderProblem(URL(fileURLWithPath: "/System/giftunnel-test")) != nil)
    }
}

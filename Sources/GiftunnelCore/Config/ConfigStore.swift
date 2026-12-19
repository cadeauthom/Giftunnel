import Foundation

/// Loads, saves and watches the two config files (ARCHITECTURE §9, D33, D34):
/// `config.json` (general settings) and `profiles.json` (profiles), in one folder.
///
/// - The app works on the config read at launch (or at the last reload / save of each
///   file). Nothing is applied by itself.
/// - Both files are watched: an edit on disk is only flagged (`changedOnDisk(_:)`); it
///   applies on `load(_:)`. Saving a file that changed on disk needs `overwrite`;
///   `saveProfiles` instead reads profiles.json again and writes what `ProfilesSync`
///   computes from it (Save All, Save Profile), `adoptProfiles` takes part of it in use
///   (Reload Profile): the profiles in use may then differ from the file. Saving
///   `profiles.json` is refused while it is invalid on disk.
/// - `$schema` of each file is kept as read and written back on save.
/// - Missing file → created with defaults (no profile) and its `$schema` (`ConfigFile.schemaURL`).
/// - Invalid file → the previous part of the config is kept, `error(file)` is set.
/// - Saves are atomic (temp file + rename), pretty-printed, sorted keys.
/// - The files are readable by their owner only (0600, folder 0700): looser
///   permissions are tightened at each load and save.
public final class ConfigStore: @unchecked Sendable {
    public enum LoadOutcome: Equatable, Sendable {
        /// The file did not exist and was created with defaults.
        case created
        /// The file was read and is valid.
        case loaded
        /// The file is invalid; the previous part of the config is kept.
        case invalid(ConfigError)
    }

    public enum SaveError: Error, Equatable {
        /// `profiles.json` on disk is invalid: it is never overwritten.
        case fileIsInvalid
        /// The config to save does not validate.
        case invalidConfig(ConfigError)
        /// The file was edited on disk since it was read: save with `overwrite`, or
        /// reload it first.
        case fileChangedOnDisk
    }

    public static func defaultDirectory(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/giftunnel")
    }

    public let directory: URL
    private let homeDirectory: String
    private let lock = NSLock()
    private var _config = Config()
    private var errors: [ConfigFile: ConfigError] = [:]
    private var lastData: [ConfigFile: Data] = [:] {
        didSet {
            checkedStamps = [:]
            seenData = lastData
        }
    }
    /// Size, dates and inode of each file at the last `checkForChange` that read it: an
    /// event of the folder (`.DS_Store`, backups…) leaves them as they were, so the files
    /// are not read again.
    private var checkedStamps: [ConfigFile: FileStamp] = [:]
    private var changed: Set<ConfigFile> = []
    /// The profiles in use differ from those of profiles.json as last written or read
    /// (after a Save Profile or a Reload Profile): flagged as changed on disk.
    private var profilesDiverged = false
    /// Content of each file at the last `checkForChange`: a new content is reported even
    /// when the flag stays set (the Settings window shows the file's profiles).
    private var seenData: [ConfigFile: Data] = [:]
    /// `$schema` of each file as last read.
    private var schemas: [ConfigFile: String] = [:]

    /// The folder (files replaced) and each file (files written in place); a file's
    /// source is opened again after each folder event (it may be a new file).
    private var folderWatcher: DispatchSourceFileSystemObject?
    private var fileWatchers: [DispatchSourceFileSystemObject] = []
    /// Pending check; set from the watch queue, cancelled from the caller's thread.
    private var debounce: DispatchWorkItem?
    /// Guards the watchers and `debounce`.
    private let watchLock = NSLock()
    private let watchQueue = DispatchQueue(label: "giftunnel.config.watch")

    public init(directory: URL = ConfigStore.defaultDirectory(), homeDirectory: String = NSHomeDirectory()) {
        self.directory = directory
        self.homeDirectory = homeDirectory
    }

    deinit {
        stopWatching()
    }

    public func url(_ file: ConfigFile) -> URL {
        directory.appendingPathComponent(file.fileName)
    }

    /// Active config: the last valid content of each file.
    public var config: Config {
        lock.withLock { _config }
    }

    /// Problem of `file` on disk, `nil` when it is valid.
    public func error(_ file: ConfigFile) -> ConfigError? {
        lock.withLock { errors[file] }
    }

    /// `file` differs from the content last read or written.
    public func changedOnDisk(_ file: ConfigFile) -> Bool {
        lock.withLock { changed.contains(file) }
    }

    /// Reads `file` (creating it if missing) and updates its part of `config`.
    @discardableResult
    public func load(_ file: ConfigFile) -> LoadOutcome {
        lock.withLock { loadLocked(file) }
    }

    /// profiles.json as on disk now: nil when unreadable or invalid; a missing file has
    /// no profile.
    public func profilesOnDisk() -> Config? {
        lock.withLock { readProfilesLocked() }
    }

    /// Save All, Save Profile or Save of a network: profiles.json is read now, `make`
    /// returns the file to write and the profiles part to use (from the file's content,
    /// nil when invalid; throwing refuses). Both are validated; the file is written
    /// atomically.
    public func saveProfiles(_ make: (Config?) throws -> (file: Config, inUse: Config)) throws {
        try lock.withLock {
            let made = try make(readProfilesLocked())
            let file = made.file.clearingAutomaticNames(), inUse = made.inUse.clearingAutomaticNames()
            for config in [file, inUse] {
                let issues = config.issues(of: .profiles, homeDirectory: homeDirectory)
                guard issues.isEmpty else { throw SaveError.invalidConfig(ConfigError(issues: issues)) }
            }
            let data = try file.encoded(as: .profiles, schema: schemas[.profiles] ?? ConfigFile.profiles.schemaURL)
            try write(data, to: url(.profiles))
            _config.takeProfilesPart(of: inUse)
            errors[.profiles] = nil
            lastData[.profiles] = data
            profilesDiverged = !Self.sameProfilesPart(file, inUse)
            updateChangedLocked(.profiles)
        }
    }

    /// Reload Profile or of a network: `inUse` (the profiles part, taken from the file
    /// read with `profilesOnDisk`) becomes active; nothing is written.
    public func adoptProfiles(_ inUse: Config) {
        lock.withLock {
            _config.takeProfilesPart(of: inUse.clearingAutomaticNames())
            let data = try? Data(contentsOf: url(.profiles))
            if let data { lastData[.profiles] = data }
            profilesDiverged = readProfilesLocked().map { !Self.sameProfilesPart($0, _config) } ?? true
            updateChangedLocked(.profiles)
        }
    }

    /// Validates and writes `file`'s part of `config`, which becomes active. A file
    /// edited on disk since it was read, or invalid on disk, is only replaced with
    /// `overwrite`.
    public func save(_ config: Config, _ file: ConfigFile, overwrite: Bool = false) throws {
        try lock.withLock {
            if !overwrite, file == .profiles, errors[.profiles] != nil { throw SaveError.fileIsInvalid }
            if !overwrite, isChangedLocked(file) { throw SaveError.fileChangedOnDisk }
            let issues = config.issues(of: file, homeDirectory: homeDirectory)
            guard issues.isEmpty else { throw SaveError.invalidConfig(ConfigError(issues: issues)) }
            let data = try config.encoded(as: file, schema: schemas[file])
            try write(data, to: url(file))
            merge(config.clearingAutomaticNames(), from: file)
            errors[file] = nil
            lastData[file] = data
            if file == .profiles { profilesDiverged = false }
            changed.remove(file)
        }
    }

    // MARK: Watching

    /// Watches the folder (editors may replace files) and each file (or write them in
    /// place). After `debounce` seconds of quiet, compares both files with the content
    /// last read or written; `onChange` is called on `queue` when `changedOnDisk(_:)`
    /// flips for one of them. Nothing is reloaded.
    public func startWatching(
        debounce delay: TimeInterval = 0.3,
        queue: DispatchQueue = .main,
        onChange: @escaping @Sendable () -> Void
    ) throws {
        stopWatching()
        try PrivateFile.createFolder(directory)
        let scheduleCheck: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.checkForChange() else { return }
                queue.async { onChange() }
            }
            self.watchLock.withLock {
                self.debounce?.cancel()
                self.debounce = work
            }
            self.watchQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
        guard let folder = watchSource(directory.path, onEvent: { [weak self] in
            self?.watchFiles(onEvent: scheduleCheck)
            scheduleCheck()
        }) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: directory.path])
        }
        watchLock.withLock { folderWatcher = folder }
        watchFiles(onEvent: scheduleCheck)
    }

    func stopWatching() {
        let sources = watchLock.withLock { () -> [DispatchSourceFileSystemObject] in
            debounce?.cancel()
            debounce = nil
            defer {
                folderWatcher = nil
                fileWatchers = []
            }
            return (folderWatcher.map { [$0] } ?? []) + fileWatchers
        }
        sources.forEach { $0.cancel() }
    }

    /// A source on `path`, delivered on the watch queue; nil when it cannot be opened.
    private func watchSource(_ path: String, onEvent: @escaping @Sendable () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: watchQueue
        )
        source.setEventHandler(handler: onEvent)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    /// (Re)opens the sources of the files present (a missing file is seen by the folder).
    private func watchFiles(onEvent: @escaping @Sendable () -> Void) {
        let sources = ConfigFile.allCases.compactMap { watchSource(url($0).path, onEvent: onEvent) }
        let replaced = watchLock.withLock { () -> [DispatchSourceFileSystemObject] in
            guard folderWatcher != nil else { return sources }  // stopped meanwhile
            defer { fileWatchers = sources }
            return fileWatchers
        }
        replaced.forEach { $0.cancel() }
    }

    /// Updates `changedOnDisk(_:)` of both files from their content. True when a flag
    /// flipped or a file's content changed. The watcher calls it; so does `giftunnel
    /// save` (the watcher's check may not have run yet).
    @discardableResult
    public func checkForChange() -> Bool {
        lock.withLock {
            var flipped = false
            for file in ConfigFile.allCases {
                let stamp = FileStamp(path: url(file).path)
                if let stamp, checkedStamps[file] == stamp { continue }
                let data = try? Data(contentsOf: url(file))
                checkedStamps[file] = stamp
                if data != seenData[file] {
                    if seenData[file] != nil || data != lastData[file] { flipped = true }
                    seenData[file] = data
                }
                let now = differsLocked(file, data)
                if now != changed.contains(file) {
                    if now { changed.insert(file) } else { changed.remove(file) }
                    flipped = true
                }
            }
            return flipped
        }
    }

    /// Like `checkForChange` for one file, at save time (the watcher may not have run yet).
    private func isChangedLocked(_ file: ConfigFile) -> Bool {
        updateChangedLocked(file)
        return changed.contains(file)
    }

    private func updateChangedLocked(_ file: ConfigFile) {
        let data = try? Data(contentsOf: url(file))
        seenData[file] = data
        if differsLocked(file, data) { changed.insert(file) } else { changed.remove(file) }
    }

    /// The file differs from what was last read or written, or (profiles.json) its
    /// profiles from those in use.
    private func differsLocked(_ file: ConfigFile, _ data: Data?) -> Bool {
        data != lastData[file] || (file == .profiles && profilesDiverged)
    }

    private func readProfilesLocked() -> Config? {
        do {
            let data = try Data(contentsOf: url(.profiles))
            return try Config.parse(data, as: .profiles, homeDirectory: homeDirectory)
        } catch CocoaError.fileReadNoSuchFile {
            return Config()
        } catch {
            return nil
        }
    }

    private static func sameProfilesPart(_ a: Config, _ b: Config) -> Bool {
        a.profiles == b.profiles && a.networks == b.networks
    }

    // MARK: Private (lock held)

    private func loadLocked(_ file: ConfigFile) -> LoadOutcome {
        changed.remove(file)
        if file == .profiles { profilesDiverged = false }
        let fileURL = url(file)
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            do {
                let created = try Config().encoded(as: file, schema: file.schemaURL)
                try write(created, to: fileURL)
                merge(Config(), from: file)
                errors[file] = nil
                lastData[file] = created
                schemas[file] = file.schemaURL
                return .created
            } catch {
                return fail(file, ConfigIssue(path: "", kind: .unreadable(error.localizedDescription)), data: nil)
            }
        } catch {
            return fail(file, ConfigIssue(path: "", kind: .unreadable(error.localizedDescription)), data: nil)
        }

        restrictPermissions(fileURL)
        schemas[file] = Config.schema(in: data)
        do {
            let parsed = try Config.parse(data, as: file, homeDirectory: homeDirectory)
            merge(parsed, from: file)
            errors[file] = nil
            lastData[file] = data
            return .loaded
        } catch let error as ConfigError {
            errors[file] = error
            lastData[file] = data
            return .invalid(error)
        } catch {
            return fail(file, ConfigIssue(path: "", kind: .invalidJSON(error.localizedDescription)), data: data)
        }
    }

    /// Takes `file`'s part of `config` into the active config.
    private func merge(_ config: Config, from file: ConfigFile) {
        switch file {
        case .general:
            _config.takeGeneralPart(of: config)
        case .profiles:
            _config.takeProfilesPart(of: config)
        }
    }

    private func fail(_ file: ConfigFile, _ issue: ConfigIssue, data: Data?) -> LoadOutcome {
        let error = ConfigError(issues: [issue])
        errors[file] = error
        lastData[file] = data
        return .invalid(error)
    }

    private func write(_ data: Data, to url: URL) throws {
        try PrivateFile.write(data, to: url)
        restrictPermissions(url)
    }

    /// Removes the group and other permissions of the folder and of `file`.
    private func restrictPermissions(_ file: URL) {
        PrivateFile.restrict(directory.path)
        PrivateFile.restrict(file.path)
    }
}

/// What `stat` says of a file: changes whenever its content may have changed.
struct FileStamp: Equatable {
    var size: Int64
    var inode: UInt64
    var modified: timespec
    var changed: timespec

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        size = Int64(info.st_size)
        inode = UInt64(info.st_ino)
        modified = info.st_mtimespec
        changed = info.st_ctimespec
    }

    static func == (a: FileStamp, b: FileStamp) -> Bool {
        a.size == b.size && a.inode == b.inode
            && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
            && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
    }
}

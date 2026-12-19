import AppKit
import Observation
import SwiftUI
import GiftunnelCore

/// Copy of the config edited by the Settings window.
@Observable
@MainActor
final class SettingsDraft {
    /// The pending changes (core), shared with the command line.
    var pending = PendingChanges()
    var config: Config {
        get { pending.config }
        set { pending.config = newValue }
    }
    /// Selected profile (index in `config.profiles`).
    var selection: Int? {
        didSet { if selection != nil { otherSelection = nil } }
    }
    /// Selected row of a profile that is not pending (deleted here, or only in the
    /// file): its `ProfilesSync` key.
    var otherSelection: String? {
        didSet { if otherSelection != nil { selection = nil } }
    }
    /// profiles.json as on disk (nil: invalid), read by the app model when it changes.
    var disk: Config?
    var aliases: [String] = []
    /// `Host` aliases of each candidate `configFile`, read when first shown; forgotten when
    /// the window opens (the files may have changed).
    @ObservationIgnored private var fileAliases: [String: [String]] = [:]
    var sshVersion = ""
    /// The ssh `sshVersion` belongs to (nil: not read yet).
    var sshVersionPath: String?
    var isOpen = false
    /// State of the `giftunnel` symlink (General tab), refreshed when the window opens.
    var commandLineLink: CommandLineLink.Status = .absent
    var commandLineError: String?
    /// Login item status (General tab), refreshed when the window opens or the app is
    /// activated (the user may change it in System Settings).
    var launchAtLogin: LaunchAtLogin.Status = .disabled
    var launchAtLoginError: String?
    /// Wi-Fi proposals of the candidate editor (§8.3), refreshed when the window opens
    /// and when Location access changes.
    var wifi = WiFiChoices()
    /// The current network (router, link), refreshed with `wifi` and before a network
    /// is created.
    var now = NetworkNow()
    /// The sheet creating a named network, or renaming one (§8.3).
    var networkSheet: NetworkSheet?
    /// The Record… sheet of the Start all ⏻ / Stop all ⏻ shortcut (General tab).
    var recorder = ShortcutRecorder()
    /// Networks tab: network waiting for the Forget confirmation.
    var networkToForget: String?
    /// Open tab; Reload and Save act on its file.
    var tab: SettingsTab = .profiles
    /// Config the draft started from (last loaded, reloaded or saved).
    var original: Config { pending.original }
    /// Last save failure, shown in the footer.
    var saveError: String?
    /// Files edited on disk since they were read (updated by the app model).
    var changedOnDisk: Set<ConfigFile> = []
    /// Files invalid on disk (a Reload failed): Save replaces them (Overwrite).
    var invalidOnDisk: Set<ConfigFile> = []
    /// Reload All waits for its confirmation (pending profile changes would be lost).
    var confirmReloadAll = false

    /// The three versions of profiles.json (§8.3); computed again when one changes.
    var sync: ProfilesSync {
        if let memo = syncMemo, memo.reference == original, memo.mine == config, memo.disk == disk { return memo }
        let sync = pending.sync(disk: disk)
        syncMemo = sync
        return sync
    }
    @ObservationIgnored private var syncMemo: ProfilesSync?

    /// The status of pending profile `index`.
    func status(ofProfile index: Int) -> ProfilesSync.ProfileEntry? {
        guard config.profiles.indices.contains(index) else { return nil }
        let id = config.profiles[index].id
        return sync.profiles.first { $0.mine?.id == id }
    }

    /// The rows of profiles that are not pending: deleted here, or only in the file.
    var otherProfiles: [ProfilesSync.ProfileEntry] { sync.profiles.filter { $0.mine == nil } }

    /// The draft's part of `file` differs from the active one.
    func isDirty(_ file: ConfigFile) -> Bool { pending.isDirty(file) }

    /// The draft differs from the files (shared with the command line: kept when the
    /// window closes, ARCHITECTURE §12).
    var hasUnsavedChanges: Bool { pending.hasUnsavedChanges }

    /// The draft's shortcut is a macOS shortcut: Save of config.json is refused.
    /// Read from macOS when the shortcut changes, or after `forgetShortcutConflict` (the
    /// footer asks at every render); the save itself always reads macOS again.
    var shortcutConflict: String? {
        let shortcut = config.toggleAutoConnectShortcut
        if let memo = conflictMemo, memo.shortcut == shortcut { return memo.conflict }
        let conflict = Self.shortcutConflict(of: config)
        conflictMemo = (shortcut, conflict)
        return conflict
    }
    @ObservationIgnored private var conflictMemo: (shortcut: String?, conflict: String?)?

    /// The window opens or the app comes back to the front (macOS shortcuts may have
    /// changed in System Settings): read them again.
    func forgetShortcutConflict() { conflictMemo = nil }

    /// The same for any config: the save check uses it on the config being saved (reading
    /// the draft there would overlap the save's write access to it: a crash).
    static func shortcutConflict(of config: Config) -> String? {
        guard let shortcut = config.toggleAutoConnectShortcut.flatMap(Shortcut.init),
              shortcut.isTaken(bySystem: GlobalShortcut.systemHotKeys()) else { return nil }
        return "\(shortcut.display) is a macOS shortcut: choose another one (Save is refused)."
    }

    /// Issues of the draft that concern `file`.
    func issues(_ file: ConfigFile) -> [ConfigIssue] { config.issues(of: file) }

    /// After the pending profiles changed under the selection (reload, save): keeps it
    /// when it still exists.
    func keepSelection() {
        if let key = otherSelection, sync.entry(key: key)?.mine != nil || sync.entry(key: key) == nil {
            let id = sync.entry(key: key)?.mine?.id
            otherSelection = nil
            selection = config.profiles.firstIndex { $0.id == id }
        }
        if otherSelection != nil { return }
        if let selection, !config.profiles.indices.contains(selection) {
            self.selection = config.profiles.isEmpty ? nil : 0
        } else if selection == nil, !config.profiles.isEmpty {
            selection = 0
        }
    }

    func load(from config: Config) {
        pending.load(config)
        saveError = nil
        keepSelection()
    }

    /// When the window opens: the `~/.ssh/config` aliases (read again: the file may have
    /// changed), and the version of ssh unless already known (read at launch for the log).
    func readSSH(sshPath: String) {
        aliases = SSHConfigAliases.load().aliases
        fileAliases = [:]
        let sshPath = ConfigValidation.expandTilde(sshPath)
        guard sshVersionPath != sshPath else { return }
        sshVersionPath = sshPath
        // Off the main thread: a hung ssh must not freeze the window (killed after a timeout).
        DispatchQueue.global(qos: .userInitiated).async {
            let version = SSHVersion.query(sshPath: sshPath) ?? "unknown version"
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.knowVersion(version, of: sshPath) }
            }
        }
    }

    /// The `Host` aliases of `configFile` (Include not followed, as for ~/.ssh/config).
    func aliases(in configFile: String) -> [String] {
        if let known = fileAliases[configFile] { return known }
        let url = URL(fileURLWithPath: ConfigValidation.expandTilde(configFile))
        let found = SSHConfigAliases.load(from: url).aliases
        fileAliases[configFile] = found
        return found
    }

    /// `version` of the ssh at `sshPath` (shown only if still the one in use).
    func knowVersion(_ version: String, of sshPath: String) {
        sshVersionPath = sshPath
        sshVersion = version
    }

    var issues: [ConfigIssue] { ConfigValidation.validate(config) }

    /// Binding to profile `index`; every edit goes through `prefillingName`.
    /// SwiftUI may still read a view's binding after its profile was removed (delete,
    /// Reload with fewer profiles): an index out of range reads a blank profile and
    /// ignores writes instead of crashing.
    func profile(_ index: Int) -> Binding<Config.Profile> {
        Binding(
            get: {
                self.config.profiles.indices.contains(index)
                    ? self.config.profiles[index]
                    : Config.Profile(name: "", port: Config.Profile.defaultPort, candidates: [])
            },
            set: {
                guard self.config.profiles.indices.contains(index) else { return }
                self.config.profiles[index] = $0.prefillingName(from: self.config.profiles[index])
            }
        )
    }

    /// Issues of profile `index` (paths start with `profiles[index]`).
    func issues(ofProfile index: Int) -> [ConfigIssue] {
        issues.ofProfile(at: index)
    }

    func addProfile() {
        selection = pending.addProfile()
    }

    func duplicateProfile() {
        guard let i = selection, let copy = pending.duplicateProfile(at: i) else { return }
        selection = copy
    }

    func deleteProfile() {
        guard let i = selection, config.profiles.indices.contains(i) else { return }
        selection = pending.deleteProfile(at: i)
    }
}

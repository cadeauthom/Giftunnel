import Foundation
import Testing
@testable import GiftunnelCore

private func profile(_ name: String, _ port: Int = 8080, host: String = "gw") -> Config.Profile {
    Config.Profile(name: name, port: port, candidates: [.init(host: host)])
}

/// Pending changes of the Settings window and the command line (F-D12).
@Suite struct PendingChangesTests {
    private let base = Config(profiles: [profile("frontdoor"), profile("lab", 8081)])

    @Test func dirtyPerFile() {
        var p = PendingChanges(base)
        #expect(!p.hasUnsavedChanges && p.diff.isEmpty)
        p.config.logs.maxLines = 300
        #expect(p.isDirty(.general) && !p.isDirty(.profiles))
        p.config.networks["home"] = Config.Network(gatewayMac: "00:11:22:33:44:55")
        #expect(p.isDirty(.profiles))
        #expect(p.diff.contains("~ logs.maxLines: 2000 → 300"))
        p.load(base)
        #expect(!p.hasUnsavedChanges)
    }

    @Test func takeKeepsTheOtherFile() {
        var p = PendingChanges(base)
        p.config.logs.maxLines = 300
        p.config.profiles[0].port = 9000
        var disk = base
        disk.profiles.append(profile("new", 8082))
        p.take(.profiles, from: disk)
        #expect(p.config.profiles == disk.profiles && !p.isDirty(.profiles))
        #expect(p.isDirty(.general) && p.config.logs.maxLines == 300)
        p.take(.general, from: disk)
        #expect(!p.hasUnsavedChanges)
    }

    @Test func addDuplicateDelete() {
        var p = PendingChanges(base)
        #expect(p.addProfile() == 2)
        #expect(p.config.profiles[2].name == "new-1" && p.config.profiles[2].candidates == [.init(host: "")])
        #expect(p.duplicateProfile(at: 0) == 1)
        #expect(p.config.profiles[1].name == "frontdoor-copy" && !p.config.profiles[1].automaticName)
        #expect(p.duplicateProfile(at: 9) == nil)
        #expect(p.deleteProfile(at: 3) == 2)
        #expect(p.deleteProfile(at: 9) == nil)
        var one = PendingChanges(Config(profiles: [profile("a")]))
        #expect(one.deleteProfile(at: 0) == nil && one.config.profiles.isEmpty)
    }
}

/// Reload, Save, Save All, Save / Reload of one profile (Q12, §8.3).
@Suite struct ConfigSessionTests {
    private let home = "/Users/test"
    private let profilesJSON = #"{"version":1,"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x"}]}]}"#
    private let otherJSON = #"{"version":1,"profiles":[{"name":"b","port":8081,"candidates":[{"host":"y"}]}]}"#
    private let invalidJSON = #"{"version":1,"profiles":[{"name":"a","port":0,"candidates":[{"host":"x"}]}]}"#

    private func setUp(_ dir: TempDir) throws -> (ConfigStore, PendingChanges) {
        let store = ConfigStore(directory: dir.file("giftunnel"), homeDirectory: home)
        try write(profilesJSON, to: store.url(.profiles))
        store.load(.profiles)
        store.load(.general)
        return (store, PendingChanges(store.config))
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func saveWritesAndTakes() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        pending.config.profiles[0].port = 9000
        #expect(ConfigSession.save(.profiles, store: store, pending: &pending, caller: .window, log: log) == nil)
        #expect(store.config.profiles[0].port == 9000 && !pending.hasUnsavedChanges)
        #expect(log.contains("profiles.json saved"))
        #expect(log.entries.last?.source == .wind)
    }

    @Test func changedOnDiskThenOverwriteOrReload() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        pending.config.profiles[0].port = 9000
        try write(otherJSON, to: store.url(.profiles))
        _ = store.checkForChange()

        let refused = ConfigSession.save(.profiles, store: store, pending: &pending, caller: .commandLine, log: log)
        #expect(refused == "Not saved: profiles.json has just changed on disk: giftunnel save --overwrite (replaces it) "
                + "or giftunnel reload (drops your pending changes of it)")
        #expect(ConfigSession.describe(ConfigStore.SaveError.fileChangedOnDisk, .general, caller: .window)
                == "config.json has just changed on disk: choose Overwrite or Reload")

        var reloaded = pending
        #expect(ConfigSession.reload(.profiles, store: store, pending: &reloaded, caller: .window, log: log) == .loaded)
        #expect(reloaded.config.profiles.map(\.name) == ["b"] && !reloaded.hasUnsavedChanges)

        try write(otherJSON.replacingOccurrences(of: "8081", with: "8082"), to: store.url(.profiles))
        _ = store.checkForChange()
        #expect(ConfigSession.save(.profiles, store: store, pending: &pending, overwrite: true,
                                   caller: .commandLine, log: log) == nil)
        #expect(store.config.profiles.map(\.name) == ["a"] && store.config.profiles[0].port == 9000)
        #expect(log.contains("profiles.json overwritten"))
        #expect(log.entries.last?.source == .term)
    }

    @Test func saveAllKeepsBothSides() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        pending.config.profiles[0].port = 9000
        // The file gains b (only on disk).
        try write(#"{"version":1,"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x"}]},"#
                  + #"{"name":"b","port":8081,"candidates":[{"host":"y"}]}]}"#, to: store.url(.profiles))
        _ = store.checkForChange()
        #expect(store.changedOnDisk(.profiles))
        #expect(ConfigSession.saveAll(store: store, pending: &pending, caller: .window, log: log) == nil)
        #expect(store.config.profiles.map(\.name) == ["a", "b"] && store.config.profiles[0].port == 9000)
        #expect(store.profilesOnDisk()?.profiles == store.config.profiles)
        #expect(!pending.hasUnsavedChanges && !store.changedOnDisk(.profiles))
        #expect(log.contains("profiles.json saved"))

        // A conflict refuses.
        pending.config.profiles[0].port = 9001
        try write(#"{"version":1,"profiles":[{"name":"a","port":9002,"candidates":[{"host":"x"}]}]}"#,
                  to: store.url(.profiles))
        #expect(ConfigSession.saveAll(store: store, pending: &pending, caller: .window, log: log)
                == "Not saved: conflict on a: save or reload each first")
    }

    @Test func saveOneProfileKeepsTheRestOfTheFile() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        pending.config.profiles[0].port = 9000
        pending.config.profiles.append(profile("n", 8090))
        // The file gains b (only on disk): not taken in use by saving a.
        try write(#"{"version":1,"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x"}]},"#
                  + #"{"name":"b","port":8081,"candidates":[{"host":"y"}]}]}"#, to: store.url(.profiles))
        let key = pending.sync(disk: store.profilesOnDisk()).entry(named: "a")!.key
        #expect(ConfigSession.save(.profile(key: key), store: store, pending: &pending, caller: .window, log: log) == nil)
        #expect(store.profilesOnDisk()?.profiles.map(\.name) == ["a", "b"])
        #expect(store.profilesOnDisk()?.profiles[0].port == 9000)
        #expect(store.config.profiles.map(\.name) == ["a"] && store.config.profiles[0].port == 9000)
        #expect(store.changedOnDisk(.profiles))  // b is in the file, not in use
        #expect(log.contains("profiles.json: a saved"))
        let sync = pending.sync(disk: store.profilesOnDisk())
        #expect(sync.entry(named: "a")?.status == nil)
        #expect(sync.entry(named: "n")?.status == .newHere)
        #expect(sync.entry(named: "b")?.status == .onlyOnDisk)

        // Reload Profile b: in use and pending; then the file matches what is in use but n.
        let b = sync.entry(named: "b")!.key
        #expect(ConfigSession.reload(.profile(key: b), store: store, pending: &pending, caller: .window, log: log) == nil)
        #expect(pending.config.profiles.map(\.name) == ["a", "b", "n"])
        #expect(store.config.profiles.map(\.name) == ["a", "b"])
        #expect(!store.changedOnDisk(.profiles))
        #expect(log.contains("profiles.json: b reloaded"))
    }

    @Test func invalidOnDisk() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        try write(invalidJSON, to: store.url(.profiles))
        pending.config.profiles[0].port = 9000
        #expect(store.profilesOnDisk() == nil)
        let key = pending.sync(disk: nil).profiles[0].key
        #expect(ConfigSession.save(.profile(key: key), store: store, pending: &pending, caller: .commandLine, log: log)
                == "Not saved: profiles.json is invalid on disk: fix it, giftunnel reload, or giftunnel save --overwrite")
        #expect(ConfigSession.reload(.profile(key: key), store: store, pending: &pending, caller: .window, log: log)
                == "Not reloaded: profiles.json is invalid on disk: Reload All")
        #expect(ConfigSession.saveAll(store: store, pending: &pending, caller: .window, log: log)
                == "Not saved: profiles.json is invalid on disk: fix it, Reload All, or Overwrite")
        #expect(ConfigSession.save(.profiles, store: store, pending: &pending, overwrite: true,
                                   caller: .commandLine, log: log) == nil)
    }

    @Test func generalChecks() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        pending.config.logs.maxLines = 300
        let folder = ConfigSession.GeneralChecks(logFolderProblem: { _ in "not writable" })
        #expect(ConfigSession.save(.general, store: store, pending: &pending, caller: .window, checks: folder, log: log)
                == "Not saved: log folder unusable (not writable)")
        let shortcut = ConfigSession.GeneralChecks(logFolderProblem: { _ in nil },
                                                   shortcutConflict: { _ in "⌘Space is a macOS shortcut" })
        #expect(ConfigSession.save(.general, store: store, pending: &pending, caller: .window, checks: shortcut, log: log)
                == "Not saved: ⌘Space is a macOS shortcut")
        #expect(pending.isDirty(.general))
        let fine = ConfigSession.GeneralChecks(logFolderProblem: { _ in nil })
        #expect(ConfigSession.save(.general, store: store, pending: &pending, caller: .window, checks: fine, log: log) == nil)
        #expect(store.config.logs.maxLines == 300)
    }
}

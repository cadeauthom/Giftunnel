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

    @Test func mergeKeepsMineAndAddsTheFiles() {
        var p = PendingChanges(base)
        p.config.profiles[0].port = 9000
        var disk = base
        disk.profiles.append(profile("new", 8082))
        let added = p.merge(disk: disk)
        #expect(added == 2)
        #expect(p.original.profiles == disk.profiles)
        #expect(p.config.profiles.map(\.name) == ["frontdoor", "lab", "frontdoor-disk", "new"])
        #expect(p.config.profiles[0].port == 9000)
        #expect(p.isDirty(.profiles))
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

/// Reload, Merge, Save of the config files (Q12).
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

    @Test func changedOnDiskThenOverwriteMergeOrReload() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        pending.config.profiles[0].port = 9000
        try write(otherJSON, to: store.url(.profiles))
        _ = store.checkForChange()

        let refused = ConfigSession.save(.profiles, store: store, pending: &pending, caller: .commandLine, log: log)
        #expect(refused == "Not saved: profiles.json has just changed on disk: giftunnel save --overwrite (replaces it), "
                + "giftunnel merge (adds its changes to yours) or giftunnel reload (drops your pending changes of it)")
        #expect(ConfigSession.describe(ConfigStore.SaveError.fileChangedOnDisk, .general, caller: .window)
                == "config.json has just changed on disk: choose Overwrite, Reload")

        var merged = pending
        #expect(try ConfigSession.merge(store: store, pending: &merged, caller: .window, log: log).get() == 1)
        #expect(merged.config.profiles.map(\.name) == ["a", "b"] && merged.config.profiles[0].port == 9000)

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
        #expect(log.entries.first { $0.message.hasPrefix("profiles.json merged") }?.source == .wind)
    }

    @Test func invalidOnDisk() throws {
        let dir = try TempDir()
        var (store, pending) = try setUp(dir)
        let log = RecordingLogger()
        try write(invalidJSON, to: store.url(.profiles))
        pending.config.profiles[0].port = 9000
        guard case .failure(let error) = ConfigSession.merge(store: store, pending: &pending, caller: .window, log: log) else {
            Issue.record("merge of an invalid file"); return
        }
        #expect(error.message.hasPrefix("profiles.json is invalid on disk ("))
        #expect(pending.config.profiles[0].port == 9000)
        let refused = ConfigSession.save(.profiles, store: store, pending: &pending, caller: .commandLine, log: log)
        #expect(refused == "Not saved: profiles.json is invalid on disk: fix it, or giftunnel save --overwrite")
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

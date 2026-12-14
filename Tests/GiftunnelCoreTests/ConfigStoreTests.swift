import Foundation
import Testing
@testable import GiftunnelCore

@Suite struct ConfigStoreTests {
    private let home = "/Users/test"

    private func store(_ dir: TempDir) -> ConfigStore {
        ConfigStore(directory: dir.file("giftunnel"), homeDirectory: home)
    }

    private let profilesJSON = #"{"version":1,"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x"}]}]}"#
    private let invalidProfilesJSON = #"{"version":1,"profiles":[{"name":"a","port":0,"candidates":[{"host":"x"}]}]}"#
    private let generalJSON = #"{"version":1,"logs":{"maxLines":300}}"#
    private let invalidGeneralJSON = #"{"version":1,"logs":{"maxLines":3}}"#

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func text(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    /// The named networks are part of profiles.json: kept on load and on save.
    @Test func networksAreLoadedAndSavedWithTheProfiles() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(#"{"version":1,"networks":{"campus":{"gatewayMac":"*","ssid":"example-wifi"}},"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x","whenNetwork":"campus"}]}]}"#,
                  to: s.url(.profiles))
        s.load(.general)
        #expect(s.load(.profiles) == .loaded)
        #expect(s.config.networks == ["campus": .wifi("example-wifi")])
        var edited = s.config
        edited.networks["home"] = .router(homeMac)
        try s.save(edited, .profiles)
        #expect(s.config.networks.count == 2)
        #expect(s.load(.profiles) == .loaded)
        #expect(s.config.networks["home"] == .router(homeMac))
    }

    @Test func defaultLocation() {
        let s = ConfigStore(directory: ConfigStore.defaultDirectory(homeDirectory: "/Users/me"))
        #expect(s.url(.general).path == "/Users/me/.config/giftunnel/config.json")
        #expect(s.url(.profiles).path == "/Users/me/.config/giftunnel/profiles.json")
    }

    @Test func missingFilesAreCreatedWithDefaults() throws {
        let dir = try TempDir()
        let s = store(dir)
        #expect(s.load(.general) == .created)
        #expect(s.load(.profiles) == .created)
        #expect(s.config == Config())
        #expect(try text(s.url(.general)) == "{\n  \"$schema\" : \"\(ConfigFile.general.schemaURL)\",\n  \"version\" : 1\n}\n")
        #expect(try Config.parse(try Data(contentsOf: s.url(.profiles)), as: .profiles, homeDirectory: home) == Config())
        // The $schema of a created file stays on save.
        #expect(try text(s.url(.profiles)).contains(ConfigFile.profiles.schemaURL))
        try s.save(Config(profiles: [Config.Profile(name: "a", port: 8080, candidates: [.init(host: "h")])]), .profiles)
        #expect(try text(s.url(.profiles)).contains(ConfigFile.profiles.schemaURL))
    }

    private func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test func createdFilesArePrivate() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.general)
        s.load(.profiles)
        #expect(try mode(s.url(.general)) == 0o600)
        #expect(try mode(s.url(.profiles)) == 0o600)
        #expect(try mode(s.directory) == 0o700)
    }

    @Test func looserPermissionsAreTightenedOnLoad() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(profilesJSON, to: s.url(.profiles))
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: s.url(.profiles).path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.directory.path)
        #expect(s.load(.profiles) == .loaded)
        #expect(try mode(s.url(.profiles)) == 0o600)
        #expect(try mode(s.directory) == 0o700)
    }

    @Test func savedFileIsPrivate() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(generalJSON, to: s.url(.general))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: s.url(.general).path)
        s.load(.general)
        var config = s.config
        config.logs.maxLines = 400
        try s.save(config, .general)
        #expect(try mode(s.url(.general)) == 0o600)
    }

    @Test func bothFilesMakeTheConfig() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(generalJSON, to: s.url(.general))
        try write(profilesJSON, to: s.url(.profiles))
        #expect(s.load(.general) == .loaded)
        #expect(s.load(.profiles) == .loaded)
        #expect(s.config.logs.maxLines == 300)
        #expect(s.config.profiles.map(\.name) == ["a"])
    }

    /// An invalid file keeps the previous part of the config, and only that part.
    @Test func invalidFileKeepsItsPreviousPart() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(generalJSON, to: s.url(.general))
        try write(profilesJSON, to: s.url(.profiles))
        s.load(.general)
        s.load(.profiles)

        try write(invalidProfilesJSON, to: s.url(.profiles))
        guard case .invalid(let error) = s.load(.profiles) else {
            Issue.record("expected invalid")
            return
        }
        #expect(error.issues.map(\.path) == [#"profiles[0] "a" › port"#])
        #expect(s.config.profiles.map(\.port) == [8080])
        #expect(s.error(.profiles) == error)
        #expect(s.error(.general) == nil)

        try write(invalidGeneralJSON, to: s.url(.general))
        guard case .invalid = s.load(.general) else {
            Issue.record("expected invalid")
            return
        }
        #expect(s.config.logs.maxLines == 300)
    }

    @Test func invalidProfilesFileIsNeverOverwritten() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(invalidProfilesJSON, to: s.url(.profiles))
        s.load(.profiles)
        #expect(throws: ConfigStore.SaveError.fileIsInvalid) { try s.save(Config(), .profiles) }
        #expect(try text(s.url(.profiles)) == invalidProfilesJSON)
        // Overwrite (Settings, user 2026-12-01): replaces the invalid file.
        try s.save(Config(), .profiles, overwrite: true)
        #expect(try text(s.url(.profiles)) != invalidProfilesJSON)
        #expect(s.error(.profiles) == nil)
    }

    /// The general file is written whatever it holds (user decision, 2026-11-28).
    @Test func generalFileIsSavedEvenIfInvalidOnDisk() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(invalidGeneralJSON, to: s.url(.general))
        s.load(.general)
        var config = s.config
        config.logs.maxLines = 500
        try s.save(config, .general)
        #expect(s.error(.general) == nil)
        #expect(s.config.logs.maxLines == 500)
        #expect(try text(s.url(.general)).contains(#""maxLines" : 500"#))
    }

    @Test func saveWritesOnlyItsFile() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.general)
        s.load(.profiles)
        let generalBefore = try Data(contentsOf: s.url(.general))
        var config = s.config
        config.profiles = [Config.Profile(name: "b", port: 9000, candidates: [.init(host: "y")])]
        config.profiles[0].automaticName = true  // an automatic name is saved as a plain one
        config.logs.maxLines = 700  // not saved: profiles only
        try s.save(config, .profiles)
        #expect(s.config.profiles.map(\.name) == ["b"])
        #expect(!s.config.profiles[0].automaticName)
        #expect(s.config.logs.maxLines == 2000)
        #expect(try Data(contentsOf: s.url(.general)) == generalBefore)
        #expect(try Data(contentsOf: s.url(.profiles)) == (try config.encoded(as: .profiles, schema: ConfigFile.profiles.schemaURL)))
    }

    @Test func saveRefusesInvalidPart() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.profiles)
        let before = try Data(contentsOf: s.url(.profiles))
        var config = s.config
        config.profiles = [Config.Profile(name: " b", port: 9000, candidates: [.init(host: "y")])]
        #expect(throws: ConfigStore.SaveError.self) { try s.save(config, .profiles) }
        #expect(try Data(contentsOf: s.url(.profiles)) == before)
        // An invalid profile does not block saving the general file.
        config.logs.maxLines = 400
        try s.save(config, .general)
        #expect(s.config.logs.maxLines == 400)
    }

    @Test func profilesChangeIsOnlyFlagged() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(profilesJSON, to: s.url(.profiles))
        s.load(.profiles)
        let loaded = s.config
        #expect(!s.checkForChange())
        try write(invalidProfilesJSON, to: s.url(.profiles))
        #expect(s.checkForChange())
        #expect(!s.checkForChange())                   // still changed: no new notification
        #expect(s.changedOnDisk(.profiles))
        #expect(s.config == loaded && s.error(.profiles) == nil)  // nothing applied
        #expect(throws: ConfigStore.SaveError.fileChangedOnDisk) { try s.save(loaded, .profiles) }
        try write(profilesJSON, to: s.url(.profiles))  // back to what was read
        #expect(s.checkForChange())
        #expect(!s.changedOnDisk(.profiles))
    }

    /// Cost 10: another file of the folder changes nothing; a same-size rewrite in place
    /// (new modification date) is still seen.
    @Test func sameSizeRewriteSeenOtherFilesIgnored() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(profilesJSON, to: s.url(.profiles))
        s.load(.profiles)
        #expect(!s.checkForChange())
        try write("x", to: s.directory.appendingPathComponent(".DS_Store"))
        #expect(!s.checkForChange())
        let sameSize = profilesJSON.replacingOccurrences(of: "8080", with: "8090")
        #expect(sameSize.utf8.count == profilesJSON.utf8.count && sameSize != profilesJSON)
        let handle = try FileHandle(forWritingTo: s.url(.profiles))
        try handle.write(contentsOf: Data(sameSize.utf8))
        try handle.close()
        #expect(s.checkForChange())
        #expect(s.changedOnDisk(.profiles))
    }

    /// config.json is watched too (no merge: Overwrite or Reload).
    @Test func generalChangeIsFlaggedAndNeedsOverwrite() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.general)
        s.load(.profiles)
        try write(generalJSON, to: s.url(.general))
        #expect(s.checkForChange())
        #expect(s.changedOnDisk(.general))
        #expect(!s.changedOnDisk(.profiles))
        var mine = s.config
        mine.logs.maxLines = 500
        #expect(throws: ConfigStore.SaveError.fileChangedOnDisk) { try s.save(mine, .general) }
        try s.save(mine, .general, overwrite: true)
        #expect(!s.changedOnDisk(.general))
        #expect(s.config.logs.maxLines == 500)
        #expect(try Config.parse(try Data(contentsOf: s.url(.general)), as: .general, homeDirectory: home).logs.maxLines == 500)
    }

    /// The watcher may not have seen the edit yet: Save checks the file itself.
    @Test func saveChecksTheFileEvenBeforeTheWatcher() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.profiles)
        try write(profilesJSON, to: s.url(.profiles))
        #expect(throws: ConfigStore.SaveError.fileChangedOnDisk) { try s.save(s.config, .profiles) }
        #expect(s.changedOnDisk(.profiles))
    }

    @Test func overwriteReplacesAChangedProfilesFile() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.profiles)
        try write(profilesJSON, to: s.url(.profiles))
        var mine = s.config
        mine.profiles = [Config.Profile(name: "b", port: 9000, candidates: [.init(host: "y")])]
        try s.save(mine, .profiles, overwrite: true)
        #expect(!s.changedOnDisk(.profiles))
        let written = try Config.parse(try Data(contentsOf: s.url(.profiles)), as: .profiles, homeDirectory: home)
        #expect(written.profiles.map(\.name) == ["b"])
    }

    @Test func schemaIsKeptOnSave() throws {
        let dir = try TempDir()
        let s = store(dir)
        let schema = "https://example.org/profiles.schema.json"
        try write(#"{"$schema":"\#(schema)","version":1,"profiles":[]}"#, to: s.url(.profiles))
        try write(#"{"$schema":"general.json","version":1}"#, to: s.url(.general))
        s.load(.profiles)
        s.load(.general)
        var config = s.config
        config.profiles = [Config.Profile(name: "b", port: 9000, candidates: [.init(host: "y")])]
        config.logs.maxLines = 400
        try s.save(config, .profiles)
        try s.save(config, .general)
        #expect(Config.schema(in: try Data(contentsOf: s.url(.profiles))) == schema)
        #expect(Config.schema(in: try Data(contentsOf: s.url(.general))) == "general.json")
        #expect(try text(s.url(.profiles)).hasPrefix("{\n  \"$schema\" : \"\(schema)\","))
        // Still a valid file of its kind.
        _ = try Config.parse(try Data(contentsOf: s.url(.profiles)), as: .profiles, homeDirectory: home)
    }

    /// A file written without `$schema` (by hand) stays without.
    @Test func noSchemaIsAddedWhenAbsent() throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(#"{"version":1,"profiles":[]}"#, to: s.url(.profiles))
        s.load(.profiles)
        var config = s.config
        config.profiles = [Config.Profile(name: "b", port: 9000, candidates: [.init(host: "y")])]
        try s.save(config, .profiles)
        #expect(Config.schema(in: try Data(contentsOf: s.url(.profiles))) == nil)
    }

    @Test func reloadAppliesAndClearsTheFlag() throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.profiles)
        try write(profilesJSON, to: s.url(.profiles))
        _ = s.checkForChange()
        #expect(s.load(.profiles) == .loaded)
        #expect(!s.changedOnDisk(.profiles))
        #expect(s.config.profiles.map(\.name) == ["a"])
    }

    @Test func watchingFlagsAnExternalEdit() async throws {
        let dir = try TempDir()
        let s = store(dir)
        try write(profilesJSON, to: s.url(.profiles))
        s.load(.profiles)
        let loaded = s.config

        let counter = Counter()
        try s.startWatching(debounce: 0.05, queue: DispatchQueue(label: "test")) { counter.increment() }
        defer { s.stopWatching() }

        // Editors usually replace the file: atomic write = new file + rename.
        try Data(invalidProfilesJSON.utf8).write(to: s.url(.profiles), options: .atomic)
        #expect(await waitUntil { counter.value == 1 })
        #expect(s.changedOnDisk(.profiles))
        #expect(s.config == loaded && s.error(.profiles) == nil)
    }

    @Test func watchingFlagsAnEditInPlaceAfterTheFileWasReplaced() async throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.profiles)
        let counter = Counter()
        try s.startWatching(debounce: 0.05, queue: DispatchQueue(label: "test")) { counter.increment() }
        defer { s.stopWatching() }

        // Own save: atomic, a new file; then written in place, the folder does not change.
        var config = s.config
        config.profiles = [Config.Profile(name: "b", port: 9000, candidates: [.init(host: "y")])]
        try s.save(config, .profiles)
        try await Task.sleep(nanoseconds: 200_000_000)
        let handle = try FileHandle(forWritingTo: s.url(.profiles))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(profilesJSON.utf8))
        try handle.close()
        #expect(await waitUntil { counter.value == 1 })
        #expect(s.changedOnDisk(.profiles))
    }

    @Test func ownSaveDoesNotTriggerChange() async throws {
        let dir = try TempDir()
        let s = store(dir)
        s.load(.profiles)
        let counter = Counter()
        try s.startWatching(debounce: 0.05, queue: DispatchQueue(label: "test")) { counter.increment() }
        defer { s.stopWatching() }
        var config = s.config
        config.profiles = [Config.Profile(name: "b", port: 9000, candidates: [.init(host: "y")])]
        try s.save(config, .profiles)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(counter.value == 0)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    func increment() { lock.withLock { _value += 1 } }
    var value: Int { lock.withLock { _value } }
}

import Foundation
import Testing
@testable import GiftunnelCore

/// Three-way comparison of profiles.json (ARCHITECTURE §8.3): statuses, Save All, and
/// Save / Reload of one profile or network.
@Suite struct ProfilesSyncTests {
    private func p(_ name: String, _ port: Int = 8080, host: String = "gw", on network: String? = nil) -> Config.Profile {
        Config.Profile(name: name, port: port, candidates: [.init(host: host, whenNetwork: network)])
    }

    /// The reference, and the pending changes starting from it (same ids).
    private func start(_ profiles: [Config.Profile], networks: [String: Config.Network] = [:]) -> (Config, Config) {
        let reference = Config(profiles: profiles, networks: networks)
        return (reference, reference)
    }

    /// The file as read from disk: same content, new ids.
    private func disk(_ config: Config) -> Config {
        var copy = config
        for i in copy.profiles.indices { copy.profiles[i].id = UUID() }
        return copy
    }

    private func statuses(_ sync: ProfilesSync) -> [String: ProfilesSync.Status] {
        var out: [String: ProfilesSync.Status] = [:]
        for entry in sync.profiles { if let s = entry.status { out[entry.name] = s } }
        for entry in sync.networks { if let s = entry.status { out["network " + entry.name] = s } }
        return out
    }

    @Test func nothingChanged() {
        let (reference, mine) = start([p("a"), p("b")])
        let sync = ProfilesSync(reference: reference, mine: mine, disk: disk(reference))
        #expect(statuses(sync).isEmpty)
        #expect(!sync.hasStatus && !sync.hasConflict && !sync.orderChanged)
        #expect(sync.profiles.map(\.name) == ["a", "b"])
    }

    @Test func everyStatus() {
        let (reference, start) = start([p("edited"), p("deleted"), p("disk"), p("diskDeleted"), p("both"), p("same"),
                                        p("gone")])
        var mine = start
        mine.profiles[0].port = 9000
        mine.profiles.removeAll { $0.name == "deleted" || $0.name == "gone" }
        mine.profiles[mine.profiles.firstIndex { $0.name == "both" }!].port = 9001
        mine.profiles[mine.profiles.firstIndex { $0.name == "same" }!].port = 9002
        mine.profiles.append(p("new"))
        var file = disk(reference)
        file.profiles[2].port = 9100
        file.profiles.removeAll { $0.name == "diskDeleted" || $0.name == "gone" }
        file.profiles[file.profiles.firstIndex { $0.name == "both" }!].port = 9101
        file.profiles[file.profiles.firstIndex { $0.name == "same" }!].port = 9002
        file.profiles.append(p("diskOnly", 9999))
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)
        #expect(statuses(sync) == ["edited": .editedHere, "deleted": .deletedHere, "disk": .changedOnDisk,
                                   "diskDeleted": .deletedOnDisk, "both": .conflict, "same": .editedHere,
                                   "new": .newHere, "diskOnly": .onlyOnDisk])
        // Pending first (in their order), then deleted here, then only in the file; gone on
        // both sides: no row.
        #expect(sync.profiles.map(\.name) == ["edited", "disk", "diskDeleted", "both", "same", "new", "deleted", "diskOnly"])
        #expect(sync.conflicts == ["both"])
        #expect(ProfilesSync.Status.allCases.map(\.rawValue)
                == ["edited", "new", "deleted", "disk", "disk only", "disk deleted", "conflict"])
    }

    @Test func deletedHereAndChangedOnDiskIsAConflict() {
        let (reference, start) = start([p("a")])
        var mine = start
        mine.profiles = []
        var file = disk(reference)
        file.profiles[0].port = 9000
        #expect(statuses(ProfilesSync(reference: reference, mine: mine, disk: file)) == ["a": .conflict])
        // New here and in the file with another content: conflict; same content: new.
        mine.profiles = [p("n", 9001)]
        file.profiles = [p("a"), p("n", 9002)]
        #expect(statuses(ProfilesSync(reference: reference, mine: mine, disk: file)) == ["a": .deletedHere, "n": .conflict])
        file.profiles = [p("a"), p("n", 9001)]
        #expect(statuses(ProfilesSync(reference: reference, mine: mine, disk: file)) == ["a": .deletedHere, "n": .newHere])
    }

    @Test func aRenameHereKeepsTheProfile() {
        let (reference, start) = start([p("lab")])
        var mine = start
        mine.profiles[0].name = "lab2"
        let sync = ProfilesSync(reference: reference, mine: mine, disk: disk(reference))
        #expect(statuses(sync) == ["lab2": .editedHere])
        #expect(sync.profiles.count == 1 && sync.profiles[0].disk?.name == "lab")
    }

    @Test func aRenameByHandInTheFileIsMatched() {
        let (reference, mine) = start([p("lab"), p("x", 9000)])
        var file = disk(reference)
        file.profiles[0].name = "lab2"
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)
        #expect(statuses(sync) == ["lab": .changedOnDisk])
        // Renamed and changed: not matched (deleted from the file + only in the file).
        file.profiles[0].port = 9500
        #expect(statuses(ProfilesSync(reference: reference, mine: mine, disk: file))
                == ["lab": .deletedOnDisk, "lab2": .onlyOnDisk])
    }

    @Test func orderAndNetworks() {
        let (reference, start) = start([p("a"), p("b")], networks: ["home": .router(homeMac), "cafe": .wifi("Cafe")])
        var mine = start
        mine.profiles.reverse()
        mine.networks["home"] = .wifi("Home")
        mine.networks["new"] = .wifi("New")
        var file = disk(reference)
        file.networks["cafe"] = nil
        file.networks["office"] = .wifi("Office")
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)
        #expect(sync.orderChanged && sync.hasStatus)
        #expect(statuses(sync) == ["network home": .editedHere, "network new": .newHere,
                                   "network cafe": .deletedOnDisk, "network office": .onlyOnDisk])
    }

    @Test func invalidFileGivesNoDiskStatus() throws {
        let (reference, start) = start([p("a")])
        var mine = start
        mine.profiles[0].port = 9000
        let sync = ProfilesSync(reference: reference, mine: mine, disk: nil)
        #expect(statuses(sync) == ["a": .editedHere])
        #expect(throws: ProfilesSync.Refusal.self) { try sync.savingProfile(key: sync.profiles[0].key) }
        #expect(throws: ProfilesSync.Refusal.self) { try sync.reloadingProfile(key: sync.profiles[0].key) }
    }

    @Test func saveAllTakesEachSide() throws {
        let (reference, start) = start([p("a"), p("b"), p("c"), p("d")],
                                       networks: ["n1": .wifi("One"), "n2": .wifi("Two")])
        var mine = start
        mine.profiles[0].port = 9000                     // a: edited here
        mine.profiles.remove(at: 3)                      // d: deleted here
        mine.networks["n1"] = .wifi("Uno")
        var file = disk(reference)
        file.profiles[1].port = 9100                     // b: changed on disk
        file.profiles.remove(at: 2)                      // c: deleted on disk
        file.profiles.insert(p("e", 9200), at: 1)        // e: only on disk, after a
        file.networks["n2"] = .wifi("Dos")
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)
        let saved = try sync.savingAll()
        #expect(saved.profiles.map(\.name) == ["a", "e", "b"])
        #expect(saved.profiles.map(\.port) == [9000, 9200, 9100])
        #expect(saved.profiles[0].id == mine.profiles[0].id && saved.profiles[2].id == mine.profiles[1].id)
        #expect(saved.networks == ["n1": .wifi("Uno"), "n2": .wifi("Dos")])
    }

    @Test func saveAllIsRefusedWhileAConflictIsLeft() {
        let (reference, start) = start([p("a")])
        var mine = start
        mine.profiles[0].port = 9000
        var file = disk(reference)
        file.profiles[0].port = 9001
        #expect(throws: ProfilesSync.Refusal(message: "conflict on a: save or reload each first")) {
            try ProfilesSync(reference: reference, mine: mine, disk: file).savingAll()
        }
    }

    @Test func saveOneProfile() throws {
        let (reference, start) = start([p("a"), p("b"), p("c")], networks: ["home": .router(homeMac)])
        var mine = start
        mine.profiles[1].port = 9000                     // b edited here
        mine.profiles[2].port = 9001                     // c edited here, not saved
        mine.profiles.insert(p("new", 9002, on: "cafe"), at: 1)  // after a
        mine.networks["cafe"] = .wifi("Cafe")
        mine.profiles.removeAll { $0.name == "a" }      // a deleted here
        var file = disk(reference)
        file.profiles[0].port = 9100                     // a: changed on disk too (conflict)
        file.profiles.append(p("z", 9300))              // only on disk
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)

        let b = try sync.savingProfile(key: sync.entry(named: "b")!.key)
        #expect(b.file.profiles.map(\.name) == ["a", "b", "c", "z"])
        #expect(b.file.profiles.map(\.port) == [9100, 9000, 8080, 9300])
        #expect(b.inUse.profiles.map(\.port) == [8080, 9000, 8080])

        // New, inserted where its predecessor is: a is no longer pending, so first.
        let new = try sync.savingProfile(key: sync.entry(named: "new")!.key)
        #expect(new.file.profiles.map(\.name) == ["new", "a", "b", "c", "z"])
        #expect(new.file.networks["cafe"] == .wifi("Cafe"))
        #expect(new.inUse.profiles.map(\.name) == ["new", "a", "b", "c"])
        #expect(new.inUse.networks["cafe"] == .wifi("Cafe"))
        #expect(!new.file.profiles[0].automaticName)

        // Deleted here (in conflict): mine wins, removed from both.
        let a = try sync.savingProfile(key: sync.entry(named: "a")!.key)
        #expect(a.file.profiles.map(\.name) == ["b", "c", "z"])
        #expect(a.inUse.profiles.map(\.name) == ["b", "c"])

        // Only on disk: saving the pending version (none) removes it from the file.
        let z = try sync.savingProfile(key: sync.entry(named: "z")!.key)
        #expect(z.file.profiles.map(\.name) == ["a", "b", "c"])
        #expect(z.inUse == reference)
    }

    @Test func reloadOneProfile() throws {
        let (reference, start) = start([p("a"), p("b")], networks: [:])
        var mine = start
        mine.profiles[0].port = 9000                     // a edited here
        mine.profiles[1].port = 9001                     // b edited here
        mine.profiles.append(p("new"))                   // new here
        var file = disk(reference)
        file.profiles[0].port = 9100                     // a: conflict
        file.profiles.insert(p("z", 9300, on: "office"), at: 1)  // only on disk, after a
        file.networks["office"] = .wifi("Office")
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)

        let a = try sync.reloadingProfile(key: sync.entry(named: "a")!.key)
        #expect(a.mine.profiles.map(\.port) == [9100, 9001, 8080])
        #expect(a.mine.profiles[0].id == reference.profiles[0].id)
        #expect(a.inUse.profiles.map(\.port) == [9100, 8080])

        let z = try sync.reloadingProfile(key: sync.entry(named: "z")!.key)
        #expect(z.mine.profiles.map(\.name) == ["a", "z", "b", "new"])
        #expect(z.inUse.profiles.map(\.name) == ["a", "z", "b"])
        #expect(z.mine.networks["office"] == .wifi("Office") && z.inUse.networks["office"] == .wifi("Office"))

        // New here, not in the file: reloading drops it.
        let new = try sync.reloadingProfile(key: sync.entry(named: "new")!.key)
        #expect(new.mine.profiles.map(\.name) == ["a", "b"])
        #expect(new.inUse == reference)
    }

    @Test func saveAndReloadOneNetwork() throws {
        let (reference, start) = start([], networks: ["home": .router(homeMac)])
        var mine = start
        mine.networks["home"] = .wifi("Home")
        var file = disk(reference)
        file.networks["home"] = .wifi("House")
        let sync = ProfilesSync(reference: reference, mine: mine, disk: file)
        #expect(sync.conflicts == ["network home"])
        let saved = try sync.savingNetwork("home")
        #expect(saved.file.networks["home"] == .wifi("Home") && saved.inUse.networks["home"] == .wifi("Home"))
        let reloaded = try sync.reloadingNetwork("home")
        #expect(reloaded.mine.networks["home"] == .wifi("House") && reloaded.inUse.networks["home"] == .wifi("House"))
    }

    @Test func profileEqualityIgnoresTheID() {
        let a = p("a")
        var b = a
        b.id = UUID()
        #expect(a == b)
        var c = a
        c.automaticName = true
        #expect(a != c && ProfilesSync.same(a, c))
    }
}

/// `giftunnel diff`: one line per status (§8.3, §12).
@Suite struct SyncDiffLinesTests {
    private func p(_ name: String, _ port: Int) -> Config.Profile {
        Config.Profile(name: name, port: port, candidates: [.init(host: "gw")])
    }

    @Test func everyStatusHasItsWord() {
        let reference = Config(profiles: [p("a", 8080), p("b", 8081), p("c", 8082)], networks: ["home": .wifi("Home")])
        var mine = reference
        mine.profiles[0].port = 9000                       // a edited
        mine.profiles[1].port = 9001                       // b conflict
        var disk = reference
        for i in disk.profiles.indices { disk.profiles[i].id = UUID() }
        disk.profiles[1].port = 9101
        disk.profiles[2].port = 9102                       // c changed on disk
        disk.profiles.append(p("z", 9300))                 // only on disk
        disk.networks["home"] = nil                        // deleted on disk
        let lines = ConfigDiff.lines(ProfilesSync(reference: reference, mine: mine, disk: disk))
        #expect(lines == [
            "edited       a  port 9000, hosts gw  (in use: port 8080, hosts gw)",
            "conflict     b  here: port 9001, hosts gw  disk: port 9101, hosts gw",
            "disk         c  port 9102, hosts gw  (in use: port 8082, hosts gw)",
            "disk only    z  port 9300, hosts gw",
            "disk deleted network home",
        ])
    }

    @Test func orderAndRenameInTheFile() {
        let reference = Config(profiles: [p("a", 8080), p("b", 8081)])
        var mine = reference
        mine.profiles.reverse()
        var disk = reference
        disk.profiles[0].name = "a2"
        #expect(ConfigDiff.lines(ProfilesSync(reference: reference, mine: mine, disk: disk)) == [
            "disk         a (named a2 in the file)  port 8080, hosts gw  (in use: port 8080, hosts gw)",
            "order        b, a",
        ])
    }
}

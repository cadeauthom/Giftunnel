import Foundation
import Testing
@testable import GiftunnelCore

/// `frontdoor` with auto connect (auto restart, not interactive), on 8080 like `cluster`.
private let frontdoor: Config.Profile = {
    var p = Harness.frontdoor
    p.autoConnect = true
    p.interactive = false
    return p
}()

private let lab: Config.Profile = {
    var p = Harness.lab
    p.autoRestart = true
    p.autoConnect = true
    p.interactive = false
    return p
}()

private let config = Config(profiles: [frontdoor, Harness.cluster, lab])

private func tempStore() -> StateStore {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gt-ac-\(UUID().uuidString)")
    return StateStore(fileURL: folder.appendingPathComponent("state.json"))
}

/// Stops remembered in state.json (ARCHITECTURE §6.5).
@Suite struct AutoConnectMemoryTests {
    @Test func everyAutoConnectProfileStartsAtLaunchInConfigOrder() {
        let memory = AutoConnectMemory(store: tempStore(), logger: RecordingLogger())
        #expect(memory.profilesAtLaunch(in: config) == ["frontdoor", "lab"])
    }

    @Test func aUserStopIsRememberedUntilAManualStart() throws {
        let store = tempStore()
        let memory = AutoConnectMemory(store: store, logger: RecordingLogger())
        memory.userStopped(frontdoor)
        #expect(memory.profilesAtLaunch(in: config) == ["lab"])
        // Written to disk: the next launch reads it.
        let next = StateStore(fileURL: store.fileURL)
        #expect(next.load() == .loaded)
        #expect(next.state.stoppedProfiles == ["frontdoor"])

        memory.userStarted(frontdoor)
        #expect(memory.profilesAtLaunch(in: config) == ["frontdoor", "lab"])
        #expect(store.state.stoppedProfiles.isEmpty)
    }

    @Test func stopOfAProfileWithoutAutoConnectIsNotRemembered() {
        let store = tempStore()
        AutoConnectMemory(store: store, logger: RecordingLogger()).userStopped(Harness.cluster)
        #expect(store.state.stoppedProfiles.isEmpty)
    }

    @Test func removedOrRenamedProfilesLoseTheirMark() throws {
        let store = tempStore()
        let memory = AutoConnectMemory(store: store, logger: RecordingLogger())
        memory.userStopped(frontdoor)
        memory.userStopped(lab)
        var renamed = config
        renamed.profiles[0].name = "office"
        memory.prune(renamed)
        #expect(store.state.stoppedProfiles == ["lab"])
    }

    /// Several `autoConnect` profiles on one port: one starts at launch, the last started
    /// by hand there, else the first in config order (§6.5).
    @Test func onePerPortAtLaunchTheLastStartedByHand() throws {
        var other = frontdoor
        other.name = "office"
        let shared = Config(profiles: [frontdoor, other, lab])
        let store = tempStore()
        let memory = AutoConnectMemory(store: store, logger: RecordingLogger())
        #expect(memory.profilesAtLaunch(in: shared) == ["frontdoor", "lab"])

        memory.userStarted(other)
        #expect(memory.profilesAtLaunch(in: shared) == ["office", "lab"])
        let next = StateStore(fileURL: store.fileURL)
        #expect(next.load() == .loaded)
        #expect(next.state.lastAutoConnect == ["8080": "office"])
        #expect(AutoConnectMemory(store: next, logger: RecordingLogger()).lastStarted == [8080: "office"])

        // The last one stopped: nothing starts on its port, not the other one.
        memory.userStopped(other)
        #expect(memory.profilesAtLaunch(in: shared) == ["lab"])
    }

    /// Starting a profile on a port taken by another one stops that one for the user.
    @Test func aSwitchStopsTheProfileReplaced() {
        var other = frontdoor
        other.name = "office"
        let shared = Config(profiles: [frontdoor, other])
        let store = tempStore()
        let memory = AutoConnectMemory(store: store, logger: RecordingLogger())
        memory.userStarted(other, replacing: frontdoor)
        #expect(store.state.stoppedProfiles == ["frontdoor"])
        #expect(memory.profilesAtLaunch(in: shared) == ["office"])

        memory.userStarted(frontdoor, replacing: other)
        #expect(store.state.stoppedProfiles == ["office"])
        #expect(memory.profilesAtLaunch(in: shared) == ["frontdoor"])

        // Restarting the same profile stops nothing.
        memory.userStarted(frontdoor, replacing: frontdoor)
        #expect(store.state.stoppedProfiles == ["office"])
    }

    @Test func aProfileWithoutAutoConnectIsNotTheLastOfItsPort() {
        let store = tempStore()
        AutoConnectMemory(store: store, logger: RecordingLogger()).userStarted(Harness.cluster)
        #expect(store.state.lastAutoConnect.isEmpty)
    }

    @Test func removedOrRenamedProfilesAreNotTheLastOfTheirPort() {
        let store = tempStore()
        let memory = AutoConnectMemory(store: store, logger: RecordingLogger())
        memory.userStarted(frontdoor)
        memory.userStarted(lab)
        var renamed = config
        renamed.profiles[0].name = "office"
        memory.prune(renamed)
        #expect(store.state.lastAutoConnect == [String(lab.port): "lab"])
    }

    /// The key is optional: a state file of an earlier build still loads, and an empty
    /// list is not written.
    @Test func stateKeysAreOptional() throws {
        let store = tempStore()
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(#"{"tunnels":[],"version":2}"#.utf8).write(to: store.fileURL)
        #expect(store.load() == .loaded)
        #expect(store.state.stoppedProfiles.isEmpty)
        #expect(store.state.lastAutoConnect.isEmpty)
        try store.removeAll()
        let text = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
        #expect(!text.contains("stoppedProfiles") && !text.contains("lastAutoConnect"))
    }
}

/// Start at launch: after the network, dropped by a manual start or stop (§6.5).
@Suite struct StartAtLaunchTests {
    private func setUp(firstPath: Bool) -> (Harness, SystemEventHandler) {
        let h = Harness(config: config)
        let handler = SystemEventHandler(supervisor: h.supervisor, scheduler: h.scheduler, logger: h.logger)
        if firstPath { handler.handle(.networkPath(satisfied: true, primaryInterface: "en0")) }
        return (h, handler)
    }

    @Test func networkAlreadyUpStartsAtOnce() {
        let (h, handler) = setUp(firstPath: true)
        handler.autoConnectAtLaunch(["frontdoor", "lab"])
        #expect(h.launcher.launched.count == 2)
        #expect(h.logger.messages.filter { $0 == "start at launch" }.count == 2)
        #expect(h.supervisor.profile(on: 8080)?.name == "frontdoor")
    }

    @Test func waitsForTheFirstNetworkPath() {
        let (h, handler) = setUp(firstPath: false)
        handler.autoConnectAtLaunch(["frontdoor"])
        #expect(h.launcher.launched.isEmpty)
        #expect(h.logger.contains("start at launch: waiting for the network (frontdoor)"))
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        #expect(h.launcher.launched.count == 1)
    }

    @Test func waitsWithoutLimitWhileTheNetworkIsDown() {
        let (h, handler) = setUp(firstPath: false)
        handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        handler.autoConnectAtLaunch(["frontdoor"])
        h.scheduler.advance(3600)
        #expect(h.launcher.launched.isEmpty)
        #expect(h.state() == .stopped)  // no alert meanwhile
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        h.scheduler.advance(2)
        #expect(h.launcher.launched.count == 1)
    }

    @Test func aManualStopOrStartOfThePortDropsIt() {
        let (h, handler) = setUp(firstPath: false)
        handler.autoConnectAtLaunch(["frontdoor", "lab"])
        h.supervisor.stop(port: 8080)                 // frontdoor dropped
        h.supervisor.start(Harness.lab)               // lab started by hand, dropped
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        #expect(h.launcher.launched.count == 1)       // the manual start only
        #expect(!h.logger.messages.contains("start at launch"))
    }

    @Test func stopAllDropsEveryPendingStart() {
        let (h, handler) = setUp(firstPath: false)
        handler.autoConnectAtLaunch(["frontdoor", "lab"])
        h.supervisor.stopActive()
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        #expect(h.launcher.launched.isEmpty)
    }

    @Test func aProfileThatLostAutoConnectMeanwhileIsSkipped() {
        let (h, handler) = setUp(firstPath: false)
        handler.autoConnectAtLaunch(["frontdoor"])
        var edited = config
        edited.profiles[0].autoConnect = false
        h.supervisor.updateConfig(edited)
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        #expect(h.launcher.launched.isEmpty)
        #expect(h.logger.contains("start at launch skipped: frontdoor no longer has auto connect"))
    }

    @Test func notWhileAsleep() {
        let (h, handler) = setUp(firstPath: true)
        handler.handle(.willSleep)
        handler.autoConnectAtLaunch(["frontdoor"])
        #expect(h.launcher.launched.isEmpty)
        h.scheduler.advance(60)
        handler.handle(.didWake)
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        h.scheduler.advance(2)
        #expect(h.launcher.launched.count == 1)
    }
}

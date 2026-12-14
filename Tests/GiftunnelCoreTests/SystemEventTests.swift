import Foundation
import Testing
@testable import GiftunnelCore

@Suite struct CutPolicyTests {
    private func cutOn(_ change: (inout Config.CutOn) -> Void = { _ in }) -> Config.CutOn {
        var c = Config.CutOn()
        change(&c)
        return c
    }

    @Test func sleepThreshold15() {
        let c = cutOn()
        #expect(CutPolicy.sleepCut(duration: 14 * 60, cutOn: c) == nil)
        #expect(CutPolicy.sleepCut(duration: 15 * 60, cutOn: c) == nil)
        #expect(CutPolicy.sleepCut(duration: 16 * 60, cutOn: c) == .sleep(thresholdMinutes: 15))
    }

    @Test func sleepThresholdZeroCutsAnySleep() {
        let c = cutOn { $0.sleepLongerThanMinutes = 0 }
        #expect(CutPolicy.sleepCut(duration: 1, cutOn: c) == .sleep(thresholdMinutes: 0))
        #expect(CutPolicy.sleepCut(duration: 0, cutOn: c) == nil)
    }

    @Test func sleepThresholdNullNeverCuts() {
        let c = cutOn { $0.sleepLongerThanMinutes = nil }
        #expect(CutPolicy.sleepCut(duration: 24 * 3600, cutOn: c) == nil)
    }

    @Test func lockAndScreensaverRespectTheirFlags() {
        #expect(CutPolicy.eventCut(.screenLocked, cutOn: cutOn()) == nil)
        #expect(CutPolicy.eventCut(.screensaverStarted, cutOn: cutOn()) == nil)
        #expect(CutPolicy.eventCut(.screenLocked, cutOn: cutOn { $0.screenLock = true }) == .screenLock)
        #expect(CutPolicy.eventCut(.screensaverStarted, cutOn: cutOn { $0.screensaver = true }) == .screensaver)
        let all = cutOn { $0.screenLock = true; $0.screensaver = true }
        #expect(CutPolicy.eventCut(.screenUnlocked, cutOn: all) == nil)
        #expect(CutPolicy.eventCut(.screensaverStopped, cutOn: all) == nil)
    }

    @Test func userSwitch() {
        #expect(CutPolicy.eventCut(.userSwitchedOut, cutOn: cutOn()) == .userSwitch)
        #expect(CutPolicy.eventCut(.userSwitchedOut, cutOn: cutOn { $0.userSwitch = false }) == nil)
        #expect(CutPolicy.eventCut(.userSwitchedIn, cutOn: cutOn()) == nil)
    }

    @Test func networkChangeOnlyComparesWhenSatisfied() {
        let home = NetworkFingerprint(interface: "en0", gatewayMac: homeMac)
        let away = NetworkFingerprint(interface: "en0", gatewayMac: otherMac)
        let none = NetworkFingerprint(interface: nil, gatewayMac: nil)
        #expect(CutPolicy.networkCut(recorded: home, current: away, pathSatisfied: true, cutOn: cutOn()))
        #expect(!CutPolicy.networkCut(recorded: home, current: home, pathSatisfied: true, cutOn: cutOn()))
        #expect(!CutPolicy.networkCut(recorded: home, current: none, pathSatisfied: false, cutOn: cutOn()))
        #expect(!CutPolicy.networkCut(recorded: nil, current: away, pathSatisfied: true, cutOn: cutOn()))
        #expect(!CutPolicy.networkCut(recorded: home, current: away, pathSatisfied: true,
                                      cutOn: cutOn { $0.networkChange = false }))
    }
}

/// Harness + handler. The handler receives a first (immediate) path update for en0.
private final class EventHarness {
    let h: Harness
    let handler: SystemEventHandler

    init(cutOn: Config.CutOn = Config.CutOn(), autoConnect: Bool = false) {
        var config = Config(profiles: [Harness.frontdoor, Harness.cluster, Harness.lab])
        config.cutOn = cutOn
        config.profiles[0].autoConnect = autoConnect  // frontdoor
        h = Harness(config: config)
        handler = SystemEventHandler(supervisor: h.supervisor, scheduler: h.scheduler, logger: h.logger)
        handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
    }

    func runFrontdoor() {
        h.supervisor.start(Harness.frontdoor)
        h.becomeReady()
    }

    func sleep(minutes: Double) {
        handler.handle(.willSleep)
        h.scheduler.advance(minutes * 60)
        handler.handle(.didWake)
    }
}

@Suite struct SystemEventHandlerTests {
    @Test func shortSleepKeepsTunnel() {
        let e = EventHarness()
        e.runFrontdoor()
        e.sleep(minutes: 5)
        #expect(e.h.isRunning)
        #expect(e.h.logger.contains("did wake after 5 min"))
    }

    @Test func longSleepCutsAllActiveTunnels() {
        let e = EventHarness()
        e.runFrontdoor()
        e.h.supervisor.start(Harness.lab)  // starting
        e.sleep(minutes: 16)
        #expect(e.h.state(8080) == .cut(reason: .sleep(thresholdMinutes: 15)))
        #expect(e.h.state(8081) == .cut(reason: .sleep(thresholdMinutes: 15)))
        #expect(e.h.logger.messages.contains("cut: sleep > 15 min"))
    }

    @Test func cutDoesNotApplyToStoppedFailedOrCut() {
        let e = EventHarness()
        e.h.probe.listening = [8080]
        e.h.supervisor.start(Harness.frontdoor)          // failed (port in use)
        e.h.probe.listening = []
        e.h.supervisor.start(Harness.lab)
        e.h.becomeReady(8081)
        e.h.supervisor.stop(port: 8081)                  // stopped
        e.h.probe.listening.remove(8081)
        e.sleep(minutes: 60)
        #expect(e.h.state(8080) == .failed(reason: "Port 8080 already in use"))
        #expect(e.h.state(8081) == .stopped)
        e.h.supervisor.start(Harness.lab)
        e.h.becomeReady(8081)
        e.handler.handle(.userSwitchedOut)               // cut
        e.handler.handle(.userSwitchedOut)               // already cut: unchanged
        #expect(e.h.state(8081) == .cut(reason: .userSwitch))
    }

    @Test func exitDuringSleepIsHandledAfterWake() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.h.sshDies()
        e.h.scheduler.advance(5 * 60)
        #expect(e.h.launcher.launched.count == 1)
        e.handler.handle(.didWake)
        #expect(e.h.supervisor.isSuspended)       // waits for a path update after the wake
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.state() == .reconnecting(host: "gw"))
        e.h.scheduler.advance(2)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func unlockWhileAsleepRunsTheMissedWake() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.h.sshDies()
        e.h.scheduler.advance(5 * 60)
        // did-wake never arrives; the user unlocks the screen.
        e.handler.handle(.screenUnlocked)
        #expect(!e.handler.isAsleep)
        #expect(e.h.logger.contains("screen unlocked while asleep: did-wake missed, waking now"))
        #expect(e.h.logger.contains("did wake after 5 min"))
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(4)
        #expect(!e.h.supervisor.isSuspended)
        #expect(e.h.launcher.launched.count == 2)
    }

    /// The real did-wake coming after a missed wake was run (unlock) starts a new wait
    /// for the network: the first one is dropped, not run a second time.
    @Test func lateDidWakeReplacesTheWaitOfTheMissedWake() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(5 * 60)
        e.handler.handle(.screenUnlocked)
        e.h.scheduler.advance(10)
        e.handler.handle(.didWake)
        e.h.scheduler.advance(60)
        #expect(e.h.logger.messages.filter { $0.contains("no network 30 s after wake") }.count == 1)
    }

    @Test func userSwitchBackWhileAsleepRunsTheMissedWake() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.h.scheduler.advance(20 * 60)
        e.handler.handle(.userSwitchedIn)
        #expect(!e.handler.isAsleep)
        #expect(e.h.state() == .cut(reason: .sleep(thresholdMinutes: 15)))
    }

    @Test func unlockAfterANormalWakeChangesNothing() {
        let e = EventHarness()
        e.runFrontdoor()
        e.sleep(minutes: 5)
        e.handler.handle(.screenUnlocked)
        #expect(!e.h.logger.contains("did-wake missed"))
        #expect(e.h.isRunning)
    }

    @Test func pathUpdateFromBeforeSleepIsIgnoredAfterWake() {
        let e = EventHarness()
        e.runFrontdoor()
        // A path update arrives just before the sleep, with no default route yet.
        e.h.network.currentGateway = nil
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.handler.handle(.willSleep)
        e.h.scheduler.advance(60)
        e.handler.handle(.didWake)
        e.h.scheduler.advance(2)
        #expect(e.h.isRunning)                    // not cut on a stale, address-less path
        e.h.atHome()
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.isRunning)
        #expect(!e.h.supervisor.isSuspended)
    }

    @Test func exitWithoutNetworkIsCutThenRelaunchedWhenTheSameNetworkIsBack() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(2)
        #expect(e.h.supervisor.suspendCause == .noNetwork)
        e.h.sshDies()
        #expect(e.h.state() == .cut(reason: .networkLost))
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.state() == .reconnecting(host: "gw"))
        e.h.scheduler.advance(2)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func sleepSuspendsAsSleepEvenWithoutNetwork() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        #expect(e.h.supervisor.suspendCause == .sleep)
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(2)
        #expect(e.h.supervisor.suspendCause == .sleep)
    }

    @Test func noPathUpdateAfterWakeResumesAfter30s() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.h.sshDies()
        e.h.scheduler.advance(60)
        e.handler.handle(.didWake)
        e.h.scheduler.advance(29)
        #expect(e.h.supervisor.isSuspended)
        e.h.scheduler.advance(1)
        #expect(!e.h.supervisor.isSuspended)
        #expect(e.h.state() == .reconnecting(host: "gw"))
    }

    @Test func exitDuringLongSleepIsCutNotRelaunched() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.h.sshDies()
        e.h.scheduler.advance(20 * 60)
        e.handler.handle(.didWake)
        e.h.scheduler.advance(60)  // 30 s wake timeout: queued exit handled, already cut
        #expect(e.h.state() == .cut(reason: .sleep(thresholdMinutes: 15)))
        #expect(e.h.launcher.launched.count == 1)
    }

    @Test func wakeWaitsForNetworkThenAppliesNetworkRule() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(5 * 60)
        e.handler.handle(.didWake)
        #expect(e.h.isRunning)                    // waiting for the network
        e.h.outside()
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)                  // debounce
        #expect(e.h.state() == .cut(reason: .networkChange))
        #expect(e.h.logger.contains("network changed: en0 gateway 00:00:5e:00:53:01 → en0 gateway 00:00:5e:00:53:99"))
    }

    @Test func wakeOnSameNetworkProcessesQueuedExit() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.sshDies()
        e.h.scheduler.advance(5 * 60)
        e.handler.handle(.didWake)
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.state() == .reconnecting(host: "gw"))
    }

    @Test func networkStillMissingAfter30sKeepsSuspension() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.willSleep)
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.sshDies()
        e.h.scheduler.advance(5 * 60)
        e.handler.handle(.didWake)
        e.h.scheduler.advance(30)
        #expect(e.h.logger.contains("no network 30 s after wake"))
        #expect(e.h.supervisor.isSuspended)
        #expect(e.h.launcher.launched.count == 1)
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(!e.h.supervisor.isSuspended)
        #expect(e.h.state() == .reconnecting(host: "gw"))
    }

    @Test func networkChangeWhileRunningCuts() {
        let e = EventHarness()
        e.runFrontdoor()
        e.h.behindVPN()
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "utun4"))
        #expect(e.h.isRunning)                    // debounced
        e.h.scheduler.advance(2)
        #expect(e.h.state() == .cut(reason: .networkChange))
        #expect(e.h.logger.contains("network: utun4 gateway not identified"))
    }

    @Test func networkChangeIgnoredWhenRuleOff() {
        var cutOn = Config.CutOn()
        cutOn.networkChange = false
        let e = EventHarness(cutOn: cutOn)
        e.runFrontdoor()
        e.h.outside()
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.isRunning)
    }

    @Test func transientWifiDropWithSameNetworkIsNotAChange() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(1)
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.isRunning)
        #expect(!e.h.supervisor.isSuspended)
    }

    @Test func pathLossSuspendsAndQueuesExit() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(2)
        #expect(e.h.supervisor.isSuspended)
        e.h.sshDies()
        e.h.scheduler.advance(10)
        #expect(e.h.launcher.launched.count == 1)
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.state() == .reconnecting(host: "gw"))
    }

    @Test func lockScreensaverUserSwitchFollowFlags() {
        let e = EventHarness()
        e.runFrontdoor()
        e.handler.handle(.screenLocked)
        e.handler.handle(.screensaverStarted)
        #expect(e.h.isRunning)
        e.handler.handle(.userSwitchedOut)
        #expect(e.h.state() == .cut(reason: .userSwitch))

        var all = Config.CutOn()
        all.screenLock = true
        let locked = EventHarness(cutOn: all)
        locked.runFrontdoor()
        locked.handler.handle(.screenLocked)
        #expect(locked.h.state() == .cut(reason: .screenLock))
    }

    @Test func everyEventIsLogged() {
        let e = EventHarness()
        for event: SystemEvent in [.screenLocked, .screenUnlocked, .screensaverStarted, .screensaverStopped,
                                   .userSwitchedOut, .userSwitchedIn] {
            e.handler.handle(event)
        }
        e.sleep(minutes: 0.5)
        #expect(e.h.logger.entries.filter { $0.tag == .system }.map(\.message) == [
            "network: en0 gateway \(homeMac)",
            "screen locked", "screen unlocked", "screensaver started", "screensaver stopped",
            "user switched out", "user switched in", "will sleep", "did wake after 30 s",
        ])
        #expect(e.h.logger.entries.filter { $0.tag == .system }.allSatisfy { $0.source == .syst })
    }
}

/// Profile option `autoConnect` (ARCHITECTURE §6.4), on for frontdoor only.
@Suite struct AutoConnectRetryTests {
    /// frontdoor ends `failed("all candidates failed")`, port free.
    private func failFrontdoor(_ e: EventHarness) {
        e.h.supervisor.start(Harness.frontdoor)
        e.h.launcher.last?.exit(255)
        e.h.launcher.last?.exit(255)
    }

    private func networkBack(_ e: EventHarness, _ interface: String = "en0") {
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(2)
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: interface))
        e.h.scheduler.advance(2)
    }

    @Test func offByDefault() {
        let e = EventHarness()
        failFrontdoor(e)
        networkBack(e)
        #expect(e.h.launcher.launched.count == 2)
        #expect(e.h.state() == .failed(reason: "all candidates failed"))
    }

    @Test func networkBackRetriesOnceThenWaitsForTheNextReconnection() {
        let e = EventHarness(autoConnect: true)
        failFrontdoor(e)
        networkBack(e)
        #expect(e.h.launcher.launched.count == 3)
        #expect(e.h.logger.contains("retry on reconnect"))
        e.h.launcher.last?.exit(255)
        e.h.launcher.last?.exit(255)
        #expect(e.h.state() == .failed(reason: "all candidates failed"))
        // Same network, nothing new: no retry, however long.
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(3600)
        #expect(e.h.launcher.launched.count == 4)
        // Next reconnection: one more try, which succeeds.
        networkBack(e)
        e.h.becomeReady()
        #expect(e.h.isRunning)
    }

    /// frontdoor failed on 8080, then moved to 8081 where lab runs: no retry, lab untouched.
    @Test func profileMovedToAnotherPortIsNotRetried() {
        let e = EventHarness(autoConnect: true)
        failFrontdoor(e)
        e.h.supervisor.start(Harness.lab)
        e.h.becomeReady(8081)
        var config = e.h.supervisor.config
        config.profiles[0].port = 8081
        e.h.supervisor.updateConfig(config)
        networkBack(e)
        #expect(e.h.state(8081).isActive)
        #expect(e.h.supervisor.profile(on: 8081)?.name == "lab")
        #expect(e.h.launcher.launched.count == 3)  // 2 frontdoor candidates + lab
        #expect(e.h.logger.contains("no retry on reconnect: profile moved to port 8081"))
    }

    @Test func periodicRetryEvery10Minutes() {
        let e = EventHarness(autoConnect: true)
        e.handler.startPeriodicRetry()
        failFrontdoor(e)
        e.h.scheduler.advance(599)
        #expect(e.h.launcher.launched.count == 2)
        e.h.scheduler.advance(1)
        #expect(e.h.launcher.launched.count == 3)
        #expect(e.h.logger.contains("retry every 10 min"))
        e.h.launcher.last?.exit(255)
        e.h.launcher.last?.exit(255)
        #expect(e.h.state() == .failed(reason: "all candidates failed"))
        e.h.scheduler.advance(600)
        e.h.becomeReady()
        #expect(e.h.isRunning)
        // Running: nothing to retry.
        e.h.scheduler.advance(600)
        #expect(e.h.launcher.launched.count == 5)
    }

    @Test func periodicRetryNeedsAutoConnect() {
        let e = EventHarness()
        e.handler.startPeriodicRetry()
        failFrontdoor(e)
        e.h.scheduler.advance(1200)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test(arguments: [SystemEvent.screenLocked, .screensaverStarted, .userSwitchedOut])
    func noPeriodicRetryWhileAway(_ event: SystemEvent) {
        let e = EventHarness(autoConnect: true)
        e.handler.startPeriodicRetry()
        failFrontdoor(e)
        e.handler.handle(event)
        e.h.scheduler.advance(1200)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func noPeriodicRetryWithoutNetworkOrAsleep() {
        let e = EventHarness(autoConnect: true)
        e.handler.startPeriodicRetry()
        failFrontdoor(e)
        e.handler.handle(.networkPath(satisfied: false, primaryInterface: nil))
        e.h.scheduler.advance(600)
        #expect(e.h.launcher.launched.count == 2)
        e.handler.handle(.willSleep)
        e.h.scheduler.advance(600)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func screensaverStoppedAllowsThePeriodicRetryAgain() {
        let e = EventHarness(autoConnect: true)
        e.handler.startPeriodicRetry()
        failFrontdoor(e)
        e.handler.handle(.screensaverStarted)
        e.h.scheduler.advance(600)
        e.handler.handle(.screensaverStopped)
        #expect(e.h.launcher.launched.count == 2)
        e.h.scheduler.advance(600)
        #expect(e.h.launcher.launched.count == 3)
    }

    @Test func noRetryOnTheStartupPath() {
        let e = EventHarness(autoConnect: true)
        failFrontdoor(e)
        e.h.scheduler.advance(10)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func networkChangeCutsThenRetries() {
        let e = EventHarness(autoConnect: true)
        e.runFrontdoor()
        let old = e.h.launcher.launched[0]
        old.exitsOnTerminate = false              // like ssh: exits a moment after SIGTERM
        e.h.behindVPN()
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "utun4"))
        e.h.scheduler.advance(2)
        // Cut, then retried at once: the port is held by its own exiting ssh.
        #expect(e.h.logger.contains("cut: network change"))
        #expect(e.h.logger.contains("retry on reconnect"))
        e.h.probe.listening.remove(8080)
        old.exit(143)
        e.h.scheduler.advance(1)
        #expect(e.h.launcher.launched.count == 2)
        #expect(e.h.state().isActive)
    }

    @Test func wakeRetriesOnceTheNetworkIsBack() {
        let e = EventHarness(autoConnect: true)
        e.runFrontdoor()
        e.sleep(minutes: 60)                       // cut: sleep > 15 min
        #expect(e.h.state() == .cut(reason: .sleep(thresholdMinutes: 15)))
        e.h.probe.listening.remove(8080)
        e.h.scheduler.advance(1)
        #expect(e.h.launcher.launched.count == 1)  // waits for the network after the wake
        e.handler.handle(.networkPath(satisfied: true, primaryInterface: "en0"))
        e.h.scheduler.advance(2)
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func unlockAndUserSwitchBackRetry() {
        let e = EventHarness(autoConnect: true)
        e.runFrontdoor()
        e.handler.handle(.userSwitchedOut)        // cut
        e.h.probe.listening.remove(8080)
        e.h.scheduler.advance(1)
        e.handler.handle(.userSwitchedIn)
        #expect(e.h.launcher.launched.count == 2)
        e.h.becomeReady()
        e.handler.handle(.screenUnlocked)         // nothing in alert: nothing to do
        #expect(e.h.launcher.launched.count == 2)
    }

    @Test func busyPortIsNotRetried() {
        let e = EventHarness(autoConnect: true)
        e.h.probe.listening = [8080]
        e.h.supervisor.start(Harness.frontdoor)   // failed: port in use
        networkBack(e)
        #expect(e.h.launcher.launched.isEmpty)
        #expect(e.h.state() == .failed(reason: "Port 8080 already in use"))
    }

    @Test func onlyProfilesWithTheOptionAreRetried() {
        let e = EventHarness(autoConnect: true)
        failFrontdoor(e)
        e.h.supervisor.start(Harness.lab)
        e.h.launcher.last?.exit(255)
        #expect(e.h.state(8081) == .failed(reason: "all candidates failed"))
        networkBack(e)
        #expect(e.h.launcher.hosts.filter { $0 == "lab-gateway" }.count == 1)
        #expect(e.h.state(8080).isActive)
        #expect(e.h.state(8081) == .failed(reason: "all candidates failed"))
    }

    @Test func profileRemovedFromTheConfigIsNotRetried() {
        let e = EventHarness(autoConnect: true)
        failFrontdoor(e)
        var config = e.h.supervisor.config
        config.profiles.removeAll { $0.name == "frontdoor" }
        e.h.supervisor.updateConfig(config)
        networkBack(e)
        #expect(e.h.launcher.launched.count == 2)
    }
}

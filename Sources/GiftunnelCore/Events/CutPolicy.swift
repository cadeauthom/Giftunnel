import Foundation

/// Global cut rules from `cutOn` (ARCHITECTURE §6.2). Pure functions.
enum CutPolicy {
    /// Reason to cut every active tunnel after a sleep of `duration`, if any.
    /// `0` = any sleep, `nil` = never.
    static func sleepCut(duration: TimeInterval, cutOn: Config.CutOn) -> CutReason? {
        guard let minutes = cutOn.sleepLongerThanMinutes, duration > TimeInterval(minutes * 60) else {
            return nil
        }
        return .sleep(thresholdMinutes: minutes)
    }

    /// Reason to cut every active tunnel for a discrete event (lock, screensaver,
    /// user switch), if its flag is on.
    static func eventCut(_ event: SystemEvent, cutOn: Config.CutOn) -> CutReason? {
        switch event {
        case .screenLocked: return cutOn.screenLock ? .screenLock : nil
        case .screensaverStarted: return cutOn.screensaver ? .screensaver : nil
        case .userSwitchedOut: return cutOn.userSwitch ? .userSwitch : nil
        default: return nil
        }
    }

    /// True if a tunnel whose network was `recorded` at `running` must be cut.
    /// Only compares when the path is satisfied: a missing network is not a change.
    static func networkCut(
        recorded: NetworkFingerprint?, current: NetworkFingerprint, pathSatisfied: Bool, cutOn: Config.CutOn
    ) -> Bool {
        guard cutOn.networkChange, pathSatisfied, let recorded else { return false }
        return recorded != current
    }
}

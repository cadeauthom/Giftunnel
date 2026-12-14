import Foundation
import GiftunnelCore
import UserNotifications

/// macOS notifications about tunnels (ARCHITECTURE §8.4): what to say is decided by
/// `TunnelNotice` (core); this posts it. The permission is asked when notifications are
/// turned on (`notifications.enabled`), not before.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let log: EventLog
    private var center: UNUserNotificationCenter { .current() }
    /// The refusal is logged once per launch.
    private var deniedLogged = false

    init(log: EventLog) {
        self.log = log
        super.init()
        center.delegate = self
    }

    /// Asks macOS for the permission when notifications are on and it was never asked.
    func requestIfNeeded(_ config: Config) {
        guard config.notifications.enabled else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                let detail = error.map { " (\($0.localizedDescription))" } ?? ""
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.log.info(.system, "notifications: \(granted ? "allowed" : "not allowed")\(detail)", from: .syst)
                    }
                }
            }
        }
    }

    /// Posts the notification due for `transition`, if any.
    func post(_ transition: TunnelTransition, settings: Config.Notifications) {
        guard let notice = TunnelNotice.notice(for: transition, settings: settings) else { return }
        center.getNotificationSettings { current in
            let allowed = current.authorizationStatus == .authorized || current.authorizationStatus == .provisional
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.deliver(notice, allowed: allowed) }
            }
        }
    }

    private func deliver(_ notice: TunnelNotice, allowed: Bool) {
        guard allowed else {
            if !deniedLogged {
                deniedLogged = true
                log.warn(.system, "notifications are on but macOS does not allow them (System Settings › Notifications › Giftunnel)")
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Shown even while Giftunnel is the active app (its menu or Settings open).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

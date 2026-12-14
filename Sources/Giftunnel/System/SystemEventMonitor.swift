import AppKit
import Network
import GiftunnelCore

/// Translates macOS notifications into `SystemEvent`s (ARCHITECTURE §6.1).
/// Events are delivered on the main queue.
final class SystemEventMonitor {
    private let onEvent: (SystemEvent) -> Void
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var pathMonitor: NWPathMonitor?

    init(onEvent: @escaping (SystemEvent) -> Void) {
        self.onEvent = onEvent
    }

    deinit {
        stop()
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification, .willSleep)
        observe(workspace, NSWorkspace.didWakeNotification, .didWake)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .userSwitchedOut)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .userSwitchedIn)

        // Undocumented but widely used distributed notifications.
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked)
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked)
        observe(distributed, Notification.Name("com.apple.screensaver.didstart"), .screensaverStarted)
        observe(distributed, Notification.Name("com.apple.screensaver.didstop"), .screensaverStopped)

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let event = SystemEvent.networkPath(
                satisfied: path.status == .satisfied,
                primaryInterface: path.availableInterfaces.first?.name
            )
            DispatchQueue.main.async { self?.onEvent(event) }
        }
        monitor.start(queue: DispatchQueue(label: "giftunnel.network-path"))
        pathMonitor = monitor
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: SystemEvent) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.onEvent(event)
        }
        tokens.append((center, token))
    }
}

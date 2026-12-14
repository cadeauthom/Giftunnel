import AppKit
import SwiftUI

/// Brings the Settings window in front of the other apps. The app has no Dock icon
/// (`LSUIElement`) and macOS does not let such an app take the focus by itself: while the
/// window is open, the app becomes a regular app (Dock icon), then goes back to a
/// menu bar app when the window closes.
struct SettingsWindow: NSViewRepresentable {
    @MainActor private static weak var window: NSWindow?
    @MainActor private static var closeObserver: NSObjectProtocol?
    @MainActor private static var closeKeyMonitor: Any?
    @MainActor private static var frameObservers: [NSObjectProtocol] = []
    @MainActor private static var lastFrame: NSRect?

    @MainActor static func bringToFront() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// The app has no Dock icon: opens the window with `show` (SwiftUI's openSettings,
    /// or the showSettingsWindow: action) and brings it to the front.
    @MainActor static func open(with show: () -> Void) {
        bringToFront()
        show()
        // The window may only exist after this run loop turn.
        DispatchQueue.main.async { bringToFront() }
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            Self.window = window
            if let observer = Self.closeObserver { NotificationCenter.default.removeObserver(observer) }
            Self.closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
            }
            Self.closeWithCommandW()
            Self.keepTabsInPlace(window)
            Self.bringToFront()
        }
        return view
    }

    /// A menu bar app has no File menu: ⌘W closes the window here, and so does Escape
    /// (not in its sheets, which are other windows and keep Escape for their Cancel).
    @MainActor private static func closeWithCommandW() {
        guard closeKeyMonitor == nil else { return }
        closeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let commandW = modifiers == .command && event.charactersIgnoringModifiers == "w"
            let escape = modifiers.subtracting([.function, .numericPad]).isEmpty && event.keyCode == 53
            guard commandW || escape else { return event }
            let number = event.windowNumber
            let closed = MainActor.assumeIsolated {
                guard let window, window.windowNumber == number else { return false }
                window.performClose(nil)
                return true
            }
            return closed ? nil : event
        }
    }

    /// The Help tab makes the window larger: it grows around its centre, top edge fixed,
    /// so the tab bar (centred) stays in the same place on the screen.
    @MainActor private static func keepTabsInPlace(_ window: NSWindow) {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
        lastFrame = window.frame
        let resize = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { notification in
            MainActor.assumeIsolated {
                guard let window = notification.object as? NSWindow else { return }
                var frame = window.frame
                if let last = lastFrame, last.size != frame.size {
                    frame.origin.x = (last.midX - frame.width / 2).rounded()
                    frame.origin.y = last.maxY - frame.height
                    lastFrame = frame
                    window.setFrame(frame, display: true)
                } else {
                    lastFrame = frame
                }
            }
        }
        let move = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { notification in
            MainActor.assumeIsolated { lastFrame = (notification.object as? NSWindow)?.frame }
        }
        frameObservers = [resize, move]
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

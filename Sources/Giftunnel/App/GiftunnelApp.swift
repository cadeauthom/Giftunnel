import SwiftUI
import GiftunnelCore

/// The menu bar app; started by `Main` (one executable, two roles).
struct GiftunnelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    // No @State here: with the macOS 26 SDK it expands to a SwiftUI macro whose
    // plugin only ships with Xcode, not with the Command Line Tools.
    private var model: AppModel { AppModel.shared }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(nsImage: model.menu.icon)
        }
        Settings {
            SettingsView(model: model, draft: model.settings)
        }
    }

    /// Quit asked from a main-queue block (command line, SIGTERM). `terminate` waits in a
    /// nested run loop for the tunnels to stop, and their completions are main-queue
    /// blocks: called from inside a main-queue block it would wait forever. A run loop
    /// perform runs it outside any queue block.
    static func quitFromQueueBlock() {
        RunLoop.main.perform { NSApplication.shared.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// SIGTERM (`kill`, `pkill`, logout) quits like the menu's Quit, so tunnels are stopped.
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                AppModel.shared.log.info(.system, "SIGTERM received", from: .syst)
                GiftunnelApp.quitFromQueueBlock()
            }
        }
        source.resume()
        sigterm = source
        MainActor.assumeIsolated { AppModel.shared.start() }
    }

    /// Quit stops every tunnel first (D16), then terminates.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            AppModel.shared.stopAll {
                // The socket file goes with the app (the lock is released by the kernel).
                AppModel.shared.control?.stop()
                AppModel.shared.control = nil
                AppModel.shared.log.info(.system, "quit")
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}

import Foundation
import GiftunnelCore

/// One executable, two roles (ARCHITECTURE §12, D35): called `giftunnel` (the symlink in a
/// PATH folder) it is the command line client of the running app; called `Giftunnel`
/// (the bundle executable: Finder, open, login) it is the menu bar app.
@main
enum Main {
    /// The single-instance lock, held until the process exits.
    nonisolated(unsafe) static var lock: Int32 = -1

    static func main() {
        let name = CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent } ?? ""
        if name == "giftunnel" {
            exit(CommandLineTool.run(Array(CommandLine.arguments.dropFirst())))
        }
        // Checked before anything else: a second instance would terminate the first
        // one's ssh processes as leftovers (state.json) and fight over the ports.
        do {
            guard let fd = try SingleInstance.acquire() else {
                FileHandle.standardError.write(Data("Giftunnel is already running\n".utf8))
                exit(1)
            }
            lock = fd
        } catch {
            FileHandle.standardError.write(Data("Giftunnel: cannot check for another instance: \(error)\n".utf8))
            exit(1)
        }
        GiftunnelApp.main()
    }
}

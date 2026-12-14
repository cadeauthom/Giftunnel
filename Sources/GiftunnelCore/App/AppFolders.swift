import Foundation

/// The app's folders under the home directory (ARCHITECTURE §9). `make uninstall`
/// removes the same ones.
enum AppFolders {
    /// `state.json`, `app.lock`, `control.sock`.
    static let support = "Library/Application Support/Giftunnel"
    /// Files made again when needed: the ssh `-F` files.
    static let caches = "Library/Caches/Giftunnel"
    /// The default log folder (`logs.directory`).
    static let logs = "Library/Logs/Giftunnel"

    /// `<home>/<folder>[/<name>]`.
    static func url(_ folder: String, _ name: String? = nil, homeDirectory: String) -> URL {
        let url = URL(fileURLWithPath: homeDirectory).appendingPathComponent(folder)
        return name.map { url.appendingPathComponent($0) } ?? url
    }
}

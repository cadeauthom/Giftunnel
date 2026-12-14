import Foundation

/// The version shown by `giftunnel --version`, the startup log line and About
/// (ARCHITECTURE §12): `GiftunnelVersion`, written into the bundle's Info.plist by the
/// Makefile ("1.0" on a tag, else "<last tag> <branch> <commit date and time> <short hash>",
/// " dirty" with uncommitted changes); else `CFBundleShortVersionString` (a bundle built another way).
public enum AppVersion {
    public static let key = "GiftunnelVersion"

    public static func text(of info: [String: Any]?) -> String? {
        (info?[key] as? String) ?? (info?["CFBundleShortVersionString"] as? String)
    }
}

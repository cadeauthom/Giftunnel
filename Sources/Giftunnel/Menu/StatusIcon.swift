import AppKit
import Observation
import GiftunnelCore

/// Menu bar icon images (ARCHITECTURE §8.1): template images from
/// `Contents/Resources/Icons/`, SF Symbols if a file is missing.
/// The idle icon is drawn semi-transparent so it reads as grey.
enum StatusIcon {
    static let size = NSSize(width: 18, height: 18)
    static let idleOpacity: CGFloat = 0.5

    private static var cache: [String: NSImage] = [:]

    static func image(_ kind: StatusIconKind) -> NSImage {
        let key = kind.rawValue
        if let cached = cache[key] { return cached }
        let base = load(kind) ?? symbol(kind)
        let image = kind == .idle ? faded(base) : base
        image.isTemplate = true
        image.size = size
        cache[key] = image
        return image
    }

    private static func load(_ kind: StatusIconKind) -> NSImage? {
        guard let url = Bundle.main.resourceURL?
            .appendingPathComponent("Icons")
            .appendingPathComponent(kind.fileName)
        else { return nil }
        return NSImage(contentsOf: url)
    }

    private static func symbol(_ kind: StatusIconKind) -> NSImage {
        let name = kind == .alert ? "exclamationmark.triangle" : "network"
        return NSImage(systemSymbolName: name, accessibilityDescription: "Giftunnel") ?? NSImage(size: size)
    }

    /// Width of `text` in the menu font, to align the port column (§8.2).
    static func menuTextWidth(_ text: String) -> Double {
        let font = NSFont.menuFont(ofSize: 0)
        return Double((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private static func faded(_ image: NSImage) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: idleOpacity)
            return true
        }
    }
}

/// State shown by the menu bar item.
@Observable
@MainActor
final class MenuState {
    var iconKind: StatusIconKind = .idle
    var lines: [MenuLine] = []
    /// First config problem when a file on disk is invalid, and which file.
    var configError: String?
    var configErrorFile: ConfigFile?
    /// Config files edited on disk and not reloaded yet.
    var changedOnDisk: [ConfigFile] = []
    /// Enable "Stop all" / "Dismiss all alerts".
    var hasActive = false
    var hasAlerts = false
    /// Start all ⏻ / Stop all ⏻ (D36): what it would do now, and its shortcut.
    var autoConnectToggle: AutoConnectToggle.Plan = .none
    var toggleShortcut: Shortcut?

    var icon: NSImage {
        StatusIcon.image(iconKind)
    }
}

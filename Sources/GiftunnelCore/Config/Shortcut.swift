import Foundation

/// A global keyboard shortcut (`toggleAutoConnectShortcut`, D36): `ctrl+opt+cmd+g`.
/// Key codes and modifier masks are the Carbon ones (`kVK_*`, `cmdKey`…), written here
/// as numbers so the core does not import Carbon.
public struct Shortcut: Equatable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public var modifiers: Modifiers
    /// `a`–`z`, `0`–`9`, `f1`–`f12`, `space`.
    public var key: String

    /// Parses the config format (lowercase, modifiers in the order ctrl, opt, shift,
    /// cmd, then the key; at least one of ctrl, opt, cmd). Nil when invalid.
    public init?(_ spec: String) {
        var parts = spec.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let key = parts.popLast(), Self.keyCodes[key] != nil else { return nil }
        let names = Self.modifierNames.map(\.name)
        let order = parts.compactMap { names.firstIndex(of: $0) }
        guard order.count == parts.count, order == order.sorted(), Set(order).count == order.count else { return nil }
        var modifiers: Modifiers = []
        for i in order { modifiers.insert(Self.modifierNames[i].modifier) }
        self.init(modifiers: modifiers, key: key)
        guard isUsable else { return nil }
    }

    public init(modifiers: Modifiers, key: String) {
        self.modifiers = modifiers
        self.key = key
    }

    /// At least one of ⌃ ⌥ ⌘ (⇧ alone would take a character from every app).
    public var isUsable: Bool {
        Self.keyCodes[key] != nil && !modifiers.intersection([.control, .option, .command]).isEmpty
    }

    /// Config format: `ctrl+opt+cmd+g`.
    public var spec: String {
        (Self.modifierNames.filter { modifiers.contains($0.modifier) }.map(\.name) + [key]).joined(separator: "+")
    }

    /// As in macOS menus: `⌃⌥⌘G`, `⌘F5`, `⌃Space`.
    public var display: String {
        let symbols = Self.modifierNames.filter { modifiers.contains($0.modifier) }.map(\.symbol).joined()
        let keyText = key == "space" ? "Space" : key.uppercased()
        return symbols + keyText
    }

    // MARK: Carbon

    public var keyCode: Int { Self.keyCodes[key]! }

    /// Carbon modifier mask (`cmdKey` 0x100, `shiftKey` 0x200, `optionKey` 0x800,
    /// `controlKey` 0x1000).
    public var carbonModifiers: Int {
        Self.modifierNames.filter { modifiers.contains($0.modifier) }.reduce(0) { $0 | $1.carbon }
    }

    /// From a key event (recorder): nil for a key that cannot be a shortcut.
    public init?(keyCode: Int, carbonModifiers: Int) {
        guard let key = Self.keyCodes.first(where: { $0.value == keyCode })?.key else { return nil }
        var modifiers: Modifiers = []
        for m in Self.modifierNames where carbonModifiers & m.carbon != 0 { modifiers.insert(m.modifier) }
        self.init(modifiers: modifiers, key: key)
    }

    /// A shortcut of macOS (`CopySymbolicHotKeys`: key code, Carbon modifiers, enabled)
    /// on the same keys. Other modifier bits (fn…) are ignored.
    public func isTaken(bySystem hotKeys: [(keyCode: Int, modifiers: Int, enabled: Bool)]) -> Bool {
        let mask = Self.modifierNames.reduce(0) { $0 | $1.carbon }
        return hotKeys.contains { $0.enabled && $0.keyCode == keyCode && $0.modifiers & mask == carbonModifiers }
    }

    private static let modifierNames: [(name: String, symbol: String, modifier: Modifiers, carbon: Int)] = [
        ("ctrl", "⌃", .control, 0x1000),
        ("opt", "⌥", .option, 0x800),
        ("shift", "⇧", .shift, 0x200),
        ("cmd", "⌘", .command, 0x100),
    ]

    /// `kVK_ANSI_*`, `kVK_F*`, `kVK_Space` (Carbon `Events.h`).
    static let keyCodes: [String: Int] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
        "7": 0x1A, "8": 0x1C, "0": 0x1D, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25,
        "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E, "space": 0x31,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62,
        "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
    ]
}

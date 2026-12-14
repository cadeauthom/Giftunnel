import AppKit
import Carbon
import GiftunnelCore

/// The global shortcut of Start all ⏻ / Stop all ⏻ (D36): Carbon `RegisterEventHotKey`,
/// which needs no permission. Another app's hotkey on the same keys is NOT reported
/// (only within one process), so Settings tests a shortcut by having it pressed.
final class GlobalShortcut {
    /// Called on the main queue when the registered shortcut is pressed.
    var onPress: (() -> Void)?
    private(set) var registered: Shortcut?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { shortcut.onPress?() }
            return noErr
        }, 1, &spec, me, &handler)
    }

    /// Replaces the registered shortcut (nil = none). Returns the Carbon status.
    @discardableResult
    func register(_ shortcut: Shortcut?) -> OSStatus {
        unregister()
        guard let shortcut else { return noErr }
        let id = EventHotKeyID(signature: OSType(0x4749_4654), id: 1)  // 'GIFT'
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.carbonModifiers), id,
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status == noErr { registered = shortcut }
        return status
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        registered = nil
    }

    /// The shortcuts of macOS as enabled now (screenshots, Spotlight, Mission Control…,
    /// including the user's changes in Keyboard settings).
    static func systemHotKeys() -> [(keyCode: Int, modifiers: Int, enabled: Bool)] {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let list = array?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        return list.map {
            ($0[kHISymbolicHotKeyCode as String] as? Int ?? -1,
             $0[kHISymbolicHotKeyModifiers as String] as? Int ?? 0,
             $0[kHISymbolicHotKeyEnabled as String] as? Bool ?? false)
        }
    }

    /// Carbon modifier mask of an AppKit event.
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        var mask = 0
        if flags.contains(.control) { mask |= controlKey }
        if flags.contains(.option) { mask |= optionKey }
        if flags.contains(.shift) { mask |= shiftKey }
        if flags.contains(.command) { mask |= cmdKey }
        return mask
    }
}

/// State of the Record… sheet (Settings › General).
struct ShortcutRecorder: Equatable {
    var isOpen = false
    /// Keys pressed (step 1); registered for the test while the sheet is open.
    var captured: Shortcut?
    /// Why it cannot be used (red); nil when usable.
    var problem: String?
    /// Pressed again and received by Giftunnel (step 2).
    var tested = false
}

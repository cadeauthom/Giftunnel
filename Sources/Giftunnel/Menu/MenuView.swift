import SwiftUI
import GiftunnelCore

/// Content of the menu bar menu (ARCHITECTURE §8.2).
struct MenuView: View {
    /// Title of the menu's Launch at login item (also how `AppModel` finds the menu).
    static let launchAtLoginTitle = "Launch at login"

    let model: AppModel
    var menu: MenuState { model.menu }
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Only a warning: loading a file is done in Settings (Reload, Save, Overwrite).
        if !menu.changedOnDisk.isEmpty {
            ForEach(menu.changedOnDisk, id: \.self) { file in
                Button("⚠ \(file.fileName) changed on disk — Open Settings…") {
                    model.settings.tab = SettingsTab(file: file)
                    showSettings()
                }
            }
            Divider()
        }
        // Draft shared with the command line (§12): kept until saved or reloaded.
        if model.settings.hasUnsavedChanges {
            Button("✎ Unsaved changes — Open Settings…") { showSettings() }
            Divider()
        }
        if let error = menu.configError, let file = menu.configErrorFile {
            Button("⚠ Error in \(file.fileName) — Open") { model.openConfigFile(file) }
            Text(error)
            Divider()
        }

        if menu.lines.isEmpty {
            Text("No profile — add one in Settings")
        }

        ForEach(Array(menu.lines.enumerated()), id: \.element.id) { index, line in
            item(line, shortcut: index < 9 ? Self.digitKey(index + 1) : nil)
        }
        Divider()

        Button("Stop all") { model.stopAll(from: .menu) }
            .disabled(!menu.hasActive)
            .modifierKeyAlternate(.option) {
                Button("Restart all") { model.restartAll(from: .menu) }
                    .disabled(!menu.hasActive)
            }
        toggleItem
        Button("Dismiss all alerts") { model.dismissAlerts(from: .menu) }
            .disabled(!menu.hasAlerts)
        Divider()

        Button("Settings…") { showSettings() }
            .keyboardShortcut(",")
        // Same toggle as Settings › General (D17); checkmark = registered as a login item.
        Toggle(Self.launchAtLoginTitle, isOn: Binding(
            get: { model.settings.launchAtLogin.isOn },
            set: { model.setLaunchAtLogin($0, from: .menu) }
        ))
        .disabled(!model.settings.launchAtLogin.canChange)
        Divider()
        Button("Quit (stops all tunnels)") {
            model.log.info(.system, "quit requested", from: .menu)
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// Start all ⏻ / Stop all ⏻ (D36), with its global shortcut shown when the key can be
    /// a menu key equivalent (letters, digits, space; not F-keys).
    @ViewBuilder private var toggleItem: some View {
        let button = Button(AutoConnectToggle.title(menu.autoConnectToggle)) { model.setAutoConnect(from: .menu) }
            .disabled(menu.autoConnectToggle == .none)
            .help("Profiles with ⏻ Auto connect: start the ones not running, or stop them all when all run")
        if let shortcut = menu.toggleShortcut, let key = Self.keyEquivalent(shortcut) {
            button.keyboardShortcut(key, modifiers: Self.eventModifiers(shortcut))
        } else {
            button
        }
    }

    private static func keyEquivalent(_ s: Shortcut) -> KeyEquivalent? {
        if s.key == "space" { return .space }
        return s.key.count == 1 ? KeyEquivalent(Character(s.key)) : nil
    }

    private static func eventModifiers(_ s: Shortcut) -> EventModifiers {
        var m: EventModifiers = []
        if s.modifiers.contains(.control) { m.insert(.control) }
        if s.modifiers.contains(.option) { m.insert(.option) }
        if s.modifiers.contains(.shift) { m.insert(.shift) }
        if s.modifiers.contains(.command) { m.insert(.command) }
        return m
    }

    /// The app has no Dock icon: bring the Settings window to the front.
    private func showSettings() {
        SettingsWindow.open { openSettings() }
    }

    /// ⌘1…⌘9 as the key of the current layout ("&" for 1 on AZERTY), never remapped by
    /// SwiftUI (`.custom` below). SwiftUI remaps "1" to "&" when it builds the menu, but
    /// sets "1" again on an item updated while the menu is open: a line and its ⌥
    /// alternate then differ, and AppKit shows both.
    private static func digitKey(_ digit: Int) -> KeyEquivalent {
        KeyEquivalent(KeyboardLayout.character(digit: digit) ?? Character(String(digit)))
    }

    /// A profile line: a click runs `action`, ⌥-click runs `alternateAction` (D29).
    /// The first nine lines have ⌘1…⌘9 (⌥⌘ for the alternate).
    /// Every line keeps its ⌥ alternate, even without an alternate action (then the same
    /// title and action): a line that gained an alternate while the menu was open was
    /// shown twice, the alternate as a plain item.
    private func item(_ line: MenuLine, shortcut: KeyEquivalent?) -> some View {
        let row = line.row
        let alternate = row.alternateAction ?? row.action
        return Button(line.title) { if let action = row.action { model.perform(action, on: row, from: .menu) } }
            .disabled(row.action == nil)
            .help(row.tooltip)
            .optionalShortcut(shortcut, modifiers: .command)
            .modifierKeyAlternate(.option) {
                Button(line.alternateTitle ?? line.title) {
                    if let alternate { model.perform(alternate, on: row, from: .menu) }
                }
                .disabled(alternate == nil)
                .help(row.tooltip)
                .optionalShortcut(shortcut, modifiers: [.command, .option])
            }
    }
}

private extension View {
    @ViewBuilder
    func optionalShortcut(_ key: KeyEquivalent?, modifiers: EventModifiers) -> some View {
        if let key {
            keyboardShortcut(KeyboardShortcut(key, modifiers: modifiers, localization: .custom))
        } else {
            self
        }
    }
}

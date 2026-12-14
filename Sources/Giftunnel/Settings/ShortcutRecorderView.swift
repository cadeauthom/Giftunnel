import AppKit
import SwiftUI
import GiftunnelCore

/// Settings › General: the Start all ⏻ / Stop all ⏻ shortcut (D36).
struct ShortcutSection: View {
    @Bindable var draft: SettingsDraft
    let model: AppModel

    private var current: Shortcut? { draft.config.toggleAutoConnectShortcut.flatMap(Shortcut.init) }

    var body: some View {
        Section {
            LabeledContent("Start all \(MenuProfileRow.autoConnectSymbol) / Stop all \(MenuProfileRow.autoConnectSymbol)") {
                HStack {
                    Text(current?.display ?? "None")
                        .font(.body.monospaced())
                        .foregroundStyle(current == nil ? .secondary : .primary)
                    Button("Record…") { model.beginRecordingShortcut() }
                    if current != nil {
                        Button("Clear") { draft.config.toggleAutoConnectShortcut = nil }
                    }
                }
            }
        } header: {
            Text("Shortcut")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("A global shortcut for the profiles with \(MenuProfileRow.autoConnectSymbol) Auto connect: starts the ones not running, or stops them all when all run. None by default; ⌃⌥⌘G is a good choice. Active once saved.")
                Text("A shortcut of another app cannot be detected: Record… lets you press it to test it.")
                if let conflict = draft.shortcutConflict {
                    Text(conflict).foregroundStyle(.red)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
        .sheet(isPresented: Binding(
            get: { draft.recorder.isOpen },
            set: { if !$0, draft.recorder.isOpen { model.endRecordingShortcut(keep: false) } }
        )) {
            RecorderSheet(recorder: draft.recorder, model: model)
        }
    }
}

/// Record…: 1. press the keys, 2. press them again to test, OK.
private struct RecorderSheet: View {
    let recorder: ShortcutRecorder
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start all \(MenuProfileRow.autoConnectSymbol) / Stop all \(MenuProfileRow.autoConnectSymbol) shortcut")
                .font(.headline)
            Text("1. Press the keys of the shortcut.")
            ZStack {
                RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 2)
                Text(recorder.captured?.display ?? "Press the shortcut…")
                    .font(.title2.monospaced())
                    .foregroundStyle(recorder.captured == nil ? .secondary : .primary)
                KeyCatcher { keyCode, modifiers in
                    switch keyCode {
                    case 53: model.endRecordingShortcut(keep: false)  // Esc
                    default: model.recordShortcut(keyCode: keyCode, carbonModifiers: modifiers)
                    }
                }
            }
            .frame(height: 56)
            if let problem = recorder.problem {
                Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if let shortcut = recorder.captured {
                Text("2. Press \(shortcut.display) again to test it.")
                if recorder.tested {
                    Label("Received by Giftunnel (nothing was started or stopped).", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("Nothing here and another app reacts (a window moves, a menu opens…)? That app uses these keys too: press other keys.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Esc cancels. At least one of ⌃ ⌥ ⌘, with a letter, a digit, F1–F12 or Space.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.endRecordingShortcut(keep: false) }
                Button("OK") { model.endRecordingShortcut(keep: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(recorder.captured == nil || recorder.problem != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Takes the key presses while the sheet is open (⌘ combinations included). A shortcut
/// registered by another app never arrives here: that is what the test shows.
private struct KeyCatcher: NSViewRepresentable {
    let onKey: (Int, Int) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onKey = onKey
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onKey = onKey
    }

    final class CatcherView: NSView {
        var onKey: ((Int, Int) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { self.window?.makeFirstResponder(self) }
        }

        override func keyDown(with event: NSEvent) {
            onKey?(Int(event.keyCode), GlobalShortcut.carbonModifiers(event.modifierFlags))
        }

        /// ⌘ combinations come here before `keyDown`.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.type == .keyDown else { return false }
            keyDown(with: event)
            return true
        }
    }
}

import AppKit
import Observation
import SwiftUI
import GiftunnelCore

// The Settings window (ARCHITECTURE §8.3): edits the pending changes (a copy of the
// config, shared with the command line) until Save.

enum SettingsTab: Hashable {
    case profiles, networks, general, help, about

    /// File edited in this tab.
    var file: ConfigFile? {
        switch self {
        case .profiles, .networks: return .profiles
        case .general: return .general
        case .help, .about: return nil
        }
    }

    /// Tab editing `file`.
    init(file: ConfigFile) {
        switch file {
        case .profiles: self = .profiles
        case .general: self = .general
        }
    }
}

struct SettingsView: View {
    let model: AppModel
    @Bindable var draft: SettingsDraft

    var body: some View {
        VStack(spacing: 0) {
            if let file = draft.tab.file {
                ConfigFileBar(model: model, file: file)
                Divider()
            }
            TabView(selection: $draft.tab) {
                ProfilesTab(draft: draft, model: model)
                    .tabItem { Label("Profiles", systemImage: "list.bullet.rectangle") }
                    .tag(SettingsTab.profiles)
                NetworksTab(draft: draft, model: model)
                    .tabItem { Label("Networks", systemImage: "wifi") }
                    .tag(SettingsTab.networks)
                GeneralTab(draft: draft, model: model)
                    .tabItem { Label("General", systemImage: "gearshape") }
                    .tag(SettingsTab.general)
                HelpView()
                    .tabItem { Label("Help", systemImage: "questionmark.circle") }
                    .tag(SettingsTab.help)
                AboutView()
                    .tabItem { Label { Text("About") } icon: { Image(nsImage: StatusIcon.image(.running)) } }
                    .tag(SettingsTab.about)
            }
            if let file = draft.tab.file {
                Divider()
                footer(file)
            }
        }
        // Help is larger: the life cycle diagram with its table on the right.
        .frame(width: draft.tab == .help ? 1200 : 760, height: draft.tab == .help ? 780 : 560)
        .background(SettingsWindow())
        .sheet(item: $draft.networkSheet) { sheet in
            NetworkSheetView(draft: draft, opened: sheet)
        }
        .onAppear {
            draft.isOpen = true
            model.refreshCommandLineLink()
            model.refreshLaunchAtLogin()
            model.refreshWiFiChoices()
            draft.readSSH(sshPath: model.configStore.config.defaults.sshPath)
            draft.forgetShortcutConflict()
            // Unsaved changes (window closed earlier, or command line edits) are kept.
            if !draft.hasUnsavedChanges { draft.load(from: model.configStore.config) }
        }
        .onDisappear { draft.isOpen = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            draft.forgetShortcutConflict()
            model.refreshLaunchAtLogin()
        }
    }

    /// Reload and Save act on the file of the open tab only.
    /// When the file changed on disk: Reload (drop the tab's changes), Merge (profiles
    /// only: keep them and add the file's profiles that differ) or Overwrite (Save
    /// replaces the file; also without changes, to put back the config in use). No merge
    /// for config.json.
    private func footer(_ file: ConfigFile) -> some View {
        HStack {
            let count = draft.issues(file).count
            let invalidOnDisk = draft.invalidOnDisk.contains(file)
            // Save replaces the file on disk: changed since read, or invalid there.
            let changedOnDisk = draft.changedOnDisk.contains(file) || invalidOnDisk
            let dirty = draft.isDirty(file)
            if let error = draft.saveError {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            } else if invalidOnDisk {
                Label("\(file.fileName) is invalid on disk: fix it and Reload, or Overwrite with this tab",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if changedOnDisk {
                Label(dirty
                      ? "\(file.fileName) changed on disk: Reload, \(file == .profiles ? "Merge or " : "")Overwrite"
                      : "\(file.fileName) changed on disk: Reload to use it, Overwrite to put back the config in use",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if count > 0 {
                Label("\(count) problem\(count == 1 ? "" : "s") to fix", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if draft.isDirty(file) {
                Text("Unsaved changes to \(file.fileName)").foregroundStyle(.secondary)
            } else {
                Text("\(file.fileName) is up to date").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Reload") { model.reload(file, caller: .window) }
                .help("Read \(file.fileName) again from disk (unsaved changes in this tab are lost)")
            if file == .profiles, changedOnDisk, !invalidOnDisk, dirty {
                Button("Merge") { model.mergeProfiles(caller: .window) }
                    .help("Keep your changes and add the profiles of the file that differ (a taken name gets \"-disk\" added: \"name-disk\"); review, then Save")
            }
            Button(changedOnDisk ? "Overwrite" : "Save") { model.save(file, overwrite: changedOnDisk, caller: .window) }
                .keyboardShortcut("s")
                .help(changedOnDisk ? "Replace \(file.fileName) on disk with this tab" : "Write \(file.fileName)")
                .disabled(!(dirty || changedOnDisk) || count > 0 || (file == .general && draft.shortcutConflict != nil))
        }
        .padding(12)
    }
}

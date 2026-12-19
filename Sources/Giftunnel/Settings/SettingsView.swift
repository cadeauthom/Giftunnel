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
            model.refreshDisk()
            // Unsaved changes (window closed earlier, or command line edits) are kept.
            if !draft.hasUnsavedChanges { draft.load(from: model.configStore.config) }
        }
        .onDisappear { draft.isOpen = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            draft.forgetShortcutConflict()
            model.refreshLaunchAtLogin()
        }
    }

    /// Reload and Save act on the file of the open tab only. profiles.json (§8.3):
    /// Reload All / Save All (Save and Reload of one profile are under its editor);
    /// config.json: Reload / Save, Overwrite when it changed or is invalid on disk.
    @ViewBuilder private func footer(_ file: ConfigFile) -> some View {
        if file == .profiles { profilesFooter } else { generalFooter }
    }

    private var profilesFooter: some View {
        HStack {
            let file = ConfigFile.profiles
            let count = draft.issues(file).count
            let invalidOnDisk = draft.invalidOnDisk.contains(file) || draft.disk == nil
            let sync = draft.sync
            let onDisk = sync.profiles.contains { $0.status?.isOnDisk == true }
                || sync.networks.contains { $0.status?.isOnDisk == true }
            let conflicts = sync.conflicts.count
            let dirty = draft.isDirty(file)
            if let error = draft.saveError {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            } else if invalidOnDisk {
                Label("profiles.json is invalid on disk: fix it and Reload All, or Overwrite with this tab",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if conflicts > 0 {
                Label("\(conflicts) conflict\(conflicts == 1 ? "" : "s"): Save or Reload each one",
                      systemImage: "arrow.triangle.merge")
                    .foregroundStyle(.red)
            } else if count > 0 {
                Label("\(count) problem\(count == 1 ? "" : "s") to fix", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if onDisk {
                Label("profiles.json changed on disk: Save All keeps its changes and yours", systemImage: "arrow.down.doc")
                    .foregroundStyle(.purple)
            } else if sync.orderChanged && !sync.profiles.contains(where: { $0.status != nil }) {
                Text("Order changed").foregroundStyle(.secondary)
            } else if dirty {
                Text("Unsaved changes to profiles.json").foregroundStyle(.secondary)
            } else {
                Text("profiles.json is up to date").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Reload All") {
                if dirty { draft.confirmReloadAll = true } else { model.reload(file, caller: .window) }
            }
            .help("Read profiles.json again from disk (unsaved changes to profiles and networks are lost)")
            .confirmationDialog("Reload all profiles from profiles.json?", isPresented: $draft.confirmReloadAll) {
                Button("Reload All", role: .destructive) { model.reload(file, caller: .window) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your unsaved changes to profiles and networks are lost.")
            }
            Button(invalidOnDisk ? "Overwrite" : "Save All") { model.save(file, overwrite: invalidOnDisk, caller: .window) }
                .keyboardShortcut("s")
                .help(invalidOnDisk ? "Replace profiles.json on disk with this tab"
                      : "Write your changes, and take those of profiles.json (refused while a conflict is left)")
                .disabled(!(dirty || sync.hasStatus || invalidOnDisk) || count > 0 || (!invalidOnDisk && conflicts > 0))
        }
        .padding(12)
    }

    /// config.json: when it changed on disk, Reload (drop the tab's changes) or Overwrite
    /// (Save replaces the file; also without changes, to put back the config in use).
    private var generalFooter: some View {
        HStack {
            let file = ConfigFile.general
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
                      ? "\(file.fileName) changed on disk: Reload or Overwrite"
                      : "\(file.fileName) changed on disk: Reload to use it, Overwrite to put back the config in use",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if count > 0 {
                Label("\(count) problem\(count == 1 ? "" : "s") to fix", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if dirty {
                Text("Unsaved changes to \(file.fileName)").foregroundStyle(.secondary)
            } else {
                Text("\(file.fileName) is up to date").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Reload") { model.reload(file, caller: .window) }
                .help("Read \(file.fileName) again from disk (unsaved changes in this tab are lost)")
            Button(changedOnDisk ? "Overwrite" : "Save") { model.save(file, overwrite: changedOnDisk, caller: .window) }
                .keyboardShortcut("s")
                .help(changedOnDisk ? "Replace \(file.fileName) on disk with this tab" : "Write \(file.fileName)")
                .disabled(!(dirty || changedOnDisk) || count > 0 || draft.shortcutConflict != nil)
        }
        .padding(12)
    }
}

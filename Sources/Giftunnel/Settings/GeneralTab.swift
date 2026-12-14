import AppKit
import Observation
import SwiftUI
import GiftunnelCore

/// Top of the window: the file of the open tab (not editable here).
struct ConfigFileBar: View {
    let model: AppModel
    let file: ConfigFile

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            Text(file == .profiles ? "Profiles file" : "Config file")
            Text((model.configStore.url(file).path as NSString).abbreviatingWithTildeInPath)
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer()
            Button("Open") { model.openConfigFile(file) }
            Button("Show in Finder") { model.showConfigFile(file) }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

// MARK: General

struct GeneralTab: View {
    @Bindable var draft: SettingsDraft
    let model: AppModel

    var body: some View {
        Form {
            launchAtLoginSection

            Section {
                LabeledContent("The Mac sleeps longer than") {
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { draft.config.cutOn.sleepLongerThanMinutes != nil },
                            set: { draft.config.cutOn.sleepLongerThanMinutes = $0 ? 15 : nil }
                        ))
                        .labelsHidden()
                        if draft.config.cutOn.sleepLongerThanMinutes != nil {
                            NumberField(Binding(
                                get: { draft.config.cutOn.sleepLongerThanMinutes ?? 0 },
                                set: { draft.config.cutOn.sleepLongerThanMinutes = $0 }
                            ), range: Config.Limits.sleepMinutes)
                            Text("min").foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("The screen is locked", isOn: $draft.config.cutOn.screenLock)
                Toggle("The screensaver starts", isOn: $draft.config.cutOn.screensaver)
                Toggle("Switching to another user", isOn: $draft.config.cutOn.userSwitch)
                Toggle("The network changes", isOn: $draft.config.cutOn.networkChange)
            } header: {
                Text("Cut the tunnels when")
            } footer: {
                Text("A cut tunnel shows 🟠. It is started again by hand, or by itself if its profile has ⏻ Auto connect.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show notifications", isOn: $draft.config.notifications.enabled)
                Group {
                    Toggle("🟢 A tunnel connects", isOn: $draft.config.notifications.connected)
                    Toggle("🔴 A tunnel fails", isOn: $draft.config.notifications.failed)
                    Toggle("🟠 A tunnel is cut", isOn: $draft.config.notifications.cut)
                }
                .disabled(!draft.config.notifications.enabled)
            } header: {
                Text("Notifications")
            } footer: {
                Text("Only for what happens without you: ↻ relaunch, ⏻ auto connect, system events. Not for what you start or stop yourself. macOS asks for the permission once they are saved on.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("SSH") {
                LabeledContent("ssh path") {
                    VStack(alignment: .trailing, spacing: 3) {
                        TextField("ssh path", text: $draft.config.defaults.sshPath)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 260)
                        Text(draft.sshVersion).font(.caption).foregroundStyle(.secondary)
                    }
                }
                seconds("Connect timeout", $draft.config.defaults.connectTimeoutSeconds)
                seconds("Keepalive interval", $draft.config.defaults.serverAliveInterval)
                LabeledContent("Keepalives missed before giving up") {
                    NumberField($draft.config.defaults.serverAliveCountMax, range: Config.Limits.serverAliveCountMax)
                }
                seconds("Wait before SIGKILL on stop", $draft.config.defaults.stopGraceSeconds)
            }

            Section("\(MenuProfileRow.autoRestartSymbol)  Auto restart") {
                seconds("Delay before relaunch", $draft.config.defaults.restartDelaySeconds, range: Config.Limits.restartDelaySeconds)
                LabeledContent("Give up after") {
                    HStack {
                        NumberField($draft.config.defaults.maxRestarts, range: Config.Limits.maxRestarts)
                        Text("relaunches within")
                        NumberField($draft.config.defaults.restartWindowMinutes, range: Config.Limits.restartWindowMinutes)
                        Text("min").foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                LabeledContent("Folder") {
                    HStack {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath:
                                ConfigValidation.expandTilde(draft.config.logs.directory)))
                        } label: {
                            Text(draft.config.logs.directory)
                                .font(.body.monospaced())
                                .underline()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.link)
                        .help("Show in Finder")
                        Button("Choose…") { chooseLogFolder() }
                        if draft.config.logs.directory != Config.Logs.defaultDirectory {
                            Button("Default") { draft.config.logs.directory = Config.Logs.defaultDirectory }
                        }
                    }
                }
                LabeledContent("Lines per file") {
                    NumberField($draft.config.logs.maxLines, range: Config.Limits.logLines, width: 90)
                }
                LabeledContent("Current log") {
                    Button("Open giftunnel.log") { model.openLogFile() }
                }
            } header: {
                Text("Logs")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Two files at most: giftunnel.log and giftunnel.log.1, at least 100 lines each.")
                    Text("On Save, both files move to the new folder. If it already holds log files, the old ones stay in the old folder: they are never deleted.")
                    if !draft.config.logs.directory.hasPrefix("~/Library/Logs/") {
                        Text("This folder is outside ~/Library/Logs, where macOS keeps app logs (Console app).")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }

            ShortcutSection(draft: draft, model: model)
            commandLineSection
        }
        .formStyle(.grouped)
    }

    // MARK: Launch at login

    private var launchAtLoginSection: some View {
        Section {
            Toggle("Open Giftunnel at login", isOn: Binding(
                get: { draft.launchAtLogin.isOn },
                set: { model.setLaunchAtLogin($0, from: .wind) }
            ))
            .disabled(!draft.launchAtLogin.canChange)
            if draft.launchAtLogin == .requiresApproval {
                LabeledContent("Approval") {
                    Button("Open Login Items") { model.openLoginItemsSettings() }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Applies at once, without Save. Also in System Settings › General › Login Items. At each opening, only the ⏻ Auto connect profiles start.")
                if let note = draft.launchAtLogin.note {
                    Text(note).foregroundStyle(.orange)
                }
                if let error = draft.launchAtLoginError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Command line

    private var commandLineSection: some View {
        Section {
            LabeledContent("giftunnel") {
                HStack {
                    Text(commandLineStatus).foregroundStyle(.secondary)
                    switch draft.commandLineLink {
                    case .absent:
                        Button("Install") { model.installCommandLineLink() }
                    case .installed:
                        Button("Remove") { model.removeCommandLineLink() }
                    case .other:
                        Button("Replace") { model.installCommandLineLink() }
                        Button("Remove") { model.removeCommandLineLink() }
                    case .notALink:
                        EmptyView()
                    }
                }
            }
            ForEach(["zsh", "bash"], id: \.self) { shell in
                LabeledContent("\(shell) completion") {
                    HStack {
                        Text(Self.completionLine(shell)).font(.body.monospaced()).textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.completionLine(shell), forType: .string)
                        }
                    }
                }
            }
        } header: {
            Text("Command line")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Install creates the symbolic link \(Self.linkDisplayPath) to this app; that folder must be in your PATH. Add the completion line of your shell to a file it reads at startup: zsh, ~/.zshrc or a file it sources, after compinit; bash, ~/.bash_profile. New terminals then follow app updates. Run giftunnel without arguments for its help.")
                if let error = draft.commandLineError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
    }

    static func completionLine(_ shell: String) -> String { #"eval "$(giftunnel completion "# + shell + #")""# }
    static let linkDisplayPath = (CommandLineLink.defaultPath() as NSString).abbreviatingWithTildeInPath

    private var commandLineStatus: String {
        switch draft.commandLineLink {
        case .absent: return "not installed"
        case .installed: return "installed in \(Self.linkDisplayPath)"
        case .other(let destination): return "\(Self.linkDisplayPath) points to \(destination)"
        case .notALink: return "\(Self.linkDisplayPath) is a file of yours: left alone"
        }
    }

    /// Folder picker for the logs (a new folder can be created in it).
    private func chooseLogFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: ConfigValidation.expandTilde(draft.config.logs.directory))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.config.logs.directory = (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func seconds(_ title: String, _ value: Binding<Int>,
                         range: ClosedRange<Int> = Config.Limits.seconds) -> some View {
        LabeledContent(title) {
            HStack {
                NumberField(value, range: range)
                Text("s").foregroundStyle(.secondary)
            }
        }
    }
}

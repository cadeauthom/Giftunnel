import SwiftUI
import GiftunnelCore

struct ProfilesTab: View {
    @Bindable var draft: SettingsDraft
    let model: AppModel

    /// A row of the list: a pending profile, or one that is not (deleted here, only in
    /// the file), by its `ProfilesSync` key.
    private enum Row: Hashable {
        case pending(Int)
        case other(String)
    }

    private var rowSelection: Binding<Row?> {
        Binding(
            get: { draft.selection.map(Row.pending) ?? draft.otherSelection.map(Row.other) },
            set: { row in
                switch row {
                case .pending(let index): draft.selection = index
                case .other(let key): draft.otherSelection = key
                case nil: draft.selection = nil; draft.otherSelection = nil
                }
            }
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                List(selection: rowSelection) {
                    ForEach(Array(draft.config.profiles.enumerated()), id: \.offset) { index, profile in
                        HStack {
                            let name = profile.name
                            Text(name.isEmpty ? "unnamed" : name)
                                .italic(name.isEmpty)
                                .foregroundStyle(name.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                            Spacer()
                            if let status = draft.status(ofProfile: index)?.status { SyncStatusBadge(status: status) }
                            if !draft.issues(ofProfile: index).isEmpty {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                            Text(String(profile.port)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .tag(Row.pending(index))
                    }
                    .onMove { draft.config.profiles.move(fromOffsets: $0, toOffset: $1) }
                    ForEach(draft.otherProfiles, id: \.key) { entry in
                        let shown = entry.disk ?? entry.reference
                        HStack {
                            Text(entry.name)
                                .strikethrough(entry.status == .deletedHere)
                                .italic(entry.status != .deletedHere)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            if let status = entry.status { SyncStatusBadge(status: status) }
                            if let shown { Text(String(shown.port)).foregroundStyle(.secondary).monospacedDigit() }
                        }
                        .tag(Row.other(entry.key))
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                HStack(spacing: 4) {
                    Button { draft.addProfile() } label: { Image(systemName: "plus").frame(width: 16) }
                        .help("New profile")
                    Button { draft.deleteProfile() } label: { Image(systemName: "minus").frame(width: 16) }
                        .help("Delete profile (written by Save Profile or Save All)")
                        .disabled(draft.selection == nil)
                    Button { draft.duplicateProfile() } label: {
                        Image(systemName: "plus.square.on.square").frame(width: 16)
                    }
                    .help("Duplicate profile")
                    .disabled(draft.selection == nil)
                    Spacer()
                    Button { model.importProfile() } label: {
                        Image(systemName: "square.and.arrow.down").frame(width: 16)
                    }
                    .help("Import… a profile file (~/.config/giftunnel/profiles)")
                    Button { model.exportSelectedProfile() } label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 16)
                    }
                    .help("Export… the profile to ~/.config/giftunnel/profiles/<name>.json")
                    .disabled(draft.selection == nil)
                }
                .controlSize(.small)
            }
            .frame(width: 210)

            if let index = draft.selection, draft.config.profiles.indices.contains(index) {
                VStack(alignment: .trailing, spacing: 8) {
                    ScrollView {
                        ProfileEditor(draft: draft, model: model, index: index)
                            .padding(.trailing, 4)
                    }
                    if let entry = draft.status(ofProfile: index) {
                        SyncItemButtons(model: model, item: .profile(key: entry.key), status: entry.status,
                                        diskReadable: draft.disk != nil, noun: "Profile")
                    }
                }
            } else if let key = draft.otherSelection, let entry = draft.sync.entry(key: key) {
                OtherProfileView(model: model, entry: entry, diskReadable: draft.disk != nil)
            } else {
                Text("No profile selected").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
    }
}

/// A profile that is not pending (§8.3): deleted here, or only in profiles.json. Shown
/// read only, laid out like the editor: the version Reload Profile would bring back (the
/// file's, else the one in use). Reload Profile brings it back, Save Profile writes its
/// absence.
private struct OtherProfileView: View {
    let model: AppModel
    let entry: ProfilesSync.ProfileEntry
    let diskReadable: Bool

    private var shown: Config.Profile? { entry.disk ?? entry.reference }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let status = entry.status {
                        Label(SyncStatusBadge.help(status)
                              + (entry.disk != nil ? " (shown as in profiles.json)" : " (shown as in use)"),
                              systemImage: SyncStatusBadge.symbol(status))
                            .foregroundStyle(SyncStatusBadge.color(status))
                    }
                    if let shown { ReadOnlyProfile(profile: shown) }
                }
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            SyncItemButtons(model: model, item: .profile(key: entry.key), status: entry.status,
                            diskReadable: diskReadable, noun: "Profile", pending: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The editor's two boxes, read only.
private struct ReadOnlyProfile: View {
    let profile: Config.Profile

    private func yes(_ on: Bool) -> String { on ? "on" : "off" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text("Name").gridColumnAlignment(.trailing)
                        Text(profile.name).textSelection(.enabled)
                    }
                    GridRow {
                        Text("Local SOCKS port")
                        Text(String(profile.port)).monospacedDigit()
                    }
                    GridRow {
                        Text("Options")
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(MenuProfileRow.autoRestartSymbol)  Auto restart: \(yes(profile.autoRestart))")
                            Text("\(MenuProfileRow.autoConnectSymbol)  Auto connect: \(yes(profile.autoConnect))")
                            Text("Interactive: \(yes(profile.interactive))")
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("Profile").font(.headline)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(profile.candidates.indices, id: \.self) { i in
                        if i > 0 { Divider().padding(.vertical, 6) }
                        let c = profile.candidates[i]
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)")
                                .font(.headline.monospacedDigit())
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(.quaternary))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(c.host.isEmpty ? "no host" : c.host).font(.body.monospaced())
                                Group {
                                    Text("ssh config: " + (c.configFile ?? "~/.ssh/config"))
                                    Text("Only on: " + (c.whenNetwork ?? "any network"))
                                    if let t = c.connectTimeoutSeconds { Text("Connect timeout: \(t) s") }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("SSH hosts, tried in order").font(.headline)
            }
        }
        .foregroundStyle(.secondary)
    }
}

private struct ProfileEditor: View {
    @Bindable var draft: SettingsDraft
    let model: AppModel
    let index: Int

    private var profile: Binding<Config.Profile> { draft.profile(index) }

    /// Under the Auto connect toggle: what it needs, and what it does.
    private func autoConnectNote(_ p: Config.Profile) -> String {
        if !p.autoRestart || p.interactive {
            return "Needs Auto restart on and Interactive off (no password dialog when it starts by itself)."
        }
        return MenuProfileRow.autoConnectBehaviour
    }

    /// Binding to candidate `i`, safe once the candidate was removed (see `profile(_:)`).
    private func candidate(_ i: Int) -> Binding<Config.Candidate> {
        let profile = self.profile
        return Binding(
            get: {
                let candidates = profile.wrappedValue.candidates
                return candidates.indices.contains(i) ? candidates[i] : Config.Candidate(host: "")
            },
            set: {
                guard profile.wrappedValue.candidates.indices.contains(i) else { return }
                profile.wrappedValue.candidates[i] = $0
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text("Name").gridColumnAlignment(.trailing)
                        TextField("Name", text: Input.name(profile.name),
                                  prompt: Text("prefilled with the first host"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                    }
                    GridRow {
                        Text("Local SOCKS port")
                        HStack {
                            NumberField(profile.port, range: Config.Profile.allowedPorts,
                                        prompt: String(Config.Profile.defaultPort), width: 70)
                            Text("1024–65535").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    GridRow {
                        Text("Options")
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("\(MenuProfileRow.autoRestartSymbol)  Auto restart", isOn: Binding(
                                get: { profile.wrappedValue.autoRestart },
                                set: { profile.wrappedValue.setAutoRestart($0) }
                            ))
                            .help("Relaunch when ssh dies on its own (public key authentication only)")
                            Toggle("\(MenuProfileRow.autoConnectSymbol)  Auto connect", isOn: profile.autoConnect)
                                .padding(.leading, 20)
                                .disabled(!profile.wrappedValue.autoRestart || profile.wrappedValue.interactive)
                                .help(MenuProfileRow.autoConnectBehaviour)
                            Text(autoConnectNote(profile.wrappedValue))
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(.leading, 40)
                                .fixedSize(horizontal: false, vertical: true)
                            Toggle("Interactive (password and host key prompts)", isOn: Binding(
                                get: { profile.wrappedValue.interactive },
                                set: { profile.wrappedValue.setInteractive($0) }
                            ))
                                .help("Off: ssh never asks anything (BatchMode) and fails at once if it needs a password")
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("Profile").font(.headline)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(profile.candidates.indices, id: \.self) { i in
                        if i > 0 { Divider().padding(.vertical, 6) }
                        CandidateRow(
                            candidate: candidate(i),
                            position: i + 1,
                            aliases: draft.aliases,
                            fileAliases: profile.wrappedValue.candidates[i].configFile.map { draft.aliases(in: $0) } ?? [],
                            canMoveUp: i > 0,
                            canMoveDown: i < profile.wrappedValue.candidates.count - 1,
                            canDelete: profile.wrappedValue.candidates.count > 1,
                            defaultTimeout: draft.config.defaults.connectTimeoutSeconds,
                            wifi: draft.wifi,
                            networks: draft.config.networks,
                            now: draft.now,
                            addNetwork: {
                                model.refreshWiFiChoices()
                                draft.addNetwork(assign: (index, i))
                            },
                            askLocation: { model.network.requestLocationAccess() },
                            move: { offset in
                                let candidates = profile.wrappedValue.candidates
                                guard candidates.indices.contains(i), candidates.indices.contains(i + offset) else { return }
                                profile.wrappedValue.candidates.swapAt(i, i + offset)
                            },
                            delete: {
                                guard profile.wrappedValue.candidates.indices.contains(i) else { return }
                                profile.wrappedValue.candidates.remove(at: i)
                            }
                        )
                    }
                    Divider().padding(.vertical, 6)
                    Button("Add host", systemImage: "plus") {
                        profile.wrappedValue.candidates.append(.init(host: ""))
                    }
                    .buttonStyle(.borderless)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("SSH hosts, tried in order").font(.headline)
            }

            let issues = draft.issues(ofProfile: index)
            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(issues, id: \.description) { issue in
                        Label(issue.message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }
}

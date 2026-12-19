import SwiftUI
import GiftunnelCore

/// SF Symbols of the network conditions (user 2026-12-01).
enum NetworkSymbol {
    static let any = "globe"
    static let router = "wifi.router"
    static let wifi = "wifi"

    static func of(_ network: Config.Network?) -> String {
        guard let network else { return "questionmark" }
        return network.isWiFi ? wifi : router
    }
}

/// Networks tab (ARCHITECTURE §8.3): the named networks of profiles.json (saved with
/// the Profiles tab). Never changes macOS.
struct NetworksTab: View {
    @Bindable var draft: SettingsDraft
    let model: AppModel

    var body: some View {
        let names = draft.config.networkNames
        Form {
            if names.isEmpty {
                Text("No named network yet. Add one (a Wi-Fi, or the router you are on), then choose it in Profiles (\"Only on\") for a host.")
                    .foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { name in
                if let network = draft.config.networks[name] { row(name, network) }
            }
            ForEach(draft.sync.networks.filter { $0.mine == nil }, id: \.name) { entry in
                Section {
                    LabeledContent {
                        Text((entry.disk ?? entry.reference).map(ConfigDiff.describe) ?? "")
                            .foregroundStyle(.secondary)
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: NetworkSymbol.of(entry.disk ?? entry.reference))
                                .font(.headline).strikethrough(entry.status == .deletedHere)
                            if let status = entry.status { SyncStatusBadge(status: status) }
                        }
                    }
                    HStack {
                        Spacer()
                        SyncItemButtons(model: model, item: .network(entry.name), status: entry.status,
                                        diskReadable: draft.disk != nil, noun: "Network", pending: false)
                    }
                }
            }
            Section {
                HStack {
                    Button("Add a network…", systemImage: NetworkSymbol.wifi) {
                        model.refreshWiFiChoices()
                        draft.addNetwork()
                    }
                    Spacer()
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A router is matched by its MAC, over Wi-Fi or cable. A Wi-Fi (any router) is matched by its name, wherever it is (needs Location access).")
                        .font(.caption).foregroundStyle(.secondary)
                    if draft.wifi.access == .refused {
                        HStack(spacing: 8) {
                            Text("Location access is refused: Wi-Fi networks are never matched.")
                                .font(.caption).foregroundStyle(.orange)
                            LocationSettingsButton()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            forgetTitle,
            isPresented: Binding(get: { draft.networkToForget != nil }, set: { if !$0 { draft.networkToForget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Forget", role: .destructive) {
                if let name = draft.networkToForget { draft.config.forgetNetwork(name) }
                draft.networkToForget = nil
            }
            Button("Cancel", role: .cancel) { draft.networkToForget = nil }
        } message: {
            Text(forgetMessage)
        }
    }

    @ViewBuilder private func row(_ name: String, _ network: Config.Network) -> some View {
        let uses = draft.config.uses(of: name)
        let current = network.matches(draft.now.reading)
        Section {
            LabeledContent {
                HStack {
                    if current {
                        Text(network.isWiFi ? "current" : "current, via \(draft.now.link ?? "?")")
                            .foregroundStyle(.green)
                    }
                    Button("Edit…") {
                        model.refreshWiFiChoices()
                        draft.editNetwork(name)
                    }
                }
            } label: {
                HStack {
                    Label(name, systemImage: NetworkSymbol.of(network)).font(.headline)
                    if let status = draft.sync.network(named: name)?.status { SyncStatusBadge(status: status) }
                }
            }
            if network.isWiFi {
                LabeledContent("Wi-Fi, any router") {
                    Text(network.ssid ?? "").font(.body.monospaced()).textSelection(.enabled)
                }
                if draft.wifi.access == .granted, let ssid = network.ssid, !draft.wifi.known.contains(ssid) {
                    Label("Not known by macOS: this Mac never joined it, or forgot it.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } else {
                LabeledContent("Router MAC") {
                    HStack {
                        Text(network.gatewayMac).font(.body.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("Use current router") {
                            model.refreshWiFiChoices()
                            if let mac = draft.now.reading.gatewayMac { draft.config.networks[name] = .router(mac) }
                        }
                        .disabled(!draft.canUseCurrentRouter(for: name))
                        .help("This network has a new box: use the router you are on now")
                    }
                }
            }
            LabeledContent("Used by") {
                Text(uses.isEmpty ? "no host" : uses.map(\.label).joined(separator: "\n"))
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(uses.isEmpty ? .secondary : .primary)
            }
            HStack {
                if let status = draft.sync.network(named: name)?.status {
                    SyncItemButtons(model: model, item: .network(name), status: status,
                                    diskReadable: draft.disk != nil, noun: "Network")
                }
                Spacer()
                Button("Forget…", role: .destructive) { draft.networkToForget = name }
            }
        }
    }

    private var forgetTitle: String {
        guard let name = draft.networkToForget else { return "" }
        return "Forget \"\(name)\"?"
    }

    private var forgetMessage: String {
        guard let name = draft.networkToForget else { return "" }
        let uses = draft.config.uses(of: name)
        let text = uses.isEmpty ? "No host uses it."
            : "These hosts are kept, \"Only on\" to fix in Profiles before saving:\n"
                + uses.map(\.label).joined(separator: "\n")
        return text + "\n\nNot saved until Save. macOS settings are not changed."
    }
}

// MARK: - Creating and renaming a network

/// The sheet adding a named network (a Wi-Fi, or the current router) or editing one;
/// the name is proposed from the Wi-Fi name (ARCHITECTURE §7).
struct NetworkSheet: Identifiable {
    let id = UUID()
    var new: NewNetwork
    /// Host put on the network once created: profile and candidate indices.
    var assign: (profile: Int, candidate: Int)?
}

extension SettingsDraft {
    /// "Use current router" for `name`: identified, another MAC, not named otherwise.
    func canUseCurrentRouter(for name: String) -> Bool { config.canUseRouter(now.reading.gatewayMac, for: name) }

    /// The add sheet: the current Wi-Fi is proposed unless already named.
    func addNetwork(assign: (profile: Int, candidate: Int)? = nil) {
        let ssid = wifi.current.flatMap { config.networkName(of: .wifi($0)) == nil ? $0 : nil } ?? ""
        networkSheet = NetworkSheet(new: NewNetwork(ssid: ssid, now: now, in: config), assign: assign)
    }

    /// Edit sheet: Wi-Fi name or router, and name (hosts follow).
    func editNetwork(_ name: String) {
        networkSheet = NetworkSheet(new: NewNetwork(editing: name, now: now, in: config))
    }

    /// Why OK is disabled; nil when the sheet can be committed.
    func problem(of sheet: NetworkSheet) -> String? { config.problem(adding: sheet.new) }

    /// Reported without disabling OK: the place is already named the other way.
    func note(of sheet: NetworkSheet) -> String? { config.samePlaceNote(adding: sheet.new) }

    func commit(_ sheet: NetworkSheet) {
        guard problem(of: sheet) == nil else { return }
        config.apply(sheet.new)
        if let assign = sheet.assign { put(assign, on: sheet.new.name) }
        networkSheet = nil
    }

    private func put(_ target: (profile: Int, candidate: Int), on name: String) {
        guard config.profiles.indices.contains(target.profile),
              config.profiles[target.profile].candidates.indices.contains(target.candidate) else { return }
        config.profiles[target.profile].candidates[target.candidate].whenNetwork = name
    }
}

/// Edits `draft.networkSheet` in place (its id is kept, so the sheet stays open).
struct NetworkSheetView: View {
    let draft: SettingsDraft
    let opened: NetworkSheet

    private var sheet: NetworkSheet { draft.networkSheet ?? opened }

    private func binding<T>(_ path: WritableKeyPath<NetworkSheet, T>) -> Binding<T> {
        Binding(get: { sheet[keyPath: path] },
                set: { value in
                    var edited = sheet
                    edited[keyPath: path] = value
                    draft.networkSheet = edited
                })
    }

    /// The current Wi-Fi first, then the ones macOS knows; those already named are left out.
    private var wifiChoices: [String] {
        let all = (draft.wifi.current.map { [$0] } ?? []) + draft.wifi.known.filter { $0 != draft.wifi.current }
        return all.filter { draft.config.networkName(of: .wifi($0)) == nil }
    }

    /// The proposed name follows the Wi-Fi name until it is edited.
    private func setSSID(_ ssid: String) {
        var edited = sheet
        edited.new.setSSID(ssid, in: draft.config)
        draft.networkSheet = edited
    }

    private var title: String {
        sheet.new.editing.map { "Edit \"\($0)\"" } ?? "Add a network"
    }

    var body: some View {
        let problem = draft.problem(of: sheet)
        let note = draft.note(of: sheet)
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Form {
                HStack {
                    TextField("Wi-Fi name", text: Binding(get: { sheet.new.ssid }, set: setSSID),
                              prompt: Text("exact, case-sensitive"))
                    Menu("Known") {
                        ForEach(wifiChoices, id: \.self) { ssid in
                            Button(ssid == draft.wifi.current ? "\(ssid) (current)" : ssid) { setSSID(ssid) }
                        }
                    }
                    .fixedSize()
                    .disabled(wifiChoices.isEmpty)
                    .help("The Wi-Fi networks macOS knows, not named yet")
                }
                if sheet.new.canMatchRouter, let mac = sheet.new.routerMac {
                    Picker("Match by", selection: binding(\.new.byRouter)) {
                        Label("Wi-Fi name, any router", systemImage: NetworkSymbol.wifi).tag(false)
                        Label("This router (MAC \(mac))", systemImage: NetworkSymbol.router).tag(true)
                    }
                    .pickerStyle(.radioGroup)
                }
                TextField("Name", text: binding(\.new.name), prompt: Text("as a Wi-Fi name, 32 bytes at most"))
            }
            Text("Wi-Fi name: the network as macOS shows it, matched wherever it is (needs Location access). This router: matched by its MAC, over Wi-Fi or cable. Name: what Giftunnel calls it, to choose in Profiles › Only on (hosts follow a new name).")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(problem ?? note ?? " ").font(.caption).foregroundStyle(.orange)
            HStack {
                Spacer()
                Button("Cancel") { draft.networkSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("OK") { draft.commit(sheet) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

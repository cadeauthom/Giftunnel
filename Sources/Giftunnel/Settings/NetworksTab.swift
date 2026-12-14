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
                Text("No named network yet. Name the router you are on, or add a Wi-Fi, then choose it in Profiles (\"Only on\") for a host.")
                    .foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { name in
                if let network = draft.config.networks[name] { row(name, network) }
            }
            Section {
                HStack {
                    Button("Name the current router…", systemImage: NetworkSymbol.router) {
                        model.refreshWiFiChoices()
                        draft.nameCurrentRouter()
                    }
                    .disabled(!draft.canNameCurrentRouter)
                    Button("Add a Wi-Fi…", systemImage: NetworkSymbol.wifi) {
                        model.refreshWiFiChoices()
                        // Always the sheet: the current Wi-Fi is proposed unless already named.
                        let current = draft.wifi.current.flatMap {
                            draft.config.networkName(of: .wifi($0)) == nil ? $0 : nil
                        }
                        draft.networkSheet = NetworkSheet(
                            kind: .wifi, name: draft.config.proposedNetworkName(fromWiFi: current) ?? "",
                            ssid: current ?? "")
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
                    Button("Rename…") {
                        model.refreshWiFiChoices()
                        draft.rename(name)
                    }
                }
            } label: {
                Label(name, systemImage: NetworkSymbol.of(network)).font(.headline)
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

/// The sheet creating a named network (current router, or a Wi-Fi by name) or
/// renaming one; the name is proposed from the Wi-Fi name (ARCHITECTURE §7).
struct NetworkSheet: Identifiable {
    enum Kind: Equatable {
        case router(mac: String)
        case wifi
        case rename(String)
    }

    let id = UUID()
    var kind: Kind
    var name: String
    var ssid = ""
    /// Host put on the network once created: profile and candidate indices.
    var assign: (profile: Int, candidate: Int)?
}

extension SettingsDraft {
    /// The current router is identified and has no name yet.
    var canNameCurrentRouter: Bool { config.canNameRouter(now.reading.gatewayMac) }

    /// "Use current router" for `name`: identified, another MAC, not named otherwise.
    func canUseCurrentRouter(for name: String) -> Bool { config.canUseRouter(now.reading.gatewayMac, for: name) }

    func nameCurrentRouter(assign: (profile: Int, candidate: Int)? = nil) {
        guard let mac = now.reading.gatewayMac else { return }
        networkSheet = NetworkSheet(kind: .router(mac: mac),
                                    name: config.proposedNetworkName(fromWiFi: now.routerWiFiName) ?? "",
                                    assign: assign)
    }

    /// A Wi-Fi, any router: an existing one is used at once, else the sheet opens.
    func addWiFi(_ ssid: String?, assign: (profile: Int, candidate: Int)? = nil) {
        if let ssid, let existing = config.networkName(of: .wifi(ssid)) {
            if let assign { put(assign, on: existing) }
            return
        }
        networkSheet = NetworkSheet(kind: .wifi, name: config.proposedNetworkName(fromWiFi: ssid) ?? "",
                                    ssid: ssid ?? "", assign: assign)
    }

    /// Rename sheet; for the current router seen over Wi-Fi, the Wi-Fi name is proposed.
    func rename(_ name: String) {
        let proposed = config.proposedRename(of: name, mac: now.reading.gatewayMac, routerWiFiName: now.routerWiFiName)
        networkSheet = NetworkSheet(kind: .rename(name), name: proposed ?? name)
    }

    /// Why OK is disabled; nil when the sheet can be committed.
    func problem(of sheet: NetworkSheet) -> String? {
        switch sheet.kind {
        case .rename(let old):
            return config.networkNameProblem(sheet.name, renaming: old)
        case .router(let mac):
            return config.networkAddProblem(.router(mac), named: sheet.name)
        case .wifi:
            return config.networkAddProblem(.wifi(sheet.ssid), named: sheet.name)
        }
    }

    func commit(_ sheet: NetworkSheet) {
        guard problem(of: sheet) == nil else { return }
        switch sheet.kind {
        case .rename(let old): config.renameNetwork(old, to: sheet.name)
        case .router(let mac): config.networks[sheet.name] = .router(mac)
        case .wifi: config.networks[sheet.name] = .wifi(sheet.ssid)
        }
        if let assign = sheet.assign { put(assign, on: sheet.name) }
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
        if edited.name == (draft.config.proposedNetworkName(fromWiFi: edited.ssid) ?? "") {
            edited.name = draft.config.proposedNetworkName(fromWiFi: ssid) ?? ""
        }
        edited.ssid = ssid
        draft.networkSheet = edited
    }

    private var title: String {
        switch sheet.kind {
        case .router: return "Name the current router"
        case .wifi: return "Add a Wi-Fi, any router"
        case .rename(let old): return "Rename \"\(old)\""
        }
    }

    var body: some View {
        let problem = draft.problem(of: sheet)
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Form {
                switch sheet.kind {
                case .router(let mac):
                    LabeledContent("Router MAC") { Text(mac).font(.body.monospaced()) }
                case .wifi:
                    HStack {
                        TextField("Wi-Fi name", text: Binding(get: { sheet.ssid }, set: setSSID),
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
                case .rename:
                    EmptyView()
                }
                TextField("Name", text: binding(\.name), prompt: Text("as a Wi-Fi name, 32 bytes at most"))
            }
            if sheet.kind == .wifi {
                Text("Wi-Fi name: the network as macOS shows it. Name: what Giftunnel calls it, to choose in Profiles › Only on.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(problem ?? " ").font(.caption).foregroundStyle(.orange)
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

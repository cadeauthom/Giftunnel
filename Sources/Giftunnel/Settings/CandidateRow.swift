import SwiftUI
import GiftunnelCore

/// Wi-Fi names the candidate editor proposes; empty without Location access.
struct WiFiChoices: Equatable {
    var access: SystemNetwork.Access = .notAsked
    var current: String?
    var known: [String] = []
}

struct CandidateRow: View {
    @Binding var candidate: Config.Candidate
    let position: Int
    let aliases: [String]
    /// `Host` aliases of the candidate's `configFile` (Include not followed).
    let fileAliases: [String]
    let canMoveUp: Bool
    let canMoveDown: Bool
    let canDelete: Bool
    /// `defaults.connectTimeoutSeconds`, used when the candidate sets none.
    let defaultTimeout: Int
    let wifi: WiFiChoices
    /// The named networks of the pending changes.
    let networks: [String: Config.Network]
    let now: NetworkNow
    let canNameRouter: Bool
    /// Opens the sheet naming the current router; this host goes on it.
    let nameRouter: () -> Void
    /// A Wi-Fi, any router (nil: typed in the sheet); this host goes on it.
    let addWiFi: (String?) -> Void
    let askLocation: () -> Void
    let move: (Int) -> Void
    let delete: () -> Void

    private var configFileName: String? {
        candidate.configFile.map { ($0 as NSString).lastPathComponent }
    }

    /// The ssh config read before the host is chosen (§5): the standard files, or a file
    /// of the user's, read instead of them (like ssh -F).
    @ViewBuilder private var configMenu: some View {
        Menu {
            Button("~/.ssh/config (standard)") { candidate.configFile = nil }
            Button("Choose a file…") { chooseConfigFile() }
        } label: {
            Text(configFileName ?? "~/.ssh/config")
        }
        .fixedSize()
        .help(candidate.configFile.map { "ssh config: \($0), read instead of ~/.ssh/config (ssh -F)" }
              ?? "ssh config: ~/.ssh/config (standard); choose a file to read instead (ssh -F)")
    }

    private func chooseConfigFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Choose"
        panel.message = "ssh config file read instead of ~/.ssh/config (ssh -F)"
        panel.directoryURL = candidate.configFile.map {
            URL(fileURLWithPath: ConfigValidation.expandTilde($0)).deletingLastPathComponent()
        } ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        candidate.configFile = (url.path as NSString).abbreviatingWithTildeInPath
    }


    private var conditionLabel: some View {
        if let name = candidate.whenNetwork {
            // A forgotten network: the host stays invalid until another one is chosen.
            guard let network = networks[name] else {
                return Label("\(name): no such network", systemImage: "exclamationmark.triangle")
            }
            return Label(name, systemImage: NetworkSymbol.of(network))
        }
        return Label("Any network", systemImage: NetworkSymbol.any)
    }

    private var onWiFiNetwork: Bool {
        candidate.whenNetwork.flatMap { networks[$0] }?.isWiFi ?? false
    }

    @ViewBuilder private var conditionMenu: some View {
        Menu {
            Button("Any network", systemImage: NetworkSymbol.any) { candidate.whenNetwork = nil }
            if !networks.isEmpty {
                Section("Named networks") {
                    ForEach(networks.keys.sorted(), id: \.self) { name in
                        let network = networks[name]!
                        Button(network.matches(now.reading) ? "\(name) (current)" : name,
                               systemImage: NetworkSymbol.of(network)) {
                            candidate.whenNetwork = name
                        }
                    }
                }
            }
            Section {
                Button("Name the current router…", systemImage: NetworkSymbol.router) { nameRouter() }
                    .disabled(!canNameRouter)
                Menu {
                    if let current = wifi.current {
                        Button("\(current) (current)") { addWiFi(current) }
                    }
                    ForEach(wifi.known.filter { $0 != wifi.current }, id: \.self) { name in
                        Button(name) { addWiFi(name) }
                    }
                    Button("Type a Wi-Fi name…") { addWiFi(nil) }
                    if wifi.access == .notAsked {
                        Button("Allow Location access to list Wi-Fi names…") { askLocation() }
                    }
                } label: {
                    Label("Wi-Fi, any router", systemImage: NetworkSymbol.wifi)
                }
            }
        } label: {
            conditionLabel
        }
        .fixedSize()
        .help("Try this host only on this network: a router (by its MAC, Wi-Fi or cable) or a Wi-Fi (by its name, any router)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(position)")
                    .font(.headline.monospacedDigit())
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.quaternary))
                configMenu
                TextField("Host", text: Input.host($candidate.host),
                          prompt: Text("alias from \(configFileName ?? "~/.ssh/config")"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Menu {
                    if let configFileName {
                        Section(configFileName) {
                            ForEach(fileAliases, id: \.self) { alias in
                                Button(alias) { candidate.host = alias }
                            }
                        }
                        // A host of the other list goes with its config: back to the standard one.
                        Section("~/.ssh/config (standard)") {
                            ForEach(aliases, id: \.self) { alias in
                                Button(alias) {
                                    candidate.configFile = nil
                                    candidate.host = alias
                                }
                            }
                        }
                    } else {
                        ForEach(aliases, id: \.self) { alias in
                            Button(alias) { candidate.host = alias }
                        }
                    }
                } label: {
                    Text("Hosts")
                }
                .fixedSize()
                .help(configFileName.map { "Hosts from \($0), then from ~/.ssh/config (choosing one of those goes back to ~/.ssh/config)" }
                      ?? "Hosts from ~/.ssh/config")
                .disabled(aliases.isEmpty && fileAliases.isEmpty)
                Spacer(minLength: 8)
                Group {
                    Button { move(-1) } label: { Image(systemName: "arrow.up") }
                        .disabled(!canMoveUp).help("Try earlier")
                    Button { move(1) } label: { Image(systemName: "arrow.down") }
                        .disabled(!canMoveDown).help("Try later")
                    Button(role: .destructive) { delete() } label: { Image(systemName: "trash") }
                        .disabled(!canDelete).help("Remove this host")
                }
                .buttonStyle(.borderless)
            }
            HStack(spacing: 8) {
                Spacer().frame(width: 22)
                Text("Only on")
                conditionMenu
            }
            if onWiFiNetwork, wifi.access != .granted {
                HStack(spacing: 8) {
                    Spacer().frame(width: 22)
                    Text(wifi.access == .refused
                         ? "Location access is refused (System Settings › Privacy & Security › Location Services): this host is always skipped."
                         : "Needs Location access, asked when the profile is saved.")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    if wifi.access == .refused {
                        LocationSettingsButton()
                    }
                }
            }
            HStack(spacing: 8) {
                Spacer().frame(width: 22)
                Text("Connect timeout")
                NumberField(optional: $candidate.connectTimeoutSeconds, range: Config.Limits.seconds,
                            prompt: String(defaultTimeout), width: 56)
                Text("s").foregroundStyle(.secondary)
                if candidate.connectTimeoutSeconds == nil {
                    Text("(default)").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

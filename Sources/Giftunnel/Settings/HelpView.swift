import SwiftUI
import GiftunnelCore

/// Settings › Help: what every icon and symbol means, and the tunnel life cycle.
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Menu bar icon") {
                    legend(StatusIconKind.idle, "No tunnel")
                    legend(StatusIconKind.connecting, "A tunnel is connecting or reconnecting")
                    legend(StatusIconKind.running, "At least one tunnel is running")
                    legend(StatusIconKind.alert, "A tunnel failed or was cut: see the 🔴 / 🟠 line")
                }

                section("Profile lines") {
                    row("🟢", "Running", "Click: stop · ⌥ click: ♻️ restart")
                    row("🟡", "Connecting or reconnecting", "Click: stop · ⌥ click: ♻️ restart")
                    row("⚪", "Off", "Click: start (stops the profile using the same port)")
                    row("🟠", "Cut by the system (sleep, lock, user switch, network change or lost)",
                        "Click: dismiss · ⌥ click: 💫 retry, or 💢 force start if another program uses the port")
                    row("🔴", "Failed (all hosts failed, port in use, restart loop)",
                        "Click: dismiss · ⌥ click: 💫 retry, or 💢 force start if another program uses the port")
                    Divider()
                    row(MenuProfileRow.fallbackSymbol, "After the dot",
                        "Connected through a fallback host (an earlier host failed)")
                    row(MenuProfileRow.autoRestartSymbol, "After the name",
                        "Auto restart: ssh is relaunched when it dies on its own")
                    row(MenuProfileRow.autoConnectSymbol, "After the name",
                        "Auto restart + auto connect: starts when Giftunnel opens (at login or by hand), and retries once on each reconnection and every 10 min while 🟠 / 🔴")
                    row("⌘1…⌘9", "Shortcuts", "Click the first nine lines; with ⌥ for the ⌥ click")
                    row("Start all \(MenuProfileRow.autoConnectSymbol)", "Menu item",
                        "Starts the \(MenuProfileRow.autoConnectSymbol) Auto connect profiles not running; when all run, Stop all \(MenuProfileRow.autoConnectSymbol) stops them (remembered the next time Giftunnel opens). Global shortcut: General › Shortcut")
                    Text("Hover a line for its details: host in use, state, what a click does.")
                        .font(.callout).foregroundStyle(.secondary)
                }

                section("Profiles and Networks tabs (profiles.json)") {
                    ForEach(ProfilesSync.Status.allCases, id: \.self) { status in
                        row(SyncStatusBadge(status: status), SyncStatusBadge.help(status),
                            "giftunnel diff: \(status.rawValue)")
                    }
                    row(ProblemIcon.image,
                        "A problem to fix", "Hover it or select the profile to see what")
                    Text("The window: a change made here (Settings or command line), not saved. The document: a change made in profiles.json, not in use. Save / Reload of a row acts on it only; Save All / Reload All on the whole file.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                section("Life cycle") {
                    StateDiagram()
                    Text("Started with giftunnel start or restart in a terminal, ssh asks there instead of in a dialog (with --dialog or --no-wait: in a dialog).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) { content() }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title).font(.headline)
        }
    }

    private func legend(_ kind: StatusIconKind, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: StatusIcon.image(kind))
                .frame(width: 24)
            Text(text)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        row(Text(symbol), title, detail)
    }

    private func row(_ icon: some View, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            icon.frame(width: 52, alignment: .center)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

}

import SwiftUI

/// Opens System Settings › Privacy & Security › Location Services, shown when Location
/// access is refused (Networks tab, a host on a Wi-Fi network).
struct LocationSettingsButton: View {
    var body: some View {
        Button("Open Location Settings…") { SystemNetwork.openLocationSettings() }
            .controlSize(.small)
            .help("macOS does not ask again once refused: allow Giftunnel there")
    }
}

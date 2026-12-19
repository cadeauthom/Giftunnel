import SwiftUI
import GiftunnelCore

/// The status of a profile or network of profiles.json (ARCHITECTURE §8.3): a window
/// (teal) for a change made here, a document (yellow) for one made in the file, with the
/// same badge for the same change (thick ring: edited, plus: new, cross: deleted); the window
/// and the document together, orange, for a conflict.
struct SyncStatusBadge: View {
    let status: ProfilesSync.Status

    /// The badge of an edit: an empty, thick circle (drawn, not a symbol).
    private static let ring = "ring"

    /// The base symbol and its badge (nil for the conflict, the window and the document).
    static func symbols(_ status: ProfilesSync.Status) -> (base: String, badge: String?) {
        switch status {
        case .editedHere: return ("macwindow", Self.ring)
        case .newHere: return ("macwindow", "plus.circle.fill")
        case .deletedHere: return ("macwindow", "xmark.circle.fill")
        case .changedOnDisk: return ("doc.fill", Self.ring)
        case .onlyOnDisk: return ("doc.fill", "plus.circle.fill")
        case .deletedOnDisk: return ("doc.fill", "xmark.circle.fill")
        case .conflict: return ("macwindow", nil)
        }
    }

    static func color(_ status: ProfilesSync.Status) -> Color {
        status == .conflict ? .orange : status.isHere ? .teal : .yellow
    }

    static func help(_ status: ProfilesSync.Status) -> String {
        switch status {
        case .editedHere: return "Edited here, not saved"
        case .newHere: return "New here, not saved"
        case .deletedHere: return "Deleted here, not saved"
        case .changedOnDisk: return "Changed in profiles.json"
        case .onlyOnDisk: return "Only in profiles.json"
        case .deletedOnDisk: return "Deleted from profiles.json"
        case .conflict: return "Changed here and in profiles.json: Save keeps yours, Reload takes the file's"
        }
    }

    var body: some View {
        icon
            .foregroundStyle(Self.color(status))
            .help(Self.help(status))
    }

    /// The badge is cut out of the base, and its glyph out of the badge: the row shows
    /// through (selected or not).
    @ViewBuilder private var icon: some View {
        let (base, badge) = Self.symbols(status)
        if let badge {
            let size: CGFloat = 13
            let ratio: CGFloat = 0.9
            let badgeSize = size * ratio
            let offset = CGSize(width: size * (0.12 + ratio * 0.25), height: size * ratio * 0.25)
            Image(systemName: base).font(.system(size: size, weight: .semibold))
                .mask {
                    Rectangle().overlay(alignment: .bottomTrailing) {
                        Image(systemName: "circle.fill").font(.system(size: badgeSize, weight: .black))
                            .scaleEffect(1.3).offset(offset).blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }
                .overlay(alignment: .bottomTrailing) {
                    if badge == Self.ring {
                        // Laid out as the other badges (circle.fill), drawn as a ring.
                        Image(systemName: "circle.fill").font(.system(size: badgeSize, weight: .black))
                            .hidden()
                            .overlay { Circle().strokeBorder(lineWidth: badgeSize * 0.22).padding(badgeSize * 0.13) }
                            .offset(offset)
                    } else {
                        Image(systemName: badge).font(.system(size: badgeSize, weight: .black)).offset(offset)
                    }
                }
                .padding(.trailing, offset.width)
                .padding(.bottom, max(0, offset.height - 2))
        } else {
            // The conflict: the document in front of the window, cut out of it.
            let size: CGFloat = 13
            let docSize = size * 0.95
            let offset = CGSize(width: size * 0.55, height: size * 0.3)
            ZStack(alignment: .topLeading) {
                Image(systemName: base).font(.system(size: size, weight: .semibold))
                    .mask {
                        Rectangle().overlay(alignment: .topLeading) {
                            Image(systemName: "doc.fill").font(.system(size: docSize, weight: .black))
                                .scaleEffect(1.3).offset(offset).blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    }
                Image(systemName: "doc.fill").font(.system(size: docSize, weight: .semibold)).offset(offset)
            }
            .padding(.trailing, offset.width)
            .padding(.bottom, max(0, offset.height - 2))
        }
    }
}

/// A problem to fix (validation): a red octagon, apart from the status icons.
enum ProblemIcon {
    static let symbol = "exclamationmark.octagon.fill"
    static let color = Color.red
    static var image: some View { Image(systemName: symbol).foregroundStyle(color) }
}

/// Save and Reload of one profile or network (§8.3): only that one, at once. Without a
/// pending version (deleted here, or only in the file), they are named after what they
/// do: Restore / Add (Reload), Delete from File (Save).
struct SyncItemButtons: View {
    let model: AppModel
    let item: ConfigSession.Item
    let status: ProfilesSync.Status?
    /// The file on disk can be read (not invalid).
    let diskReadable: Bool
    let noun: String
    /// It has a pending version (shown in the editor).
    var pending = true

    private var reloadTitle: String {
        if pending { return "Reload \(noun)" }
        return status == .onlyOnDisk ? "Add \(noun)" : "Restore \(noun)"
    }

    private var reloadHelp: String {
        if pending { return "Take the version of profiles.json for this \(noun.lowercased()) only (your changes to it are lost)" }
        return "Take this \(noun.lowercased()) back from profiles.json"
    }

    var body: some View {
        HStack {
            Button(reloadTitle) { model.reload(item, caller: .window) }
                .help(reloadHelp)
            Button(pending ? "Save \(noun)" : "Delete from File") { model.save(item, caller: .window) }
                .help(pending ? "Write your version of this \(noun.lowercased()) only to profiles.json (the rest of the file is kept)"
                      : "Remove this \(noun.lowercased()) from profiles.json (the rest of the file is kept)")
        }
        .disabled(status == nil || !diskReadable)
    }
}

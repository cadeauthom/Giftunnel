import SwiftUI
import GiftunnelCore

/// The status of a profile or network of profiles.json (ARCHITECTURE §8.3): blue for a
/// change made here, purple for one made in the file, red for a conflict.
struct SyncStatusBadge: View {
    let status: ProfilesSync.Status

    static func symbol(_ status: ProfilesSync.Status) -> String {
        switch status {
        case .editedHere: return "pencil"
        case .newHere: return "plus.circle"
        case .deletedHere: return "minus.circle"
        case .changedOnDisk: return "arrow.down.doc"
        case .onlyOnDisk: return "doc.badge.plus"
        case .deletedOnDisk: return "trash"
        case .conflict: return "arrow.triangle.merge"
        }
    }

    static func color(_ status: ProfilesSync.Status) -> Color {
        status == .conflict ? .red : status.isHere ? .blue : .purple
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
        Image(systemName: Self.symbol(status))
            .foregroundStyle(Self.color(status))
            .help(Self.help(status))
    }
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

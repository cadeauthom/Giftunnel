import AppKit
import GiftunnelCore

/// Export… / Import… of the Profiles tab (ARCHITECTURE §8.3): one profile per file in
/// `~/.config/giftunnel/profiles/`, as `giftunnel export` / `import`.
extension AppModel {
    /// Writes the selected profile, as shown (pending changes included, problems too),
    /// to `profiles/<name>.json`; asks before replacing a file.
    func exportSelectedProfile() {
        guard let index = settings.selection, settings.config.profiles.indices.contains(index) else { return }
        let profile = settings.config.profiles[index]
        guard let url = ProfileFiles.file(named: profile.name, configDirectory: configStore.directory) else {
            return alert("Not exported", "Give the profile a valid name first: it names the file.")
        }
        var replace = false
        if FileManager.default.fileExists(atPath: url.path) {
            let ask = NSAlert()
            ask.messageText = "Replace \(url.lastPathComponent)?"
            ask.informativeText = "\(url.path) exists."
            ask.addButton(withTitle: "Replace")
            ask.addButton(withTitle: "Cancel")
            guard ask.runModal() == .alertFirstButtonReturn else { return }
            replace = true
        }
        do {
            try ProfileFiles.write(profile, to: url, replace: replace)
        } catch {
            return alert("Not exported", "\(error)")
        }
        log.info(.system, "\(profile.name) exported to \(url.path)", from: .wind)
        let done = NSAlert()
        done.messageText = "\(profile.name) exported"
        done.informativeText = url.path
        done.addButton(withTitle: "OK")
        done.addButton(withTitle: "Show in Finder")
        if done.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// Picks a file (in `profiles/` first) and adds its profile to the pending changes;
    /// a new name is asked only when the file's name is taken.
    func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = ProfileFiles.folder(configDirectory: configStore.directory)
        panel.message = "Profile to import (one profile, as exported)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let json: String
        do {
            json = try String(contentsOf: url, encoding: .utf8)
        } catch {
            return alert("Not imported", "Cannot read \(url.path): \(error.localizedDescription)")
        }
        var rename: String?
        while true {
            do {
                _ = try ProfileEdit.importProfile(json: json, rename: rename).apply(to: &settings.config)
                break
            } catch let error as ProfileEditError {
                // Only a taken (or, once renamed, invalid) name is worth asking again.
                guard let taken = refusedName(error, rename: rename) else {
                    return alert("Not imported", error.message)
                }
                guard let name = askName(taken: taken, problem: rename == nil ? nil : error.message) else { return }
                rename = name
            } catch {
                return alert("Not imported", "\(error)")
            }
        }
        settings.selection = settings.config.profiles.count - 1
        log.info(.system, "\(settings.config.profiles.last?.name ?? "?") imported from \(url.path), not saved yet", from: .wind)
    }

    /// The name that blocked the import: taken, or a new name refused; nil for any other
    /// error (the file's own name invalid: nothing to ask).
    private func refusedName(_ error: ProfileEditError, rename: String?) -> String? {
        switch error.name {
        case .taken(let name): return name
        case .invalid(let name): return rename == nil ? nil : name
        case nil: return nil
        }
    }

    private func askName(taken: String, problem: String?) -> String? {
        let ask = NSAlert()
        ask.messageText = problem == nil ? "A profile named \(taken) exists" : "Name refused"
        ask.informativeText = problem.map { "\($0). Another name:" } ?? "Import it under another name:"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = settings.config.freeProfileName(taken)
        ask.accessoryView = field
        ask.addButton(withTitle: "Import")
        ask.addButton(withTitle: "Cancel")
        ask.window.initialFirstResponder = field
        return ask.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

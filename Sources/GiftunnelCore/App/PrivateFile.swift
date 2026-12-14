import Foundation

/// The app's files are for their owner only (ARCHITECTURE §9, §11): folders 0700,
/// files 0600. One place for that rule.
enum PrivateFile {
    /// Creates a missing folder (and missing parents) for the owner only. An existing
    /// folder is left as it is.
    static func createFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// Writes `data` atomically (temp file + rename), its folder created as above, the
    /// file 0600.
    static func write(_ data: Data, to url: URL) throws {
        try createFolder(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Removes the group and other permissions of `path` (made by older versions, or by
    /// hand). Returns true when it changed them.
    @discardableResult
    static func restrict(_ path: String) -> Bool {
        let fm = FileManager.default
        guard let mode = (try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber,
              mode.intValue & 0o077 != 0 else { return false }
        return (try? fm.setAttributes([.posixPermissions: mode.intValue & 0o700], ofItemAtPath: path)) != nil
    }
}

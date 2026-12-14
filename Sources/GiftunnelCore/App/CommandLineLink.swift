import Foundation

/// The `giftunnel` symlink that makes the app's executable a command (ARCHITECTURE §12):
/// installed and removed from the Settings window.
public enum CommandLineLink {
    public static func defaultPath(homeDirectory: String = NSHomeDirectory()) -> String {
        homeDirectory + "/.local/bin/giftunnel"
    }

    public enum Status: Equatable {
        /// Nothing at the link path.
        case absent
        /// A symlink to this app's executable.
        case installed
        /// A symlink to something else (another copy of the app, or a broken link).
        case other(destination: String)
        /// A file or folder that is not a symlink: never touched.
        case notALink
    }

    enum LinkError: Error, Equatable, CustomStringConvertible {
        case notALink(String)
        case system(String)

        public var description: String {
            switch self {
            case .notALink(let path): return "\(path) exists and is not a symbolic link"
            case .system(let message): return message
            }
        }
    }

    public static func status(at path: String, target: String) -> Status {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: path) else { return .absent }
        guard attributes[.type] as? FileAttributeType == .typeSymbolicLink,
              let destination = try? fm.destinationOfSymbolicLink(atPath: path)
        else { return .notALink }
        return resolved(destination, from: path) == resolved(target, from: target)
            ? .installed : .other(destination: destination)
    }

    /// Creates (or replaces) the symlink to `target`; its folder is created if needed.
    public static func install(at path: String, target: String) throws {
        if status(at: path, target: target) == .notALink { throw LinkError.notALink(path) }
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                   withIntermediateDirectories: true)
            if (try? fm.attributesOfItem(atPath: path)) != nil { try fm.removeItem(atPath: path) }
            try fm.createSymbolicLink(atPath: path, withDestinationPath: target)
        } catch {
            throw LinkError.system(error.localizedDescription)
        }
    }

    /// Removes the symlink (whatever it points to); a file that is not a symlink stays.
    public static func remove(at path: String) throws {
        switch status(at: path, target: "") {
        case .absent: return
        case .notALink: throw LinkError.notALink(path)
        case .installed, .other:
            do { try FileManager.default.removeItem(atPath: path) } catch {
                throw LinkError.system(error.localizedDescription)
            }
        }
    }

    /// Absolute, symlink-free path of `destination` (relative to the link's folder).
    private static func resolved(_ destination: String, from link: String) -> String {
        let absolute = destination.hasPrefix("/")
            ? destination
            : ((link as NSString).deletingLastPathComponent as NSString).appendingPathComponent(destination)
        return URL(fileURLWithPath: absolute).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

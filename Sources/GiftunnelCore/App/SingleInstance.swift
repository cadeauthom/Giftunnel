import Darwin
import Foundation

/// Only one app instance may run (it owns the tunnels and the state file): the first one
/// holds an exclusive lock on a file until it exits; the kernel releases it on exit,
/// crash included.
public enum SingleInstance {
    public static func defaultPath(homeDirectory: String = NSHomeDirectory()) -> String {
        AppFolders.url(AppFolders.support, "app.lock", homeDirectory: homeDirectory).path
    }

    /// Takes the lock and returns its descriptor (keep it open for the process lifetime),
    /// or nil when another process holds it. Throws if the lock file cannot be opened.
    public static func acquire(path: String = defaultPath()) throws -> Int32? {
        let folder = (path as NSString).deletingLastPathComponent
        try PrivateFile.createFolder(URL(fileURLWithPath: folder))
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ControlSocket.SocketError.system("open", errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { return nil }
            throw ControlSocket.SocketError.system("flock", code)
        }
        return fd
    }
}

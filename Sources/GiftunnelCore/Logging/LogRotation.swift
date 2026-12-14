import Foundation

/// Log files (ARCHITECTURE §10): `giftunnel.log` (current) and `giftunnel.log.1`
/// (previous), each limited to `maxLines` lines. When the current file is full it
/// becomes the previous one (the old previous file is deleted) and a new current
/// file starts.
enum LogRotation {
    static let currentName = "giftunnel.log"
    static let previousName = "giftunnel.log.1"

    /// Moves the current file to the previous one, keeping at most `maxLines` lines
    /// (the current file can be longer than the limit after the limit was lowered).
    static func rotate(directory: URL, maxLines: Int) {
        let fm = FileManager.default
        let current = directory.appendingPathComponent(currentName)
        let previous = directory.appendingPathComponent(previousName)
        guard fm.fileExists(atPath: current.path) else { return }
        try? fm.removeItem(at: previous)
        try? fm.moveItem(at: current, to: previous)
        if lineCount(of: previous) > maxLines {
            keepLastLines(maxLines, of: previous)
        }
    }

    static func lineCount(of url: URL) -> Int {
        guard let data = try? Data(contentsOf: url) else { return 0 }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    /// Rewrites `url` with its last `count` lines.
    static func keepLastLines(_ count: Int, of url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        var newlines = 0
        var index = data.endIndex
        // The last byte is a newline: stop at the newline before the `count` last lines.
        while index > data.startIndex {
            index -= 1
            if data[index] == 0x0A {
                newlines += 1
                if newlines == count + 1 {
                    try? PrivateFile.write(Data(data[(index + 1)...]), to: url)
                    return
                }
            }
        }
    }
}

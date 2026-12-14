import Foundation

/// Host aliases declared in `~/.ssh/config` (ARCHITECTURE §5.2).
///
/// Collects the names of `Host` lines (keyword case-insensitive, `Host a b`,
/// `Host=a` and `Host = a` forms), in order of first appearance, skipping patterns
/// (`*`, `?`, `!`). `Include` is not followed; its presence is reported so the
/// caller can log a warning.
public struct SSHConfigAliases: Equatable, Sendable {
    public var aliases: [String]
    var hasInclude: Bool

    public init(aliases: [String] = [], hasInclude: Bool = false) {
        self.aliases = aliases
        self.hasInclude = hasInclude
    }

    public static func defaultFileURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory).appendingPathComponent(".ssh/config")
    }

    /// Reads and parses the file; a missing or unreadable file gives no alias.
    public static func load(from url: URL = defaultFileURL()) -> SSHConfigAliases {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return SSHConfigAliases()
        }
        return parse(text)
    }

    public static func parse(_ text: String) -> SSHConfigAliases {
        var result = SSHConfigAliases()
        var seen: Set<String> = []
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard let (keyword, arguments) = splitLine(String(rawLine)) else { continue }
            switch keyword.lowercased() {
            case "host":
                for name in arguments where !isPattern(name) && seen.insert(name).inserted {
                    result.aliases.append(name)
                }
            case "include":
                result.hasInclude = true
            default:
                break
            }
        }
        return result
    }

    /// `keyword args…` or `keyword=args…`; `nil` for blank lines and comments.
    static func splitLine(_ line: String) -> (String, [String])? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { return nil }
        guard let end = trimmed.firstIndex(where: { $0 == "=" || $0.isWhitespace }) else {
            return (trimmed, [])
        }
        let keyword = String(trimmed[..<end])
        var rest = trimmed[end...].drop(while: \.isWhitespace)
        if rest.first == "=" { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        return (keyword, arguments(String(rest)))
    }

    /// Splits on whitespace; double quotes group words and are removed.
    static func arguments(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var hasToken = false
        for ch in text {
            if ch == "\"" {
                inQuotes.toggle()
                hasToken = true
            } else if ch.isWhitespace && !inQuotes {
                if hasToken { result.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(ch)
                hasToken = true
            }
        }
        if hasToken { result.append(current) }
        return result.filter { !$0.isEmpty }
    }

    static func isPattern(_ name: String) -> Bool {
        name.contains("*") || name.contains("?") || name.contains("!")
    }
}

import Foundation

/// Where the project is published: the JSON schemas of the config files are served from
/// there (`$schema`, CONFIG.md).
public enum Repository {
    public static let url = "https://github.com/cadeauthom/Giftunnel"
    /// Raw files of the `main` branch.
    static let raw = "https://raw.githubusercontent.com/cadeauthom/Giftunnel/main"
}

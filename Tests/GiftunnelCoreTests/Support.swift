import Foundation
@testable import GiftunnelCore

/// Repository paths, computed from this file's location
/// (`Tests/GiftunnelCoreTests/Support.swift` → three levels up).
enum Repo {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let examples = root.appendingPathComponent("docs/examples")

    static func example(_ name: String) throws -> Data {
        try Data(contentsOf: examples.appendingPathComponent(name))
    }

    static func jsonFiles(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") }
            .sorted()
    }
}

/// A temporary directory removed when the value is deinitialised.
final class TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("giftunnel-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ relativePath: String) -> URL {
        url.appendingPathComponent(relativePath)
    }
}

/// Polls `condition` until true or `timeout` elapses.
func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

extension ProfileEdit {
    /// Profile edits on a list of profiles (with `networks` for `--when-network`).
    @discardableResult
    func apply(to profiles: inout [Config.Profile], networks: [String: Config.Network] = [:],
               current: CurrentNetwork = CurrentNetwork()) throws -> String {
        var config = Config(profiles: profiles, networks: networks)
        let summary = try apply(to: &config, current: current)
        profiles = config.profiles
        return summary
    }
}

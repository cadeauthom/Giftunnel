import Foundation
import Testing
@testable import GiftunnelCore

/// The answers of the app to the command line built from values (`ControlReplies`).
@Suite struct ControlRepliesTests {
    private let rows = [
        MenuProfileRow(profileName: "frontdoor", port: 8080, state: .running(host: "gw", since: Date()), inConfig: true),
        MenuProfileRow(profileName: "lab", port: 8081, state: .stopped, inConfig: true),
        MenuProfileRow(profileName: "cluster", port: 8082, state: .failed(reason: "x"), inConfig: true),
    ]

    private let config = Config(profiles: [
        Config.Profile(name: "frontdoor", port: 8080, autoRestart: true, autoConnect: true, interactive: false,
                       candidates: [.init(host: "gw")]),
        Config.Profile(name: "lab", port: 8081, autoRestart: false, autoConnect: false, interactive: false,
                       candidates: [.init(host: "lab")]),
    ])

    private func row(_ name: String) -> MenuProfileRow { rows.first { $0.profileName == name }! }

    @Test func statusAndState() {
        #expect(ControlReplies.status(rows, profile: "lab", json: false).exitCode == ControlExit.stopped)
        #expect(ControlReplies.state(rows, profile: "frontdoor") == ControlResponse(output: ["running"]))
        #expect(ControlReplies.state(rows, profile: "cluster").exitCode == ControlExit.failed)
        #expect(ControlReplies.status(rows, profile: "nope", json: true) == .unknownProfile("nope"))
        #expect(ControlReplies.state(rows, profile: "nope") == .unknownProfile("nope"))
    }

    @Test func lists() {
        #expect(ControlReplies.listFiltered(rows, active: true, port: nil, names: true, json: false).output == ["frontdoor"])
        #expect(ControlReplies.listFiltered(rows, active: false, port: 9999, names: false, json: false).output == [])
        #expect(ControlReplies.list(rows, json: false).output.count == 3)
        #expect(ControlReplies.list(rows, json: true).output.first == "[")
    }

    @Test func tunnelSteps() {
        typealias Step = ControlReplies.TunnelStep
        #expect(ControlReplies.tunnelStep(.stop, on: row("lab")) == Step.reply(ControlResponse(output: ["lab is not running"])))
        #expect(ControlReplies.tunnelStep(.stop, on: row("frontdoor")) == .perform(.stop))
        #expect(ControlReplies.tunnelStep(.dismiss, on: row("lab")) == Step.reply(ControlResponse(output: ["lab has no alert"])))
        #expect(ControlReplies.tunnelStep(.dismiss, on: row("cluster")) == .perform(.dismiss))
        // Start: already active → its line; in alert → retry.
        #expect(ControlReplies.tunnelStep(.start, on: row("frontdoor")) == Step.reply(ControlResponse(output: ControlOutput.lines([row("frontdoor")]))))
        #expect(ControlReplies.tunnelStep(.start, on: row("lab")) == .perform(.start))
        #expect(ControlReplies.tunnelStep(.start, on: row("cluster")) == .perform(.retry))
        #expect(ControlReplies.tunnelStep(.restart, on: row("lab"))
                == Step.reply(.failure(ControlExit.failed, "lab is not running (giftunnel start lab)")))
        #expect(ControlReplies.tunnelStep(.restart, on: row("frontdoor")) == .perform(.restart))
        #expect(ControlReplies.tunnelStep(.force, on: row("lab")) == .perform(.forceStart))
    }

    @Test func autoConnectLinesListOnlyThoseProfiles() {
        let response = ControlReplies.autoConnectLines(rows, config: config)
        #expect(response.output.count == 1 && response.output[0].contains("frontdoor"))
    }

    @Test func reload() {
        let ok = ControlReplies.reload([.init(file: .profiles, droppedChanges: true, error: nil),
                                        .init(file: .general, droppedChanges: false, error: nil)])
        #expect(ok == ControlResponse(output: ["profiles.json reloaded; its pending changes dropped", "config.json reloaded"]))
        let bad = ControlReplies.reload([.init(file: .general, droppedChanges: false, error: "bad port")])
        #expect(bad == ControlResponse(exitCode: ControlExit.failed,
                                       errors: ["config.json is invalid: bad port (the config in use is kept)"]))
    }

    @Test func save() {
        let dirty: Set<ConfigFile> = [.general]
        let onDisk: Set<ConfigFile> = [.profiles]
        #expect(ControlReplies.filesToSave(overwrite: false, isDirty: dirty.contains, differsOnDisk: onDisk.contains) == [.general])
        #expect(Set(ControlReplies.filesToSave(overwrite: true, isDirty: dirty.contains, differsOnDisk: onDisk.contains)) == [.general, .profiles])
        #expect(ControlReplies.save([], overwrite: false) { _ in nil } == ControlResponse(output: ["nothing to save"]))
        #expect(ControlReplies.save([.profiles, .general], overwrite: true) { _ in nil }
                == ControlResponse(output: ["profiles.json written", "config.json written"]))
        // Stops at the first refusal, with what was saved before.
        let refused = ControlReplies.save([.profiles, .general], overwrite: false) { $0 == .general ? "refused" : nil }
        #expect(refused == ControlResponse(exitCode: ControlExit.failed, output: ["profiles.json saved"], errors: ["refused"]))
    }

    @Test func diff() {
        let same = ProfilesSync(reference: config, mine: config, disk: config)
        #expect(ControlReplies.diff(same, from: config, to: config).output == ["no pending change"])
        var changed = config
        changed.profiles[1].port = 9091
        let sync = ProfilesSync(reference: config, mine: changed, disk: config)
        #expect(ControlReplies.diff(sync, from: config, to: changed).output.first?.hasPrefix("edited       lab  port 9091") == true)
    }

    @Test func itemsByName() {
        var mine = config
        mine.networks["home"] = .wifi("Home")
        let sync = ProfilesSync(reference: config, mine: mine, disk: config)
        let found = ControlReplies.items(profiles: ["lab"], networks: ["home"], in: sync)
        #expect(found.unknown == nil && found.items.map(\.name) == ["lab", "network home"])
        #expect(ControlReplies.items(profiles: ["nope"], networks: [], in: sync).unknown == .unknownProfile("nope"))
        #expect(ControlReplies.items(profiles: [], networks: ["nope"], in: sync).unknown?.exitCode == ControlExit.usage)
        let each = ControlReplies.each(found.items, verb: "saved") { $0 == .network("home") ? "Not saved: x" : nil }
        #expect(each == ControlResponse(exitCode: ControlExit.failed, output: ["profiles.json: lab saved"],
                                        errors: ["Not saved: x"]))
    }

    @Test func configAndOutcome() {
        var edited = config
        #expect(ControlReplies.config(key: nil, value: nil, in: &edited).output == GeneralSettings.lines(config))
        let unknown = ControlReplies.config(key: "nope", value: nil, in: &edited)
        #expect(unknown.exitCode == ControlExit.usage && unknown.errors[0].hasPrefix("unknown setting \"nope\""))
        struct Other: Error {}
        #expect(ControlReplies.outcome { "done" } == ControlResponse(output: ["done"]))
        #expect(ControlReplies.outcome { throw Other() }.exitCode == ControlExit.usage)
    }

    @Test func launchAtLogin() {
        #expect(ControlReplies.launchAtLogin(true, status: .disabled, error: "denied")
                == .failure(ControlExit.failed, "launch at login: denied"))
        // Read only: the error is not a failure of this command.
        #expect(ControlReplies.launchAtLogin(nil, status: .disabled, error: "denied").exitCode == ControlExit.ok)
    }

    @Test func show() {
        #expect(ControlReplies.show(profile: "nope", json: false, config: config) == .unknownProfile("nope"))
        #expect(ControlReplies.show(profile: "lab", json: false, config: config).output[0].hasPrefix("lab: "))
        #expect(ControlReplies.show(profile: "lab", json: true, config: config).output.first == "{")
    }

    @Test func export() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(ControlReplies.export(profile: "nope", to: nil, replace: false, config: config, configDirectory: folder)
                == .unknownProfile("nope"))
        let file = folder.appendingPathComponent("profiles/lab.json")
        #expect(ControlReplies.export(profile: "lab", to: nil, replace: false, config: config, configDirectory: folder)
                == ControlResponse(output: ["lab exported to \(file.path)"]))
        let again = ControlReplies.export(profile: "lab", to: nil, replace: false, config: config, configDirectory: folder)
        #expect(again.exitCode == ControlExit.failed && again.errors[0].hasSuffix("exists (--force to replace it)"))
        let to = folder.appendingPathComponent("elsewhere.json").path
        #expect(ControlReplies.export(profile: "lab", to: to, replace: false, config: config, configDirectory: folder)
                == ControlResponse(output: ["lab exported to \(to)"]))
    }
}

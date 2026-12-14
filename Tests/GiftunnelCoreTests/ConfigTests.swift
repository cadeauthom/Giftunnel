import Foundation
import Testing
@testable import GiftunnelCore

private let home = "/Users/test"

/// A file with a key of config.json is read as config.json, else as profiles.json.
private func parse(_ json: String) throws -> Config {
    let general = ["\"defaults\"", "\"logs\"", "\"cutOn\"", "\"toggleAutoConnectShortcut\""].contains { json.contains($0) }
    return try Config.parse(Data(json.utf8), as: general ? .general : .profiles, homeDirectory: home)
}

private func issues(_ json: String) -> [ConfigIssue] {
    do {
        _ = try parse(json)
        return []
    } catch let error as ConfigError {
        return error.issues
    } catch {
        Issue.record("unexpected error \(error)")
        return []
    }
}

/// `config*.json` examples are general files, the others profiles files.
private func role(_ name: String) -> ConfigFile {
    (name as NSString).lastPathComponent.hasPrefix("config") ? .general : .profiles
}

private func parseExample(_ name: String) throws -> Config {
    try Config.parse(try Repo.example(name), as: role(name), homeDirectory: home)
}

private func issues(ofExample name: String) throws -> [ConfigIssue] {
    do {
        _ = try parseExample(name)
        return []
    } catch let error as ConfigError {
        return error.issues
    }
}

@Suite struct ConfigExampleTests {
    @Test func validExamplesDecodeAndValidate() throws {
        let files = try Repo.jsonFiles(in: Repo.examples)
        #expect(files == ["config.json", "profiles-full.json", "profiles-minimal.json", "profiles-shared-port.json"])
        for file in files {
            #expect(throws: Never.self, "\(file)") { _ = try parseExample(file) }
        }
    }

    /// config.json repeats every default.
    @Test func generalExampleContent() throws {
        #expect(try parseExample("config.json") == Config())
    }

    @Test func fullExampleContent() throws {
        let config = try parseExample("profiles-full.json")
        let expected = Config(profiles: [
            Config.Profile(
                name: "frontdoor", port: 8080, autoRestart: true, autoConnect: true, interactive: false,
                candidates: [
                    Config.Candidate(host: "gw", whenNetwork: "home", connectTimeoutSeconds: 3),
                    Config.Candidate(host: "frontdoor", configFile: "~/.ssh/tunnels.conf"),
                ]
            )
        ], networks: homeNetworks)
        #expect(config == expected)
    }

    static let expectedInvalid: [String: ConfigIssue] = [
        "auto-connect-interactive.json": ConfigIssue(
            path: #"profiles[0] "a" › autoConnect"#, kind: .autoConnectInteractive),
        "auto-connect-without-auto-restart.json": ConfigIssue(
            path: #"profiles[0] "a" › autoConnect"#, kind: .autoConnectWithoutAutoRestart),
        "bad-port.json": ConfigIssue(
            path: #"profiles[0] "a" › port"#, kind: .outOfRange(value: 70000, allowed: "1024–65535")),
        "bad-version.json": ConfigIssue(path: "version", kind: .unsupportedVersion(2)),
        "duplicate-name.json": ConfigIssue(path: #"profiles[1] "a" › name"#, kind: .duplicateName("a")),
        "network-bad-mac.json": ConfigIssue(path: "networks › home › gatewayMac", kind: .invalidMAC("00:00:5e:00:53")),
        "network-same-mac.json": ConfigIssue(path: "networks › office", kind: .sameNetwork("home")),
        "network-same-ssid.json": ConfigIssue(path: "networks › office", kind: .sameNetwork("home")),
        "network-any-without-ssid.json": ConfigIssue(path: "networks › home", kind: .anyRouterWithoutSsid),
        "network-mac-with-ssid.json": ConfigIssue(path: "networks › home › ssid", kind: .ssidWithRouter),
        "network-unknown.json": ConfigIssue(
            path: #"profiles[0] "a" › candidates[0] › whenNetwork"#, kind: .unknownNetwork("office")),
        "network-name-too-long.json": ConfigIssue(path: "networks › example-network-name-longer-than-32-bytes",
                                                  kind: .networkNameTooLong("example-network-name-longer-than-32-bytes")),
        "ssid-empty.json": ConfigIssue(path: "networks › home › ssid", kind: .invalidSsid("")),
        "ssid-too-long.json": ConfigIssue(
            path: "networks › home › ssid", kind: .invalidSsid("example-wifi-name-longer-than-32-bytes")),
        "when-ssid.json": ConfigIssue(path: "profiles[0] › candidates[0] › whenSsid", kind: .unknownKey),
        "when-lan.json": ConfigIssue(path: "profiles[0] › candidates[0] › whenLan", kind: .unknownKey),
        "when-ip.json": ConfigIssue(path: "profiles[0] › candidates[0] › whenIp", kind: .unknownKey),
        "host-injection.json": ConfigIssue(
            path: #"profiles[0] "a" › candidates[0] › host"#,
            kind: .invalidHost("-oProxyCommand=evil", .leadingDash)),
        "host-whitespace.json": ConfigIssue(
            path: #"profiles[0] "a" › candidates[0] › host"#, kind: .invalidHost("frontdoor lan", .whitespace)),
        "name-whitespace.json": ConfigIssue(
            path: #"profiles[0] " frontdoor " › name"#, kind: .profileNameCharacters(" frontdoor ")),
        "name-characters.json": ConfigIssue(
            path: #"profiles[0] "lab (old)" › name"#, kind: .profileNameCharacters("lab (old)")),
        "no-candidate.json": ConfigIssue(path: #"profiles[0] "a" › candidates"#, kind: .noCandidate),
        "candidate-config-file-relative.json": ConfigIssue(
            path: #"profiles[0] "a" › candidates[0] › configFile"#, kind: .relativePath("tunnels.conf")),
        "candidate-config-file-wildcard.json": ConfigIssue(
            path: #"profiles[0] "a" › candidates[0] › configFile"#, kind: .configFileCharacters("~/.ssh/conf.d/*")),
        "config-bad-shortcut.json": ConfigIssue(path: "toggleAutoConnectShortcut", kind: .invalidShortcut("g")),
        "config-relative-ssh-path.json": ConfigIssue(path: "defaults › sshPath", kind: .relativeSSHPath("bin/ssh")),
        "config-relative-log-directory.json": ConfigIssue(path: "logs › directory", kind: .relativePath("logs")),
        "config-with-profiles.json": ConfigIssue(path: "profiles", kind: .belongsInOtherFile("profiles.json")),
        "profiles-with-defaults.json": ConfigIssue(path: "defaults", kind: .belongsInOtherFile("config.json")),
        "unknown-key.json": ConfigIssue(path: "profiles[0] › autorestart", kind: .unknownKey),
        "wrong-type.json": ConfigIssue(path: "profiles[0] › port", kind: .wrongType(expected: "an integer")),
    ]

    @Test func configFileRules() {
        let home = "/Users/test"
        for ok in ["/etc/ssh/tunnels.conf", "~/.ssh/my tunnels.conf", "~"] {
            #expect(ConfigValidation.configFileProblem(ok, homeDirectory: home) == nil)
        }
        #expect(ConfigValidation.configFileProblem("tunnels.conf", homeDirectory: home) == .relativePath("tunnels.conf"))
        for bad in ["/a\"b", "/a\nb", "/a\tb", "/a*", "/a?", "/a[b]"] {
            #expect(ConfigValidation.configFileProblem(bad, homeDirectory: home) == .configFileCharacters(bad))
        }
    }

    @Test func everyInvalidExampleHasAnExpectation() throws {
        let files = try Repo.jsonFiles(in: Repo.examples.appendingPathComponent("invalid"))
        #expect(files == Self.expectedInvalid.keys.sorted())
    }

    @Test(arguments: expectedInvalid.keys.sorted())
    func invalidExampleFailsWithExpectedIssue(file: String) throws {
        let found = try issues(ofExample: "invalid/\(file)")
        #expect(found == [Self.expectedInvalid[file]!])
    }
}

@Suite struct ConfigDecodingTests {
    @Test func defaultsAppliedWhenKeysAreMissing() throws {
        let config = try parse(#"{"version":1,"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x"}]}]}"#)
        #expect(config.defaults == Config.Defaults())
        #expect(config.logs == Config.Logs())
        #expect(config.cutOn == Config.CutOn())
        #expect(config.defaults.sshPath == "/usr/bin/ssh")
        #expect(config.defaults.serverAliveInterval == 30)
        #expect(config.defaults.serverAliveCountMax == 3)
        #expect(config.defaults.connectTimeoutSeconds == 10)
        #expect(config.defaults.restartDelaySeconds == 2)
        #expect(config.defaults.maxRestarts == 5)
        #expect(config.defaults.restartWindowMinutes == 5)
        #expect(config.defaults.stopGraceSeconds == 3)
        #expect(config.logs.maxLines == 2_000)
        #expect(config.cutOn.sleepLongerThanMinutes == 15)
        #expect(config.cutOn.screenLock == false)
        #expect(config.cutOn.screensaver == false)
        #expect(config.cutOn.userSwitch == true)
        #expect(config.cutOn.networkChange == true)
        let profile = config.profiles[0]
        #expect(profile.autoRestart == false)
        #expect(profile.interactive == false)  // user 2026-11-30: off by default
        #expect(profile.candidates[0].whenNetwork == nil)
        #expect(config.networks.isEmpty)
        #expect(profile.candidates[0].connectTimeoutSeconds == nil)
    }

    @Test func partialSectionKeepsOtherDefaults() throws {
        let config = try parse(#"{"version":1,"defaults":{"connectTimeoutSeconds":4}}"#)
        #expect(config.defaults.connectTimeoutSeconds == 4)
        #expect(config.defaults.serverAliveInterval == 30)
    }

    @Test func sleepThresholdNullMeansNever() throws {
        let config = try parse(#"{"version":1,"cutOn":{"sleepLongerThanMinutes":null}}"#)
        #expect(config.cutOn.sleepLongerThanMinutes == nil)
        let zero = try parse(#"{"version":1,"cutOn":{"sleepLongerThanMinutes":0}}"#)
        #expect(zero.cutOn.sleepLongerThanMinutes == 0)
    }

    @Test func schemaKeyToleratedAtTopLevelOnly() throws {
        #expect(throws: Never.self) { try parse(#"{"$schema":"x","version":1,"profiles":[]}"#) }
        #expect(issues(#"{"version":1,"logs":{"$schema":"x"}}"#)
            == [ConfigIssue(path: "logs › $schema", kind: .unknownKey)])
    }

    @Test func unknownKeysRejectedAtEveryLevel() {
        #expect(issues(#"{"version":1,"profiles":[],"extra":1}"#)
            == [ConfigIssue(path: "extra", kind: .unknownKey)])
        #expect(issues(#"{"version":1,"defaults":{"sshpath":"/x"}}"#)
            == [ConfigIssue(path: "defaults › sshpath", kind: .unknownKey)])
        #expect(issues(#"{"version":1,"logs":{"maxDays":7}}"#)
            == [ConfigIssue(path: "logs › maxDays", kind: .unknownKey)])
        #expect(issues(#"{"version":1,"cutOn":{"sleep":1}}"#)
            == [ConfigIssue(path: "cutOn › sleep", kind: .unknownKey)])
        #expect(issues(#"{"version":1,"profiles":[{"name":"a","port":1,"candidates":[{"host":"x","ip":"1.2.3.4"}]}]}"#)
            == [ConfigIssue(path: "profiles[0] › candidates[0] › ip", kind: .unknownKey)])
    }

    @Test func missingRequiredKeys() {
        #expect(issues(#"{"profiles":[]}"#) == [ConfigIssue(path: "version", kind: .missingKey)])
        #expect(issues(#"{"version":1}"#).isEmpty)  // profiles live in their own file (D34)
        #expect(issues(#"{"version":1,"profiles":[{"name":"a","candidates":[{"host":"x"}]}]}"#)
            == [ConfigIssue(path: "profiles[0] › port", kind: .missingKey)])
        #expect(issues(#"{"version":1,"profiles":[{"name":"a","port":1,"candidates":[{}]}]}"#)
            == [ConfigIssue(path: "profiles[0] › candidates[0] › host", kind: .missingKey)])
    }

    @Test func wrongTypes() {
        #expect(issues(#"{"version":1,"profiles":[{"name":"a","port":1,"autoRestart":"yes","candidates":[{"host":"x"}]}]}"#)
            == [ConfigIssue(path: "profiles[0] › autoRestart", kind: .wrongType(expected: "a boolean"))])
        #expect(issues(#"{"version":1,"profiles":{}}"#)
            == [ConfigIssue(path: "profiles", kind: .wrongType(expected: "an array"))])
        #expect(issues(#"{"version":1,"profiles":[{"name":null,"port":1,"candidates":[{"host":"x"}]}]}"#)
            == [ConfigIssue(path: "profiles[0] › name", kind: .wrongType(expected: "a string"))])
        #expect(issues(#"[]"#) == [ConfigIssue(path: "", kind: .wrongType(expected: "an object"))])
    }

    @Test func invalidJSON() {
        let found = issues("{")
        #expect(found.count == 1)
        if case .invalidJSON = found.first?.kind {} else { Issue.record("expected invalidJSON, got \(found)") }
    }

    @Test func autoConnectIsWrittenOnlyWhenOn() throws {
        var config = Config(profiles: [Config.Profile(name: "a", port: 1024, autoRestart: true, interactive: false,
                                                      candidates: [.init(host: "h")])])
        #expect(!String(decoding: try config.encoded(as: .profiles), as: UTF8.self).contains("autoConnect"))
        config.profiles[0].autoConnect = true
        let reparsed = try Config.parse(try config.encoded(as: .profiles), as: .profiles, homeDirectory: home)
        #expect(reparsed.profiles[0].autoConnect)
    }

    @Test func roundTripPreservesContentAndOrder() throws {
        for file in try Repo.jsonFiles(in: Repo.examples) {
            let original = try parseExample(file)
            let reparsed = try Config.parse(try original.encoded(as: role(file)), as: role(file), homeDirectory: home)
            #expect(reparsed == original, "\(file)")
        }
        let shared = try parseExample("profiles-shared-port.json")
        let reparsed = try Config.parse(try shared.encoded(as: .profiles), as: .profiles, homeDirectory: home)
        #expect(reparsed.profiles.map(\.name) == ["frontdoor", "cluster", "lab", "lab-batch"])
    }

    @Test func roundTripKeepsNullSleepThreshold() throws {
        var config = Config()
        config.cutOn.sleepLongerThanMinutes = nil
        let data = try config.encoded(as: .general)
        #expect(String(decoding: data, as: UTF8.self).contains(#""sleepLongerThanMinutes" : null"#))
        #expect(try Config.parse(data, as: .general, homeDirectory: home) == config)
    }

    @Test func encodingWritesOnlyNonDefaultValues() throws {
        let minimal = try parseExample("profiles-minimal.json")
        #expect(String(decoding: try minimal.encoded(as: .profiles), as: UTF8.self) == """
            {
              "profiles" : [
                {
                  "candidates" : [
                    {
                      "host" : "frontdoor"
                    }
                  ],
                  "name" : "frontdoor",
                  "port" : 8080
                }
              ],
              "version" : 1
            }

            """)
        // config.json only repeats the defaults: nothing but the version is written.
        let general = try parseExample("config.json")
        #expect(String(decoding: try general.encoded(as: .general), as: UTF8.self) == """
            {
              "version" : 1
            }

            """)
        let full = try parseExample("profiles-full.json")
        let text = String(decoding: try full.encoded(as: .profiles), as: UTF8.self)
        for key in ["defaults", "logs", "cutOn", "$schema"] {
            #expect(!text.contains("\"\(key)\""), "\(key)")
        }
        #expect(text.contains(#""autoRestart" : true"#))
        #expect(!text.contains("interactive"))  // false: the default, not written
        #expect(text.contains(#""connectTimeoutSeconds" : 3"#))
    }

    @Test func encodingWritesChangedValuesSortedWithoutEscapedSlashes() throws {
        var config = Config()
        config.defaults.sshPath = "/opt/homebrew/bin/ssh"
        config.logs.maxLines = 500
        config.cutOn.screenLock = true
        config.profiles = [Config.Profile(name: "a", port: 1024, interactive: true, candidates: [.init(host: "x")])]
        let text = String(decoding: try JSONFile.encode(config), as: UTF8.self)
        #expect(text.contains(#""sshPath" : "/opt/homebrew/bin/ssh""#))
        #expect(!text.contains("serverAliveInterval"))
        #expect(text.contains(#""maxLines" : 500"#))
        #expect(text.contains(#""screenLock" : true"#))
        #expect(!text.contains("userSwitch"))
        #expect(text.contains(#""interactive" : true"#))
        #expect(!text.contains("autoRestart"))
        let keys = ["cutOn", "defaults", "logs", "profiles", "version"]
        let positions = keys.compactMap { text.range(of: "\"\($0)\"")?.lowerBound }
        #expect(positions.count == keys.count)
        #expect(positions == positions.sorted())
        #expect(text.hasSuffix("\n"))
        let general = try Config.parse(config.encoded(as: .general), as: .general, homeDirectory: home)
        let profiles = try Config.parse(config.encoded(as: .profiles), as: .profiles, homeDirectory: home)
        #expect(general.defaults == config.defaults && general.logs == config.logs && general.cutOn == config.cutOn)
        #expect(profiles.profiles == config.profiles)
    }
}

@Suite struct ConfigValidationTests {
    private func profile(name: String = "a", port: Int = 8080, candidates: [Config.Candidate] = [.init(host: "x")]) -> Config.Profile {
        Config.Profile(name: name, port: port, candidates: candidates)
    }

    private func validate(_ config: Config) -> [ConfigIssue] {
        ConfigValidation.validate(config, homeDirectory: home)
    }

    @Test func defaultConfigIsValid() {
        #expect(validate(Config()).isEmpty)
    }

    @Test func rangesOfGlobalSettings() {
        var config = Config()
        config.defaults.serverAliveInterval = 0
        config.defaults.serverAliveCountMax = 0
        config.defaults.connectTimeoutSeconds = 0
        config.defaults.restartDelaySeconds = -1
        config.defaults.maxRestarts = 0
        config.defaults.restartWindowMinutes = 0
        config.defaults.stopGraceSeconds = 0
        config.logs.maxLines = 99
        config.cutOn.sleepLongerThanMinutes = -1
        let paths = validate(config).map(\.path)
        #expect(paths == [
            "defaults › serverAliveInterval", "defaults › serverAliveCountMax",
            "defaults › connectTimeoutSeconds", "defaults › restartDelaySeconds",
            "defaults › maxRestarts", "defaults › restartWindowMinutes", "defaults › stopGraceSeconds",
            "logs › maxLines", "cutOn › sleepLongerThanMinutes",
        ])
    }

    @Test func boundaryValuesAreValid() {
        var config = Config(profiles: [profile(port: 1024), profile(name: "b", port: 65535)])
        config.defaults.restartDelaySeconds = 0
        config.logs.maxLines = 100
        config.cutOn.sleepLongerThanMinutes = 0
        #expect(validate(config).isEmpty)
    }

    @Test func portRange() {
        #expect(validate(Config(profiles: [profile(port: 0)])).map(\.kind)
            == [.outOfRange(value: 0, allowed: "1024–65535")])
    }

    @Test func sshPathTildeExpansion() {
        var config = Config()
        config.defaults.sshPath = "~/bin/ssh"
        #expect(validate(config).isEmpty)
        config.defaults.sshPath = "~"
        #expect(validate(config).isEmpty)
        config.defaults.sshPath = "~other/ssh"
        #expect(validate(config).map(\.kind) == [.relativeSSHPath("~other/ssh")])
        #expect(ConfigValidation.expandTilde("~/bin/ssh", homeDirectory: home) == "/Users/test/bin/ssh")
        #expect(ConfigValidation.expandTilde("/usr/bin/ssh", homeDirectory: home) == "/usr/bin/ssh")
    }

    /// Profile names: `[A-Za-z0-9._-]`, not starting with "-".
    @Test func profileNames() {
        for ok in ["frontdoor", "Frontdoor", "lab-batch", "lab_2", "a.b", "x", "9", "a-", "a.-_"] {
            #expect(ConfigValidation.validateProfileName(ok).isEmpty, "\(ok)")
        }
        #expect(ConfigValidation.validateProfileName("").map(\.kind) == [.emptyName])
        for bad in ["my profile", " a", "a ", "-a", "--x", "lab (old)", "été", "a/b", "a\n", "a\t", "a:b", "café"] {
            #expect(ConfigValidation.validateProfileName(bad).map(\.kind) == [.profileNameCharacters(bad)], "\(bad)")
        }
        #expect(validate(Config(profiles: [profile(name: "")])).map(\.path) == ["profiles[0] › name"])
        #expect(validate(Config(profiles: [profile(name: "a b")])).map(\.kind) == [.profileNameCharacters("a b")])
    }

    /// Profile names: at most 24 characters.
    @Test func profileNameLength() {
        let longest = String(repeating: "a", count: 24)
        #expect(ConfigValidation.validateProfileName(longest).isEmpty)
        #expect(ConfigValidation.validateProfileName(longest + "b").map(\.kind) == [.profileNameTooLong(longest + "b")])
        #expect(ConfigIssue(path: "name", kind: .profileNameTooLong(longest + "b")).message.contains("longer than 24 characters"))
        #expect(validate(Config(profiles: [profile(name: longest + "b")])).map(\.kind) == [.profileNameTooLong(longest + "b")])
    }

    @Test func hosts() {
        #expect(ConfigValidation.hostProblem("gw") == nil)
        #expect(ConfigValidation.hostProblem("user@host") == nil)
        #expect(ConfigValidation.hostProblem("a-b") == nil)
        #expect(ConfigValidation.hostProblem("") == .empty)
        #expect(ConfigValidation.hostProblem("-x") == .leadingDash)
        #expect(ConfigValidation.hostProblem("gw lan") == .whitespace)
        #expect(ConfigValidation.hostProblem("a\u{00A0}b") == .whitespace)
        #expect(ConfigValidation.hostProblem("a\tb") == .controlCharacter)
        #expect(ConfigValidation.hostProblem("a\u{01}b") == .controlCharacter)
        #expect(ConfigValidation.hostProblem("a\u{7F}b") == .controlCharacter)
        #expect(ConfigValidation.hostProblem("x\n") == .controlCharacter)
        // One definition, shared with the Settings input filter: U+0080–U+009F are not in it.
        #expect(ConfigValidation.isControl("\u{1F}") && ConfigValidation.isControl("\u{7F}"))
        #expect(!ConfigValidation.isControl("\u{80}") && !ConfigValidation.isControl(" "))
    }


    @Test func candidateTimeout() {
        let config = Config(profiles: [profile(candidates: [.init(host: "x", connectTimeoutSeconds: 0)])])
        #expect(validate(config).map(\.path) == [#"profiles[0] "a" › candidates[0] › connectTimeoutSeconds"#])
    }

    @Test func allIssuesReported() {
        let config = Config(profiles: [
            profile(name: "a", port: 0, candidates: [.init(host: "-x", whenNetwork: "nope")]),
            profile(name: "a", candidates: []),
        ])
        #expect(validate(config).map(\.kind) == [
            .outOfRange(value: 0, allowed: "1024–65535"),
            .invalidHost("-x", .leadingDash),
            .unknownNetwork("nope"),
            .duplicateName("a"),
            .noCandidate,
        ])
    }

    @Test func messagesNameTheProfileCandidateAndKey() {
        let config = Config(profiles: [profile(name: "frontdoor", candidates: [.init(host: "ok"), .init(host: "-x")])])
        let text = validate(config).map(\.description)
        #expect(text == [#"profiles[0] "frontdoor" › candidates[1] › host: host "-x" must not start with "-""#])
    }
}

@Suite struct ProfileRuleTests {
    private func issues(_ profile: Config.Profile) -> [ConfigIssue.Kind] {
        ConfigValidation.validate(Config(profiles: [profile])).map(\.kind)
    }

    @Test func systemPortsAreRefused() {
        let p = { Config.Profile(name: "a", port: $0, candidates: [.init(host: "x")]) }
        #expect(issues(p(1023)) == [.outOfRange(value: 1023, allowed: "1024–65535")])
        #expect(issues(p(1024)).isEmpty)
        #expect(issues(p(Config.Profile.defaultPort)).isEmpty)
    }

    @Test func autoConnectRequiresAutoRestartAndNoInteractive() throws {
        var profile = Config.Profile(name: "a", port: 8080, autoConnect: true, interactive: true,
                                     candidates: [.init(host: "x")])
        #expect(issues(profile) == [.autoConnectWithoutAutoRestart, .autoConnectInteractive])
        profile.autoRestart = true
        #expect(issues(profile) == [.autoConnectInteractive])
        profile.interactive = false
        #expect(issues(profile).isEmpty)
        // interactive absent = false (user 2026-11-30): valid as is.
        let json = #"{"version":1,"profiles":[{"name":"a","port":8080,"autoRestart":true,"autoConnect":true,"candidates":[{"host":"x"}]}]}"#
        #expect(try ConfigValidation.validate(Config.parse(Data(json.utf8), as: .profiles)).isEmpty)
    }

    /// Several profiles of a port may have `autoConnect`: one starts (§6.5).
    @Test func autoConnectProfilesMayShareAPort() {
        let p = { (name: String, port: Int, connect: Bool) in
            Config.Profile(name: name, port: port, autoRestart: true, autoConnect: connect, interactive: false,
                           candidates: [.init(host: "x")])
        }
        let kinds = { (profiles: [Config.Profile]) in ConfigValidation.validate(Config(profiles: profiles)).map(\.kind) }
        #expect(kinds([p("a", 8080, true), p("b", 8080, false)]).isEmpty)
        #expect(kinds([p("a", 8080, true), p("b", 8081, true)]).isEmpty)
        #expect(kinds([p("a", 8080, true), p("b", 8080, true)]).isEmpty)
    }
}

@Suite struct NamePrefillTests {
    private func profile(_ name: String, _ hosts: [String]) -> Config.Profile {
        Config.Profile(name: name, port: 8080, candidates: hosts.map { .init(host: $0) })
    }

    @Test func emptyNameFollowsTheFirstHost() {
        let before = profile("", [""])
        #expect(profile("", ["p"]).prefillingName(from: before).name == "p")
        #expect(profile("p", ["gw"]).prefillingName(from: profile("p", ["p"])).name == "gw")
    }

    @Test func aNameOfItsOwnIsKept() {
        #expect(profile("home", ["gw"]).prefillingName(from: profile("home", ["nas"])).name == "home")
    }

    @Test func clearingTheNameLeavesItEmpty() {
        #expect(profile("", ["gw"]).prefillingName(from: profile("gw", ["gw"])).name == "")
    }

    @Test func reorderingChangesTheFirstHost() {
        let before = profile("gw", ["gw", "frontdoor"])
        #expect(profile("gw", ["frontdoor", "gw"]).prefillingName(from: before).name == "frontdoor")
    }

    @Test func noTrimming() {
        #expect(profile(" gw ", ["nas"]).prefillingName(from: profile(" gw ", ["gw"])).name == " gw ")
    }

    /// New profiles: `new-N`, the first free N (user 2026-12-02).
    @Test func newProfileNames() {
        var config = Config(profiles: [profile("new-1", ["x"]), profile("new-3", ["y"])])
        #expect(config.newProfileName() == "new-2")
        let added = config.newProfile(candidates: [.init(host: "")])
        #expect(added.name == "new-2" && added.automaticName && added.port == 8080)
        config.profiles.append(added)
        #expect(config.newProfileName() == "new-4")
        #expect(!config.newProfile(name: "lab").automaticName)
    }

    @Test func automaticNameFollowsUntilSetByHand() {
        var auto = profile("new-1", [""])
        auto.automaticName = true
        let followed = profile("new-1", ["gw"]).with(automatic: true).prefillingName(from: auto)
        #expect(followed.name == "gw" && followed.automaticName)
        // Typed by hand (even new-3): no longer automatic, never follows again.
        let typed = profile("new-3", ["gw"]).with(automatic: true).prefillingName(from: followed)
        #expect(typed.name == "new-3" && !typed.automaticName)
        #expect(profile("new-3", ["nas"]).prefillingName(from: typed).name == "new-3")
        // A name new-N that is not automatic (loaded from the file) does not follow.
        #expect(profile("new-1", ["nas"]).prefillingName(from: profile("new-1", ["x"])).name == "new-1")
    }

    @Test func savingOrLoadingClearsTheMarks() {
        var config = Config(profiles: [profile("new-1", [])])
        config.profiles[0].automaticName = true
        #expect(!config.clearingAutomaticNames().profiles[0].automaticName)
    }
}

private extension Config.Profile {
    func with(automatic: Bool) -> Config.Profile {
        var profile = self
        profile.automaticName = automatic
        return profile
    }
}

@Suite struct ConfigFileTests {
    private let profilesJSON = #"{"version":1,"profiles":[{"name":"a","port":8080,"candidates":[{"host":"x"}]}]}"#

    @Test func eachFileKeepsItsOwnPart() throws {
        var config = Config(profiles: [Config.Profile(name: "a", port: 8080, candidates: [.init(host: "x")])])
        config.logs.directory = "/tmp/giftunnel-logs"
        let general = String(decoding: try config.encoded(as: .general), as: UTF8.self)
        #expect(general.contains("giftunnel-logs") && !general.contains("profiles"))
        let profiles = String(decoding: try config.encoded(as: .profiles), as: UTF8.self)
        #expect(profiles.contains(#""name" : "a""#) && !profiles.contains("logs"))
    }

    /// Issues of the other file do not block a file.
    @Test func validationIsPerFile() throws {
        var config = Config(profiles: [Config.Profile(name: "a", port: 80, candidates: [.init(host: "x")])])
        config.defaults.sshPath = "ssh"
        #expect(config.issues(of: .general).map(\.path) == ["defaults › sshPath"])
        #expect(config.issues(of: .profiles).map(\.path) == [#"profiles[0] "a" › port"#])
    }

    @Test func emptyProfilesFileIsValid() throws {
        let config = try Config.parse(Data(#"{"version":1}"#.utf8), as: .profiles, homeDirectory: home)
        #expect(config.profiles.isEmpty)
    }

    @Test func logDirectoryMustBeAbsolute() {
        var config = Config()
        config.logs.directory = "~/logs"
        #expect(config.issues(of: .general).isEmpty)
        config.logs.directory = "logs"
        #expect(config.issues(of: .general).map(\.kind) == [.relativePath("logs")])
    }
}

/// Settings "Merge" of profiles.json (§8.3).
@Suite struct ProfileMergeTests {
    private func p(_ name: String, _ port: Int = 8080, host: String = "h") -> Config.Profile {
        Config.Profile(name: name, port: port, candidates: [.init(host: host)])
    }

    @Test func identicalProfilesAreNotDuplicated() {
        let mine = [p("a"), p("b")]
        #expect(Config.mergeProfiles(mine: mine, disk: [p("a"), p("b")]) == mine)
    }

    @Test func newNamesAreAddedAsTheyAre() {
        let merged = Config.mergeProfiles(mine: [p("a")], disk: [p("a"), p("c", 9000)])
        #expect(merged == [p("a"), p("c", 9000)])
    }

    @Test func sameNameDifferentContentGetsTheSuffix() {
        let merged = Config.mergeProfiles(mine: [p("a", host: "mine")], disk: [p("a", host: "disk")])
        #expect(merged.map(\.name) == ["a", "a-disk"])
        #expect(merged[1].candidates.first?.host == "disk")
    }

    @Test func suffixStaysUnique() {
        let merged = Config.mergeProfiles(
            mine: [p("a", host: "1"), p("a-disk", host: "2")],
            disk: [p("a", host: "3")]
        )
        #expect(merged.map(\.name) == ["a", "a-disk", "a-disk-2"])
    }

    @Test func profileDeletedInSettingsComesBackFromTheFile() {
        let merged = Config.mergeProfiles(mine: [p("a")], disk: [p("a"), p("gone")])
        #expect(merged.map(\.name) == ["a", "gone"])
    }

    @Test func mergedProfilesValidate() {
        var config = Config()
        config.profiles = Config.mergeProfiles(
            mine: [p("a", host: "x"), p("b")], disk: [p("a", host: "y"), p("b"), p("c")]
        )
        #expect(config.issues(of: .profiles, homeDirectory: "/Users/test").isEmpty)
    }
}

import Foundation
import Testing
import GiftunnelAskpassKit
@testable import GiftunnelCore

@Suite struct SSHCommandBuilderTests {
    private let askpass = "/Applications/Giftunnel.app/Contents/MacOS/giftunnel-askpass"

    private func build(
        interactive: Bool = true,
        autoRestart: Bool = false,
        candidate: Config.Candidate = .init(host: "frontdoor"),
        defaults: Config.Defaults = .init(),
        env: [String: String] = ["PATH": "/usr/bin", "SSH_AUTH_SOCK": "/tmp/agent"]
    ) -> SSHCommand {
        let profile = Config.Profile(
            name: "frontdoor", port: 8080, autoRestart: autoRestart, interactive: interactive,
            candidates: [candidate]
        )
        return SSHCommandBuilder.build(
            profile: profile, candidate: candidate, defaults: defaults,
            configPath: "/c/default.conf",
            askpassPath: askpass, baseEnvironment: env, homeDirectory: "/Users/test"
        )
    }

    @Test func defaultCommand() {
        let command = build()
        #expect(command.executable == "/usr/bin/ssh")
        #expect(command.arguments == [
            "-D", "127.0.0.1:8080", "-N",
            "-F", "/c/default.conf",
            "-o", "ConnectTimeout=10",
            "--", "frontdoor",
        ])
    }

    @Test func nonInteractiveAddsBatchMode() {
        let args = build(interactive: false).arguments
        #expect(args.contains("BatchMode=yes"))
        #expect(!build(interactive: true).arguments.contains("BatchMode=yes"))
    }

    @Test func autoRestartAddsPublicKeyOnly() {
        #expect(build(autoRestart: true).arguments.contains("PreferredAuthentications=publickey"))
        #expect(!build(autoRestart: false).arguments.contains { $0.hasPrefix("PreferredAuthentications") })
    }

    @Test func bothFlagsKeepOrderAndHostLast() {
        let args = build(interactive: false, autoRestart: true).arguments
        #expect(Array(args.suffix(6)) == [
            "-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey", "--", "frontdoor",
        ])
    }

    @Test func candidateTimeoutOverridesDefault() {
        let args = build(candidate: .init(host: "gw", whenNetwork: "home", connectTimeoutSeconds: 3)).arguments
        #expect(args.contains("ConnectTimeout=3"))
        #expect(!args.contains("ConnectTimeout=10"))
        #expect(args.last == "gw")
    }

    @Test func globalSettingsAreUsed() {
        var defaults = Config.Defaults()
        defaults.sshPath = "~/bin/ssh"
        defaults.connectTimeoutSeconds = 7
        let command = build(defaults: defaults)
        #expect(command.executable == "/Users/test/bin/ssh")
        #expect(command.arguments.contains("ConnectTimeout=7"))
    }

    @Test func hostComesAfterDoubleDashAndBindIsLocalhost() {
        let args = build().arguments
        let dash = args.firstIndex(of: "--")
        #expect(dash == args.count - 2)
        #expect(args[args.firstIndex(of: "-D")! + 1] == "127.0.0.1:8080")
    }

    @Test func environmentAddsAskpass() {
        let env = build().environment
        #expect(env["SSH_ASKPASS"] == askpass)
        #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(env["GIFTUNNEL_ASKPASS_CANCEL_LINE"]?.hasPrefix("giftunnel-askpass: cancelled by the user (") == true)
        #expect(env["DISPLAY"] == ":0")
        #expect(env["SSH_AUTH_SOCK"] == "/tmp/agent")
        #expect(env["PATH"] == "/usr/bin")
    }

    @Test func displayKeptWhenAlreadySet() {
        let env = build(env: ["DISPLAY": "/private/tmp/launchd/org.xquartz:0"]).environment
        #expect(env["DISPLAY"] == "/private/tmp/launchd/org.xquartz:0")
    }

    @Test func askpassOverridesInheritedValues() {
        let env = build(env: ["SSH_ASKPASS": "/other", "SSH_ASKPASS_REQUIRE": "never"]).environment
        #expect(env["SSH_ASKPASS"] == askpass)
        #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(env["GIFTUNNEL_ASKPASS_CANCEL_LINE"]?.hasPrefix("giftunnel-askpass: cancelled by the user (") == true)
    }

    @Test func cancelLineCarriesItsToken() {
        let profile = Config.Profile(name: "frontdoor", port: 8080, candidates: [.init(host: "frontdoor")])
        let a = SSHCommandBuilder.build(
            profile: profile, candidate: profile.candidates[0], defaults: Config.Defaults(),
            configPath: "/c/default.conf",
            askpassPath: askpass, baseEnvironment: [:], homeDirectory: "/Users/test", cancelToken: "T1"
        )
        #expect(a.environment["GIFTUNNEL_ASKPASS_CANCEL_LINE"] == "giftunnel-askpass: cancelled by the user (T1)")
        // A new random token for each launch by default.
        #expect(build().environment["GIFTUNNEL_ASKPASS_CANCEL_LINE"] != build().environment["GIFTUNNEL_ASKPASS_CANCEL_LINE"])
    }
}

@Suite struct SSHConfigFileTests {
    private let home = "/Users/test"

    @Test func defaultFileHasTheGenericOptionsThenTheStandardFiles() {
        var defaults = Config.Defaults()
        defaults.serverAliveInterval = 20
        defaults.serverAliveCountMax = 5
        let lines = SSHConfigFile.content(configFile: nil, defaults: defaults, homeDirectory: home)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(lines == [
            "ExitOnForwardFailure yes", "ControlMaster no", "ControlPath none",
            "ServerAliveInterval 20", "ServerAliveCountMax 5",
            "Include ~/.ssh/config", "Include /etc/ssh/ssh_config",
        ])
    }

    @Test func configFileReplacesTheStandardFiles() {
        let text = SSHConfigFile.content(configFile: "~/my ssh/tunnels.conf", defaults: .init(), homeDirectory: home)
        #expect(text.hasSuffix("ServerAliveCountMax 3\nInclude \"/Users/test/my ssh/tunnels.conf\"\n"))
        #expect(!text.contains("~/.ssh/config"))
    }

    @Test func namesAreDefaultOrTheHashOfTheExpandedPath() {
        #expect(SSHConfigFile.name(configFile: nil, homeDirectory: home) == "default.conf")
        let name = SSHConfigFile.name(configFile: "~/x.conf", homeDirectory: home)
        #expect(name == SSHConfigFile.name(configFile: "/Users/test/x.conf", homeDirectory: home))
        #expect(name.count == 21 && name.hasSuffix(".conf"))
        #expect(name != SSHConfigFile.name(configFile: "/Users/test/y.conf", homeDirectory: home))
    }

    @Test func fnv1a64KnownValues() {
        #expect(SSHConfigFile.fnv1a64("") == 0xcbf2_9ce4_8422_2325)
        #expect(SSHConfigFile.fnv1a64("a") == 0xaf63_dc4c_8601_ec8c)
        #expect(SSHConfigFile.fnv1a64("foobar") == 0x8594_4171_f739_67e8)
    }

    @Test func writesOnlyWhenTheContentChangesWithPrivateModes() throws {
        let dir = try TempDir()
        let configs = SSHConfigDirectory(directory: dir.file("ssh"), homeDirectory: home)
        let path = try configs.path(configFile: nil, defaults: .init())
        #expect(path == dir.file("ssh/default.conf").path)
        let fm = FileManager.default
        #expect((try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int) == 0o600)
        #expect((try fm.attributesOfItem(atPath: dir.file("ssh").path)[.posixPermissions] as? Int) == 0o700)
        let date = Date(timeIntervalSince1970: 1_000_000)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: path)
        _ = try configs.path(configFile: nil, defaults: .init())
        #expect((try fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) == date)
        var defaults = Config.Defaults()
        defaults.serverAliveInterval = 45
        _ = try configs.path(configFile: nil, defaults: defaults)
        #expect(try String(contentsOfFile: path, encoding: .utf8).contains("ServerAliveInterval 45"))
    }

    @Test func folderPathHasNoWhitespace() throws {
        #expect(SSHConfigFile.defaultDirectory(homeDirectory: home).path == "/Users/test/Library/Caches/Giftunnel/ssh")
        let dir = try TempDir()
        let configs = SSHConfigDirectory(directory: dir.file("a b/ssh"), homeDirectory: home)
        #expect(throws: SSHConfigFileError.self) { try configs.path(configFile: nil, defaults: .init()) }
        #expect(!FileManager.default.fileExists(atPath: dir.file("a b").path))
    }

    @Test func configFileMustBeAReadableFile() throws {
        let dir = try TempDir()
        let configs = SSHConfigDirectory(directory: dir.file("ssh"), homeDirectory: dir.url.path)
        #expect(throws: SSHConfigFileError.self) { try configs.path(configFile: "~/missing", defaults: .init()) }
        #expect(throws: SSHConfigFileError.self) { try configs.path(configFile: "~/", defaults: .init()) }
        try Data("Host a\n".utf8).write(to: dir.file("mine.conf"))
        let path = try configs.path(configFile: "~/mine.conf", defaults: .init())
        #expect(try String(contentsOfFile: path, encoding: .utf8).contains("Include \"\(dir.url.path)/mine.conf\""))
    }

    @Test func pruneKeepsDefaultAndTheConfigFilesInUse() throws {
        let dir = try TempDir()
        let configs = SSHConfigDirectory(directory: dir.file("ssh"), homeDirectory: home)
        try FileManager.default.createDirectory(at: dir.file("ssh"), withIntermediateDirectories: true)
        let used = SSHConfigFile.name(configFile: "~/a.conf", homeDirectory: home)
        for name in ["default.conf", used, "0123456789abcdef.conf", "notes.txt"] {
            try Data().write(to: dir.file("ssh/\(name)"))
        }
        let config = Config(profiles: [.init(name: "p", port: 8080, candidates: [
            .init(host: "a", configFile: "~/a.conf"), .init(host: "b"),
        ])])
        #expect(configs.prune(keeping: config) == ["0123456789abcdef.conf"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.file("ssh").path).sorted()
                == [used, "default.conf", "notes.txt"].sorted())
    }
}

@Suite struct AskpassModeTests {
    @Test func promptVariableWins() {
        #expect(AskpassMode(environment: ["SSH_ASKPASS_PROMPT": "confirm"], prompt: "Allow use of key?") == .confirm)
        #expect(AskpassMode(environment: ["SSH_ASKPASS_PROMPT": "CONFIRM"], prompt: "x (yes/no)?") == .confirm)
        #expect(AskpassMode(environment: ["SSH_ASKPASS_PROMPT": "none"], prompt: "Touch your key") == .information)
    }

    @Test func hostKeyQuestionIsYesNo() {
        let prompt = "Are you sure you want to continue connecting (yes/no/[fingerprint])?"
        #expect(AskpassMode(environment: [:], prompt: prompt) == .yesNo)
        #expect(AskpassMode(environment: [:], prompt: "Continue (YES/NO)?") == .yesNo)
    }

    @Test func otherPromptsAreSecret() {
        #expect(AskpassMode(environment: [:], prompt: "user@host's password:") == .secret)
        #expect(AskpassMode(environment: [:], prompt: "Enter passphrase for key '/Users/x/.ssh/id_ed25519':") == .secret)
        #expect(AskpassMode(environment: [:], prompt: "") == .secret)
        #expect(AskpassMode(environment: ["SSH_ASKPASS_PROMPT": "other"], prompt: "Password:") == .secret)
    }

    /// The app and the helper agree on the variable name.
    @Test func sameCancelVariableOnBothSides() {
        #expect(SSHCommandBuilder.cancelLineVariable == AskpassEnvironment.cancelLineVariable)
    }

    @Test func promptJoinsAndTrimsArguments() {
        #expect(AskpassMode.prompt(arguments: ["Password", "for", "x: "]) == "Password for x:")
        #expect(AskpassMode.prompt(arguments: ["\nPassword:\n"]) == "Password:")
        #expect(AskpassMode.prompt(arguments: []) == "")
    }
}

@Suite struct SSHConfigAliasesTests {
    @Test func fixture() {
        let text = """
            # Personal hosts
            Host gw
                HostName 203.0.113.35
                User gw

            Host frontdoor frontdoor-v6
              HostName example.org

            host=lab-gateway
            HOST = cluster "quoted name"
            \tHost\tindented
            Host *.internal !bad-host
            Host bastion-?? jump
            Host *
                ServerAliveInterval 30
            # Host commented
            Match host foo
            Include ~/.ssh/config.d/*
            Host gw
            """
        let parsed = SSHConfigAliases.parse(text)
        #expect(parsed.aliases == [
            "gw", "frontdoor", "frontdoor-v6", "lab-gateway", "cluster", "quoted name", "indented", "jump",
        ])
        #expect(parsed.hasInclude)
    }

    @Test func noIncludeNoAlias() {
        #expect(SSHConfigAliases.parse("") == SSHConfigAliases())
        #expect(SSHConfigAliases.parse("User me\n  # Include x\n") == SSHConfigAliases())
    }

    @Test func includeKeywordIsCaseInsensitive() {
        #expect(SSHConfigAliases.parse("include other").hasInclude)
        #expect(SSHConfigAliases.parse("INCLUDE=other").hasInclude)
    }

    @Test func windowsLineEndings() {
        #expect(SSHConfigAliases.parse("Host a\r\nHost b\r\n").aliases == ["a", "b"])
    }

    @Test func missingFile() throws {
        let dir = try TempDir()
        #expect(SSHConfigAliases.load(from: dir.file("nope")) == SSHConfigAliases())
    }

    @Test func loadFromFile() throws {
        let dir = try TempDir()
        try Data("Host gw\nHost frontdoor\n".utf8).write(to: dir.file("config"))
        #expect(SSHConfigAliases.load(from: dir.file("config")).aliases == ["gw", "frontdoor"])
    }

    @Test func defaultLocation() {
        #expect(SSHConfigAliases.defaultFileURL(homeDirectory: "/Users/me").path == "/Users/me/.ssh/config")
    }
}

/// Records calls and returns a canned result.
final class FakeCommandRunner: CommandRunner, @unchecked Sendable {
    var result: CommandResult
    private(set) var calls: [(String, [String])] = []
    init(_ result: CommandResult) { self.result = result }
    func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
        calls.append((executable, arguments))
        return result
    }
}

@Suite struct SSHVersionTests {
    @Test func parsesFirstLine() {
        #expect(SSHVersion.parse("OpenSSH_10.5p1, LibreSSL 3.3.6\n") == "OpenSSH_10.5p1, LibreSSL 3.3.6")
        #expect(SSHVersion.parse("\n  OpenSSH_7.4p1  \nother\n") == "OpenSSH_7.4p1")
        #expect(SSHVersion.parse("") == nil)
    }

    @Test func queryReadsStderr() {
        let runner = FakeCommandRunner(CommandResult(status: 0, stdout: "", stderr: "OpenSSH_9.9p2, LibreSSL 3.3.6\n"))
        #expect(SSHVersion.query(sshPath: "/usr/bin/ssh", runner: runner) == "OpenSSH_9.9p2, LibreSSL 3.3.6")
        #expect(runner.calls.first?.1 == ["-V"])
    }
}

@Suite struct SystemCommandRunnerTests {
    @Test func capturesStatusStdoutAndStderr() throws {
        let result = try SystemCommandRunner().run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        #expect(result == CommandResult(status: 3, stdout: "out\n", stderr: "err\n"))
    }

    @Test func largeOutputOnBothPipesDoesNotBlock() throws {
        let script = "i=0; while [ $i -lt 20000 ]; do echo line$i; echo err$i >&2; i=$((i+1)); done"
        let result = try SystemCommandRunner().run("/bin/sh", ["-c", script])
        #expect(result.stdout.split(separator: "\n").count == 20000)
        #expect(result.stderr.split(separator: "\n").count == 20000)
    }

    @Test func hungCommandIsKilledAfterTimeout() throws {
        let start = Date()
        let result = try SystemCommandRunner(timeout: 0.3).run("/bin/sleep", ["10"])
        #expect(result.status == SIGKILL)
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func missingExecutableThrows() {
        #expect(throws: (any Error).self) { try SystemCommandRunner().run("/nonexistent/ssh", []) }
    }

    @Test func realSshVersion() throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/bin/ssh"))
        let version = SSHVersion.query(sshPath: "/usr/bin/ssh")
        #expect(version?.hasPrefix("OpenSSH_") == true)
    }
}

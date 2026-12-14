import Foundation
import GiftunnelAskpassKit
import Testing
@testable import GiftunnelCore

/// ssh's prompts in the terminal of the waiting command (ARCHITECTURE §5.1, §12).
@Suite struct PromptRelayTests {
    private let tunnel = (profile: "frontdoor", port: 8080)
    private let tag = LogTag.profile(name: "frontdoor", port: 8080)

    private func ask(_ mode: AskpassMode = .secret) -> AskpassRequest {
        AskpassRequest(kind: .ask, token: "T", mode: mode, prompt: "user@frontdoor's password:")
    }

    private func lines(_ log: RecordingLogger) -> [String] {
        log.entries.map { "\(LogSource.column($0.source)) \($0.message)" }
    }

    @Test func noTerminalMeansTheDialog() {
        let log = RecordingLogger()
        let relay = PromptRelay(logger: log)
        var reply: AskpassReply?
        relay.handle(ask(), tunnel: tunnel) { reply = $0 }
        #expect(reply == .dialog)
        relay.handle(AskpassRequest(kind: .answered, token: "T", mode: .secret, prompt: ""), tunnel: tunnel) { _ in }
        #expect(lines(log) == ["(dial) password asked", "(dial) password answered"])
        #expect(log.entries.allSatisfy { $0.tag == tag })
    }

    @Test func unknownTokenIsTheDialogAndNotLogged() {
        let log = RecordingLogger()
        let relay = PromptRelay(logger: log)
        _ = relay.attach(profile: "frontdoor") { _, _ in Issue.record("asked") }
        var reply: AskpassReply?
        relay.handle(ask(), tunnel: nil) { reply = $0 }
        #expect(reply == .dialog && log.entries.isEmpty)
    }

    @Test func terminalAnswerIsRelayedNeverLogged() {
        let log = RecordingLogger()
        let relay = PromptRelay(logger: log)
        var shown: ControlPrompt?
        _ = relay.attach(profile: "frontdoor") { prompt, outcome in
            shown = prompt
            outcome(.answer("s3cret"))
        }
        var reply: AskpassReply?
        relay.handle(ask(), tunnel: tunnel) { reply = $0 }
        #expect(reply == .answer("s3cret"))
        #expect(shown?.profile == "frontdoor" && shown?.mode == .secret && shown?.text == "user@frontdoor's password:")
        #expect(lines(log) == ["(term) password asked", "(term) password answered"])
        #expect(!log.contains("s3cret") && !log.contains("user@"))
    }

    @Test func otherProfilesAndDetachedTerminalsGetTheDialog() {
        let relay = PromptRelay(logger: RecordingLogger())
        let id = relay.attach(profile: "lab") { _, _ in Issue.record("asked") }
        var reply: AskpassReply?
        relay.handle(ask(), tunnel: tunnel) { reply = $0 }
        #expect(reply == .dialog)
        relay.detach(id)
        relay.handle(ask(), tunnel: (profile: "lab", port: 8081)) { reply = $0 }
        #expect(reply == .dialog)
    }

    @Test func cancelAndGoneCommand() {
        let log = RecordingLogger()
        let relay = PromptRelay(logger: log)
        var next = PromptOutcome.cancel
        _ = relay.attach(profile: "frontdoor") { _, outcome in outcome(next) }
        var reply: AskpassReply?
        relay.handle(ask(.yesNo), tunnel: tunnel) { reply = $0 }
        #expect(reply == .cancel)
        // The command left before the prompt: the dialog takes it, and the next ones.
        next = .unreachable
        relay.handle(ask(), tunnel: tunnel) { reply = $0 }
        #expect(reply == .dialog)
        next = .answer("x")
        relay.handle(ask(), tunnel: tunnel) { reply = $0 }
        #expect(reply == .dialog)
        #expect(lines(log) == ["(term) yes/no question asked", "(term) password asked", "(dial) password asked",
                               "(dial) password asked"])
    }

    @Test func informationIsShownNotAnswered() {
        let log = RecordingLogger()
        let relay = PromptRelay(logger: log)
        _ = relay.attach(profile: "frontdoor") { _, outcome in outcome(.answer("")) }
        relay.handle(ask(.information), tunnel: tunnel) { _ in }
        #expect(lines(log) == ["(term) information shown"])
    }

    /// The 30 s wait of the command stops while a prompt is shown, and starts again
    /// after the answer.
    @Test func promptsPushTheDeadlineBack() {
        var clock = Date(timeIntervalSince1970: 1000)
        let relay = PromptRelay(logger: RecordingLogger(), now: { clock })
        #expect(relay.extraWait(profile: "frontdoor", wait: 30) == nil)
        var answer: ((PromptOutcome) -> Void)?
        _ = relay.attach(profile: "frontdoor") { _, outcome in answer = outcome }
        relay.handle(ask(), tunnel: tunnel) { _ in }
        #expect(relay.extraWait(profile: "frontdoor", wait: 30) == 1)
        clock += 100
        answer?(.answer("x"))
        clock += 10
        #expect(relay.extraWait(profile: "frontdoor", wait: 30) == 20)
        clock += 25
        #expect(relay.extraWait(profile: "frontdoor", wait: 30) == nil)
    }
}

@Suite struct TerminalPromptTests {
    @Test func answersByMode() {
        #expect(TerminalPrompt.answer(for: .secret, typed: " pass word ") == " pass word ")
        #expect(TerminalPrompt.answer(for: .secret, typed: nil) == nil)
        #expect(TerminalPrompt.answer(for: .yesNo, typed: "") == "no")
        #expect(TerminalPrompt.answer(for: .yesNo, typed: "n") == "no")
        #expect(TerminalPrompt.answer(for: .yesNo, typed: "Y") == "yes")
        #expect(TerminalPrompt.answer(for: .yesNo, typed: "yes") == "yes")
        #expect(TerminalPrompt.answer(for: .yesNo, typed: " SHA256:abc ") == "SHA256:abc")
        #expect(TerminalPrompt.answer(for: .confirm, typed: "y") == "")
        #expect(TerminalPrompt.answer(for: .confirm, typed: "") == nil)
        #expect(TerminalPrompt.answer(for: .information, typed: nil) == "")
    }

    @Test func questionsNameTheProfile() {
        func q(_ mode: AskpassMode, _ text: String) -> String {
            TerminalPrompt.question(ControlPrompt(id: 1, profile: "frontdoor", mode: mode, text: text))
        }
        #expect(q(.secret, "Password: ") == "[frontdoor] Password: ")
        #expect(q(.confirm, "Allow use of key?") == "[frontdoor] Allow use of key? [y/N] ")
        #expect(q(.information, "Touch your key\n") == "[frontdoor] Touch your key\n")
    }
}

/// The messages askpass and the app exchange (separate targets: same JSON).
@Suite struct AskpassWireTests {
    @Test func askpassRequestIsAControlCommand() throws {
        let request = AskpassRequest(kind: .ask, token: "T", mode: .yesNo, prompt: "Continue (yes/no)?")
        let command = try JSONDecoder().decode(ControlCommand.self, from: request.line())
        #expect(command == .askpass(request: request))
    }

    @Test func replyTravelsInAControlResponse() throws {
        for reply in [AskpassReply.dialog, .answer("p w"), .answer(""), .cancel] {
            let data = try JSONEncoder().encode(ControlResponse(output: reply.lines))
            #expect(AskpassReply(responseLine: data) == reply)
        }
        #expect(AskpassReply(responseLine: Data("nope".utf8)) == nil)
    }

    @Test func sshGetsTheTokenAndSocketOnlyWithASocket() {
        let profile = Config.Profile(name: "frontdoor", port: 8080, candidates: [.init(host: "frontdoor")])
        func build(_ socket: String?, base: [String: String] = [:]) -> [String: String] {
            SSHCommandBuilder.build(profile: profile, candidate: profile.candidates[0], defaults: Config.Defaults(),
                                    configPath: "/c/default.conf", askpassPath: "/askpass", baseEnvironment: base, homeDirectory: "/Users/test",
                                    askpassSocket: socket, cancelToken: "T1").environment
        }
        let env = build("/s.sock")
        #expect(env["GIFTUNNEL_ASKPASS_TOKEN"] == "T1" && env["GIFTUNNEL_ASKPASS_SOCKET"] == "/s.sock")
        let none = build(nil, base: ["GIFTUNNEL_ASKPASS_TOKEN": "old", "GIFTUNNEL_ASKPASS_SOCKET": "/old"])
        #expect(none["GIFTUNNEL_ASKPASS_TOKEN"] == nil && none["GIFTUNNEL_ASKPASS_SOCKET"] == nil)
    }
}

/// The tunnel side: its token, and a cancel typed in the terminal.
@Suite struct AskpassTunnelTests {
    @Test func tokenNamesTheTunnel() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        let token = h.launcher.last!.command.environment["GIFTUNNEL_ASKPASS_TOKEN"]!
        #expect(h.supervisor.tunnel(askpassToken: token)! == (profile: "frontdoor", port: 8080))
        #expect(h.supervisor.tunnel(askpassToken: "guessed") == nil)
        #expect(h.supervisor.tunnel(askpassToken: "") == nil)
    }

    @Test func cancelInTheTerminalIsLoggedAsSuch() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.stderr(h.cancelLine + AskpassEnvironment.terminalCancelSuffix)
        h.launcher.last?.exit(143)
        #expect(h.state() == .stopped && h.launcher.hosts == ["gw"])
        let line = h.logger.entries.last { $0.message == "password prompt cancelled by the user, start abandoned" }
        #expect(line?.source == .term)
    }

    @Test func cancelInTheDialogIsLoggedAsSuch() {
        let h = Harness()
        h.supervisor.start(Harness.frontdoor)
        h.launcher.last?.stderr(h.cancelLine)
        h.launcher.last?.exit(143)
        let line = h.logger.entries.last { $0.message == "password prompt cancelled by the user, start abandoned" }
        #expect(line?.source == .dial)
    }
}

/// Prompts over the real socket: the command answers, goes away, or askpass asks.
@Suite struct PromptSocketTests {
    @Test func promptAnsweredByTheCommand() throws {
        let path = shortSocketPath()
        let outcome = Locked<PromptOutcome?>(nil)
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { _, connection in
            connection.ask(ControlPrompt(id: 0, profile: "frontdoor", mode: .secret, text: "Password:")) { result in
                outcome.value = result
                connection.reply(ControlResponse(output: ["done"]))
            }
        }
        try server.start()
        defer { server.stop() }
        let asked = Locked<[ControlPrompt]>([])
        let response = try ControlSocket.send(.tunnel(.start, profile: "frontdoor", wait: true, terminal: true),
                                              path: path, timeout: 5) { prompt in
            asked.value.append(prompt)
            return "s3cret"
        }
        #expect(response.output == ["done"])
        #expect(asked.value.map(\.text) == ["Password:"] && asked.value[0].id > 0)
        #expect(outcome.value == .answer("s3cret"))
    }

    /// A prompt and the final answer sent at once (a stop from the menu during a prompt)
    /// arrive whole and in order: the writes never interleave.
    @Test func promptThenAnswerAtOnceDoNotInterleave() throws {
        let path = shortSocketPath()
        let text = String(repeating: "p", count: 300_000)
        let output = [String(repeating: "o", count: 300_000)]
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { _, connection in
            connection.ask(ControlPrompt(id: 0, profile: "frontdoor", mode: .secret, text: text)) { _ in }
            connection.reply(ControlResponse(output: output))
        }
        try server.start()
        defer { server.stop() }
        let fd = try ControlSocket.connect(path)
        defer { close(fd) }
        try ControlSocket.writeLine(fd, try JSONEncoder().encode(
            ControlCommand.tunnel(.start, profile: "frontdoor", wait: true, terminal: true)))
        let reader = ControlSocket.LineReader(fd)
        var lines: [Data] = []
        while let line = try? reader.next() { lines.append(line) }
        #expect(lines.count == 2)
        #expect((try? JSONDecoder().decode(ControlPrompt.Line.self, from: lines.first ?? Data()))?.prompt.text == text)
        #expect((try? JSONDecoder().decode(ControlResponse.self, from: lines.last ?? Data()))?.output == output)
    }

    @Test func noPromptFunctionCancels() throws {
        let path = shortSocketPath()
        let outcome = Locked<PromptOutcome?>(nil)
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { _, connection in
            connection.ask(ControlPrompt(id: 0, profile: "frontdoor", mode: .confirm, text: "Allow?")) { result in
                outcome.value = result
                connection.reply(ControlResponse())
            }
        }
        try server.start()
        defer { server.stop() }
        _ = try ControlSocket.send(.list(json: false), path: path, timeout: 5)
        #expect(outcome.value == .cancel)
    }

    @Test func commandGoneDuringThePromptCancels() throws {
        let path = shortSocketPath()
        let outcome = Locked<PromptOutcome?>(nil)
        let done = DispatchSemaphore(value: 0)
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { _, connection in
            connection.ask(ControlPrompt(id: 0, profile: "frontdoor", mode: .secret, text: "Password:")) { result in
                outcome.value = result
                connection.reply(ControlResponse())
                done.signal()
            }
        }
        try server.start()
        defer { server.stop() }
        // A command that reads the prompt, then quits (Ctrl-C) without replying.
        let fd = try ControlSocket.connect(path)
        try ControlSocket.writeLine(fd, try JSONEncoder().encode(ControlCommand.list(json: false)))
        _ = try ControlSocket.readLine(fd)
        close(fd)
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(outcome.value == .cancel)
    }

    @Test func askpassClientGetsTheReply() throws {
        let path = shortSocketPath()
        let got = Locked<ControlCommand?>(nil)
        let server = ControlServer(path: path, queue: DispatchQueue(label: "test")) { command, reply in
            got.value = command
            reply(ControlResponse(output: AskpassReply.answer("s3cret").lines))
        }
        try server.start()
        defer { server.stop() }
        let request = AskpassRequest(kind: .ask, token: "T", mode: .secret, prompt: "Password:")
        #expect(AskpassRelayClient.send(request, socketPath: path, timeout: 5) == .answer("s3cret"))
        #expect(got.value == .askpass(request: request))
        // No app: the dialog.
        #expect(AskpassRelayClient.send(request, socketPath: shortSocketPath(), timeout: 1) == .dialog)
    }
}

/// A value shared with the server's queue.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

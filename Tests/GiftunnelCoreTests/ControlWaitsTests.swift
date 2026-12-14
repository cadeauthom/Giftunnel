import Foundation
import Testing
@testable import GiftunnelCore

@Suite("Control waits")
struct ControlWaitsTests {
    func row(_ name: String, _ state: TunnelState) -> MenuProfileRow {
        MenuProfileRow(profileName: name, port: 8080, state: state, inConfig: true)
    }
    let running = TunnelState.running(host: "gw", since: Date())
    let starting = TunnelState.starting(host: "gw")

    /// Collects the answers given to a wait.
    final class Answers {
        var all: [ControlResponse] = []
        func reply(_ r: ControlResponse) { all.append(r) }
    }

    @Test func decidedAtOnceIsNotKept() {
        let waits = ControlWaits()
        let answers = Answers()
        #expect(waits.add(.outcome("a"), rows: [row("a", running)], reply: answers.reply) == nil)
        #expect(answers.all.map(\.exitCode) == [ControlExit.ok])
        #expect(waits.isEmpty)
    }

    @Test func outcomeAnsweredOnChange() {
        let waits = ControlWaits()
        let answers = Answers()
        let id = waits.add(.outcome("a"), rows: [row("a", starting)], reply: answers.reply)
        #expect(id != nil && answers.all.isEmpty)
        waits.update(rows: [row("a", starting)])
        #expect(answers.all.isEmpty)
        waits.update(rows: [row("a", .failed(reason: "x"))])
        #expect(answers.all.map(\.exitCode) == [ControlExit.failed])
        #expect(waits.isEmpty)
        waits.expire(id!, rows: [])
        #expect(answers.all.count == 1)
    }

    @Test func outcomeTimesOut() {
        let waits = ControlWaits(startWait: 30)
        let answers = Answers()
        let id = waits.add(.outcome("a"), rows: [row("a", starting)], reply: answers.reply)!
        #expect(waits.seconds(of: .outcome("a")) == 30)
        waits.expire(id, rows: [row("a", starting)])
        #expect(answers.all.first?.exitCode == ControlExit.failed)
        #expect(answers.all.first?.errors == ["still connecting after 30 s"])
    }

    @Test func outcomeOfRemovedProfileFails() {
        #expect(ControlWaits.verdict(.outcome("a"), rows: [], timedOut: false, startWait: 30)?.exitCode == ControlExit.failed)
    }

    @Test func waitIgnoresOtherStatesUntilRunning() {
        let waits = ControlWaits()
        let answers = Answers()
        let goal = ControlWaits.Goal.running("a", timeout: 60)
        #expect(waits.seconds(of: goal) == 60)
        let id = waits.add(goal, rows: [row("a", .stopped)], reply: answers.reply)!
        waits.update(rows: [row("a", .failed(reason: "x"))])
        #expect(answers.all.isEmpty)
        waits.update(rows: [row("a", running)])
        #expect(answers.all.map(\.exitCode) == [ControlExit.ok])
        waits.expire(id, rows: [])
        #expect(answers.all.count == 1)
    }

    @Test func waitTimesOutWithTheStateCode() {
        let r = ControlWaits.verdict(.running("a", timeout: 5), rows: [row("a", .stopped)], timedOut: true, startWait: 30)
        #expect(r?.exitCode == ControlExit.status(of: .stopped))
        #expect(r?.errors == ["not running after 5 s"])
    }

    @Test func waitOfRemovedProfile() {
        let r = ControlWaits.verdict(.running("a", timeout: 5), rows: [], timedOut: false, startWait: 30)
        #expect(r?.exitCode == ControlResponse.unknownProfile("a").exitCode)
    }

    @Test func outcomesWaitForAll() {
        let goal = ControlWaits.Goal.outcomes(["a", "b"])
        #expect(ControlWaits.verdict(goal, rows: [row("a", running), row("b", starting)], timedOut: false, startWait: 30) == nil)
        #expect(ControlWaits.verdict(goal, rows: [row("a", running), row("b", running)], timedOut: false, startWait: 30)?.exitCode == ControlExit.ok)
        #expect(ControlWaits.verdict(goal, rows: [row("a", running), row("b", .failed(reason: "x"))], timedOut: false, startWait: 30)?.exitCode == ControlExit.failed)
        #expect(ControlWaits.verdict(goal, rows: [row("a", running)], timedOut: false, startWait: 30)?.exitCode == ControlExit.failed)
        let late = ControlWaits.verdict(goal, rows: [row("a", running), row("b", starting)], timedOut: true, startWait: 30)
        #expect(late?.exitCode == ControlExit.failed && late?.errors == ["still connecting after 30 s"])
    }

    @Test func severalWaitsAnsweredInOrder() {
        let waits = ControlWaits()
        var order: [String] = []
        _ = waits.add(.outcome("a"), rows: [row("a", starting)]) { _ in order.append("first") }
        _ = waits.add(.running("a", timeout: 9), rows: [row("a", starting)]) { _ in order.append("second") }
        waits.update(rows: [row("a", running)])
        #expect(order == ["first", "second"])
        #expect(waits.isEmpty)
    }
}

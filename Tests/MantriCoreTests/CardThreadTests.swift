import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What the King writes on a card: words for one running task, straight into
/// its session, and a follow-up to an order that has ended.
@Suite(.removesItsFolders) struct CardThreadTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    private func refusals(_ log: EventLog) async -> [(orderID: String, delegationID: String?, text: String, reason: String)] {
        await log.events.compactMap {
            if case .replyRefused(let orderID, let delegationID, let text, let reason) = $0 { return (orderID, delegationID, text, reason) }
            return nil
        }
    }

    @Test func wordsForOneTaskReachOnlyItsSessionWithoutWaitingForMantri() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build it") + fixture.delegates("c2", to: "acharya", "Read it"),
                saying: "My King, both are at work."))
        // Both sessions stay open, so the test plays them by hand.
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        // Each result may be heard in a turn of its own.
        backend.script(.mantri, fixture.turn(saying: "My King, one is done."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built and read."))

        await core.send(.issueOrder(text: "Build and read"))
        let building = try await log.delegation(.running, persona: .senapati)
        let reading = try await log.delegation(.running, persona: .acharya)
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 && backend.sessions(of: .acharya).count == 1 }

        await core.send(.tellTask(delegationID: building.id, text: "  Use pnpm, not npm.  "))
        let senapati = try #require(backend.sessions(of: .senapati).first)
        let acharya = try #require(backend.sessions(of: .acharya).first)
        try await TestSupport.eventually { senapati.sent.count == 1 }
        #expect(senapati.sent[0].hasPrefix("A message from the King, written on this task's card while you work."))
        #expect(senapati.sent[0].hasSuffix("\n\nUse pnpm, not npm."))
        // The member is asked to say first, in one short sentence, what long work it is about to do.
        #expect(senapati.sent[0].contains("first say in one short sentence what you will do"))
        // The other task is not told, nothing is restarted, and MANTRI is not woken for it.
        #expect(acharya.sent.isEmpty)
        #expect(senapati.stopCount == 0)
        #expect(backend.sessions(of: .mantri).count == 1)
        try await TestSupport.eventually { await !log.activity.filter { $0.kind == .told }.isEmpty }
        let told = await log.activity.filter { $0.kind == .told }
        #expect(told.map(\.text) == ["Use pnpm, not npm."])
        #expect(told.first?.delegationID == building.id)
        #expect(told.first?.persona == .senapati)

        await core.send(.tellTask(delegationID: reading.id, text: "Only the README."))
        try await TestSupport.eventually { acharya.sent.count == 1 }
        #expect(senapati.sent.count == 1)

        // MANTRI hears what the King told each task with that task's result.
        senapati.push(fixture.reports("Built with pnpm."))
        acharya.push(fixture.reports("Read the README."))
        _ = try await log.order(.reported)
        let heard = backend.sessions(of: .mantri).dropFirst().map(\.request.message).joined(separator: "\n")
        #expect(heard.contains("the King told SENAPATI this from the task's card, straight into its session:\n- \"Use pnpm, not npm.\""))
        #expect(heard.contains("the King told ACHARYA this from the task's card, straight into its session:\n- \"Only the README.\""))
        #expect(await refusals(log).isEmpty)

        // The King's words are on record with the task's activity.
        let record = try await log.record(of: building.orderID, from: core)
        #expect(record.activity.filter { $0.kind == .told }.map(\.delegationID) == [building.id, reading.id])
    }

    @Test func wordsForATaskThatCannotTakeThemAreHandedBack() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))

        await core.send(.issueOrder(text: "Build it"))
        let task = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        let senapati = try #require(backend.sessions(of: .senapati).first)

        // A session that has finished its stretch of work takes no more.
        senapati.takesMessages = false
        await core.send(.tellTask(delegationID: task.id, text: "One more thing."))
        try await TestSupport.eventually { await refusals(log).count == 1 }
        var refused = try #require(await refusals(log).last)
        #expect(refused.orderID == task.orderID)
        #expect(refused.delegationID == task.id)
        #expect(refused.text == "One more thing.")
        #expect(refused.reason.contains("already finished"))

        // Nothing is said for empty words, and a task nobody knows is refused.
        await core.send(.tellTask(delegationID: task.id, text: "   "))
        await core.send(.tellTask(delegationID: "nope", text: "Hello?"))
        try await TestSupport.eventually { await refusals(log).count == 2 }
        refused = try #require(await refusals(log).last)
        #expect(refused.delegationID == "nope")
        #expect(refused.reason == "This task is no longer at work, so it cannot be told anything.")

        senapati.takesMessages = true
        senapati.push(fixture.reports("Built."))
        _ = try await log.order(.reported)
        await core.send(.tellTask(delegationID: task.id, text: "Too late."))
        try await TestSupport.eventually { await refusals(log).count == 3 }
        #expect(await log.activity.filter { $0.kind == .told }.isEmpty)
        #expect(senapati.sent.isEmpty)
    }

    @Test func aReplyOnAnEndedOrderIsAFollowUpThatMantriHearsInTheSameConversation() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, the flag is added."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is documented too."))

        await core.send(.issueOrder(text: "Add a flag"))
        let first = try await log.order(.reported)
        let seen = await log.events.count

        await core.send(.followUp(orderID: first.id, text: "  Document it in the README.  "))
        let followUp = try await log.first(after: seen) { event -> Order? in
            if case .orderChanged(let order) = event, order.status == .running { return order }
            return nil
        }
        #expect(followUp.followUpOf == first.id)
        #expect(followUp.text == "Document it in the README.")
        #expect(followUp.workspacePath == first.workspacePath)
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        let turn = backend.sessions(of: .mantri)[1]
        #expect(turn.request.message.hasPrefix("[Follow-up from the King] This follows up the King's earlier order \"Add a flag\", which you reported on."))
        #expect(turn.request.message.hasSuffix("\n\nDocument it in the README."))
        // It goes on in MANTRI's conversation in this folder.
        #expect(turn.request.resumeSessionID == "mantri-1")

        _ = try await log.first(after: seen) { event -> Bool? in
            if case .orderChanged(let order) = event, order.id == followUp.id, order.status == .reported { return true }
            return nil
        }
        // The link is kept in the records, across a quit.
        await core.shutdown()
        let (reopened, again) = try await fixture.core()
        let orders = try await again.snapshot(from: reopened).orders.map(\.order)
        #expect(orders.map(\.followUpOf) == [nil, first.id])
        #expect(await refusals(log).isEmpty)
    }

    @Test func aFollowUpIsRefusedWhileItsOrderIsAtWorkOrInAnotherFolder() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read it"), saying: "My King, reading."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, it is read."))

        await core.send(.issueOrder(text: "Read it"))
        let task = try await log.delegation(.running, persona: .acharya)
        await core.send(.followUp(orderID: task.orderID, text: "And the tests."))
        try await TestSupport.eventually { await refusals(log).count == 1 }
        #expect(await refusals(log)[0].reason.hasPrefix("This order is still at work."))
        #expect(await refusals(log)[0].delegationID == nil)
        #expect(await refusals(log)[0].text == "And the tests.")

        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 1 }
        backend.sessions(of: .acharya)[0].push(fixture.reports("Read."))
        _ = try await log.order(.reported)

        let elsewhere = try TestSupport.temporaryFolder()
        await core.send(.chooseWorkspace(path: elsewhere.path))
        try await TestSupport.eventually { try await log.snapshot(from: core).workspacePath == elsewhere.path }
        await core.send(.followUp(orderID: task.orderID, text: "And the tests."))
        try await TestSupport.eventually { await refusals(log).count == 2 }
        #expect(await refusals(log)[1].reason.contains("Choose that folder again to follow it up"))

        await core.send(.followUp(orderID: "gone", text: "Hello?"))
        try await TestSupport.eventually { await refusals(log).count == 3 }
        #expect(await refusals(log)[2].reason.hasPrefix("That order is no longer in the records"))
        #expect(try await log.snapshot(from: core).orders.count == 1)
    }
}

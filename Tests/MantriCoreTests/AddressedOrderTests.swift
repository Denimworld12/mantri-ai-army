import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// An order the King opens with an at-sign and a member's name goes to that member alone.
@Suite(.removesItsFolders) struct AddressedOrderTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    @Test func anOrderGivenToOneMemberGoesToThatMemberAlone() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build it", brief: "Build the page.")
                    + fixture.delegates("c2", to: "acharya", "Look it over", brief: "Look the page over."),
                saying: "My King, ACHARYA is looking it over."))
        backend.script(.acharya, fixture.work(.acharya, session: "acharya-1", reporting: "It reads well."))
        backend.script(.mantri, fixture.turn(saying: "My King, ACHARYA finds that it reads well."))
        await core.send(.issueOrder(text: "@acharya, look over the new page"))

        _ = try await log.order(.reported)
        let turn = try #require(backend.sessions(of: .mantri).first)
        // MANTRI hears whose order it is, before the King's words, which are kept as they were typed.
        #expect(turn.request.message.contains("The King gave this order to ACHARYA alone."))
        #expect(turn.request.message.hasSuffix("@acharya, look over the new page"))
        // The court refuses work for it given to anyone else, and lets ACHARYA's through.
        #expect(turn.answer(to: "c1")?.isError == true)
        #expect(turn.answer(to: "c1")?.text.contains("gave this order to ACHARYA alone") == true)
        #expect(turn.answer(to: "c2")?.isError == false)
        #expect(backend.sessions(of: .senapati).isEmpty)
        let order = try #require(try await log.snapshot(from: core).orders.first)
        #expect(order.order.text == "@acharya, look over the new page")
        #expect(order.delegations.map(\.persona) == [.acharya])
    }

    @Test func anOrderGivenToOneMemberCannotReachAnotherThroughATaskAlreadyAtWork() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        // The King's second order, to ACHARYA alone, is heard in a turn played by hand below.
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Build it"))
        let task = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }

        await core.send(.issueOrder(text: "@acharya make the page read better"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        let turn = backend.sessions(of: .mantri)[1]
        turn.push([.toolCalled(callID: "steer", tool: .steer, arguments: ["task": task.id, "instruction": "Reword the page."])])
        try await TestSupport.eventually { turn.answer(to: "steer") != nil }

        // SENAPATI's task, already at work for another order, is not given this order's work.
        #expect(turn.answer(to: "steer")?.isError == true)
        #expect(turn.answer(to: "steer")?.text.contains("gave this order to ACHARYA alone") == true)
        let senapati = try #require(backend.sessions(of: .senapati).first)
        #expect(senapati.sent.isEmpty)
        #expect(await log.activity.filter { $0.kind == .steered }.isEmpty)

        // An order to the whole court may still steer the same task.
        turn.push([.turnResult(text: "My King, I will give it to ACHARYA.", isError: false), fixture.ends])
        _ = try await log.order(.reported)
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Tell SENAPATI to use Python 3"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 3 }
        let free = backend.sessions(of: .mantri)[2]
        free.push([.toolCalled(callID: "steer", tool: .steer, arguments: ["task": task.id, "instruction": "Use Python 3."])])
        try await TestSupport.eventually { free.answer(to: "steer") != nil }
        #expect(free.answer(to: "steer")?.isError == false)
        #expect(senapati.sent == ["A new instruction from MANTRI, while you work:\n\nUse Python 3."])

        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        free.push([.turnResult(text: "My King, SENAPATI has been told.", isError: false), fixture.ends])
        senapati.push(fixture.reports("Built in Python 3."))
        try await TestSupport.eventually { try await log.snapshot(from: core).runningOrderIDs.isEmpty }
    }

    @Test func theMemberIsNamedByIdOrNameWholeAndOnlyAtTheStart() async throws {
        let (core, _) = try await fixture.core()
        #expect(await core.addressee(of: "@SENAPATI: build it") == .senapati)
        #expect(await core.addressee(of: "@senapati build it") == .senapati)
        #expect(await core.addressee(of: "@Acharya") == .acharya)
        // Not a member: the start of a longer word, MANTRI itself, a service, or a name later in the order.
        #expect(await core.addressee(of: "@senapatis build it") == nil)
        #expect(await core.addressee(of: "@mantri build it") == nil)
        #expect(await core.addressee(of: "@doot send it") == nil)
        #expect(await core.addressee(of: "Ask @senapati to build it") == nil)
        #expect(await core.addressee(of: "@ senapati build it") == nil)
    }

    @Test func anOrderToTheWholeCourtIsHeardAsTypedAndMayGoToAnyone() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(fixture.delegates("c1", to: "acharya", "Look it over"), saying: "My King, ACHARYA is on it."))
        backend.script(.acharya, fixture.work(.acharya, session: "acharya-1", reporting: "Done."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is done."))
        await core.send(.issueOrder(text: "Look over the new page"))

        _ = try await log.order(.reported)
        let turn = try #require(backend.sessions(of: .mantri).first)
        #expect(!turn.request.message.contains("alone"))
        #expect(turn.answer(to: "c1")?.isError == false)
    }
}

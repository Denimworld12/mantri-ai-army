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

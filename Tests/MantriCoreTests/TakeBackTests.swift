import CourtContract
import Foundation
import Testing

@testable import MantriCore

extension CourtCore {
    /// Gives the King a different time to take an order back in.
    func takeBack(within seconds: TimeInterval) { takeBackWindow = seconds }
}

/// The King takes back an order just given, before the court acts on it.
@Suite(.removesItsFolders) struct TakeBackTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    private func deleted(_ orderID: String, in log: EventLog) async throws {
        _ = try await log.first { event -> Bool? in
            if case .orderDeleted(let id) = event, id == orderID { return true }
            return nil
        }
    }

    @Test func anOrderTakenBackStopsMantrisTurnAndLeavesNothingOnRecord() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Paint the gate red"))
        let order = try await log.order(.running)
        try await TestSupport.eventually { backend.sessions.count == 1 }

        await core.send(.takeBackOrder(orderID: order.id))
        try await deleted(order.id, in: log)
        #expect(backend.sessions[0].stopCount == 1)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.isEmpty)
        #expect(snapshot.runningOrderIDs.isEmpty)
        #expect(snapshot.personas.allSatisfy { $0.status == .idle })
        // It never ended as stopped or failed: it is gone, and no one is told it ended.
        #expect(await !log.events.contains { if case .orderChanged(let o) = $0 { o.status != .running } else { false } })
        #expect(fixture.notifier.posted.isEmpty)

        // MANTRI had begun to hear it, so its next turn in the folder is told to let it go, once.
        backend.script(.mantri, fixture.turn(saying: "My King, blue it is."))
        await core.send(.issueOrder(text: "Paint the gate blue"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        let next = try #require(backend.sessions.last?.request.message)
        #expect(next.hasPrefix("Paint the gate blue\n\n[Court news] "))
        #expect(next.hasSuffix("\n- " + CourtCore.takenBackNews("Paint the gate red")))
        backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Oil the hinges"))
        try await TestSupport.eventually { backend.sessions.count == 3 && backend.sessions[2].hasEnded }
        #expect(backend.sessions[2].request.message == "Oil the hinges")
    }

    @Test func anOrderTakenBackToChangeAndGivenAgainInTheSameWordsIsNotToldAsTakenBack() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Paint the gate red"))
        let order = try await log.order(.running)
        try await TestSupport.eventually { backend.sessions.count == 1 }
        await core.send(.takeBackOrder(orderID: order.id))
        try await deleted(order.id, in: log)

        // Changed in the box, and given again word for word: the news after it must not read as taking it back.
        backend.script(.mantri, fixture.turn(saying: "My King, red it is."))
        await core.send(.issueOrder(text: "Paint the gate red"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        let told = try #require(backend.sessions.last?.request.message)
        #expect(told.hasPrefix("Paint the gate red\n\n[Court news] "))
        let news = try #require(told.components(separatedBy: "\n- ").last)
        #expect(news.contains("an earlier giving of the order \"Paint the gate red\""))
        #expect(news.contains("An order the King gave after it, even in the very same words, is a new order and stands"))
        #expect(!news.contains("Do nothing more about it"))
    }

    @Test func mantriIsStillToldOfAnOrderTakenBackWhenTheTurnThatTellsItIsTriedAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.05])
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Paint the gate red"))
        let order = try await log.order(.running)
        try await TestSupport.eventually { backend.sessions.count == 1 }
        await core.send(.takeBackOrder(orderID: order.id))
        try await deleted(order.id, in: log)

        // The turn that first tells it ends with an error, and is tried again: the news goes with it again.
        backend.script(
            .mantri,
            [fixture.mantriStarts, .turnResult(text: "API Error: Connection error.", isError: true), .ended(exitCode: 1, errorOutput: "")])
        backend.script(.mantri, fixture.turn(saying: "My King, blue it is."))
        await core.send(.issueOrder(text: "Paint the gate blue"))
        try await TestSupport.eventually { backend.sessions.count == 3 && backend.sessions[2].hasEnded }
        let news = "\n- " + CourtCore.takenBackNews("Paint the gate red")
        #expect(backend.sessions[1].request.message.hasSuffix(news))
        #expect(backend.sessions[2].request.message.hasSuffix(news))
    }

    @Test func anOrderTakenBackWhileItWaitsIsNeverHeard() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Think for a long time"))
        let first = try await log.order(.running)
        try await TestSupport.eventually { backend.sessions.count == 1 }
        await core.send(.issueOrder(text: "Then sweep the hall"))
        let waiting = try await log.first { event -> Order? in
            if case .orderChanged(let order) = event, order.id != first.id { return order }
            return nil
        }

        await core.send(.takeBackOrder(orderID: waiting.id))
        try await deleted(waiting.id, in: log)
        // MANTRI's turn on the other order goes on.
        #expect(backend.sessions[0].stopCount == 0)
        #expect(try await log.snapshot(from: core).runningOrderIDs == [first.id])

        await core.send(.stopOrder(orderID: first.id))
        _ = try await log.order(.stopped)
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { backend.sessions.count == 2 && backend.sessions[1].hasEnded }
        // The stopped order is news (it was heard); the order taken back while it waited never was.
        let told = backend.sessions[1].request.message
        #expect(told.hasPrefix("Next"))
        #expect(!told.contains("Then sweep the hall"))
    }

    @Test func anOrderCannotBeTakenBackOnceWorkIsGivenOutOrItsTimeHasPassed() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, ACHARYA plans it."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        await core.send(.issueOrder(text: "Plan the feast"))
        try await TestSupport.eventually { await log.tasksGivenOut.count == 1 }
        let given = try await log.order(.running)

        await core.send(.takeBackOrder(orderID: given.id))
        try await TestSupport.eventually { await log.notices.contains { $0.contains("has already given out work for it. Stop it instead.") } }
        #expect(try await log.snapshot(from: core).runningOrderIDs == [given.id])
        await core.send(.stopOrder(orderID: given.id))
        _ = try await log.order(.stopped)

        await core.takeBack(within: -1)
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Count the spoons"))
        let late = try await log.first { event -> Order? in
            if case .orderChanged(let order) = event, order.id != given.id { return order }
            return nil
        }
        await core.send(.takeBackOrder(orderID: late.id))
        try await TestSupport.eventually { await log.notices.contains { $0.contains("can be taken back only in the first") } }
        #expect(try await log.snapshot(from: core).runningOrderIDs == [late.id])

        await core.send(.takeBackOrder(orderID: "nothing"))
        try await TestSupport.eventually { await log.notices.contains("That order has already ended, so there is nothing to take back.") }
    }
}

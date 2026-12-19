import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Setting an order aside to come back to later: its sessions stop, each
/// task keeps its copy of the folder and its conversation, and taking the
/// order up again carries each task on from where it stopped.
@Suite(.removesItsFolders) struct SetAsideTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    /// An order whose SENAPATI task is at work, has written half of app.py
    /// in its own copy, and whose MANTRI turn is over. Returns the order and that copy.
    private func orderAtWork(_ core: CourtCore, _ log: EventLog) async throws -> (Order, URL) {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "senapati-1")])
        await core.send(.issueOrder(text: "Build it"))
        _ = try await log.delegation(.running, persona: .senapati)
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .waiting { return true }
            return nil
        }
        let folder = backend.sessions(of: .senapati)[0].request.folder
        try fixture.write("half", to: "app.py", in: folder)
        return (try await log.order(.running), folder)
    }

    /// Takes the order up again and waits for its report.
    private func takeUpAndFinish(_ order: Order, _ core: CourtCore, _ log: EventLog, folder: URL) async throws {
        backend.script(.senapati, fixture.work(.senapati, session: "senapati-1", reporting: "Built app.py after the break."))
        backend.script(.mantri, fixture.turn(saying: "My King, app.py is built."))
        await core.send(.takeUpOrder(orderID: order.id))
        #expect(try await log.order(.reported).id == order.id)

        // The task went on in the conversation it was in, in its own copy.
        let resumed = try #require(backend.sessions(of: .senapati).last)
        #expect(backend.sessions(of: .senapati).count == 2)
        #expect(resumed.request.resumeSessionID == "senapati-1")
        #expect(resumed.request.message == CourtCore.setAsideResumeMessage)
        #expect(resumed.request.folder == folder)
        // What it had written before it was set aside was brought in with the rest.
        #expect(fixture.read("app.py", in: fixture.workspace) == "half")
        let record = try await log.record(of: order.id, from: core)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.activity.contains { $0.text == "Taking the task up again after the order was set aside." && $0.lane == .working })
        // Set aside, each task waited in line: the order's own line says so, for all of them.
        #expect(record.activity.contains { $0.delegationID == nil && $0.text.hasPrefix("Setting the order aside.") && $0.lane == .queued })
    }

    @Test func anOrderSetAsideKeepsItsCopyAndConversationAndGoesOnFromThereWhenTakenUp() async throws {
        let (core, log) = try await fixture.readyCore()
        let (order, folder) = try await orderAtWork(core, log)

        await core.send(.setOrderAside(orderID: order.id))
        #expect(try await log.order(.setAside).id == order.id)
        // Its session was stopped, and nothing of it is at work or waiting.
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
        #expect(backend.sessions(of: .senapati)[0].hasEnded)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.runningOrderIDs.isEmpty)
        #expect(snapshot.waitingOrderIDs.isEmpty)
        // The task is not ended, and its copy is not kept aside as a finished task's would be: it is still its own.
        #expect(snapshot.orders.first?.order.status == .setAside)
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running])
        #expect(snapshot.keptWorktrees.isEmpty)
        #expect(fixture.read("app.py", in: folder) == "half")
        // Nobody is told the order ended: the King set it aside.
        #expect(fixture.notifier.posted.isEmpty)

        try await takeUpAndFinish(order, core, log, folder: folder)
    }

    @Test func anOrderIsNotSetAsideInTheMiddleOfMantrisTurn() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Build it"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 1 }
        let order = try await log.order(.running)
        _ = try await log.settled(core)

        await core.send(.setOrderAside(orderID: order.id))
        try await TestSupport.eventually { await log.notices.contains { $0.contains("in the middle of a turn on this order") } }
        #expect(backend.sessions(of: .mantri)[0].stopCount == 0)
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])

        // Once the turn is over the order ends as usual; it was never set aside.
        backend.sessions(of: .mantri)[0].push([
            .said(.orchestrator, text: "My King, done."), .turnResult(text: "My King, done.", isError: false), fixture.ends,
        ])
        #expect(try await log.order(.reported).id == order.id)
        #expect(await !log.events.contains { if case .orderChanged(let o) = $0 { o.status == .setAside } else { false } })
    }

    @Test func aSetAsideOrderStaysSetAsideAcrossARelaunchUntilTheKingTakesItUp() async throws {
        var order: Order
        var folder: URL
        do {
            let (core, log) = try await fixture.readyCore()
            (order, folder) = try await orderAtWork(core, log)
            await core.send(.setOrderAside(orderID: order.id))
            _ = try await log.order(.setAside)
            #expect(await core.shutdown())
        }

        // Reopen: the order is not taken up by itself.
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        _ = try await log.settled(core)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.order.status == .setAside)
        #expect(snapshot.runningOrderIDs.isEmpty)
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(backend.sessions(of: .mantri).count == 1)

        // A set-aside order is not deleted with its tasks' copies.
        await core.send(.deleteOrder(orderID: order.id))
        try await TestSupport.eventually { await log.notices.contains { $0.contains("set-aside order cannot be deleted") } }
        #expect(FileManager.default.fileExists(atPath: folder.path))

        // It is taken up only in the folder it was given in.
        await core.send(.chooseWorkspace(path: try TestSupport.temporaryFolder().path))
        await core.send(.takeUpOrder(orderID: order.id))
        try await TestSupport.eventually {
            await log.notices.contains { $0.contains("Choose that folder as the working folder to take it up again.") }
        }
        #expect(backend.sessions(of: .senapati).count == 1)

        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        try await takeUpAndFinish(order, core, log, folder: folder)
    }
}

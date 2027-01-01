import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A task's key, and what the King can do with one task besides stopping it:
/// close it as done before its member hands it back, and try it again once it
/// failed or was stopped.
@Suite(.removesItsFolders) struct TaskRecordTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
    }

    /// An order with ACHARYA and SENAPATI both at work and MANTRI's turn over.
    private func orderWithTwoAtWork(_ core: CourtCore, _ log: EventLog) async throws -> Order {
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Plan it") + fixture.delegates("c2", to: "senapati", "Build it"),
                saying: "My King, both are at work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        let seen = await log.events.count
        await core.send(.issueOrder(text: "Plan and build"))
        try await TestSupport.eventually { backend.sessions.count >= 3 && backend.sessions(of: .mantri).last?.hasEnded == true }
        try await TestSupport.eventually { await log.tasksGivenOut.count >= 2 }
        _ = try await log.settled(core)
        return try await log.first(after: seen) { event -> Order? in
            if case .orderChanged(let order) = event, order.status == .running { return order }
            return nil
        }
    }

    private func task(of persona: PersonaID, in log: EventLog) async throws -> Delegation {
        try #require(await log.tasksGivenOut.last { $0.persona == persona })
    }

    /// The `index`th turn of MANTRI's has ended; returns what it was told.
    private func mantriHeard(turn index: Int) async throws -> String {
        try await TestSupport.eventually {
            backend.sessions(of: .mantri).count > index && backend.sessions(of: .mantri)[index].hasEnded
        }
        return backend.sessions(of: .mantri)[index].request.message
    }

    // MARK: - Keys

    @Test func aFoldersLettersAreItsInitialsOrTheStartOfItsName() {
        #expect(TaskKey.prefix(forFolder: "/Users/king/almanac") == "ALM")
        #expect(TaskKey.prefix(forFolder: "/Users/king/mantri-ai-army") == "MAA")
        #expect(TaskKey.prefix(forFolder: "/Users/king/MyGreatApp/") == "MGA")
        #expect(TaskKey.prefix(forFolder: "/work/two words here and more") == "TWHA")
        #expect(TaskKey.prefix(forFolder: "/work/2024_notes") == "NOT")
        #expect(TaskKey.prefix(forFolder: "/work/ab") == "AB")
        #expect(TaskKey.prefix(forFolder: "/work/मंत्री") == "TASK")
        #expect(TaskKey.key(forFolder: "/Users/king/almanac", number: 12) == "ALM-12")
    }

    @Test func eachTaskIsNumberedInItsFolderInTurnAndANumberIsNeverGivenTwice() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let prefix = TaskKey.prefix(forFolder: workspace.path)
        #expect(await log.tasksGivenOut.map(\.key) == ["\(prefix)-1", "\(prefix)-2"])
        // MANTRI is told the name the King sees each task by, since the King may use it.
        let answer = try #require(backend.sessions(of: .mantri)[0].answer(to: "c2"))
        #expect(answer.text.contains("(known to the King as \(prefix)-2) is with SENAPATI"))
        // The records and the snapshot carry the keys.
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.key) == ["\(prefix)-1", "\(prefix)-2"])

        // The order is stopped and deleted; its numbers are not given again.
        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        await core.send(.deleteOrder(orderID: order.id))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.isEmpty }
        backend.script(.mantri, fixture.turn(fixture.delegates("c3", to: "acharya", "Read it"), saying: "My King, reading."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-2")])
        let seen = await log.events.count
        await core.send(.issueOrder(text: "Read it"))
        let next = try await log.delegation(.running, persona: .acharya, after: seen)
        #expect(next.key == "\(prefix)-3")
        #expect(await core.shutdown())

        // And not after a relaunch either.
        let (again, relaunched) = try await fixture.core()
        #expect(try await relaunched.snapshot(from: again).orders.first?.delegations.map(\.key) == ["\(prefix)-3"])
        #expect(await again.shutdown())
    }

    @Test func tasksRecordedBeforeKeysAreNamedInTheOrderTheyWereGiven() throws {
        let url = fixture.records.appendingPathComponent("old.sqlite")
        let start = Date(timeIntervalSince1970: 1_000_000)
        do {
            let store = try CourtStore(url: url)
            try store.save(Order(id: "o1", text: "One", workspacePath: "/work/almanac", status: .reported, createdAt: start))
            try store.save(Order(id: "o2", text: "Two", workspacePath: "/work/ledger", status: .reported, createdAt: start))
            for (id, order, at) in [("late", "o1", 30.0), ("early", "o1", 10.0), ("other", "o2", 20.0)] {
                try store.save(
                    Delegation(
                        id: id, orderID: order, persona: .senapati, summary: id, brief: "Do it.", status: .completed,
                        startedAt: start.addingTimeInterval(at)))
            }
        }
        // As a build from before keys left them.
        try SQLiteDatabase(url: url).execute("ALTER TABLE delegations DROP COLUMN task_key")

        let store = try CourtStore(url: url)
        let keys = Dictionary(uniqueKeysWithValues: try store.loadRecords().flatMap(\.delegations).map { ($0.id, $0.key) })
        #expect(keys == ["early": "ALM-1", "late": "ALM-2", "other": "LED-1"])
        // A folder goes on counting from where it was.
        #expect(try store.takeTaskKey(in: "/work/almanac") == "ALM-3")
        #expect(try store.takeTaskKey(in: "/work/ledger") == "LED-2")
    }

    // MARK: - Finish it now

    @Test func aTaskClosedAsDoneIsStoppedAndWhatItWroteIsBroughtInAndMantriIsTold() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let build = try await task(of: .senapati, in: log)
        let folder = URL(fileURLWithPath: try #require(build.folder))
        try fixture.write("half", to: "half.txt", in: folder)
        backend.sessions(of: .senapati)[0].push([.turnResult(text: "Half of it is built.", isError: false)])
        backend.script(.mantri, fixture.turn(saying: "My King, the building is in; the plan goes on."))

        await core.send(.closeTaskAsDone(delegationID: build.id))
        let done = try await log.delegation(.completed, persona: .senapati)
        #expect(done.id == build.id)
        #expect(done.key == build.key)
        #expect(done.result == CourtCore.closedAsDoneResult(lastWords: "Half of it is built."))
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
        // What it had written is in the King's folder, as for work handed back.
        #expect(fixture.read("half.txt", in: workspace) == "half")
        #expect(await log.activity.contains { $0.text == "Closing the task as done, at the King's word." })

        // MANTRI hears it as handed back, and that the King closed it.
        let told = try await mantriHeard(turn: 1)
        #expect(told.contains("SENAPATI has handed back task \(build.id)"))
        #expect(told.contains("The King closed this task as done before it was handed back."))
        #expect(told.contains("Half of it is built."))

        // The other task was left at work, and the order goes on.
        #expect(!backend.sessions(of: .acharya)[0].hasEnded)
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])
        // Closing it again does nothing.
        await core.send(.closeTaskAsDone(delegationID: build.id))
        #expect(await log.activity.filter { $0.text == "Closing the task as done, at the King's word." }.count == 1)
        #expect(await core.shutdown())
    }

    @Test func aTaskBetweenTriesIsClosedAsDoneAtOnceAndNotTriedAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [60])
        _ = try await orderWithTwoAtWork(core, log)
        let build = try await task(of: .senapati, in: log)
        backend.sessions(of: .senapati)[0].push([
            .turnResult(text: "API Error: overloaded", isError: true), .ended(exitCode: 1, errorOutput: ""),
        ])
        try await TestSupport.eventually {
            await log.activity.contains { $0.persona == .senapati && $0.text.hasPrefix("The session ended with an error") }
        }
        backend.script(.mantri, fixture.turn(saying: "My King, the building is in."))

        await core.send(.closeTaskAsDone(delegationID: build.id))
        let done = try await log.delegation(.completed, persona: .senapati)
        #expect(done.result == CourtCore.closedAsDoneResult(lastWords: nil))
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(await core.shutdown())
    }

    // MARK: - Trying again

    @Test func aStoppedTaskStartsAgainInItsFolderAndMantriHearsHowTheNewTryEnded() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let build = try await task(of: .senapati, in: log)
        backend.script(.mantri, fixture.turn(saying: "My King, the building was stopped; the plan goes on."))
        await core.send(.stopTask(delegationID: build.id))
        _ = try await log.delegation(.stopped, persona: .senapati)
        _ = try await mantriHeard(turn: 1)
        #expect(try await log.snapshot(from: core).keptWorktrees.map(\.delegationID) == [build.id])

        let seen = await log.events.count
        await core.send(.retryTask(delegationID: build.id))
        let again = try await log.delegation(.running, persona: .senapati, after: seen)
        #expect(again.id == build.id)
        #expect(again.key == build.key)
        #expect(again.result == nil)
        #expect(again.endedAt == nil)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        let second = backend.sessions(of: .senapati)[1]
        // It carries on its own conversation, in the folder it worked in, told why.
        #expect(second.request.resumeSessionID == "s-1")
        #expect(second.request.message == CourtCore.kingRetryMessage)
        #expect(second.request.folder.path == build.folder)
        // Said in the same step as the session starts, so the log, which takes the court's events one at a
        // time, may not have heard it yet when the session is there.
        _ = try await log.first(after: seen) { event -> Bool? in
            if case .activity(let activity) = event, activity.persona == .senapati,
                activity.text == "Starting the task again, at the King's word."
            {
                return true
            }
            return nil
        }
        // Its folder is in use again, so it is no longer kept aside.
        #expect(try await log.snapshot(from: core).keptWorktrees.isEmpty)
        // Asking again while it is at work does nothing.
        await core.send(.retryTask(delegationID: build.id))
        #expect(backend.sessions(of: .senapati).count == 2)

        backend.script(.mantri, fixture.turn(saying: "My King, it is built; the plan goes on."))
        second.push(fixture.reports("Built it."))
        _ = try await log.delegation(.completed, persona: .senapati)
        let told = try await mantriHeard(turn: 2)
        #expect(told.contains("SENAPATI has handed back task \(build.id)"))
        #expect(told.contains("The King had SENAPATI try this task again after it had ended without finishing"))
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])
        #expect(await core.shutdown())
    }

    @Test func aTaskOfAnOrderThatHasEndedIsNotStartedAgain() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let build = try await task(of: .senapati, in: log)
        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        _ = try await log.settled(core)

        await core.send(.retryTask(delegationID: build.id))
        try await TestSupport.eventually {
            await log.notices.contains("That task's order has ended, so the task cannot start again. Follow the order up instead.")
        }
        #expect(backend.sessions(of: .senapati).count == 1)
        // A task at work, or one nobody knows, is not started again either.
        await core.send(.retryTask(delegationID: "nothing"))
        #expect(backend.sessions(of: .senapati).count == 1)
    }

    @Test func aTaskIsNotStartedAgainWhenAsManyAsMayAreAtWork() async throws {
        let (core, log) = try await fixture.readyCore(taskLimits: CourtCore.TaskLimits(perOrder: 30, atOnce: 2))
        _ = try await orderWithTwoAtWork(core, log)
        let build = try await task(of: .senapati, in: log)
        backend.script(.mantri, fixture.turn(fixture.delegates("c3", to: "acharya", "Plan more"), saying: "My King, planning more."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-2")])
        await core.send(.stopTask(delegationID: build.id))
        _ = try await log.delegation(.stopped, persona: .senapati)
        // MANTRI fills the place the stopped task left.
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 2 }

        await core.send(.retryTask(delegationID: build.id))
        try await TestSupport.eventually { await log.notices.contains { $0.contains("cannot start again now") } }
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(await core.shutdown())
    }
}

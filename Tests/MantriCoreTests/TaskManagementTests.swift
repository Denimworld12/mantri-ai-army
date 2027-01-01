import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Looking after the court's work and records: stopping one task, trying a
/// failed turn again, the task folders kept aside, and removing old orders.
@Suite(.removesItsFolders) struct TaskManagementTests {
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
        await core.send(.issueOrder(text: "Plan and build"))
        try await TestSupport.eventually { backend.sessions.count == 3 && backend.sessions[0].hasEnded }
        try await TestSupport.eventually { await log.tasksGivenOut.count == 2 }
        return try await log.order(.running)
    }

    /// An order whose one SENAPATI task fails, leaving its folder and branch
    /// kept aside, and which MANTRI then reports on.
    private func orderWithAKeptTask(_ core: CourtCore, _ log: EventLog, text: String = "Build it") async throws -> (
        Order, Delegation
    ) {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-\(text)")])
        backend.script(.mantri, fixture.turn(saying: "My King, SENAPATI could not finish."))
        let seen = await log.events.count
        await core.send(.issueOrder(text: text))
        let task = try await log.delegation(.running, persona: .senapati, after: seen)
        // The court starts the session in the same step as it says the task
        // is at work, and the event can come before that step is over.
        _ = try await log.settled(core)
        let folder = URL(fileURLWithPath: try #require(task.folder))
        try fixture.write("half", to: "half.txt", in: folder)
        try #require(backend.sessions(of: .senapati).last).push([fixture.ends])
        let order = try await log.first { event -> Order? in
            if case .orderChanged(let order) = event, order.text == text, order.status == .reported { return order }
            return nil
        }
        return (order, task)
    }

    private func branchExists(_ branch: String) -> Bool {
        Git().succeeds(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: workspace)
    }

    // MARK: - Stopping one task

    @Test func theKingCanStopOneTaskAndTheRestOfTheOrderGoesOn() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let build = try #require(await log.tasksGivenOut.first { $0.persona == .senapati })
        backend.script(.mantri, fixture.turn(saying: "My King, the building was stopped; the plan goes on."))

        await core.send(.stopTask(delegationID: build.id))
        let stopped = try await log.delegation(.stopped, persona: .senapati)
        #expect(stopped.id == build.id)
        #expect(stopped.result == CourtCore.stoppedByKingReason)
        // Only that task's session was stopped.
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
        #expect(backend.sessions(of: .acharya)[0].stopCount == 0)
        #expect(!backend.sessions(of: .acharya)[0].hasEnded)

        // MANTRI hears that the task did not finish, as of a task that failed.
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 && backend.sessions(of: .mantri)[1].hasEnded }
        let told = backend.sessions(of: .mantri)[1].request.message
        #expect(told.contains("SENAPATI did not finish task \(build.id) (\"Build it\")"))
        #expect(told.contains(CourtCore.stoppedByKingReason))

        // The order is still running, and the stopped task's work is kept aside.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.runningOrderIDs == [order.id])
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running, .stopped])
        #expect(snapshot.keptWorktrees.map(\.delegationID) == [build.id])

        // Stopping it again, or a task nobody knows, does nothing.
        await core.send(.stopTask(delegationID: build.id))
        await core.send(.stopTask(delegationID: "nothing"))
        #expect(await log.activity.filter { $0.text == "Stopping the task." }.count == 1)

        // The task still at work finishes, and the order is reported as usual.
        backend.script(.mantri, fixture.turn(saying: "My King, the plan is ready; the building was stopped."))
        backend.sessions(of: .acharya)[0].push(fixture.reports("The plan."))
        #expect(try await log.order(.reported).id == order.id)
        let record = try await log.record(of: order.id, from: core)
        #expect(record.delegations.map(\.status) == [.completed, .stopped])
        #expect(record.report?.text == "My King, the plan is ready; the building was stopped.")
    }

    @Test func aTaskOfAnOrderThatIsNotRunningCannotBeStopped() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let plan = try #require(await log.tasksGivenOut.first { $0.persona == .acharya })
        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        // Counted once all that stopping the order said has come.
        let seen = try await log.settled(core)
        await core.send(.stopTask(delegationID: plan.id))
        // Nothing came of it but the snapshot asked for after it.
        let after = try await log.settled(core)
        #expect(after == seen + 1)
    }

    // MARK: - Trying a failed turn again

    @Test func aFailedTurnIsTriedAgainWithWhatItWasToldAndNothingIsStopped() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.05, 0.05, 0.05])
        let order = try await orderWithTwoAtWork(core, log)
        let plan = try #require(await log.tasksGivenOut.first { $0.persona == .acharya })
        backend.script(
            .mantri,
            [fixture.mantriStarts, .turnResult(text: "API Error: overloaded", isError: true), .ended(exitCode: 1, errorOutput: "")])
        backend.script(.mantri, fixture.turn(saying: "My King, the plan is in; SENAPATI builds on."))
        backend.sessions(of: .acharya)[0].push(fixture.reports("The plan."))

        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 3 && backend.sessions(of: .mantri)[2].hasEnded }
        let failedTurn = backend.sessions(of: .mantri)[1].request.message
        let retried = backend.sessions(of: .mantri)[2].request.message
        // The turn that failed was hearing ACHARYA's result; the next try hears it again.
        #expect(failedTurn.contains("ACHARYA has handed back task \(plan.id)"))
        #expect(retried.hasPrefix("[Court note] Your last turn on this ended with an error"))
        #expect(retried.hasSuffix(failedTurn))

        // The task still at work was not stopped, and the order goes on.
        #expect(backend.sessions(of: .senapati)[0].stopCount == 0)
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])
        // The King was shown that the turn is being tried again.
        #expect(
            await log.activity.contains {
                $0.persona == .mantri && $0.text == "This turn ended with an error: API Error: overloaded. Trying again in a moment (1 of 3)."
            })
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .waiting,
                state.detail.hasPrefix("Retrying")
            {
                return true
            }
            return nil
        }

        // Once heard, ACHARYA's result is not told again: the next turn hears only SENAPATI's.
        backend.script(.mantri, fixture.turn(saying: "My King, it is planned and built."))
        backend.sessions(of: .senapati)[0].push(fixture.reports("Built it."))
        #expect(try await log.order(.reported).id == order.id)
        let last = try #require(backend.sessions(of: .mantri).last).request.message
        #expect(last.contains("SENAPATI has handed back"))
        #expect(!last.contains("ACHARYA has handed back"))
        #expect(!last.hasPrefix("[Court note]"))
    }

    @Test func aTurnThatKeepsFailingFailsTheOrderOnceTheTriesRunOut() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.02, 0.02])
        let order = try await orderWithTwoAtWork(core, log)
        for attempt in 1...3 {
            backend.script(
                .mantri,
                [fixture.mantriStarts, .turnResult(text: "API Error: overloaded \(attempt)", isError: true), .ended(exitCode: 1, errorOutput: "")])
        }
        backend.sessions(of: .acharya)[0].push(fixture.reports("The plan."))

        let failed = try await log.order(.failed)
        #expect(failed.id == order.id)
        #expect(failed.failure == "API Error: overloaded 3")
        // One turn and two more tries, each hearing the same result.
        let turns = backend.sessions(of: .mantri).dropFirst()
        #expect(turns.count == 3)
        #expect(turns.allSatisfy { $0.request.message.contains("ACHARYA has handed back") })
        // As before: the task still at work is stopped with the order.
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.status) == [.completed, .stopped])
        try await TestSupport.eventually { !fixture.notifier.posted.isEmpty }
        #expect(
            fixture.notifier.posted == [
                .init(title: "Order failed · \(workspace.lastPathComponent)", body: "“Plan and build”: API Error: overloaded 3")
            ])
    }

    @Test func stoppingAnOrderWhileItsTurnWaitsToBeTriedAgainStopsTheWait() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.3])
        backend.script(.mantri, [fixture.mantriStarts, .turnResult(text: "API Error", isError: true), .ended(exitCode: 1, errorOutput: "")])
        await core.send(.issueOrder(text: "Think"))
        let order = try await log.order(.running)
        try await TestSupport.eventually { await log.activity.contains { $0.text.hasPrefix("This turn ended with an error") } }

        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        try await Task.sleep(for: .milliseconds(500))
        // No further try was made for an order the King stopped.
        #expect(backend.sessions(of: .mantri).count == 1)
    }

    @Test func anOrderWithTasksAtWorkIsNotToldAsWaitingWhenItsFailedTurnIsDueAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.2])
        let failed: [SessionEvent] = [.turnResult(text: "API Error", isError: true), .ended(exitCode: 1, errorOutput: "")]
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "acharya", "Plan it"))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "First"))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 1 }
        backend.sessions(of: .mantri)[0].push(failed)
        try await TestSupport.eventually { await log.activity.contains { $0.text.hasPrefix("This turn ended with an error") } }
        await core.send(.issueOrder(text: "Second"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        await core.send(.issueOrder(text: "Third"))

        // The first order's pause ends while MANTRI is busy with the second.
        try await Task.sleep(for: .milliseconds(500))
        #expect(backend.sessions(of: .mantri).count == 2)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first { $0.order.text == "First" }?.delegations.map(\.status) == [.running])
        #expect(snapshot.waitingOrderIDs == snapshot.orders.filter { $0.order.text == "Third" }.map(\.id))
    }

    @Test func anOrderTriedAgainByAFreeMantriIsNeverToldAsWaiting() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.02])
        backend.script(.mantri, [fixture.mantriStarts, .turnResult(text: "API Error", isError: true), .ended(exitCode: 1, errorOutput: "")])
        backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Think"))
        _ = try await log.order(.reported)
        #expect(!(await log.events.contains { if case .waitingOrdersChanged(let ids) = $0 { !ids.isEmpty } else { false } }))
    }

    // MARK: - Task limits

    @Test func anOrderCanGiveOutOnlySoManyTasks() async throws {
        let (core, log) = try await fixture.readyCore(taskLimits: .init(perOrder: 2, atOnce: 10))
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "One") + fixture.delegates("c2", to: "acharya", "Two")
                    + fixture.delegates("c3", to: "acharya", "Three") + fixture.delegates("c4", to: "acharya", "Four"),
                saying: "Asking."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-2")])
        await core.send(.issueOrder(text: "Plan many things"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.answer(to: "c4") != nil }
        let turn = try #require(backend.sessions(of: .mantri).first)
        #expect(turn.answer(to: "c1")?.isError == false)
        #expect(turn.answer(to: "c2")?.isError == false)
        for call in ["c3", "c4"] {
            let refused = try #require(turn.answer(to: call))
            #expect(refused.isError)
            #expect(refused.text.hasPrefix("Refused: this order has already given out 2 tasks, the most one order may."))
        }
        #expect(backend.sessions(of: .acharya).count == 2)
        #expect(await log.tasksGivenOut.count == 2)
        // The King is told once, however often MANTRI tries.
        try await TestSupport.eventually {
            await log.activity.contains { $0.persona == .sarathi && $0.text.contains("reached the limit of 2 tasks") }
        }
        let notices = await log.events.compactMap { if case .notice(let text) = $0 { text } else { nil } }
        #expect(notices.filter { $0.contains("reached the limit of 2 tasks") }.count == 1)
        #expect(await log.activity.filter { $0.persona == .sarathi && $0.text.contains("reached the limit of 2 tasks") }.count == 1)

        // The tasks it did give out carry on and are reported as usual.
        backend.script(.mantri, fixture.turn(saying: "One back."))
        backend.script(.mantri, fixture.turn(saying: "My King, two of four are planned."))
        backend.sessions(of: .acharya)[0].push(fixture.reports("Planned one."))
        backend.sessions(of: .acharya)[1].push(fixture.reports("Planned two."))
        _ = try await log.order(.reported)
    }

    @Test func onlySoManyTasksMayBeAtWorkAtOnceAcrossOrders() async throws {
        let (core, log) = try await fixture.readyCore(taskLimits: .init(perOrder: 30, atOnce: 2))
        backend.script(
            .mantri,
            fixture.turn(fixture.delegates("c1", to: "acharya", "One") + fixture.delegates("c2", to: "senapati", "Two"), saying: "Asking."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "First"))
        try await TestSupport.eventually { await log.tasksGivenOut.count == 2 }

        // A second order finds both places taken.
        backend.script(.mantri, fixture.turn(fixture.delegates("c3", to: "acharya", "Three"), saying: "My King, the court is full."))
        await core.send(.issueOrder(text: "Second"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 && backend.sessions(of: .mantri)[1].answer(to: "c3") != nil }
        let refused = try #require(backend.sessions(of: .mantri)[1].answer(to: "c3"))
        #expect(refused.isError)
        #expect(refused.text.hasPrefix("Refused: 2 tasks are already at work across the court, the most that may run at once"))
        #expect(refused.text.hasSuffix("None of them is this order's, so tell the King this work could not be started now and can be given again once the court is less busy."))
        #expect(backend.sessions(of: .acharya).count == 1)
        try await TestSupport.eventually { await log.activity.contains { $0.persona == .sarathi && $0.text.contains("at work at once") } }
        let notices = await log.events.compactMap { if case .notice(let text) = $0 { text } else { nil } }
        #expect(notices.contains { $0.contains("2 tasks are at work at once, the limit") })

        // Once one is back, there is room again.
        backend.script(.mantri, fixture.turn(fixture.delegates("c4", to: "acharya", "Four"), saying: "Asking again."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-2")])
        backend.sessions(of: .acharya)[0].push(fixture.reports("Planned one."))
        try await TestSupport.eventually { backend.sessions(of: .mantri).last?.answer(to: "c4") != nil }
        #expect(backend.sessions(of: .mantri).last?.answer(to: "c4")?.isError == false)
        #expect(backend.sessions(of: .acharya).count == 2)
        #expect(await core.shutdown())
    }

    // MARK: - Kept task folders

    @Test func keptTaskFoldersAreListedAndCanBeRemovedWithTheirBranch() async throws {
        let (core, log) = try await fixture.readyCore()
        let (order, task) = try await orderWithAKeptTask(core, log)
        let branch = try #require(task.branch)
        let root = fixture.worktrees.appendingPathComponent(task.id)

        let kept = try #require(try await log.snapshot(from: core).keptWorktrees.first)
        #expect(kept.delegationID == task.id)
        #expect(kept.orderID == order.id)
        #expect(kept.persona == .senapati)
        #expect(kept.summary == "Build it")
        #expect(kept.status == .failed)
        #expect(kept.path == root.path)
        #expect(kept.branch == branch)
        #expect(FileManager.default.fileExists(atPath: root.path))
        #expect(branchExists(branch))
        #expect(!kept.mergeable)

        let seen = await log.events.count
        await core.send(.removeKeptWorktree(delegationID: task.id))
        _ = try await log.first(after: seen) { event -> Bool? in
            guard case .keptWorktreesChanged(let list) = event else { return nil }
            return list.isEmpty ? true : nil
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(!branchExists(branch))
        #expect(try await log.snapshot(from: core).keptWorktrees.isEmpty)
        #expect(await log.activity.contains { $0.text == "The kept folder and the branch \(branch) were removed." })
        #expect(await log.notices.isEmpty)
        // The King's folder was not touched, and the order is still on record.
        #expect(fixture.read("half.txt", in: workspace) == nil)
        #expect(try await log.snapshot(from: core).orders.map(\.id) == [order.id])

        // Removing it again, or something unknown, changes nothing: each
        // only says again that nothing is kept.
        let before = try await log.settled(core)
        await core.send(.removeKeptWorktree(delegationID: task.id))
        await core.send(.removeKeptWorktree(delegationID: "nothing"))
        let after = try await log.settled(core)
        #expect(Array(await log.events[before..<(after - 1)]) == [.keptWorktreesChanged([]), .keptWorktreesChanged([])])
        #expect(await log.notices.isEmpty)
    }

    @Test func theKeptFolderOfATaskThatDidNotFinishDoesNotGoOnAMergeCard() async throws {
        let (core, log) = try await fixture.readyCore()
        let (_, task) = try await orderWithAKeptTask(core, log)

        // A failed task's work was never committed, so there is nothing on its branch to merge.
        await core.send(.putBackOnMergeCard(delegationID: task.id))
        _ = try await log.settled(core)
        #expect(await log.notices.contains("Only the work of a task that finished can go on a Merge card. This folder can be looked at or removed."))
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.waitingMerges.isEmpty)
        #expect(snapshot.keptWorktrees.map(\.delegationID) == [task.id])
    }

    @Test func aKeptFolderWhoseKingsFolderIsGoneIsStillRemoved() async throws {
        let (core, log) = try await fixture.readyCore()
        let (_, task) = try await orderWithAKeptTask(core, log)
        let root = fixture.worktrees.appendingPathComponent(task.id)
        try FileManager.default.removeItem(at: workspace)

        await core.send(.removeKeptWorktree(delegationID: task.id))
        try await TestSupport.eventually { !FileManager.default.fileExists(atPath: root.path) }
        #expect(try await log.snapshot(from: core).keptWorktrees.isEmpty)
    }

    @Test func aCourtThatOnlyLooksRemovesNothing() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            _ = try await orderWithAKeptTask(core, log)
            await core.shutdown()
        }
        let looking = try TestSupport.core(in: fixture.records, backend: backend, takesUpWork: false)
        let log = await EventLog(looking)
        let snapshot = try await log.snapshot(from: looking)
        let kept = try #require(snapshot.keptWorktrees.first)
        await looking.send(.removeKeptWorktree(delegationID: kept.delegationID))
        await looking.send(.deleteOrder(orderID: kept.orderID))
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(try await log.snapshot(from: looking).orders.count == 1)
    }

    // MARK: - The records: loading and deleting

    @Test func theSnapshotCarriesNoActivityAndAnOrderIsLoadedInFull() async throws {
        let (core, log) = try await fixture.readyCore()
        let (order, task) = try await orderWithAKeptTask(core, log)

        let header = try #require(try await log.snapshot(from: core).orders.first)
        #expect(header.id == order.id)
        #expect(header.activity.isEmpty)
        // The rest of the order is there, to list it and show its tasks.
        #expect(header.report?.text == "My King, SENAPATI could not finish.")
        #expect(header.delegations.map(\.id) == [task.id])

        let full = try await log.record(of: order.id, from: core)
        #expect(full.order == header.order)
        #expect(full.delegations == header.delegations)
        #expect(full.report == header.report)
        #expect(full.activity == (await log.activity).filter { $0.orderID == order.id })
        #expect(full.activity.contains { $0.persona == .senapati && $0.kind == .assigned })

        // An order nobody knows is not sent.
        let seen = await log.events.count
        await core.send(.loadOrder(orderID: "nothing"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await log.events.dropFirst(seen).isEmpty)
    }

    @Test func anOrderThatHasEndedCanBeDeletedWithTheFoldersItKept() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Keep me"))
        let other = try await log.order(.reported)
        let (order, task) = try await orderWithAKeptTask(core, log, text: "Delete me")
        let branch = try #require(task.branch)
        let root = fixture.worktrees.appendingPathComponent(task.id)
        try #require(FileManager.default.fileExists(atPath: root.path))

        await core.send(.deleteOrder(orderID: order.id))
        _ = try await log.first { event -> Bool? in
            if case .orderDeleted(let id) = event, id == order.id { return true }
            return nil
        }
        // Its kept folder and branch went with it.
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(!branchExists(branch))
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.map(\.id) == [other.id])
        #expect(snapshot.keptWorktrees.isEmpty)
        // Nothing of it is left to load; the other order is as it was.
        let seen = await log.events.count
        await core.send(.loadOrder(orderID: order.id))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await log.events.dropFirst(seen).isEmpty)
        #expect(try await log.record(of: other.id, from: core).report?.text == "My King, yes.")

        // A new order after the deletion runs as usual.
        backend.script(.mantri, fixture.turn(saying: "My King, again."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report?.text == "My King, again." }
    }

    @Test func aRunningOrderCannotBeDeleted() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        await core.send(.deleteOrder(orderID: order.id))
        try await TestSupport.eventually { await !log.notices.isEmpty }
        #expect(await log.notices == ["An order cannot be deleted while it is running. Stop it first."])
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.map(\.id) == [order.id])
        #expect(snapshot.runningOrderIDs == [order.id])
        #expect(backend.sessions.allSatisfy { $0.stopCount == 0 })
    }
}

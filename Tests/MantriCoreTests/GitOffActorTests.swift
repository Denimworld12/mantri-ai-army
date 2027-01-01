import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The court's git work runs off its actor. These hold a git command up
/// and check that everything else in the court carries on meanwhile.
@Suite(.removesItsFolders) struct GitOffActorTests {
    private let fixture: CourtFixture
    private let gate: GitGate
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
        gate = try GitGate()
    }

    /// Gives SENAPATI two tasks under one order and ends MANTRI's turn.
    /// Returns the two tasks and their sessions, oldest first.
    private func twoAtWork(_ core: CourtCore, _ log: EventLog) async throws -> [(task: Delegation, session: FakeSession)] {
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "One") + fixture.delegates("c2", to: "senapati", "Two"),
                saying: "My King, two are at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-2")])
        await core.send(.issueOrder(text: "Build two things"))
        try await TestSupport.eventually {
            await log.tasksGivenOut.count == 2 && backend.sessions(of: .senapati).count == 2
        }
        let tasks = await log.tasksGivenOut
        return Array(zip(tasks, backend.sessions(of: .senapati))).map { (task: $0, session: $1) }
    }

    private func folder(of task: Delegation) throws -> URL {
        URL(fileURLWithPath: try #require(task.folder))
    }

    private func isCompleted(_ id: String, _ log: EventLog) async -> Bool {
        await log.events.contains {
            if case .delegationChanged(let delegation) = $0 { return delegation.id == id && delegation.status == .completed }
            return false
        }
    }

    // MARK: Choosing the working folder

    @Test(arguments: [true, false], [true, false])
    func anOlderChoiceOfFolderThatFinishesLateChangesNothingAndSaysNothing(olderIsUsable: Bool, newerIsUsable: Bool) async throws {
        let (core, log) = try await fixture.core(git: gate.git)
        let older = try TestSupport.temporaryFolder()
        if !olderIsUsable {
            let inside = older.appendingPathComponent("alpha")
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            try Git().run(["init"], in: inside)
        }
        let newer = newerIsUsable ? workspace.path : "/no/such/folder"
        gate.shut()
        let first = Task { await core.send(.chooseWorkspace(path: older.path)) }
        try await gate.holdsACommand()
        let second = Task { await core.send(.chooseWorkspace(path: newer)) }
        if !newerIsUsable { await second.value }
        // Long enough for the second choice to be heard behind the first.
        try await Task.sleep(for: .milliseconds(200))
        #expect(gate.isHoldingACommand)
        gate.open()
        await first.value
        await second.value

        #expect(try await log.snapshot(from: core).workspacePath == (newerIsUsable ? newer : nil))
        #expect(!(await log.events.contains(.workspaceChanged(path: older.path))))
        #expect(await log.folderRefusals.filter { $0.contains(older.path) }.isEmpty)
    }

    // MARK: Making a task's folder

    /// No task has a folder or a branch left in the King's repository.
    private func nothingIsLeftOfAnyTaskFolder() throws -> Bool {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: fixture.worktrees.path)) ?? []
        return try folders.isEmpty && Git().run(["branch", "--list", "mantri/*"], in: workspace).isEmpty
    }

    @Test func aFolderThatIsSlowToMakeDoesNotHoldUpATaskAtWorkOrSarathi() async throws {
        let (core, log) = try await fixture.readyCore(stallAfter: 0.3, git: gate.git)
        // ACHARYA needs no folder of its own and starts at once; SENAPATI's is held up.
        backend.script(
            .mantri,
            [fixture.mantriStarts] + fixture.delegates("c1", to: "acharya", "Plan it")
                + fixture.delegates("c2", to: "senapati", "Build it"))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        gate.shut()
        await core.send(.issueOrder(text: "Plan and build"))
        try await gate.holdsACommand()

        // The task already at work is heard all the while.
        let planning = try await log.delegation(.running, persona: .acharya)
        // Said to be at work in the same step as its session starts, which may still be under way.
        try await TestSupport.eventually { backend.sessions(of: .acharya).first != nil }
        let acharya = try #require(backend.sessions(of: .acharya).first)
        acharya.push([.toolUsed(.orchestrator, tool: "Read", detail: "notes.txt")])
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.delegationID == planning.id, activity.kind == .tool {
                return true
            }
            return nil
        }
        // The court answers a client, and MANTRI's other tools.
        #expect(try await log.snapshot(from: core).runningOrderIDs.count == 1)
        let mantri = try #require(backend.sessions(of: .mantri).first)
        mantri.push([.toolCalled(callID: "c3", tool: .courtStatus, arguments: [:])])
        try await TestSupport.eventually { mantri.answer(to: "c3") != nil }
        #expect(mantri.answer(to: "c3")?.text.contains("task \(planning.id)") == true)
        // SARATHI's check runs: the quiet task is flagged.
        _ = try await log.first { event -> StallFlag? in
            if case .stallsChanged(let flags) = event { return flags.first { $0.delegationID == planning.id } }
            return nil
        }

        // None of that was SENAPATI's task starting: git is still held up.
        #expect(gate.isHoldingACommand)
        #expect(mantri.answer(to: "c2") == nil)
        #expect(backend.sessions(of: .senapati).isEmpty)
        #expect(await log.tasksGivenOut.map(\.persona) == [.acharya])

        gate.open()
        let building = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        try await TestSupport.eventually { mantri.answer(to: "c2") != nil }
        #expect(mantri.answer(to: "c2")?.isError == false)
        #expect(building.branch == "mantri/task-\(building.id)")
        #expect(FileManager.default.fileExists(atPath: try folder(of: building).path))
        await core.shutdown()
    }

    @Test func aTaskRefusedWhileItsOwnOrdersTasksAwaitTheirFoldersIsToBeGivenOutAgain() async throws {
        let (core, _) = try await fixture.readyCore(git: gate.git, taskLimits: .init(perOrder: 30, atOnce: 2))
        backend.script(
            .mantri,
            [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "One") + fixture.delegates("c2", to: "senapati", "Two")
                + fixture.delegates("c3", to: "senapati", "Three"))
        gate.shut()
        await core.send(.issueOrder(text: "Build three things"))
        try await gate.holdsACommand()
        let mantri = try #require(backend.sessions(of: .mantri).first)
        try await TestSupport.eventually { mantri.answer(to: "c3") != nil }
        #expect(backend.sessions(of: .senapati).isEmpty)
        let refused = try #require(mantri.answer(to: "c3"))
        #expect(refused.isError)
        #expect(refused.text.contains("Give it out again when a result of this order's is brought to you"))
        #expect(!refused.text.contains("None of them is this order's"))
        gate.open()
        await core.shutdown()
    }

    @Test func aTurnDoesNotEndBeforeTheTaskItGaveOutHasItsFolder() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        // The whole turn is played at once: its end is known before git has made the folder.
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built it."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        gate.shut()
        await core.send(.issueOrder(text: "Build it"))
        try await gate.holdsACommand()
        try await Task.sleep(for: .milliseconds(200))
        // The order is not taken for finished while its only task waits for a folder.
        #expect(try await log.snapshot(from: core).runningOrderIDs.count == 1)
        #expect(backend.sessions(of: .senapati).isEmpty)

        gate.open()
        let order = try await log.order(.reported)
        #expect(order.failure == nil)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.status) == [.completed])
        #expect(backend.sessions(of: .mantri).last?.request.message.contains("Built it.") == true)
    }

    @Test func anOrderStoppedWhileATaskFolderIsMadeStartsNoTaskAndLeavesNoFolder() async throws {
        try Git().run(["init"], in: workspace)
        try Git().run(
            ["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "--allow-empty", "-m", "The King's"], in: workspace)
        let (core, log) = try await fixture.readyCore(git: gate.git)
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "Build it"))
        gate.shut(on: " worktree add ")
        await core.send(.issueOrder(text: "Build it"))
        try await gate.holdsACommand()
        let order = try await log.order(.running)

        await core.send(.stopOrder(orderID: order.id))
        let mantri = try #require(backend.sessions(of: .mantri).first)
        // Well before the gate would open by itself.
        _ = try await log.order(.stopped, within: 10)
        #expect(gate.isHoldingACommand)
        #expect(mantri.hasEnded)
        #expect(mantri.answer(to: "c1")?.isError == true)
        #expect(backend.sessions(of: .senapati).isEmpty)
        #expect(await log.tasksGivenOut.isEmpty)
        #expect(try nothingIsLeftOfAnyTaskFolder())
    }

    @Test func aCourtThatClosesWhileATaskFolderIsMadeStartsNoTaskAndLeavesNoFolder() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "Build it"))
        gate.shut()
        await core.send(.issueOrder(text: "Build it"))
        try await gate.holdsACommand()

        let closing = Task { await core.shutdown() }
        let mantri = try #require(backend.sessions(of: .mantri).first)
        try await TestSupport.eventually { mantri.hasEnded }
        #expect(gate.isHoldingACommand)

        gate.open()
        #expect(await closing.value)
        #expect(backend.sessions(of: .senapati).isEmpty)
        #expect(await log.tasksGivenOut.isEmpty)
        #expect(try nothingIsLeftOfAnyTaskFolder())
        // The order is still the court's to finish, and will be heard again.
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        #expect(try store.loadRecords().first?.order.status == .running)
        #expect(try store.waitingInbox().map(\.text) == ["Build it"])
    }

    @Test func aFolderThatCannotBeMadeIsToldToMantriAndNoTaskStarts() async throws {
        let (core, log) = try await fixture.readyCore(git: Git(searchPath: "/nowhere"))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, it cannot be built."))
        await core.send(.issueOrder(text: "Build it"))

        _ = try await log.order(.reported)
        let answer = try #require(backend.sessions(of: .mantri).first?.answer(to: "c1"))
        #expect(answer.isError)
        #expect(answer.text.contains("could not be given a folder to work in"))
        #expect(backend.sessions(of: .senapati).isEmpty)
    }

    // MARK: Bringing work in

    @Test func aTaskWhoseWorkIsSlowToBringInDoesNotHoldUpAnotherTaskOrSarathi() async throws {
        let (core, log) = try await fixture.readyCore(stallAfter: 2, git: gate.git)
        let atWork = try await twoAtWork(core, log)
        let (first, second) = (atWork[0], atWork[1])
        try fixture.write("one", to: "one.txt", in: try folder(of: first.task))

        // The first task hands its work back, and git is held up bringing it in.
        gate.shut()
        first.session.push(fixture.reports("Built one."))
        try await gate.holdsACommand()

        // The second task's session is heard all the while.
        second.session.push([.toolUsed(.orchestrator, tool: "Write", detail: "two.txt")])
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.delegationID == second.task.id, activity.kind == .tool {
                return true
            }
            return nil
        }
        // The court answers a client.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.runningOrderIDs.count == 1)
        // SARATHI's check runs: the second task goes quiet and is flagged.
        let flag = try await log.first { event -> StallFlag? in
            if case .stallsChanged(let flags) = event { return flags.first { $0.delegationID == second.task.id } }
            return nil
        }
        #expect(flag.persona == .senapati)
        // And a sign of life from it clears the flag.
        let seen = await log.events.count
        second.session.push([.heartbeat])
        try await TestSupport.eventually {
            await log.events.dropFirst(seen).contains {
                if case .stallsChanged(let flags) = $0 { return !flags.contains { $0.delegationID == second.task.id } }
                return false
            }
        }

        // None of that was the first task finishing: git is still held up.
        #expect(gate.isHoldingACommand)
        #expect(!(await isCompleted(first.task.id, log)))
        #expect(fixture.read("one.txt", in: workspace) == nil)

        gate.open()
        let done = try await log.delegation(.completed)
        #expect(done.id == first.task.id)
        #expect(done.outcome?.contains("is now in the King's working folder") == true)
        #expect(fixture.read("one.txt", in: workspace) == "one")
        await core.shutdown()
    }

    @Test func aTasksResultIsNotReportedBeforeItsWorkIsBroughtIn() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build it"))
        let task = try await log.delegation(.running, persona: .senapati)
        // Said to be at work in the same step as its session starts, which may still be under way.
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        try fixture.write("built", to: "app.txt", in: try folder(of: task))
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }

        gate.shut()
        try #require(backend.sessions(of: .senapati).first).push(fixture.reports("Built it."))
        try await gate.holdsACommand()
        // The session is gone and its work handed back, but MANTRI hears
        // nothing until git has finished: no second turn, no result on record.
        try await Task.sleep(for: .milliseconds(200))
        #expect(backend.sessions(of: .mantri).count == 1)
        let held = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(held.status == .running)
        #expect(held.result == nil)

        gate.open()
        _ = try await log.order(.reported)
        let heard = try #require(backend.sessions(of: .mantri).last?.request.message)
        #expect(heard.contains("Built it."))
        #expect(heard.contains("is now in the King's working folder"))
        #expect(fixture.read("app.txt", in: workspace) == "built")
    }

    @Test func anOrderStoppedWhileWorkIsBroughtInEndsOnlyOnceGitIsDoneAndTheWorkIsKept() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        let atWork = try await twoAtWork(core, log)
        let (first, second) = (atWork[0], atWork[1])
        try fixture.write("one", to: "one.txt", in: try folder(of: first.task))

        gate.shut()
        first.session.push(fixture.reports("Built one."))
        try await gate.holdsACommand()
        let order = try await log.order(.running)
        await core.send(.stopOrder(orderID: order.id))

        // The other task is stopped at once; the order waits for git.
        try await TestSupport.eventually { second.session.hasEnded }
        _ = try await log.delegation(.stopped)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])

        gate.open()
        let stopped = try await log.order(.stopped)
        #expect(stopped.id == order.id)
        // What git did is recorded as it happened, and nothing was torn.
        let record = try #require(try await log.snapshot(from: core).orders.first)
        let landed = try #require(record.delegations.first { $0.id == first.task.id })
        #expect(landed.status == .completed)
        #expect(landed.outcome?.contains("is now in the King's working folder") == true)
        #expect(fixture.read("one.txt", in: workspace) == "one")
        #expect(try Git().run(["status", "--porcelain"], in: workspace).isEmpty)
        // MANTRI is not woken for a stopped order.
        #expect(backend.sessions(of: .mantri).count == 1)

        // With its next turn MANTRI hears that only the other task was stopped, then where the work brought in went.
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        let told = backend.sessions(of: .mantri)[1].request.message
        let stopNote = try #require(told.range(of: "it is kept in their own copies: task \(second.task.id) (\"Two\")."))
        let handedBack = try #require(
            told.range(
                of: "- Task \(first.task.id) (\"One\") had handed its work back as the King stopped the order \"Build two things\", "
                    + "and that work was not stopped: The work is recorded as commit"))
        #expect(stopNote.lowerBound < handedBack.lowerBound)
        #expect(told.contains("is now in the King's working folder"))
        #expect(!told[..<handedBack.lowerBound].contains(first.task.id))
    }

    // MARK: Shutdown

    @Test func shutdownStopsTheSessionsAtOnceAndThenWaitsForGit() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        let atWork = try await twoAtWork(core, log)
        let (first, second) = (atWork[0], atWork[1])
        try fixture.write("one", to: "one.txt", in: try folder(of: first.task))

        gate.shut()
        first.session.push(fixture.reports("Built one."))
        try await gate.holdsACommand()

        let closing = Task { await core.shutdown() }
        // The session still at work is stopped while git is held up.
        try await TestSupport.eventually { second.session.hasEnded }
        #expect(gate.isHoldingACommand)
        #expect(!(await isCompleted(first.task.id, log)))

        gate.open()
        #expect(await closing.value)
        // The work that was being brought in is whole, and on record.
        #expect(fixture.read("one.txt", in: workspace) == "one")
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        let record = try #require(try store.loadRecords().first)
        #expect(record.order.status == .running)
        #expect(record.delegations.first { $0.id == first.task.id }?.status == .completed)
        #expect(record.delegations.first { $0.id == second.task.id }?.status == .running)
        #expect(try store.waitingInbox().count == 1)
    }

    @Test func shutdownGivesUpOnGitThatNeverFinishes() async throws {
        let (core, log) = try await fixture.readyCore(shutdownTimeout: 0.3, gitShutdownTimeout: 0.3, git: gate.git)
        let atWork = try await twoAtWork(core, log)
        try fixture.write("one", to: "one.txt", in: try folder(of: atWork[0].task))

        gate.shut()
        atWork[0].session.push(fixture.reports("Built one."))
        try await gate.holdsACommand()

        let started = Date()
        #expect(!(await core.shutdown()))
        #expect(Date().timeIntervalSince(started) >= 0.3)
        #expect(Date().timeIntervalSince(started) < 5)
        // The session at work was told to stop. Its end comes when it comes:
        // shutdown gives up on that after 0.3 seconds too, and a busy machine
        // can take longer than that to deliver it.
        #expect(atWork[1].session.stopCount == 1)
        try await TestSupport.eventually { atWork[1].session.hasEnded }
        // Let the held command go, so nothing is left running after the test.
        gate.open()
        try await TestSupport.eventually { await isCompleted(atWork[0].task.id, log) }
    }

    @Test func shutdownWaitsLongerForGitThanForSessions() async throws {
        let (core, log) = try await fixture.readyCore(shutdownTimeout: 0.2, gitShutdownTimeout: 10, git: gate.git)
        let atWork = try await twoAtWork(core, log)
        try fixture.write("one", to: "one.txt", in: try folder(of: atWork[0].task))

        gate.shut()
        atWork[0].session.push(fixture.reports("Built one."))
        try await gate.holdsACommand()

        let quitting = Task { await core.shutdown() }
        try await Task.sleep(for: .milliseconds(600))
        gate.open()
        #expect(await quitting.value)
        #expect(await isCompleted(atWork[0].task.id, log))
    }

    @Test func courtStatusShowsATaskWhoseWorkIsBeingBroughtIn() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "Build it"))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Build it"))
        let task = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        try fixture.write("one", to: "one.txt", in: try folder(of: task))

        gate.shut()
        try #require(backend.sessions(of: .senapati).first).push(fixture.reports("Built it."))
        try await gate.holdsACommand()

        let mantri = try #require(backend.sessions(of: .mantri).first)
        mantri.push([.toolCalled(callID: "cs", tool: .courtStatus, arguments: [:])])
        try await TestSupport.eventually { mantri.answer(to: "cs") != nil }
        let status = try #require(mantri.answer(to: "cs")?.text)
        #expect(status.contains("task \(task.id)") && status.contains("work being brought in"))
        gate.open()
        await core.shutdown()
    }
}

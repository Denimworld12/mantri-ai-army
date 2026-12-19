import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// An approved plan whose steps say what they wait for is given out a task
/// to a step. Each task starts by itself once the tasks it waits for are
/// merged; one whose task was dropped waits for the King's word.
@Suite(.removesItsFolders) struct PlanPartsTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
    }

    // MARK: How a plan splits

    @Test func aPlanSplitsOnlyWhenItsStepsSayWhatTheyWaitForAndTheKingsOwnAreNotGivenOut() {
        // Steps one after another, as the member gave them: carried out whole by the member.
        #expect(CourtCore.parts(of: [PlanStep(title: "Build"), PlanStep(title: "Upload")]) == nil)
        // One step left for a member once the King's own is taken out.
        #expect(CourtCore.parts(of: [PlanStep(title: "Build"), PlanStep(title: "Sign in", byKing: true, after: [1])]) == nil)
        let parts = CourtCore.parts(of: [
            PlanStep(title: "Build"),
            PlanStep(title: "Write the notes", after: []),
            PlanStep(title: "Sign in to the store", byKing: true, after: [1, 2]),
            // Said nothing, so it follows the King's step, and so waits for what that waits for.
            PlanStep(title: "Upload"),
            PlanStep(title: "Announce", after: [2]),
        ])
        #expect(
            parts == [
                .init(step: 0, waits: []), .init(step: 1, waits: []), .init(step: 3, waits: [0, 1]), .init(step: 4, waits: [1]),
            ])
    }

    @Test func whatAStepWaitsForSurvivesReopeningAndItsFolderIsWrittenWhenItStarts() throws {
        let url = try TestSupport.temporaryFolder().appendingPathComponent("court.sqlite")
        let start = Date(timeIntervalSince1970: 100)
        var part = Delegation(
            id: "d2", orderID: "o1", persona: .senapati, summary: "Write two", brief: "Do step 2.", status: .waiting,
            folder: "/work", startedAt: start, key: "WOR-2", partOf: "d0", waitsFor: ["d1"])
        do {
            let store = try CourtStore(url: url)
            try store.save(Order(id: "o1", text: "Go", workspacePath: "/work", status: .running, createdAt: start))
            try store.save(part)
        }
        let store = try CourtStore(url: url)
        #expect(try store.tasks(ofOrder: "o1").map(\.delegation) == [part])

        part.status = .running
        part.startedAt = start.addingTimeInterval(60)
        part.folder = "/copies/d2/work"
        part.branch = "mantri/task-d2"
        try store.save(part, worktreeRoot: "/copies/d2", startedFrom: "main")
        let record = try #require(try store.tasks(ofOrder: "o1").first)
        #expect(record.delegation == part)
        #expect(record.worktreeRoot == "/copies/d2" && record.startedFrom == "main")
        // Saving it again without them keeps them.
        part.status = .completed
        try store.save(part)
        #expect(try store.tasks(ofOrder: "o1").first?.worktreeRoot == "/copies/d2")
        #expect(try store.tasks(ofOrder: "o1").first?.delegation.branch == "mantri/task-d2")
    }

    // MARK: Fragments

    /// An order whose SENAPATI task proposes a plan of `steps` (the JSON text of the list).
    /// The proposer's session is left open for the test to play.
    private func proposing(_ steps: String, _ core: CourtCore, _ log: EventLog) async throws -> (FakeSession, CourtQuestion) {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Ship it"), saying: "My King, SENAPATI is at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-plan")])
        await core.send(.issueOrder(text: "Ship it"))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 && backend.sessions(of: .mantri).first?.hasEnded == true }
        let proposer = backend.sessions(of: .senapati)[0]
        proposer.push([.toolCalled(callID: "plan-1", tool: .propose, arguments: ["title": "Ship the release", "steps": steps])])
        let plan = try await log.first { event -> CourtQuestion? in
            if case .questionChanged(let question) = event, question.status == .open { return question }
            return nil
        }
        return (proposer, plan)
    }

    private static let chain =
        #"[{"title": "Write one", "after": []}, {"title": "Write two", "after": [1]}, {"title": "Write three", "after": [2]}]"#

    /// The parts of the plan, in its order, as each was first given out.
    private func parts(_ log: EventLog) async -> [Delegation] {
        await log.tasksGivenOut.filter { $0.partOf != nil }
    }

    private func latest(_ id: String, _ log: EventLog) async -> Delegation? {
        await log.events.reversed().lazy.compactMap { event -> Delegation? in
            if case .delegationChanged(let delegation) = event, delegation.id == id { return delegation }
            return nil
        }.first
    }

    /// The session of the part that is step `number`, once it has one.
    private func session(ofStep number: Int) -> FakeSession? {
        backend.sessions(of: .senapati).first { $0.request.message.contains("This task is step \(number):") }
    }

    /// Writes a file in the copy of the part that is step `number`, holding its name without
    /// the extension, and hands it back.
    private func finish(_ part: Delegation, step number: Int, writing name: String, _ log: EventLog) async throws {
        let running = try #require(await latest(part.id, log))
        try fixture.write((name as NSString).deletingPathExtension + "\n", to: name, in: URL(fileURLWithPath: try #require(running.folder)))
        let seen = await log.events.count
        try #require(session(ofStep: number)).push(fixture.reports("Done."))
        _ = try await log.first(after: seen) { event -> Bool? in
            if case .delegationChanged(let delegation) = event, delegation.id == part.id, delegation.status == .completed { return true }
            return nil
        }
    }

    // MARK: Splitting and starting

    @Test func approvedAChainsStepsBecomeTasksThatEachStartOnceTheOneBeforeIsMerged() async throws {
        let (core, log) = try await fixture.readyCore()
        let (proposer, plan) = try await proposing(Self.chain, core, log)
        for number in 1...3 { backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-\(number)")]) }
        // MANTRI hears the proposer and each step in turns of their own; only the last reports.
        for _ in 0..<3 { backend.script(.mantri, fixture.turn(saying: "My King, one more is done.")) }
        backend.script(.mantri, fixture.turn(saying: "My King, all three are done."))

        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .approve, note: nil))
        try await TestSupport.eventually { proposer.answer(to: "plan-1") != nil }
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        _ = try await log.settled(core)

        // One task a step, each waiting at first and recording what it waits for.
        let proposed = try #require(await log.tasksGivenOut.first)
        let given = await parts(log)
        #expect(given.map(\.summary) == ["Write one", "Write two", "Write three"])
        #expect(given.allSatisfy { $0.status == .waiting && $0.partOf == proposed.id && $0.persona == .senapati })
        #expect(given.map { $0.waitsFor ?? [] } == [[], [given[0].id], [given[1].id]])
        #expect(given.allSatisfy { $0.key != nil })
        // In a step's timeline its wait is time in line, and its start sets it to work.
        let waitLanes = await log.activity.filter { $0.text.hasPrefix("Given out with the plan.") }.map { [$0.delegationID, $0.lane?.rawValue] }
        #expect(waitLanes == [[given[1].id, "queued"], [given[2].id, "queued"]])
        // The member who proposed it is told to do none of it.
        let words = try #require(proposer.answer(to: "plan-1")?.text)
        #expect(words.contains("Do not carry out any step yourself"))
        #expect(words.contains("\(given[0].key!) (Write one), \(given[1].key!) (Write two), \(given[2].key!) (Write three)"))
        // Each step's brief is the work's brief, the whole plan, and its own step.
        let first = try #require(session(ofStep: 1))
        #expect(first.request.message.contains("Do it.\n\n---\n\nThe King approved the plan \"Ship the release\""))
        #expect(first.request.message.contains("1. Write one (this task)\n2. Write two (task \(given[1].key!))"))

        // Only the first is at work; the order goes on though the proposer hands back.
        #expect(session(ofStep: 2) == nil && session(ofStep: 3) == nil)
        let seen = await log.events.count
        proposer.push(fixture.reports("The plan was approved and given out."))
        _ = try await log.delegation(.completed, persona: .senapati, after: seen)
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 && backend.sessions(of: .mantri)[1].hasEnded }
        _ = try await log.settled(core)
        #expect(try await log.snapshot(from: core).orders.first?.order.status == .running)
        #expect(backend.sessions(of: .mantri)[1].request.message.contains("the court gave each step to a task of its own"))

        // Step 1 is merged, so step 2 starts, from the folder with step 1's work in it; step 3 still waits.
        try await finish(given[0], step: 1, writing: "one.txt", log)
        try await TestSupport.eventually { session(ofStep: 2) != nil }
        _ = try await log.settled(core)
        #expect(fixture.read("one.txt", in: workspace) == "one\n")
        #expect(await log.activity.first { $0.delegationID == given[1].id && $0.text.hasPrefix("Starting") }?.lane == .working)
        let second = try #require(await latest(given[1].id, log))
        #expect(second.status == .running)
        #expect(fixture.read("one.txt", in: URL(fileURLWithPath: try #require(second.folder))) == "one\n")
        #expect(session(ofStep: 3) == nil)
        #expect(await latest(given[2].id, log)?.status == .waiting)

        try await finish(given[1], step: 2, writing: "two.txt", log)
        try await TestSupport.eventually { session(ofStep: 3) != nil }
        _ = try await log.settled(core)
        let third = try #require(await latest(given[2].id, log))
        let copy = URL(fileURLWithPath: try #require(third.folder))
        #expect(fixture.read("one.txt", in: copy) == "one\n" && fixture.read("two.txt", in: copy) == "two\n")
        #expect(try await log.snapshot(from: core).orders.first?.order.status == .running)
        // They started in the plan's order, each after the one before it.
        let started = backend.sessions(of: .senapati).map(\.request.message).compactMap { message in
            (1...3).first { message.contains("This task is step \($0):") }
        }
        #expect(started == [1, 2, 3])
        // What it waited for stays on record once it has started.
        #expect(third.waitsFor == [given[1].id])

        try await finish(given[2], step: 3, writing: "three.txt", log)
        _ = try await log.order(.reported)
        #expect(fixture.read("three.txt", in: workspace) == "three\n")
        await core.shutdown()
    }

    @Test func aStepWhoseTaskIsDroppedAsksTheKingAndStartsOnlyAtTheKingsWord() async throws {
        let (core, log) = try await fixture.readyCore()
        let (proposer, plan) = try await proposing(Self.chain, core, log)
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-3")])
        for _ in 0..<4 { backend.script(.mantri, fixture.turn(saying: "My King, noted.")) }

        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .approve, note: nil))
        try await TestSupport.eventually { session(ofStep: 1) != nil }
        _ = try await log.settled(core)
        let given = await parts(log)
        proposer.push(fixture.reports("Given out."))

        // The King stops step 1: step 2 does not start, and says the choice is the King's. Step 3 waits on.
        await core.send(.stopTask(delegationID: given[0].id))
        try await TestSupport.eventually {
            await log.activity.contains { $0.delegationID == given[1].id && $0.text.contains("not merged") }
        }
        _ = try await log.settled(core)
        let asked = try #require(await log.activity.last { $0.delegationID == given[1].id })
        #expect(asked.text.hasPrefix("\(given[0].key!) (Write one), which it waits for, was not merged"))
        #expect(asked.text.contains("Start it anyway, from the folder as it is, or drop it too."))
        #expect(asked.lane == .waiting)
        #expect(await latest(given[1].id, log)?.status == .waiting)
        #expect(await log.activity.contains { $0.delegationID == given[2].id && $0.text.contains("not merged") } == false)
        #expect(try await log.snapshot(from: core).orders.first?.order.status == .running)

        // Dropped by the King, step 2 ends without starting, MANTRI hears so, and step 3 asks in turn.
        await core.send(.stopTask(delegationID: given[1].id))
        try await TestSupport.eventually { await latest(given[1].id, log)?.status == .stopped }
        #expect(await latest(given[1].id, log)?.result == CourtCore.droppedByKingReason)
        try await TestSupport.eventually {
            await log.activity.contains { $0.delegationID == given[2].id && $0.text.contains("not merged") }
        }
        try await TestSupport.eventually {
            backend.sessions(of: .mantri).contains { $0.request.message.contains(CourtCore.droppedByKingReason) }
        }
        #expect(session(ofStep: 2) == nil && session(ofStep: 3) == nil)

        // Started at the King's word, step 3 goes to work.
        await core.send(.startWaitingTask(delegationID: given[2].id))
        try await TestSupport.eventually { session(ofStep: 3) != nil }
        try await TestSupport.eventually { await latest(given[2].id, log)?.status == .running }
        #expect(await log.activity.contains { $0.delegationID == given[2].id && $0.text.hasPrefix("Starting at the King's word") })
        await core.shutdown()
    }

    @Test func inAFolderThatAsksBeforeMergingAStepWaitsForTheKingsMerge() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (proposer, plan) = try await proposing(#"[{"title": "Write one", "after": []}, {"title": "Write two", "after": [1]}]"#, core, log)
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-2")])
        for _ in 0..<3 { backend.script(.mantri, fixture.turn(saying: "My King, noted.")) }

        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .approve, note: nil))
        try await TestSupport.eventually { session(ofStep: 1) != nil }
        _ = try await log.settled(core)
        let given = await parts(log)
        proposer.push(fixture.reports("Given out."))

        // Handed back, step 1's work waits for the King: step 2 waits with it.
        try await finish(given[0], step: 1, writing: "one.txt", log)
        _ = try await log.settled(core)
        #expect(try await log.snapshot(from: core).waitingMerges.map(\.delegationID) == [given[0].id])
        // A step is said to start as it is started, before git makes its copy: so this is not a race.
        #expect(await log.activity.contains { $0.delegationID == given[1].id && $0.text.hasPrefix("Starting") } == false)
        #expect(session(ofStep: 2) == nil)
        #expect(await latest(given[1].id, log)?.status == .waiting)

        // Merged, step 2 starts from the folder with it.
        await core.send(.mergeWork(delegationID: given[0].id))
        try await TestSupport.eventually { session(ofStep: 2) != nil }
        _ = try await log.settled(core)
        let second = try #require(await latest(given[1].id, log))
        #expect(fixture.read("one.txt", in: URL(fileURLWithPath: try #require(second.folder))) == "one\n")
        await core.shutdown()
    }

    @Test func aStepWhoseTaskWasMergedWhileItsOrderWasSetAsideStartsWhenItIsTakenUp() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (proposer, plan) = try await proposing(#"[{"title": "Write one", "after": []}, {"title": "Write two", "after": [1]}]"#, core, log)
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-2")])
        for _ in 0..<3 { backend.script(.mantri, fixture.turn(saying: "My King, noted.")) }
        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .approve, note: nil))
        try await TestSupport.eventually { session(ofStep: 1) != nil }
        _ = try await log.settled(core)
        let given = await parts(log)
        proposer.push(fixture.reports("Given out."))
        try await finish(given[0], step: 1, writing: "one.txt", log)
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 3 && backend.sessions(of: .mantri).allSatisfy(\.hasEnded) }
        _ = try await log.settled(core)

        await core.send(.setOrderAside(orderID: given[0].orderID))
        _ = try await log.order(.setAside)
        await core.send(.mergeWork(delegationID: given[0].id))
        _ = try await log.settled(core)
        #expect(fixture.read("one.txt", in: workspace) == "one\n")
        #expect(session(ofStep: 2) == nil)

        await core.send(.takeUpOrder(orderID: given[0].orderID))
        try await TestSupport.eventually { session(ofStep: 2) != nil }
        await core.shutdown()
    }

    @Test func aStepWhoseTaskWasMergedBeforeTheAppClosedStartsWhenItReopens() async throws {
        let start = Date()
        let merged = Delivery(way: .merged, byKing: false, workspacePath: workspace.path, branch: "mantri/task-d1", commit: "abc1234", files: [], at: start)
        do {
            let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
            try store.save(Order(id: "o1", text: "Ship it", workspacePath: workspace.path, status: .running, createdAt: start))
            try store.save(
                Delegation(
                    id: "d0", orderID: "o1", persona: .senapati, summary: "Ship it", brief: "Do it.", status: .completed, result: "Given out.",
                    folder: workspace.path, startedAt: start, endedAt: start))
            try store.save(
                Delegation(
                    id: "d1", orderID: "o1", persona: .senapati, summary: "Write one", brief: "Step 1.", status: .completed, result: "Done.",
                    folder: workspace.path, startedAt: start, endedAt: start, delivery: merged, partOf: "d0", waitsFor: []))
            try store.save(
                Delegation(
                    id: "d2", orderID: "o1", persona: .senapati, summary: "Write two", brief: "This task is step 2: Write two.",
                    status: .waiting, folder: workspace.path, startedAt: start, partOf: "d0", waitsFor: ["d1"]))
        }
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-step-2")])
        let (core, log) = try await fixture.readyCore()
        try await TestSupport.eventually { session(ofStep: 2) != nil }
        try await TestSupport.eventually { await latest("d2", log)?.status == .running }
        // The order was not taken for one with nothing left to wait for.
        #expect(try await log.snapshot(from: core).orders.first?.order.status == .running)
        await core.shutdown()
    }

    @Test func theMemberIsToldWhatGivingStepsWhatTheyWaitForDoes() {
        #expect(CourtTool.propose.summary.contains("the court gives each step that is not the King's to a task of its own"))
    }

    @Test func aPlanOfStepsOneAfterAnotherIsStillCarriedOutByItsMember() async throws {
        let (core, log) = try await fixture.readyCore()
        let (proposer, plan) = try await proposing(#"["Write one", "Write two"]"#, core, log)
        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .approve, note: nil))
        try await TestSupport.eventually { proposer.answer(to: "plan-1") != nil }
        _ = try await log.settled(core)
        #expect(proposer.answer(to: "plan-1")?.text.contains("Carry it out now, step by step") == true)
        #expect(await parts(log).isEmpty)
        await core.shutdown()
    }
}

import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Interrupting a task's turn at the King's word: the work stops at once,
/// the task does not end, nothing it did is lost, and it carries on in the
/// same conversation at the King's word.
@Suite(.removesItsFolders) struct InterruptTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    /// An order whose one SENAPATI task is at work in session "s-1", has
    /// written half a file in its own copy, and MANTRI's turn is over.
    private func taskAtWork(_ core: CourtCore, _ log: EventLog) async throws -> Delegation {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1"), .toolUsed(.orchestrator, tool: "Write", detail: "app.py")])
        await core.send(.issueOrder(text: "Build it"))
        let task = try await log.delegation(.running, persona: .senapati)
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.text == "Write: app.py" { return true }
            return nil
        }
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
        try fixture.write("half", to: "app.py", in: URL(fileURLWithPath: try #require(task.folder)))
        return task
    }

    private func interrupted(_ log: EventLog, _ id: String) async throws -> Delegation {
        try await log.first { event -> Delegation? in
            if case .delegationChanged(let task) = event, task.id == id, task.interruptedAt != nil { return task }
            return nil
        }
    }

    private func personaLine(_ log: EventLog, _ persona: PersonaID, _ detail: String) async throws {
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == persona, state.detail == detail { return true }
            return nil
        }
    }

    @Test func theKingInterruptsATurnAtOnceAndTheTaskWaitsWithItsWorkKept() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)

        await core.send(.interruptTask(delegationID: task.id))
        let held = try await interrupted(log, task.id)
        // Its session is stopped at once, but the task is still at work, waiting for the King.
        #expect(held.status == .running)
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
        try await TestSupport.eventually { backend.sessions(of: .senapati)[0].hasEnded }
        try await personaLine(log, .senapati, "Interrupted: waits for your word")
        try await personaLine(log, .mantri, "Waiting for your word to SENAPATI")
        _ = try await log.settled(core)
        // Nothing was tried again, nobody else was woken, and nothing was brought in or thrown away.
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(backend.sessions(of: .mantri).count == 1)
        #expect(await log.activity.filter { $0.kind == .interrupted }.map(\.delegationID) == [task.id])
        #expect(!(await log.activity.contains { $0.kind == .refused }))
        #expect(fixture.read("app.py", in: URL(fileURLWithPath: try #require(task.folder))) == "half")
        #expect(fixture.read("app.py", in: fixture.workspace) == nil)
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.runningOrderIDs == [task.orderID])
        #expect(snapshot.orders.first?.delegations.first?.interruptedAt != nil)
        #expect(snapshot.orders.first?.delegations.first?.status == .running)
        // With its session gone, the member waits on the King, and so does MANTRI.
        let senapati = try #require(snapshot.personas.first { $0.persona == .senapati })
        #expect(senapati.status == .waiting)
        #expect(senapati.detail == "Interrupted: waits for your word")
        #expect(snapshot.personas.first { $0.persona == .mantri }?.detail == "Waiting for your word to SENAPATI")

        // The King's next words take it up again, in the same conversation and folder.
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built app.py as a list."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built as a list."))
        await core.send(.tellTask(delegationID: task.id, text: "  Make it a list instead.  "))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        let resumed = backend.sessions(of: .senapati)[1]
        #expect(resumed.request.resumeSessionID == "s-1")
        #expect(resumed.request.folder.path == task.folder)
        #expect(resumed.request.message.hasPrefix(CourtCore.interruptedMessage + "\n\n"))
        #expect(resumed.request.message.contains("after interrupting your work"))
        // Long work is announced first, so the King knows before it begins.
        #expect(resumed.request.message.contains("first say in one short sentence what you will do"))
        #expect(resumed.request.message.hasSuffix("\n\nMake it a list instead."))
        _ = try await log.order(.reported)

        // What it had written before the interruption was brought in with the rest.
        #expect(fixture.read("app.py", in: fixture.workspace) == "half")
        let record = try await log.record(of: task.orderID, from: core)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.interruptedAt == nil)
        #expect(record.activity.filter { $0.kind == .told }.map(\.text) == ["Make it a list instead."])
        // MANTRI hears what the King told it, as of any task told from its card.
        let heard = backend.sessions(of: .mantri).last?.request.message ?? ""
        #expect(heard.contains("the King told SENAPATI this from the task's card, straight into its session:\n- \"Make it a list instead.\""))
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.first?.interruptedAt == nil)
    }

    @Test func carryingOnTakesTheTaskUpWhereItStoppedWithNoNewWords() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await interrupted(log, task.id)
        try await TestSupport.eventually { backend.sessions(of: .senapati)[0].hasEnded }
        // Pressed twice: once is enough.
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await log.settled(core)
        #expect(await log.activity.filter { $0.kind == .interrupted }.count == 1)

        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.carryOnTask(delegationID: task.id))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        let resumed = backend.sessions(of: .senapati)[1]
        #expect(resumed.request.resumeSessionID == "s-1")
        #expect(resumed.request.message == CourtCore.carryOnMessage)
        _ = try await log.order(.reported)
        // Only the King's own words are told to MANTRI as the King's: carrying on says none.
        #expect(await log.activity.filter { $0.kind == .told }.isEmpty)
        // A task that is not interrupted is not started again by carrying on.
        await core.send(.carryOnTask(delegationID: task.id))
        _ = try await log.settled(core)
        #expect(backend.sessions(of: .senapati).count == 2)
    }

    @Test func wordsGivenWhileTheInterruptedSessionWindsDownWaitForItToEnd() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        // A session that takes its time to stop.
        backend.stopDelay = nil
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await interrupted(log, task.id)
        // Pressed again while it winds down: once is enough.
        await core.send(.interruptTask(delegationID: task.id))
        await core.send(.tellTask(delegationID: task.id, text: "Use a list."))
        _ = try await log.settled(core)
        // Nothing is sent into the session that is going, and no second one runs beside it.
        let first = backend.sessions(of: .senapati)[0]
        #expect(first.sent.isEmpty)
        #expect(backend.sessions(of: .senapati).count == 1)

        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        first.push([.ended(exitCode: 15, errorOutput: "")])
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        let resumed = backend.sessions(of: .senapati)[1]
        #expect(resumed.request.resumeSessionID == "s-1")
        #expect(resumed.request.message.hasSuffix("\n\nUse a list."))
        // On record as told once the session that is told them has started.
        try await TestSupport.eventually { await log.activity.contains { $0.kind == .told } }
        #expect(await log.activity.filter { $0.kind == .told }.map(\.text) == ["Use a list."])
        #expect(await log.activity.filter { $0.kind == .interrupted }.count == 1)
        #expect(first.stopCount == 1)
    }

    @Test func wordsGivenAsTheInterruptedSessionHandsItsWorkBackGoBackToTheKingUntold() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        backend.stopDelay = nil
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await interrupted(log, task.id)
        // The King's words while it winds down, and then its work is handed back after all.
        await core.send(.tellTask(delegationID: task.id, text: "Use a list."))
        _ = try await log.settled(core)
        let first = backend.sessions(of: .senapati)[0]
        first.push(fixture.reports("Built app.py."))
        _ = try await log.delegation(.completed, persona: .senapati)
        // Never given, so they come back to the King with why, and are not on record as told.
        let (text, reason) = try await log.first { event -> (String, String)? in
            if case .replyRefused(_, let id, let text, let reason) = event, id == task.id { return (text, reason) }
            return nil
        }
        #expect(text == "Use a list.")
        #expect(reason == "SENAPATI had already handed its work back, so your words were not given to it. Follow the order up instead.")
        _ = try await log.order(.reported)
        #expect(first.sent.isEmpty)
        #expect(backend.sessions(of: .senapati).count == 1)
        let record = try await log.record(of: task.orderID, from: core)
        #expect(record.activity.filter { $0.kind == .told }.isEmpty)
        #expect(record.activity.contains { $0.text == "The King's words after the interruption were not given: SENAPATI had already handed its work back." })
        // MANTRI is not told the King said something that never reached the member.
        let heard = backend.sessions(of: .mantri).last?.request.message ?? ""
        #expect(!heard.contains("the King told SENAPATI"))
    }

    @Test func aQuestionAskedAsTheInterruptedSessionWindsDownIsNotPutToTheKing() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        backend.stopDelay = nil
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await interrupted(log, task.id)
        let first = backend.sessions(of: .senapati)[0]
        first.push([
            .toolCalled(callID: "ask", tool: .ask, arguments: ["title": "Which file?", "questions": #"[{"question": "Which?", "options": ["A", "B"]}]"#])
        ])
        try await TestSupport.eventually { first.answer(to: "ask") != nil }
        #expect(first.answer(to: "ask")?.isError == true)
        #expect(first.answer(to: "ask")?.text.hasPrefix("The King has interrupted your work on this task, so this was not put to the King.") == true)
        _ = try await log.settled(core)
        #expect(await log.activity.filter { $0.kind == .asked }.isEmpty)
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.questions.isEmpty == true)

        // It waits for the King's word, as any interrupted task does, and the King's words take it up.
        first.push([.ended(exitCode: 15, errorOutput: "")])
        try await TestSupport.eventually { first.hasEnded }
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.tellTask(delegationID: task.id, text: "Use B."))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        #expect(backend.sessions(of: .senapati)[1].request.message.hasSuffix("\n\nUse B."))
        _ = try await log.settled(core)
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.first?.interruptedAt == nil)
    }

    @Test func answeringAQuestionLeftOnAnInterruptedTaskTakesItUpAsATaskAtWork() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            let task = try await taskAtWork(core, log)
            await core.send(.interruptTask(delegationID: task.id))
            _ = try await interrupted(log, task.id)
            try await TestSupport.eventually { backend.sessions(of: .senapati)[0].hasEnded }
            #expect(await core.shutdown())
            // A question on record for it, as one asked in the moment before the interruption took hold.
            let item = QuestionItem(prompt: "Which?", options: [QuestionOption(label: "A"), QuestionOption(label: "B")])
            try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).save(
                CourtQuestion(
                    id: "q1", orderID: task.orderID, delegationID: task.id, persona: .senapati, kind: .choice, title: "Which file?",
                    items: [item], askedAt: Date()))
        }
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        _ = try await log.settled(core)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.interruptedAt != nil)

        // Answered, it starts a session: the task is at work again, no longer interrupted.
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 1)], verdict: nil, note: nil))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        _ = try await log.first { event -> Bool? in
            if case .delegationChanged(let changed) = event, changed.id == task.id, changed.interruptedAt == nil { return true }
            return nil
        }
        _ = try await log.settled(core)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.first?.interruptedAt == nil)
        let stored = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).loadRecords().first?.delegations.first
        #expect(stored?.interruptedAt == nil)
        // So the King's next words go straight into that session.
        await core.send(.tellTask(delegationID: task.id, text: "Use B."))
        try await TestSupport.eventually { backend.sessions(of: .senapati)[1].sent.count == 1 }
        #expect(backend.sessions(of: .senapati)[1].sent.first?.hasSuffix("\n\nUse B.") == true)
        #expect(backend.sessions(of: .senapati).count == 2)
    }

    @Test func workHandedBackAsTheInterruptionArrivesIsBroughtInAndNotLost() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        backend.stopDelay = nil
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await interrupted(log, task.id)
        // It had handed its work back before the session stopped.
        backend.sessions(of: .senapati)[0].push(fixture.reports("Built app.py."))
        let done = try await log.delegation(.completed, persona: .senapati)
        #expect(done.result == "Built app.py.")
        #expect(done.interruptedAt == nil)
        _ = try await log.order(.reported)
        #expect(fixture.read("app.py", in: fixture.workspace) == "half")
        #expect(backend.sessions(of: .senapati).count == 1)
    }

    @Test func anInterruptedTaskStillWaitsForTheKingAfterARelaunch() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            let task = try await taskAtWork(core, log)
            await core.send(.interruptTask(delegationID: task.id))
            _ = try await interrupted(log, task.id)
            try await TestSupport.eventually { backend.sessions(of: .senapati)[0].hasEnded }
            #expect(await core.shutdown())
        }
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        _ = try await log.settled(core)
        // It is not taken up again on its own, and its order is not failed as one with nothing at work.
        #expect(backend.sessions(of: .senapati).count == 1)
        var snapshot = try await log.snapshot(from: core)
        let task = try #require(snapshot.orders.first?.delegations.first)
        #expect(snapshot.orders.first?.order.status == .running)
        #expect(task.status == .running)
        #expect(task.interruptedAt != nil)
        #expect(await log.activity.contains { $0.text.hasPrefix("The King had interrupted this task when the app closed.") && $0.lane == .waiting })

        // The King's word takes it up in the conversation it was in.
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.tellTask(delegationID: task.id, text: "Go on."))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        #expect(backend.sessions(of: .senapati)[1].request.resumeSessionID == "s-1")
        _ = try await log.order(.reported)
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.first?.status == .completed)
    }

    @Test func mantriCannotRestartAnInterruptedTaskButTheKingCanStopIt() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await interrupted(log, task.id)
        try await TestSupport.eventually { backend.sessions(of: .senapati)[0].hasEnded }

        // MANTRI hears of it as interrupted, and its instruction is refused: the King says when it goes on.
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Tell Senapati to use Python 3"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        let steering = backend.sessions(of: .mantri)[1]
        steering.push([.toolCalled(callID: "status", tool: .courtStatus, arguments: [:])])
        try await TestSupport.eventually { steering.answer(to: "status") != nil }
        #expect(steering.answer(to: "status")?.text.contains("task \(task.id): SENAPATI, \"Build it\", interrupted by the King") == true)
        steering.push([.toolCalled(callID: "steer", tool: .steer, arguments: ["task": task.id, "instruction": "Use Python 3."])])
        try await TestSupport.eventually { steering.answer(to: "steer") != nil }
        #expect(steering.answer(to: "steer")?.isError == true)
        #expect(steering.answer(to: "steer")?.text.hasPrefix("Task \(task.id) was interrupted by the King and waits for the King's word.") == true)
        #expect(backend.sessions(of: .senapati).count == 1)
        steering.push([.said(.orchestrator, text: "My King, it waits for you."), .turnResult(text: "", isError: false), fixture.ends])

        // Stopping it ends it, and MANTRI hears that it did not finish.
        backend.script(.mantri, fixture.turn(saying: "My King, the building was stopped."))
        await core.send(.stopTask(delegationID: task.id))
        let stopped = try await log.delegation(.stopped, persona: .senapati)
        #expect(stopped.interruptedAt == nil)
        #expect(stopped.result == CourtCore.stoppedByKingReason)
        // Unfinished work in its copy is kept, as for any task stopped before it finished.
        #expect(stopped.outcome?.hasPrefix("Whatever was written is kept in") == true)
    }

    @Test func aTaskWaitingOnTheKingsAnswerIsNotInterrupted() async throws {
        let (core, log) = try await fixture.readyCore()
        let task = try await taskAtWork(core, log)
        backend.sessions(of: .senapati)[0].push([
            .toolCalled(callID: "ask", tool: .ask, arguments: ["title": "Which file?", "questions": #"[{"question": "Which?", "options": ["A", "B"]}]"#])
        ])
        _ = try await log.first { event -> Bool? in
            if case .questionChanged(let question) = event, question.status == .open { return true }
            return nil
        }
        await core.send(.interruptTask(delegationID: task.id))
        let said = try await log.first { event -> String? in
            if case .notice(let text) = event, text.contains("is waiting for your answer") { return text }
            return nil
        }
        #expect(said.hasPrefix("SENAPATI is waiting for your answer to \"Which file?\""))
        #expect(backend.sessions(of: .senapati)[0].stopCount == 0)
        await core.send(.interruptTask(delegationID: "nobody"))
        _ = try await log.first { event -> Bool? in
            if case .notice(let text) = event, text == "This task is no longer at work, so there is nothing to interrupt." { return true }
            return nil
        }
    }

    @Test func aBriefThatStandsInForALostConversationSaysTheKingInterruptedTheWork() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let task = Delegation(id: "t1", orderID: "a", persona: .senapati, summary: "Build it", brief: "Do it.", status: .running, startedAt: start)
        let lines = [
            Activity(id: "1", orderID: "a", persona: .senapati, delegationID: "t1", kind: .interrupted, text: "The King interrupted the work.", at: start),
            Activity(id: "2", orderID: "a", persona: .senapati, delegationID: "t1", kind: .told, text: "Only the docs.", at: start),
        ]
        let name: (PersonaID) -> String = { $0.rawValue.uppercased() }
        let forTask = HandoffBrief.forTask(task, activity: lines, reason: "it was lost", name: name)
        #expect(forTask.contains("The King interrupted your work here, then let it go on."))
        var record = OrderRecord(order: Order(id: "a", text: "Build", workspacePath: "/w", status: .running, createdAt: start), delegations: [task])
        record.activity = lines
        let forMantri = HandoffBrief.forMantri(current: record, earlier: [], reason: "it was lost", name: name)
        #expect(forMantri.contains("The King interrupted task t1 while it worked"))
    }
}

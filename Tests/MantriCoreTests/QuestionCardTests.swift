import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What a court member puts to the King in the middle of a task: a question
/// with options (`ask`) or a plan (`propose`). Its session waits on the
/// answer while the rest of the court works on, and the answer goes back
/// into that one session.
@Suite(.removesItsFolders) struct QuestionCardTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    // MARK: Fragments

    /// The questions of an `ask`, as the bridges hand them over: the JSON text of the list.
    private static let packageQuestions = """
        [{"question": "Which package manager?", "options": [
            {"label": "npm", "detail": "What the folder uses now", "default": true},
            {"label": "pnpm", "detail": "Faster, stricter", "recommended": true},
            {"label": "yarn"}],
          "tradeoff": {"columns": ["Option", "Speed"], "rows": [["npm", "slow"], ["pnpm", "fast"], ["yarn", "fast"]]}},
         {"question": "Keep the lock file?", "options": ["Yes", "No"]}]
        """

    private func asks(_ callID: String, _ title: String, questions: String = packageQuestions) -> SessionEvent {
        .toolCalled(callID: callID, tool: .ask, arguments: ["title": title, "context": "The brief does not say.", "questions": questions])
    }

    private func proposes(_ callID: String, _ title: String) -> SessionEvent {
        .toolCalled(
            callID: callID, tool: .propose,
            arguments: ["title": title, "summary": "Rename the module.", "steps": #"[{"title": "Rename", "detail": "git mv"}, "Fix the imports"]"#])
    }

    private func questions(_ log: EventLog, _ status: QuestionStatus? = nil) async -> [CourtQuestion] {
        await log.events.compactMap {
            if case .questionChanged(let question) = $0, status == nil || question.status == status { return question }
            return nil
        }
    }

    private func question(_ log: EventLog, _ status: QuestionStatus, persona: PersonaID? = nil) async throws -> CourtQuestion {
        try await log.first { event -> CourtQuestion? in
            if case .questionChanged(let question) = event, question.status == status, persona == nil || question.persona == persona {
                return question
            }
            return nil
        }
    }

    private func refusals(_ log: EventLog) async -> [String] {
        await log.events.compactMap {
            if case .answerRefused(_, let reason) = $0 { return reason }
            return nil
        }
    }

    /// An order with ACHARYA and SENAPATI at work, their sessions left open for the test to play.
    private func twoAtWork(_ core: CourtCore, _ log: EventLog) async throws -> (acharya: FakeSession, senapati: FakeSession) {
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
        return (try #require(backend.sessions(of: .acharya).first), try #require(backend.sessions(of: .senapati).first))
    }

    // MARK: The folder's decision mode

    /// Every part has a recommended or default option.
    private static let answerableQuestions = """
        [{"question": "Which package manager?", "options": [
            {"label": "npm", "default": true}, {"label": "pnpm", "recommended": true}]},
         {"question": "Keep the lock file?", "options": [{"label": "Yes", "default": true}, "No"]}]
        """

    /// In a folder that takes the recommended answer, a question whose every part has one is answered at
    /// once, by the court and not the King, and nothing is posted; one with a part that has neither waits.
    /// A plan waits in every mode.
    @Test func aFolderThatTakesTheRecommendedAnswerAnswersAtOnce() async throws {
        let (core, log) = try await fixture.readyCore()
        await core.send(.setDecisionMode(mode: .takeRecommended))
        _ = try await log.first { event -> Bool? in
            if case .standingChanged(let standing) = event, standing.decisionMode == .takeRecommended { return true }
            return nil
        }
        let (_, senapati) = try await twoAtWork(core, log)
        senapati.push([asks("ask-1", "How to install", questions: Self.answerableQuestions)])
        let answered = try await question(log, .answered)
        // It was never shown as waiting on the King.
        #expect(await questions(log, .open).isEmpty)
        #expect(answered.answer?.choices == [QuestionChoice(option: 1), QuestionChoice(option: 0)])
        #expect(answered.answer?.byItself == true)
        // The answer reaches the session just after the card says it was given.
        try await TestSupport.eventually { senapati.answer(to: "ask-1") != nil }
        let words = try #require(senapati.answer(to: "ask-1"))
        #expect(!words.isError)
        #expect(words.text.hasPrefix("\"How to install\" was not put to the King: in this folder the King takes the answer you recommended"))
        #expect(words.text.contains("1. Which package manager?\nThe court took: pnpm (the option you recommended)"))
        #expect(words.text.contains("2. Keep the lock file?\nThe court took: Yes (your default)"))
        #expect(words.text.hasSuffix("Carry on with the work with these answers."))
        #expect(!words.text.contains("The King chose") && !words.text.contains("as the King has chosen"))
        try await TestSupport.eventually {
            await log.activity.contains { $0.text == "Took the recommended answer by itself: “pnpm”, “Yes”" }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!fixture.notifier.posted.contains { $0.title == "SENAPATI asks you" })

        // "Keep the lock file?" has neither in the usual questions: it waits on the King.
        senapati.push([asks("ask-2", "How to install, again")])
        let open = try await question(log, .open)
        #expect(open.title == "How to install, again")
        #expect(senapati.answer(to: "ask-2") == nil)
        await core.send(.answerQuestion(questionID: open.id, choices: [QuestionChoice(option: 0), QuestionChoice(option: 1)], verdict: nil, note: nil))
        try await TestSupport.eventually { senapati.answer(to: "ask-2") != nil }
        #expect(senapati.answer(to: "ask-2")?.text.hasPrefix("The King has answered") == true)

        senapati.push([proposes("plan-1", "Rename it")])
        let plan = try await log.first { event -> CourtQuestion? in
            if case .questionChanged(let q) = event, q.kind == .plan, q.status == .open { return q }
            return nil
        }
        #expect(plan.title == "Rename it")
        #expect(senapati.answer(to: "plan-1") == nil)
        await core.shutdown()
    }

    /// In a folder that leaves questions to the member, it is told at once to choose and say what it chose;
    /// no card is raised. A plan still waits. Each folder keeps its own mode.
    @Test func aFolderThatLeavesQuestionsToTheMemberTellsItToChoose() async throws {
        let (core, log) = try await fixture.readyCore()
        #expect(try await log.snapshot(from: core).standing?.decisionMode == .bringToKing)
        await core.send(.setDecisionMode(mode: .leaveToMember))
        _ = try await log.first { event -> Bool? in
            if case .standingChanged(let standing) = event, standing.decisionMode == .leaveToMember { return true }
            return nil
        }
        let (_, senapati) = try await twoAtWork(core, log)
        senapati.push([asks("ask-1", "How to install")])
        try await TestSupport.eventually { senapati.answer(to: "ask-1") != nil }
        let words = try #require(senapati.answer(to: "ask-1"))
        #expect(!words.isError)
        #expect(words.text.hasPrefix("The King leaves questions like \"How to install\" to you in this folder"))
        #expect(words.text.contains("say in your report what you chose and why"))
        #expect(await questions(log).isEmpty)
        try await TestSupport.eventually {
            await log.activity.contains {
                $0.text == "Asked \"How to install\", and decided it without you: this folder lets the court decide its own questions."
            }
        }

        senapati.push([proposes("plan-1", "Rename it")])
        let plan = try await question(log, .open)
        #expect(plan.kind == .plan)
        #expect(await core.decisionMode(in: fixture.workspace.path) == .leaveToMember)
        #expect(await core.decisionMode(in: fixture.records.path) == .bringToKing)
        await core.shutdown()
    }

    // MARK: Asking and answering

    @Test func aMemberAsksAndWaitsWhileTheRestWorkAndTheAnswerGoesBackIntoItsSession() async throws {
        let (core, log) = try await fixture.readyCore()
        let (acharya, senapati) = try await twoAtWork(core, log)
        backend.script(.mantri, fixture.turn(saying: "My King, the plan is in."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built with pnpm."))

        senapati.push([.toolUsed(.orchestrator, tool: "mcp__court__ask", detail: ""), asks("ask-1", "How to install")])
        let asked = try await question(log, .open)
        #expect(asked.persona == .senapati)
        #expect(asked.kind == .choice)
        #expect(asked.title == "How to install")
        #expect(asked.context == "The brief does not say.")
        #expect(asked.items.map(\.prompt) == ["Which package manager?", "Keep the lock file?"])
        #expect(asked.items[0].options.map(\.label) == ["npm", "pnpm", "yarn"])
        #expect(asked.items[0].defaultIndex == 0)
        #expect(asked.items[0].options[1].isRecommended)
        #expect(asked.items[0].tradeoff == Tradeoff(columns: ["Option", "Speed"], rows: [["npm", "slow"], ["pnpm", "fast"], ["yarn", "fast"]]))
        #expect(asked.items[1].options.map(\.label) == ["Yes", "No"])
        // The call is held: SENAPATI's session waits on the King.
        try await Task.sleep(for: .milliseconds(100))
        #expect(senapati.answer(to: "ask-1") == nil)
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.questions.map(\.id) == [asked.id])
        #expect(snapshot.personas.first { $0.persona == .senapati }?.detail == "Awaits your word: How to install")
        try await TestSupport.eventually {
            fixture.notifier.posted.contains(
                .init(
                    title: "Decision needed · \(fixture.workspace.lastPathComponent)",
                    body: "SENAPATI asks “How to install”: 2 questions to answer on its card."))
        }

        // The rest of the court goes on: ACHARYA hands back meanwhile, and MANTRI hears it.
        acharya.push(fixture.reports("The plan."))
        _ = try await log.delegation(.completed, persona: .acharya)
        #expect(senapati.answer(to: "ask-1") == nil)

        await core.send(
            .answerQuestion(questionID: asked.id, choices: [QuestionChoice(option: 1), QuestionChoice(other: "Only if it is small")], verdict: nil, note: "Thanks."))
        let answered = try await question(log, .answered)
        #expect(answered.id == asked.id)
        #expect(answered.answer?.choices == [QuestionChoice(option: 1), QuestionChoice(other: "Only if it is small")])
        // The answer reaches the session just after the card says it was given.
        try await TestSupport.eventually { senapati.answer(to: "ask-1") != nil }
        let words = try #require(senapati.answer(to: "ask-1"))
        #expect(!words.isError)
        #expect(words.text.hasPrefix("The King has answered \"How to install\"."))
        #expect(words.text.contains("1. Which package manager?\nThe King chose: pnpm (the option you recommended)"))
        #expect(words.text.contains("2. Keep the lock file?\nThe King answered in their own words: Only if it is small"))
        #expect(words.text.contains("The King adds: Thanks."))
        // Nothing else was sent or started for it.
        #expect(senapati.sent.isEmpty)
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(acharya.answer(to: "ask-1") == nil)

        senapati.push(fixture.reports("Built with pnpm."))
        _ = try await log.order(.reported)
        let heard = backend.sessions(of: .mantri).last?.request.message ?? ""
        #expect(heard.contains("While it worked, SENAPATI put this to the King on the task's card:\n- asked \"How to install\": Picked “pnpm”, “Only if it is small” (your own words). Thanks."))

        // All of it is on record.
        snapshot = try await log.snapshot(from: core)
        let record = try await log.record(of: try #require(snapshot.orders.first).id, from: core)
        #expect(record.questions.map(\.status) == [.answered])
        #expect(record.activity.filter { $0.kind == .asked }.map(\.text) == ["How to install"])
        #expect(record.activity.filter { $0.kind == .answered }.map(\.text) == ["Picked “pnpm”, “Only if it is small” (your own words). Thanks."])
        #expect(await refusals(log).isEmpty)
        await core.shutdown()
    }

    @Test func twoTasksAskAtOnceAndEachAnswerReachesOnlyItsOwnSession() async throws {
        let (core, log) = try await fixture.readyCore()
        let (acharya, senapati) = try await twoAtWork(core, log)
        acharya.push([asks("a-ask", "Which sources", questions: #"[{"question": "Read the wiki too?", "options": ["Yes", "No"]}]"#)])
        // The two sessions run side by side, so which question is recorded first is a race:
        // ACHARYA's is on record before SENAPATI asks, and both are then open at once.
        let reading = try await question(log, .open, persona: .acharya)
        senapati.push([proposes("s-plan", "Rename the module")])
        let renaming = try await question(log, .open, persona: .senapati)
        #expect(renaming.kind == .plan)
        #expect(renaming.steps == [PlanStep(title: "Rename", detail: "git mv"), PlanStep(title: "Fix the imports")])
        #expect(renaming.context == "Rename the module.")
        let status = try await log.snapshot(from: core).orders.first?.questions.map(\.id)
        #expect(status == [reading.id, renaming.id])

        // The second is answered first, and only its session hears.
        await core.send(.answerQuestion(questionID: renaming.id, choices: [], verdict: .approve, note: nil))
        try await TestSupport.eventually { senapati.answer(to: "s-plan") != nil }
        #expect(senapati.answer(to: "s-plan")?.text.hasPrefix("The King approved your plan \"Rename the module\".") == true)
        #expect(acharya.answer(to: "a-ask") == nil)
        #expect(await questions(log, .open).map(\.id).contains(reading.id))

        await core.send(.answerQuestion(questionID: reading.id, choices: [QuestionChoice(option: 1)], verdict: nil, note: nil))
        try await TestSupport.eventually { acharya.answer(to: "a-ask") != nil }
        #expect(acharya.answer(to: "a-ask")?.text.contains("The King chose: No") == true)
        #expect(senapati.sent.isEmpty && acharya.sent.isEmpty)
        #expect(await refusals(log).isEmpty)

        // An answer is taken once.
        await core.send(.answerQuestion(questionID: reading.id, choices: [QuestionChoice(option: 0)], verdict: nil, note: nil))
        try await TestSupport.eventually { await refusals(log).count == 1 }
        #expect(await refusals(log).first?.hasPrefix("This question is no longer open") == true)
        await core.shutdown()
    }

    @Test func aPlanIsSentBackOnlyWithWordsAndLetGoWithAWayToHandBack() async throws {
        let (core, log) = try await fixture.readyCore()
        let (_, senapati) = try await twoAtWork(core, log)
        senapati.push([proposes("plan-1", "Rename the module")])
        let plan = try await question(log, .open)

        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: nil, note: nil))
        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .critique, note: "   "))
        try await TestSupport.eventually { await refusals(log).count == 2 }
        #expect(await refusals(log) == ["Approve the plan, send it back or let it go.", "Say what to change in the plan, then send it back."])
        #expect(senapati.answer(to: "plan-1") == nil)

        await core.send(.answerQuestion(questionID: plan.id, choices: [], verdict: .critique, note: "Keep the old name as an alias."))
        try await TestSupport.eventually { senapati.answer(to: "plan-1") != nil }
        let critique = try #require(senapati.answer(to: "plan-1")?.text)
        #expect(critique.contains("The King's reasons:\n\nKeep the old name as an alias."))
        #expect(critique.contains("Propose it again with the propose tool"))

        // It proposes again, and this time the King abandons it.
        senapati.push([proposes("plan-2", "Rename the module, with an alias")])
        let again = try await log.first { event -> CourtQuestion? in
            if case .questionChanged(let question) = event, question.status == .open, question.id != plan.id { return question }
            return nil
        }
        await core.send(.answerQuestion(questionID: again.id, choices: [], verdict: .abandon, note: nil))
        try await TestSupport.eventually { senapati.answer(to: "plan-2") != nil }
        #expect(senapati.answer(to: "plan-2")?.text.contains("Do not carry it out.") == true)
        #expect(senapati.answer(to: "plan-2")?.text.contains("hand back with the report tool") == true)
        // The thread keeps each answer in the court's words.
        let snapshot = try await log.snapshot(from: core)
        let record = try await log.record(of: try #require(snapshot.orders.first).id, from: core)
        #expect(record.activity.filter { $0.kind == .answered }.map(\.text) == ["Sent the plan back: Keep the old name as an alias.", "Let the plan go"])
        await core.shutdown()
    }

    @Test func whatCannotBePutToTheKingIsRefusedToTheMember() async throws {
        let (core, log) = try await fixture.readyCore()
        let (acharya, senapati) = try await twoAtWork(core, log)

        senapati.push([asks("bad-1", "One way", questions: #"[{"question": "Which?", "options": ["Only this"]}]"#)])
        try await TestSupport.eventually { senapati.answer(to: "bad-1") != nil }
        #expect(senapati.answer(to: "bad-1")?.isError == true)
        #expect(senapati.answer(to: "bad-1")?.text == "Question 1 needs at least two options, each with a \"label\".")
        senapati.push([.toolCalled(callID: "bad-2", tool: .ask, arguments: ["title": " ", "questions": Self.packageQuestions])])
        try await TestSupport.eventually { senapati.answer(to: "bad-2") != nil }
        #expect(senapati.answer(to: "bad-2")?.text == "The title is empty. Name the decision in a few words.")
        #expect(await questions(log).isEmpty)

        // One question at a time for a task: the second, while the first is waited on, is refused.
        senapati.push([asks("ask-1", "How to install")])
        let first = try await question(log, .open)
        senapati.push([asks("ask-2", "And how to test")])
        try await TestSupport.eventually { senapati.answer(to: "ask-2") != nil }
        #expect(senapati.answer(to: "ask-2")?.isError == true)
        #expect(senapati.answer(to: "ask-2")?.text.hasPrefix("Your question \"How to install\" is still with the King.") == true)
        #expect(senapati.answer(to: "ask-1") == nil)

        // An answer that does not fit is refused, and the question stays open.
        await core.send(.answerQuestion(questionID: first.id, choices: [QuestionChoice(option: 0)], verdict: nil, note: nil))
        await core.send(.answerQuestion(questionID: first.id, choices: [QuestionChoice(option: 9), QuestionChoice()], verdict: nil, note: nil))
        await core.send(.answerQuestion(questionID: "no-such", choices: [], verdict: nil, note: nil))
        try await TestSupport.eventually { await refusals(log).count == 3 }
        #expect(
            await refusals(log) == [
                "Answer every question on the card: 2 questions asked, 1 answered.",
                "Question 1 has no answer. Choose one of its options, or write your own.",
                "This question is no longer open: its task has ended, or it was answered already.",
            ])
        #expect(senapati.answer(to: "ask-1") == nil)
        #expect(acharya.answer(to: "ask-1") == nil)
        await core.shutdown()
    }

    @Test func mantriHasNoUseForThem() async throws {
        let (core, _) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn([asks("m-ask", "Anything"), proposes("m-plan", "Anything")], saying: "My King."))
        await core.send(.issueOrder(text: "Ask me"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).last?.answer(to: "m-plan") != nil }
        for call in ["m-ask", "m-plan"] {
            #expect(backend.sessions(of: .mantri).last?.answer(to: call)?.text == "That tool is for the members of the court, not for MANTRI.")
        }
        await core.shutdown()
    }

    @Test func aTaskThatEndsWithdrawsItsQuestion() async throws {
        let (core, log) = try await fixture.readyCore()
        let (_, senapati) = try await twoAtWork(core, log)
        senapati.push([asks("ask-1", "How to install")])
        let asked = try await question(log, .open)
        await core.send(.stopTask(delegationID: asked.delegationID))
        let withdrawn = try await question(log, .withdrawn)
        #expect(withdrawn.id == asked.id)
        #expect(withdrawn.withdrawnBecause == "The task was stopped before the King answered.")
        await core.send(.answerQuestion(questionID: asked.id, choices: [QuestionChoice(option: 0), QuestionChoice(option: 0)], verdict: nil, note: nil))
        try await TestSupport.eventually { await refusals(log).count == 1 }
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.questions.map(\.status) == [.withdrawn])
        await core.shutdown()
    }

    // MARK: SARATHI

    @Test func sarathiDoesNotFlagATaskThatWaitsOnTheKingAndCountsAgainFromTheAnswer() async throws {
        let clock = StillClock()
        let (core, log) = try await fixture.readyCore(stallAfter: 0.2, awake: { clock.read() })
        let (acharya, senapati) = try await twoAtWork(core, log)
        senapati.push([asks("ask-1", "How to install")])
        let asked = try await question(log, .open)
        try await TestSupport.eventually {
            try await log.snapshot(from: core).personas.first { $0.persona == .senapati }?.detail.hasPrefix("Awaits your word") == true
        }

        // Both are silent. Only the one that is not waiting on the King is flagged.
        clock.advance(by: 1)
        let flags = try await log.first { event -> [StallFlag]? in
            if case .stallsChanged(let flags) = event, !flags.isEmpty { return flags }
            return nil
        }
        #expect(flags.map(\.persona) == [.acharya])
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await log.snapshot(from: core).stalls.map(\.persona) == [.acharya])
        acharya.push([.heartbeat])

        // Answered, it is watched again from then.
        clock.advance(by: 100)
        try await Task.sleep(for: .milliseconds(100))
        await core.send(.answerQuestion(questionID: asked.id, choices: [QuestionChoice(option: 0), QuestionChoice(option: 0)], verdict: nil, note: nil))
        try await TestSupport.eventually { senapati.answer(to: "ask-1") != nil }
        clock.advance(by: 1)
        _ = try await log.first { event -> Bool? in
            if case .stallsChanged(let flags) = event, flags.contains(where: { $0.persona == .senapati }) { return true }
            return nil
        }
        await core.shutdown()
    }

    /// Copilot names the court's tool `court-ask`, and may report it after
    /// the call itself: that report is not the session moving on.
    @Test func aCopilotAskReportedAfterTheCallIsNotTakenAsMovingOn() async throws {
        backend.copilotToolNames = true
        let clock = StillClock()
        let (core, log) = try await fixture.readyCore(stallAfter: 0.2, awake: { clock.read() })
        let (acharya, senapati) = try await twoAtWork(core, log)
        senapati.push([asks("ask-1", "How to install"), .toolUsed(.orchestrator, tool: "court-ask", detail: "")])
        let asked = try await question(log, .open)
        try await TestSupport.eventually {
            try await log.snapshot(from: core).personas.first { $0.persona == .senapati }?.detail.hasPrefix("Awaits your word") == true
        }
        try await Task.sleep(for: .milliseconds(100))

        // Still waiting on the King, so only the other silent task is flagged.
        clock.advance(by: 1)
        let flags = try await log.first { event -> [StallFlag]? in
            if case .stallsChanged(let flags) = event, !flags.isEmpty { return flags }
            return nil
        }
        #expect(flags.map(\.persona) == [.acharya])
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await log.snapshot(from: core).stalls.map(\.persona) == [.acharya])
        acharya.push([.heartbeat])

        // The answer goes back once, as the call's result, and not again as a message.
        await core.send(.answerQuestion(questionID: asked.id, choices: [QuestionChoice(option: 0), QuestionChoice(option: 0)], verdict: nil, note: nil))
        try await TestSupport.eventually { senapati.answer(to: "ask-1") != nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(senapati.sent.isEmpty)
        await core.shutdown()
    }

    // MARK: Across a relaunch

    @Test func anOpenQuestionSurvivesARelaunchAndItsAnswerTakesTheTaskUpAgain() async throws {
        var asked: CourtQuestion
        var folder = URL(fileURLWithPath: "/")
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
            backend.script(.senapati, [fixture.starts(.senapati, session: "senapati-1"), asks("ask-1", "How to install")])
            await core.send(.issueOrder(text: "Build it"))
            asked = try await question(log, .open)
            folder = backend.sessions(of: .senapati)[0].request.folder
            #expect(await core.shutdown())
            #expect(backend.sessions(of: .senapati)[0].hasEnded)
        }

        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        // Still open, on record, and nothing is started until it is answered.
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.questions == [asked])
        #expect(snapshot.orders.first?.delegations.first?.status == .running)
        #expect(snapshot.runningOrderIDs == [asked.orderID])
        try await TestSupport.eventually {
            await log.activity.contains {
                $0.text.hasPrefix("The task was waiting for the King's answer to \"How to install\" when the app closed.") && $0.lane == .waiting
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(backend.sessions(of: .senapati).count == 1)
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.personas.first { $0.persona == .senapati }?.status == .waiting)
        #expect(snapshot.personas.first { $0.persona == .senapati }?.detail == "Awaits your word: How to install")

        // MANTRI can tell it is waiting, and cannot steer a task with no session.
        backend.script(
            .mantri,
            [
                fixture.mantriStarts, .toolCalled(callID: "status", tool: .courtStatus, arguments: [:]),
                .toolCalled(callID: "steer", tool: .steer, arguments: ["task_id": asked.delegationID, "instruction": "Hurry"]),
            ])
        await core.send(.issueOrder(text: "How goes it?"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).last?.answer(to: "steer") != nil }
        let mantri = try #require(backend.sessions(of: .mantri).last)
        #expect(mantri.answer(to: "status")?.text.contains("waiting for the King's answer to \"How to install\"") == true)
        #expect(mantri.answer(to: "steer")?.isError == true)

        backend.script(.senapati, fixture.work(.senapati, session: "senapati-1", reporting: "Built with npm."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.answerQuestion(questionID: asked.id, choices: [QuestionChoice(option: 0), QuestionChoice(option: 1)], verdict: nil, note: nil))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        let resumed = backend.sessions(of: .senapati)[1]
        #expect(resumed.request.resumeSessionID == "senapati-1")
        #expect(resumed.request.folder == folder)
        #expect(resumed.request.message.hasPrefix(CourtCore.answeredAfterReopeningMessage + "\n\nThe King has answered \"How to install\"."))
        #expect(resumed.request.message.contains("The King chose: npm (your default)"))
        _ = try await log.delegation(.completed)
        let record = try await log.record(of: asked.orderID, from: core)
        #expect(record.questions.map(\.status) == [.answered])
        await core.shutdown()
    }

    // MARK: Reading what is asked

    @Test func argumentsAreHandedOverAsTextAndListsAsJSON() throws {
        let arguments = CourtTool.arguments([
            "title": "T", "flag": true, "count": 3,
            "questions": [["question": "Q", "options": [["label": "A", "recommended": true], "B"]]],
        ])
        #expect(arguments["title"] == "T")
        #expect(arguments["flag"] == "true")
        #expect(arguments["count"] == "3")
        let read = try KingsQuestion.read(.ask, arguments).get()
        #expect(read.items == [QuestionItem(prompt: "Q", options: [QuestionOption(label: "A", isRecommended: true), QuestionOption(label: "B")])])
    }

    @Test func onlyTheFirstRecommendedAndDefaultOptionCount() throws {
        let read = try KingsQuestion.read(
            .ask,
            [
                "title": "T",
                "questions": #"[{"question": "Q", "options": [{"label": "A", "default": true}, {"label": "B", "default": "true", "recommended": true}, {"label": "C", "recommended": true}]}]"#,
            ]
        ).get()
        #expect(read.items[0].options.map(\.isDefault) == [true, false, false])
        #expect(read.items[0].options.map(\.isRecommended) == [false, true, false])
    }

    @Test(arguments: [
        (CourtTool.ask, [String: String](), "The title is empty. Name the decision in a few words."),
        (.ask, ["title": "T"], "Give at least one question, as a list of objects with \"question\" and \"options\"."),
        (.ask, ["title": "T", "questions": "not json"], "Give at least one question, as a list of objects with \"question\" and \"options\"."),
        (.ask, ["title": "T", "questions": #"[{"options": ["A", "B"]}]"#], "Question 1 has no words."),
        (.ask, ["title": "T", "questions": #"["Q"]"#], "Question 1 is not an object with \"question\" and \"options\"."),
        (.ask, ["title": "T", "questions": #"[{"question": "Q", "options": ["1","2","3","4","5","6","7"]}]"#], "Question 1 has more than 6 options."),
        (.propose, ["title": "T"], "Give the plan's steps, as a list of objects with a \"title\"."),
        (.propose, ["title": "T", "steps": #"[{"detail": "d"}]"#], "Step 1 has no title."),
        (.propose, ["title": "T", "steps": #"[{"title": "A", "after": [1]}]"#], "Step 1 can wait only for steps before it; it is the first."),
        (.propose, ["title": "T", "steps": #"["A", {"title": "B", "after": [2]}]"#], "Step 2 can wait only for steps before it, 1 to 1."),
        (.propose, ["title": "T", "steps": #"["A", "B", {"title": "C", "after": [0, 1]}]"#], "Step 3 can wait only for steps before it, 1 to 2."),
        (.propose, ["title": "T", "steps": #"["A", {"title": "B", "after": "first"}]"#], "Step 2: \"after\" is a list of step numbers, such as [1, 2]."),
        (.propose, ["title": "T", "steps": #"["A", {"title": "B", "after": [1.5]}]"#], "Step 2: \"after\" is a list of step numbers, such as [1, 2]."),
        (.report, ["title": "T"], "That tool does not put anything to the King."),
    ])
    func whatCannotBeReadIsRefusedWithAReason(tool: CourtTool, arguments: [String: String], reason: String) {
        #expect(throws: KingsQuestion.Refusal(reason)) { try KingsQuestion.read(tool, arguments).get() }
    }

    @Test func aPlanSaysWhichStepsAreTheKingsWhatEachWaitsForAndWhichToLookAtClosely() throws {
        let read = try KingsQuestion.read(
            .propose,
            [
                "title": "Ship the release",
                "steps": #"""
                    [{"title": "Build"}, {"title": "Write the notes", "after": []},
                     {"title": "Sign in to the store", "king": true, "after": ["1", 2, 1]},
                     {"title": "Upload", "careful": true}, "Announce"]
                    """#,
            ]
        ).get()
        #expect(
            read.steps == [
                PlanStep(title: "Build"), PlanStep(title: "Write the notes", after: []),
                PlanStep(title: "Sign in to the store", byKing: true, after: [1, 2]), PlanStep(title: "Upload", careful: true),
                PlanStep(title: "Announce"),
            ])
        // The member is told it is offered all three.
        let item = try #require(((CourtTool.propose.inputSchema["properties"] as? [String: Any])?["steps"] as? [String: Any])?["items"] as? [String: Any])
        #expect(Set((item["properties"] as? [String: Any])?.keys.map { $0 } ?? []) == ["title", "detail", "king", "after", "careful"])
        #expect(CourtTool.propose.summary.contains("Mark a step `king` when only the King can do it"))
    }

    @Test func aQuestionNamesThePartOfTheContextItIsAboutAndTheWordsItWouldChange() throws {
        let context = """
            What I found.

            ## Install **steps**
            The README says npm.

            ```sh
            # Tests
            ```

            ## The tests ##
            They run on CI.
            """
        let read = try KingsQuestion.read(
            .ask,
            [
                "title": "Tidy the README",
                "context": context,
                "questions": #"""
                    [{"question": "Which manager?", "options": ["npm", "pnpm"], "section": "install  STEPS"},
                     {"question": "Reword it?", "options": ["Yes", "No"], "section": "## The tests",
                      "rewording": {"current": "Run the tests on CI.", "proposed": "Run every test on CI."}},
                     {"question": "Anything else?", "options": ["No", "Yes"]}]
                    """#,
            ]
        ).get()
        #expect(read.items.map(\.section) == ["install  STEPS", "The tests", nil])
        #expect(read.items.map(\.rewording) == [nil, Rewording(current: "Run the tests on CI.", proposed: "Run every test on CI."), nil])
        #expect(KingsQuestion.headingsOf(context) == ["Install **steps**", "The tests"])
        // The member is told of both.
        let item = try #require(
            ((CourtTool.ask.inputSchema["properties"] as? [String: Any])?["questions"] as? [String: Any])?["items"] as? [String: Any])
        #expect(Set((item["properties"] as? [String: Any])?.keys.map { $0 } ?? []) == ["question", "options", "tradeoff", "section", "rewording"])
        // A question kept before either was recorded reads as one about the whole card.
        let old = try JSONDecoder().decode(QuestionItem.self, from: Data(#"{"prompt": "Q", "options": [{"label": "A", "isRecommended": false, "isDefault": false}]}"#.utf8))
        #expect(old.section == nil && old.rewording == nil)
    }

    @Test(arguments: [
        (#"[{"question": "Q", "options": ["A", "B"], "section": "Usage"}]"#, "Question 1's section \"Usage\" is not a heading of your context. Give a heading as it is written there, or leave the section out."),
        (#"[{"question": "Q", "options": ["A", "B"], "section": "Tests"}]"#, "Question 1's section \"Tests\" is not a heading of your context. Give a heading as it is written there, or leave the section out."),
        (#"[{"question": "Q", "options": ["A", "B"], "rewording": {"current": "a", "proposed": "a"}}]"#, "Question 1's rewording needs \"current\" and \"proposed\" words, and they must differ."),
        (#"[{"question": "Q", "options": ["A", "B"], "rewording": {"proposed": "a"}}]"#, "Question 1's rewording needs \"current\" and \"proposed\" words, and they must differ."),
    ])
    func aSectionMustBeAHeadingAndARewordingMustChangeSomething(questions: String, reason: String) {
        let arguments = ["title": "T", "context": "## Install\n\n```\n# Tests\n```", "questions": questions]
        #expect(throws: KingsQuestion.Refusal(reason)) { try KingsQuestion.read(.ask, arguments).get() }
    }

    @Test func approvedTheMemberIsToldToLeaveTheKingsStepsToTheKing() {
        func approved(_ steps: [PlanStep]) -> String {
            let plan = CourtQuestion(
                id: "p", orderID: "o", delegationID: "t", persona: .senapati, kind: .plan, title: "Ship", steps: steps, askedAt: Date())
            return CourtCore.answerWords(plan, QuestionAnswer(verdict: .approve, answeredAt: Date()))
        }
        let plain = approved([PlanStep(title: "Build"), PlanStep(title: "Upload")])
        #expect(plain == "The King approved your plan \"Ship\". Carry it out now, step by step, and hand back with the report tool when it is done.")
        #expect(
            approved([PlanStep(title: "Build"), PlanStep(title: "Sign in", byKing: true)])
                == plain + " Step 2 (Sign in) is the King's own to do: do not do it yourself. Leave the work ready for the King, and "
                + "say in your report what the King must do. The King is asked to do it once your work is merged.")
        #expect(
            approved([PlanStep(title: "Pay", byKing: true), PlanStep(title: "Build"), PlanStep(title: "Sign in", byKing: true), PlanStep(title: "Call", byKing: true)])
                .contains(" Steps 1 (Pay), 3 (Sign in) and 4 (Call) are the King's own to do: do not do them yourself."))
    }

    @Test func aPlanStepKeptBeforeItCouldBeTheKingsReadsAsAPlainStepInOrder() throws {
        let old = try JSONDecoder().decode(PlanStep.self, from: Data(#"{"title": "Rename", "detail": "git mv"}"#.utf8))
        #expect(old == PlanStep(title: "Rename", detail: "git mv"))
        #expect(old.byKing == false && old.after == nil && old.careful == false)
        let new = PlanStep(title: "Sign in", byKing: true, after: [], careful: true)
        #expect(try JSONDecoder().decode(PlanStep.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func theToolsAreOfferedWithTheirShapes() throws {
        let schema = CourtTool.ask.inputSchema
        let properties = try #require(schema["properties"] as? [String: Any])
        let questions = try #require(properties["questions"] as? [String: Any])
        #expect(questions["type"] as? String == "array")
        #expect(Set(schema["required"] as? [String] ?? []) == ["title", "questions"])
        let steps = try #require((CourtTool.propose.inputSchema["properties"] as? [String: Any])?["steps"] as? [String: Any])
        #expect(steps["type"] as? String == "array")
    }
}

import CourtContract
import Foundation

/// What court members put to the King in the middle of a task: questions
/// with options (`ask`) and plans (`propose`).
///
/// The member's tool call is held open until the King answers on the task's
/// card, so its session waits for the answer, exactly as it waits for any
/// other tool, while every other task and MANTRI go on. The answer goes
/// straight back into that one session, as the call's result. SARATHI does
/// not flag a session while it waits.
///
/// An open question is in the records. If the app quits while one waits,
/// the task is not taken up again at the next launch until the King has
/// answered: the answer then opens its next session.
extension CourtCore {
    /// The tool call a question was asked with, while it may still be answered as that call.
    struct AskCall {
        /// The session that asked.
        var token: UUID
        var callID: String
        /// The session showed it went on after asking: its runtime gave up
        /// waiting for the call. The answer is then also sent as a message.
        var movedOn = false
    }

    /// What a task that waited for the King's answer when the app closed is told when it is answered.
    static let answeredAfterReopeningMessage =
        "The court was closed while you waited for the King's answer, and has now reopened. The King has answered."

    // MARK: - Asking

    /// A member's session called `ask` or `propose`. The call is answered
    /// when the King answers, unless it cannot be put to the King at all.
    func askKing(_ tool: CourtTool, _ arguments: [String: String], callID: String, delegation: Delegation, session: TaskSession) {
        let id = delegation.id
        let asked: KingsQuestion.Asked
        switch KingsQuestion.read(tool, arguments) {
        case .failure(let refusal):
            session.run.answer(callID, refusal.reason, true)
            return
        case .success(let read):
            asked = read
        }
        guard endings[delegation.orderID] == nil, delegation.status == .running else {
            session.run.answer(callID, "This order has been stopped. Hand back what you have with the report tool.", true)
            return
        }
        // Asked as the interrupted session winds down: nothing is put to the
        // King from a turn the King has stopped. The task waits for the
        // King's word instead.
        guard !session.interruptedByKing else {
            session.run.answer(
                callID, "The King has interrupted your work on this task, so this was not put to the King. Stop here: the King "
                    + "will say how to go on.", true)
            return
        }
        // One question at a time for a task. One its session is still
        // waiting on stands; one its runtime gave up on gives way to this one.
        if let waiting = openQuestion(of: id) {
            if let call = askCalls[waiting.id], call.token == session.token, !call.movedOn {
                session.run.answer(
                    callID,
                    "Your question \"\(waiting.title)\" is still with the King. Ask one thing at a time: several questions go "
                        + "in one ask, as a list.", true)
                return
            }
            withdraw(waiting, because: "\(name(delegation.persona)) asked again.")
        }
        // The folder may leave the member's questions to it (a plan always waits on the King).
        let mode = tool == .ask ? orders[delegation.orderID].map { decisionMode(in: $0.workspacePath) } ?? .bringToKing : .bringToKing
        if mode == .leaveToMember {
            note(
                delegation.persona,
                "Asked \"\(asked.title)\", and decided it without you: this folder lets the court decide its own questions.",
                orderID: delegation.orderID, delegationID: id)
            session.run.answer(callID, Self.leftToYouWords(asked.title), false)
            return
        }
        let question = CourtQuestion(
            id: UUID().uuidString, orderID: delegation.orderID, delegationID: id, persona: delegation.persona,
            kind: tool == .propose ? .plan : .choice, title: asked.title, context: asked.context, items: asked.items,
            steps: asked.steps, askedAt: now())
        guard persist({ try store.save(question) }) else {
            session.run.answer(callID, "The court could not record the question. Carry on as best you can, and say so.", true)
            return
        }
        questions[question.id] = question
        askCalls[question.id] = AskCall(token: session.token, callID: callID)
        // Answered at once with the member's recommendation: it is never shown as waiting on the King.
        let picks = mode == .takeRecommended ? Self.recommendedChoices(question) : nil
        if picks == nil { emit(.questionChanged(question)) }
        record(delegation.persona, .asked, question.title, orderID: delegation.orderID, delegationID: id)
        if let picks {
            answerQuestion(questionID: question.id, choices: picks, verdict: nil, note: nil, byItself: true)
            guard questions[question.id]?.status == .open else { return }
            // The court's answer was refused: the question waits on the King, as any other.
            emit(.questionChanged(question))
        }
        if supervisor.waitOnKing(key: id, true, at: moment()) { emit(.stallsChanged(supervisor.flags)) }
        latestLine[id] = "Awaits your word: \(question.title)"
        refreshCourt()
        Task { await deliverQuestion(question) }
    }

    /// For each part of a choice question, the option its member marked
    /// recommended, or else its default; `nil` when a part has neither.
    static func recommendedChoices(_ question: CourtQuestion) -> [QuestionChoice]? {
        guard question.kind == .choice, !question.items.isEmpty else { return nil }
        var picks: [QuestionChoice] = []
        for item in question.items {
            guard let index = item.options.firstIndex(where: \.isRecommended) ?? item.defaultIndex else { return nil }
            picks.append(QuestionChoice(option: index))
        }
        return picks
    }

    /// What a member is told when its folder leaves its question to it.
    static func leftToYouWords(_ title: String) -> String {
        "The King leaves questions like \"\(title)\" to you in this folder, so nothing was put to the King. "
            + "Choose as you judge best (the option you would recommend, unless you see a reason not to), carry on with the work, "
            + "and say in your report what you chose and why."
    }

    /// DOOT carries word of the question out of the window, as of a report.
    private func deliverQuestion(_ question: CourtQuestion) async {
        let folder = orders[question.orderID]?.workspacePath ?? workspace?.path ?? ""
        let posted = await dispatch.deliverQuestion(question, from: name(question.persona), in: folder)
        note(
            .doot,
            posted
                ? "Posted a notification that \(name(question.persona)) waits on your answer."
                : "Could not post a notification; the question is on its card in the window.",
            orderID: question.orderID)
    }

    /// The question a task is waiting on, if it is waiting on one.
    func openQuestion(of delegationID: String) -> CourtQuestion? {
        questions.values.filter { $0.delegationID == delegationID && $0.status == .open }.min { $0.askedAt < $1.askedAt }
    }

    /// A task that is waiting for the King's answer with no session at work:
    /// it was waiting when the app closed, and is taken up again once answered.
    func isParked(_ delegationID: String) -> Bool {
        tasks[delegationID] == nil && taskRetryWaits[delegationID] == nil && !landing.contains(delegationID)
            && delegations[delegationID]?.status == .running && openQuestion(of: delegationID) != nil
    }

    /// The session of task `id` did something after it asked: if its
    /// question's call was not answered, the runtime gave up waiting for it.
    func noteMovedOn(_ event: SessionEvent, task id: String, token: UUID) {
        switch event {
        case .said(.orchestrator, _), .turnResult, .toolUsed(.orchestrator, _, _), .toolCalled:
            break
        default:
            return
        }
        // The report of the court's own tool, in this runtime's spelling of it
        // (Copilot's may come after the call): the call is what counts.
        if case .toolUsed(_, let tool, _) = event, let session = tasks[id], let delegation = delegations[id],
            let persona = court.persona(delegation.persona),
            registry.backend(session.backend)?.courtToolNames(for: persona).contains(tool) == true
        {
            return
        }
        // Asking again while the first is waited on is refused, in `askKing`.
        if case .toolCalled(_, let tool, _) = event, tool == .ask || tool == .propose { return }
        guard let question = openQuestion(of: id), var call = askCalls[question.id], call.token == token, !call.movedOn else {
            return
        }
        call.movedOn = true
        askCalls[question.id] = call
        // It is at work again, and watched as any session at work.
        if supervisor.waitOnKing(key: id, false, at: moment()) { emit(.stallsChanged(supervisor.flags)) }
    }

    // MARK: - Answering

    func answerQuestion(
        questionID: String, choices: [QuestionChoice], verdict: PlanVerdict?, note: String?, byItself: Bool = false
    ) {
        guard !shuttingDown else { return }
        func refuse(_ reason: String) { emit(.answerRefused(questionID: questionID, reason: reason)) }
        guard takesUpWork else { return refuse("This court is only looking at the records, so it cannot answer anything.") }
        guard var question = questions[questionID], question.status == .open else {
            return refuse("This question is no longer open: its task has ended, or it was answered already.")
        }
        let id = question.delegationID
        guard let delegation = delegations[id], delegation.status == .running, endings[delegation.orderID] == nil,
            !landing.contains(id)
        else {
            return refuse("\(name(question.persona))'s task is no longer at work, so it cannot be answered.")
        }
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        var answer = QuestionAnswer(note: note, answeredAt: now(), byItself: byItself ? true : nil)
        switch question.kind {
        case .choice:
            guard choices.count == question.items.count else {
                return refuse("Answer every question on the card: \(plural(question.items.count, "question")) asked, \(choices.count) answered.")
            }
            for (index, choice) in choices.enumerated() {
                let other = choice.other?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                if let option = choice.option, question.items[index].options.indices.contains(option) {
                    answer.choices.append(QuestionChoice(option: option))
                } else if let other {
                    answer.choices.append(QuestionChoice(other: other))
                } else {
                    return refuse("Question \(index + 1) has no answer. Choose one of its options, or write your own.")
                }
            }
        case .plan:
            guard let verdict else { return refuse("Approve the plan, send it back or let it go.") }
            if verdict == .critique, note == nil { return refuse("Say what to change in the plan, then send it back.") }
            answer.verdict = verdict
        }

        question.status = .answered
        question.answer = answer
        question.endedAt = answer.answeredAt
        guard persist({ try store.save(question) }) else { return refuse("The answer could not be recorded. Try again.") }
        questions[questionID] = nil
        let call = askCalls.removeValue(forKey: questionID)
        emit(.questionChanged(question))
        record(delegation.persona, .answered, Self.answerLine(question, answer), orderID: delegation.orderID, delegationID: id)

        // An approved plan whose steps wait on each other is given out a task to a step.
        let parts = question.kind == .plan && answer.verdict == .approve ? split(question, of: delegation) : []
        let words = parts.isEmpty ? Self.answerWords(question, answer) : Self.splitWords(question, answer, parts: parts)
        if let session = tasks[id] {
            if let call, call.token == session.token {
                session.run.answer(call.callID, words, false)
                if call.movedOn, !session.run.send(words) { pendingAnswers[id] = words }
            } else if !session.run.send(words) {
                pendingAnswers[id] = words
            }
            if supervisor.waitOnKing(key: id, false, at: moment()) { emit(.stallsChanged(supervisor.flags)) }
            latestLine[id] = Self.answerLine(question, answer)
        } else if taskRetryWaits[id] != nil {
            // Its next session is told, as it starts.
            pendingAnswers[id] = words
        } else {
            // It waited with no session: the app closed while it waited, or it waits for a sign-in.
            pendingAnswers[id] = words
            self.note(delegation.persona, "Taking the task up again with the King's answer.", orderID: delegation.orderID, delegationID: id)
            // Still signed out, it is held again for a sign-in rather than failed (carryOn).
            if signInHolds.removeValue(forKey: id) != nil { announceSignInWaits() }
            carryOn(delegation, after: resumable[id], resuming: Self.answeredAfterReopeningMessage)
        }
        refreshCourt()
        if !parts.isEmpty { startReadyParts() }
    }

    /// Ends a question that can no longer be answered, and says why.
    func withdraw(_ question: CourtQuestion, because reason: String) {
        var question = question
        question.status = .withdrawn
        question.withdrawnBecause = reason
        question.endedAt = now()
        persist { try store.save(question) }
        questions[question.id] = nil
        askCalls[question.id] = nil
        emit(.questionChanged(question))
        note(question.persona, "Its question \"\(question.title)\" was withdrawn: \(reason)", orderID: question.orderID, delegationID: question.delegationID)
    }

    /// A task has ended: whatever it asked and was not answered is withdrawn.
    func withdrawQuestions(of delegation: Delegation) {
        pendingAnswers[delegation.id] = nil
        let reason =
            switch delegation.status {
            case .completed: "the task handed its work back before the King answered."
            case .stopped: "the task was stopped before the King answered."
            case .failed, .running, .waiting: "the task ended before the King answered."
            }
        for question in questions.values.filter({ $0.delegationID == delegation.id }).sorted(by: { $0.askedAt < $1.askedAt }) {
            withdraw(question, because: reason.prefix(1).uppercased() + reason.dropFirst())
        }
    }

    /// The words a task's next session is to be told along with its message,
    /// once: an answer that could not reach its last one. `nil` when there are none.
    func takePendingAnswer(for delegationID: String) -> String? {
        pendingAnswers.removeValue(forKey: delegationID)
    }

    // MARK: - Words

    /// What the member is told of the King's answer.
    static func answerWords(_ question: CourtQuestion, _ answer: QuestionAnswer) -> String {
        switch question.kind {
        case .choice:
            var lines =
                answer.byItself == true
                ? [
                    "\"\(question.title)\" was not put to the King: in this folder the King takes the answer you recommended, "
                        + "so the court answered with it."
                ]
                : ["The King has answered \"\(question.title)\". It comes straight from the King, and where it differs from your brief the King's word stands."]
            for (index, item) in question.items.enumerated() {
                let choice = answer.choices.indices.contains(index) ? answer.choices[index] : QuestionChoice()
                lines.append("")
                lines.append("\(index + 1). \(item.prompt)")
                if let option = choice.option, item.options.indices.contains(option) {
                    let picked = item.options[option]
                    var said = answer.byItself == true ? "The court took: \(picked.label)" : "The King chose: \(picked.label)"
                    if picked.isDefault { said += " (your default)" } else if picked.isRecommended { said += " (the option you recommended)" }
                    lines.append(said)
                } else {
                    lines.append("The King answered in their own words: \(choice.other ?? "")")
                }
            }
            if let note = answer.note { lines += ["", "The King adds: \(note)"] }
            lines += ["", answer.byItself == true ? "Carry on with the work with these answers." : "Carry on with the work as the King has chosen."]
            return lines.joined(separator: "\n")
        case .plan:
            switch answer.verdict ?? .approve {
            case .approve:
                return "The King approved your plan \"\(question.title)\"."
                    + (answer.note.map { " The King adds: \($0)" } ?? "")
                    + " Carry it out now, step by step, and hand back with the report tool when it is done."
                    + kingsStepsWords(question.steps)
            case .critique:
                return "The King does not approve your plan \"\(question.title)\" as it stands. The King's reasons:\n\n"
                    + (answer.note ?? "")
                    + "\n\nChange the plan as the King says. Propose it again with the propose tool if it changes a lot; "
                    + "otherwise carry it out with the changes."
            case .abandon:
                return "The King abandoned your plan \"\(question.title)\". Do not carry it out."
                    + (answer.note.map { " The King adds: \($0)" } ?? "")
                    + " Stop now and hand back with the report tool, saying that the plan was abandoned and what, if anything, was done before."
            }
        }
    }

    /// What the member is told of the steps it marked as the King's own. Empty when there are none.
    static func kingsStepsWords(_ steps: [PlanStep]) -> String {
        let kings = steps.indices.filter { steps[$0].byKing }
        guard !kings.isEmpty else { return "" }
        let named = kings.map { "\($0 + 1) (\(steps[$0].title))" }
        let which = kings.count == 1 ? "Step \(named[0]) is" : "Steps \(named.dropLast().joined(separator: ", ")) and \(named.last!) are"
        return " \(which) the King's own to do: do not do \(kings.count == 1 ? "it" : "them") yourself. Leave the work ready for "
            + "the King, and say in your report what the King must do. The King is asked to do \(kings.count == 1 ? "it" : "them") once your work is merged."
    }

    /// The answer in one line, as the task's activity and its card's thread show it.
    static func answerLine(_ question: CourtQuestion, _ answer: QuestionAnswer) -> String {
        switch question.kind {
        case .choice:
            let picks = question.items.enumerated().map { index, item -> String in
                let choice = answer.choices.indices.contains(index) ? answer.choices[index] : QuestionChoice()
                if let option = choice.option, item.options.indices.contains(option) { return "“\(item.options[option].label)”" }
                return "“\(choice.other ?? "")” (your own words)"
            }
            let who = answer.byItself == true ? "Took the recommended answer by itself: " : "Picked "
            return who + picks.joined(separator: ", ") + (answer.note.map { ". \($0)" } ?? "")
        case .plan:
            switch answer.verdict ?? .approve {
            case .approve: return "Approved the plan" + (answer.note.map { ". \($0)" } ?? "")
            case .critique: return "Sent the plan back: \(answer.note ?? "")"
            case .abandon: return "Let the plan go" + (answer.note.map { ". \($0)" } ?? "")
            }
        }
    }

    /// What MANTRI is told, with a task's result, of what the task asked the
    /// King and what the King answered. `nil` when it asked nothing.
    func askedWords(for delegation: Delegation) -> String? {
        var asked: [CourtQuestion] = []
        persist { asked = try store.questions(delegationID: delegation.id) }
        guard !asked.isEmpty else { return nil }
        let lines = asked.map { question -> String in
            let what = question.kind == .plan ? "proposed the plan" : "asked"
            let outcome: String
            switch question.status {
            case .answered: outcome = question.answer.map { Self.answerLine(question, $0) } ?? "answered"
            case .withdrawn: outcome = "not answered (\(question.withdrawnBecause ?? "withdrawn"))"
            case .open: outcome = "not answered yet"
            }
            return "- \(what) \"\(ClaudeStreamParser.shorten(question.title, to: 200))\": \(outcome)"
        }
        return "While it worked, \(name(delegation.persona)) put this to the King on the task's card:\n" + lines.joined(separator: "\n")
    }

    private func plural(_ count: Int, _ word: String) -> String { count == 1 ? "1 \(word)" : "\(count) \(word)s" }
}

extension String {
    /// `nil` for empty text.
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}

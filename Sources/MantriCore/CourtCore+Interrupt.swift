import CourtContract
import Foundation

/// Interrupting a task's turn at the King's word, without ending the task.
///
/// The task's session is stopped at once, as it is when the app quits. What
/// the task had done stays where it is: its conversation, its own copy of the
/// folder and whatever it wrote there. The task stays at work, recorded with
/// `Delegation.interruptedAt`, with no session, and waits for the King's
/// word. The King's next words to it from its card (`tellTask`), or
/// `carryOnTask`, take it up again in the same conversation, as a task is
/// taken up again after a quit. Its order waits for it meanwhile, as it waits
/// for any task at work; stopping the task or its order still ends it.
///
/// The interruption is written to the records before the session is
/// stopped, so a quit or a crash in between leaves the task waiting at the
/// next launch rather than taken up again on its own.
extension CourtCore {
    /// What an interrupted task is told when the King lets it carry on with no new words.
    static let carryOnMessage =
        "The King interrupted your work on this task and now lets you carry on from where you stopped. What you had done "
        + "still stands. When the work is done, hand it back with the report tool."

    /// What an interrupted task is told when the King takes it up again with words of the King's own, which follow.
    static let interruptedMessage =
        "The King interrupted your work on this task. What you had done still stands. The King's word follows."

    /// The King's words to a task, as its session is told them. `interrupted`
    /// is for words that take up a task the King interrupted.
    static func kingsWords(_ text: String, interrupted: Bool = false, mantri: String) -> String {
        let written = interrupted ? "written on this task's card after interrupting your work" : "written on this task's card while you work"
        return "A message from the King, \(written). It comes straight from the King, not through \(mantri), and where it "
            + "differs from your brief the King's word stands. If doing what it asks takes more than a few steps, first say "
            + "in one short sentence what you will do, so the King knows before the work begins:\n\n\(text)"
    }

    /// Interrupts one task's turn at once and leaves the task waiting for the King's word.
    func interruptTask(delegationID id: String) {
        func refuse(_ reason: String) { emit(.notice(reason)) }
        guard takesUpWork else { return refuse("This court is only looking at the records, so it cannot interrupt anything.") }
        guard let delegation = delegations[id], delegation.status == .running, orders[delegation.orderID] != nil,
            endings[delegation.orderID] == nil
        else { return refuse("This task is no longer at work, so there is nothing to interrupt.") }
        let who = name(delegation.persona)
        if let hold = signInHolds[id] {
            let tool = registry.backend(hold.backend)?.displayName ?? hold.backend.rawValue
            return refuse(
                "\(who) is waiting for a sign-in to \(tool), so there is no work going on to interrupt. Sign in or move "
                    + "it to another tool on its card, or stop the task.")
        }
        if let hold = stuckHolds[id] {
            return refuse(
                "\(who)'s task is held because \(toolDisplayName(hold.backend)) kept failing, so there is no work going on to "
                    + "interrupt. Move it, wait and try again, or stop it, on its card.")
        }
        // Asked twice, as by a second press while the first is under way: once is enough.
        guard delegation.interruptedAt == nil else { return }
        guard !landing.contains(id) else {
            return refuse("\(who) has already handed this work back. Its result is on its way to \(name(.mantri)).")
        }
        if let question = openQuestion(of: id) {
            return refuse(
                "\(who) is waiting for your answer to \"\(question.title)\", so there is no work going on to interrupt. "
                    + "Answer it on the card, or stop the task.")
        }
        if var session = tasks[id] {
            // Already being stopped, or closed as done: that ends it anyway.
            guard !session.stoppedByKing, !session.closedByKing else { return }
            // Handed back already: the work is finished, and is brought in as it is.
            guard session.reported == nil else {
                return refuse("\(who) has just handed this work back. Its result is on its way to \(name(.mantri)).")
            }
            session.interruptedByKing = true
            tasks[id] = session
            holdForTheKing(delegation)
            session.run.stop()
        } else if let wait = taskRetryWaits.removeValue(forKey: id) {
            // Between tries after an error: the next try waits for the King instead.
            wait.cancel()
            holdForTheKing(delegation)
        } else {
            refuse("\(who) has no session at work on this task right now. Say it again in a moment.")
        }
        refreshCourt()
    }

    /// Lets an interrupted task carry on where it stopped, with no new words.
    func carryOnTask(delegationID id: String) {
        guard takesUpWork, !shuttingDown, let delegation = delegations[id], delegation.status == .running,
            delegation.interruptedAt != nil, endings[delegation.orderID] == nil, !landing.contains(id), signInHolds[id] == nil,
            stuckHolds[id] == nil
        else { return }
        note(delegation.persona, "The King let the work carry on.", orderID: delegation.orderID, delegationID: id)
        takeUp(delegation, resuming: Self.carryOnMessage)
    }

    /// Gives an interrupted task the King's words and takes it up again with them.
    func tellInterrupted(_ delegation: Delegation, text: String) {
        // They wait for the task's next session. The interrupted one may
        // still hand its work back as it winds down, and then they are never
        // given: see `returnWordsNotGiven(to:)`.
        wordsForInterrupted[delegation.id, default: []].append(text)
        takeUp(delegation, resuming: Self.interruptedMessage)
    }

    /// A task has ended before the King's words to it after interrupting it
    /// reached a session. They were never given, so they are not on record
    /// as told: they go back to the King, with why.
    func returnWordsNotGiven(to delegation: Delegation) {
        guard let texts = wordsForInterrupted.removeValue(forKey: delegation.id), !texts.isEmpty else { return }
        let who = name(delegation.persona)
        let why =
            switch delegation.status {
            case .completed: "\(who) had already handed its work back"
            case .stopped: "\(who)'s task was stopped"
            case .failed, .running, .waiting: "\(who)'s task ended before it could be told"
            }
        note(
            delegation.persona, "The King's words after the interruption were not given: \(why).", orderID: delegation.orderID,
            delegationID: delegation.id)
        let reason =
            "\(why), so your words were not given to it."
            + (delegation.status == .completed ? " Follow the order up instead." : "")
        for text in texts {
            emit(.replyRefused(orderID: delegation.orderID, delegationID: delegation.id, text: text, reason: reason))
        }
    }

    /// A task the King interrupted whose session is gone, waiting for the King's word.
    func isInterrupted(_ id: String) -> Bool {
        tasks[id] == nil && !landing.contains(id) && signInHolds[id] == nil && stuckHolds[id] == nil && delegations[id]?.status == .running
            && delegations[id]?.interruptedAt != nil
    }

    /// Records that the King interrupted `delegation`, before its session is stopped.
    private func holdForTheKing(_ delegation: Delegation) {
        var delegation = delegation
        delegation.interruptedAt = now()
        delegations[delegation.id] = delegation
        persist { try store.save(delegation) }
        emit(.delegationChanged(delegation))
        record(delegation.persona, .interrupted, "The King interrupted the work.", orderID: delegation.orderID, delegationID: delegation.id)
        latestLine[delegation.id] = "Interrupted: waits for your word"
    }

    /// Takes an interrupted task up again, once the session it was
    /// interrupted in is gone: at once if it is, or as soon as it ends.
    private func takeUp(_ delegation: Delegation, resuming: String) {
        let id = delegation.id
        if var session = tasks[id] {
            session.carryOnWhenEnded = resuming
            tasks[id] = session
            return
        }
        // Its tool was signed out meanwhile: it waits for a sign-in, as any
        // task taken up again does (`carryOn`), and the King's words are
        // held for it, not lost with a failed task.
        if let persona = court.persona(delegation.persona),
            resolvePlace(for: persona, after: resumable[id], mayChangeTool: mayChangeTool(delegation)) == nil,
            !mantriSignedOut
        {
            for text in wordsForInterrupted[id] ?? [] { holdWords(text, for: delegation) }
            wordsForInterrupted[id] = nil
            holdForSignIn(delegation, after: resumable[id], resuming: resuming)
            return
        }
        // The King's words are told with the opening message of its next
        // session, whether that session continues the conversation or
        // starts afresh. Starting it clears the interruption (`startTask`).
        let told = wordsForInterrupted[id] ?? []
        for text in told {
            let words = Self.kingsWords(text, interrupted: true, mantri: name(.mantri))
            pendingAnswers[id] = pendingAnswers[id].map { $0 + "\n\n" + words } ?? words
        }
        if let failure = startTask(delegation, after: resumable[id], resuming: resuming) {
            // Ending it gives back the words it was not told.
            closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
            return
        }
        // Given now, so on record as told.
        wordsForInterrupted[id] = nil
        for text in told {
            record(delegation.persona, .told, text, orderID: delegation.orderID, delegationID: id)
        }
    }

    /// Whether MANTRI's own tool has nobody signed in: then nobody can hear of a task, and it is not held for a sign-in.
    private var mantriSignedOut: Bool {
        if case .notSignedIn = readiness { return true }
        return false
    }

    /// A session the King interrupted has ended without handing its work
    /// back: the task waits for the King, or carries on if the King has
    /// already said so.
    func interruptedSessionEnded(_ session: TaskSession) {
        guard let delegation = delegations[session.delegationID] else { return }
        if let resuming = session.carryOnWhenEnded {
            takeUp(delegation, resuming: resuming)
        } else {
            note(delegation.persona, "Interrupted. The task waits for the King's word.", orderID: delegation.orderID, delegationID: delegation.id)
            refreshCourt()
        }
    }
}

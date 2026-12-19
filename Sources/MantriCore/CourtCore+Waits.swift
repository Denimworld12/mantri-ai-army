import CourtContract
import Foundation

/// What a task waits on while it has no session, and what the King can do
/// about a task that is stuck.
///
/// A task whose member's tool has nobody signed in, with no other tool
/// allowed to take it, does not fail: it waits for the King, its work so
/// far kept, and its card says so in plain words. It carries on where it
/// stopped once the King signs in, or afresh on another signed-in tool if
/// the King moves it there (`moveTask`).
///
/// What the King writes on the card of a task with no session (waiting for
/// a sign-in, or to start again after an error) is held, not refused, and
/// told to the task first when it carries on (`HeldWords`).
///
/// A session SARATHI flagged as gone quiet may be waited out: the King's
/// "Give it more time" lifts the flag, and SARATHI counts its silence again.
extension CourtCore {
    /// A task waiting for a sign-in, and how it is to carry on.
    struct SignInHold {
        var orderID: String
        var persona: PersonaID
        var backend: BackendID
        var accountID: String
        var since: Date
        /// Where its last session ran, to carry on from.
        var previous: ResumePoint?
        /// What its next session is told, if it continues its conversation.
        var resuming: String
    }

    /// What a task that waited for a sign-in is told when it continues its conversation.
    static let signedInAgainMessage =
        "Your work stopped for a while because nobody was signed in to the tool you run on. That is mended now. "
        + "What you had done still stands. Carry on from where you stopped. When the work is done, hand it back with the report tool."

    // MARK: - Waiting for a sign-in

    /// Holds a task whose member's tool has nobody signed in, for the King to
    /// sign in or move it. Its work so far is kept where it is.
    func holdForSignIn(_ delegation: Delegation, after previous: ResumePoint?, resuming: String) {
        let tool = backend(for: delegation.persona)
        // The account it last ran on, if that is on this tool; otherwise the tool's own.
        let last = previous?.backend == tool.id ? previous?.accountID.flatMap { account(id: $0)?.id } : nil
        let accountID = last ?? BackendAccount.ordinary(tool.id).id
        signInHolds[delegation.id] = SignInHold(
            orderID: delegation.orderID, persona: delegation.persona, backend: tool.id, accountID: accountID, since: now(),
            previous: previous, resuming: resuming)
        let who = name(delegation.persona)
        note(
            delegation.persona,
            "No \(tool.displayName) account is signed in, so \(who) waits, with the work so far kept. Sign in to "
                + "\(tool.displayName) and it carries on where it stopped, or move the task to another tool, from its card.",
            orderID: delegation.orderID, delegationID: delegation.id, lane: .waiting)
        announceSignInWaits()
        refreshCourt()
        let (orderID, id, toolName) = (delegation.orderID, delegation.id, tool.displayName)
        Task { await deliverSignInWait(who: who, tool: toolName, orderID: orderID, delegationID: id) }
    }

    /// DOOT carries word of the wait out of the window, as of a question.
    private func deliverSignInWait(who: String, tool: String, orderID: String, delegationID: String) async {
        let posted = await dispatch.deliverSignInWait(who: who, tool: tool, orderID: orderID, identifier: "sign-in:\(delegationID)")
        note(
            .doot,
            posted
                ? "Posted a notification that \(who) waits for a sign-in to \(tool)."
                : "Could not post a notification; the sign-in is asked for on the task's card in the window.",
            orderID: orderID)
    }

    /// The tasks waiting for a sign-in, oldest first.
    func tasksWaitingForSignIn() -> [Delegation] {
        signInHolds.keys.compactMap { delegations[$0] }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    /// Every task waiting for a sign-in, as the window shows it, oldest wait first.
    func signInWaitList() -> [SignInWait] {
        signInHolds.sorted { ($0.value.since, $0.key) < ($1.value.since, $1.key) }.map { id, hold in
            SignInWait(
                orderID: hold.orderID, delegationID: id, persona: hold.persona, backend: hold.backend, accountID: hold.accountID,
                movableTo: toolsToMoveTo(hold.persona, leaving: hold.backend), since: hold.since)
        }
    }

    /// The tools a member's task could be moved to now: signed in, with room,
    /// and allowed to run it, in the order the court would switch to them.
    func toolsToMoveTo(_ persona: PersonaID, leaving tool: BackendID) -> [BackendID] {
        guard let member = court.persona(persona) else { return [] }
        return registry.backends.filter { $0.id != tool && policyRefusal(for: member, on: $0) == nil && nothingLeft(on: $0.id) == nil }
            .map(\.id)
    }

    func announceSignInWaits() {
        emit(.signInWaitsChanged(signInWaitList()))
    }

    /// Takes up again every task waiting for a sign-in that can run now:
    /// its tool has an account signed in again, or the King chose another
    /// tool for its member, or let the court switch tools.
    func resumeSignInWaits() {
        guard takesUpWork, !shuttingDown, !signInHolds.isEmpty else { return }
        var changed = false
        for (id, hold) in signInHolds.sorted(by: { ($0.value.since, $0.key) < ($1.value.since, $1.key) }) {
            guard let delegation = delegations[id], delegation.status == .running, endings[delegation.orderID] == nil,
                tasks[id] == nil, !landing.contains(id)
            else {
                signInHolds[id] = nil
                changed = true
                continue
            }
            guard let persona = court.persona(delegation.persona),
                let place = resolvePlace(for: persona, after: hold.previous, mayChangeTool: mayChangeTool(delegation))
            else { continue }
            signInHolds[id] = nil
            changed = true
            note(
                delegation.persona,
                "\(place.place.backend.displayName) can take the task now, so \(name(delegation.persona)) carries on.",
                orderID: delegation.orderID, delegationID: id, lane: .working)
            if let failure = startTask(delegation, after: hold.previous, resuming: Self.signedInAgainMessage) {
                closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
            }
        }
        if changed {
            announceSignInWaits()
            refreshCourt()
        }
    }

    /// Carries a task that waits for a sign-in on to another tool, at the
    /// King's word: afresh there, with a summary of the work so far.
    func moveTask(delegationID id: String, to backendID: BackendID) {
        // One the court stopped trying moves on its own terms (`CourtCore+Stuck`).
        if stuckHolds[id] != nil { return moveStuckTask(delegationID: id, to: backendID) }
        guard takesUpWork, let hold = signInHolds[id], let delegation = delegations[id], delegation.status == .running,
            endings[delegation.orderID] == nil, tasks[id] == nil, !landing.contains(id)
        else {
            emit(.notice("That task is no longer waiting for a sign-in, so it was not moved."))
            return
        }
        guard let persona = court.persona(delegation.persona), let target = registry.backend(backendID) else {
            emit(.notice("There is no tool named \(backendID.rawValue) in this app."))
            return
        }
        if let refusal = policyRefusal(for: persona, on: target) {
            emit(.notice(refusal))
            return
        }
        let away = ToolSwitch(from: hold.backend, to: target.id, why: .signedOut)
        guard nothingLeft(on: target.id) == nil, let place = resolvePlace(for: persona, on: target, after: hold.previous, away: away)
        else {
            emit(.notice("\(target.displayName) has no account that can take the task now, so \(name(delegation.persona)) still waits."))
            return
        }
        signInHolds[id] = nil
        announceSignInWaits()
        note(
            .sarathi, "The King moved the task to \(target.displayName).", orderID: delegation.orderID, delegationID: id,
            lane: .working)
        if let failure = startTask(delegation, after: hold.previous, resuming: Self.signedInAgainMessage, chosen: place) {
            closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
        }
        refreshCourt()
    }

    // MARK: - The King's words, held

    /// Keeps what the King wrote for a task that has no session to take it now.
    func holdWords(_ text: String, for delegation: Delegation) {
        let words = HeldWords(id: UUID().uuidString, orderID: delegation.orderID, delegationID: delegation.id, text: text, at: now())
        persist { try store.save(words) }
        heldWords[delegation.id, default: []].append(words)
        emit(.heldWordsChanged(heldWordList()))
    }

    /// Every word held for a task, oldest first.
    func heldWordList() -> [HeldWords] {
        heldWords.values.flatMap { $0 }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    }

    /// What a task's new session is told of the King's held words, which stay
    /// held until the session has started. `nil` when there are none.
    func heldWordsMessage(for delegation: Delegation) -> String? {
        guard let held = heldWords[delegation.id], !held.isEmpty else { return nil }
        return "While you were stopped, the King wrote this on your task's card. It comes straight from the King, not through "
            + "\(name(.mantri)), and where it differs from your brief the King's word stands:\n\n"
            + held.map(\.text).joined(separator: "\n\n")
    }

    /// The task's new session has started and was told its held words: they
    /// are no longer held, and are recorded as told from now.
    func commitHeldWords(for delegation: Delegation) {
        guard let held = heldWords.removeValue(forKey: delegation.id), !held.isEmpty else { return }
        persist { try store.deleteHeldWords(delegationID: delegation.id) }
        for words in held {
            record(delegation.persona, .told, words.text, orderID: delegation.orderID, delegationID: delegation.id)
        }
        emit(.heldWordsChanged(heldWordList()))
    }

    /// A task has ended: it waits on nothing any more. Words held for it that
    /// it never heard go back to the King's card.
    func forgetWaits(of delegationID: String) {
        if signInHolds.removeValue(forKey: delegationID) != nil { announceSignInWaits() }
        releaseStuck(delegationID)
        guard let held = heldWords.removeValue(forKey: delegationID) else { return }
        persist { try store.deleteHeldWords(delegationID: delegationID) }
        emit(.heldWordsChanged(heldWordList()))
        let who = delegations[delegationID].map { name($0.persona) } ?? "The task"
        for words in held {
            emit(
                .replyRefused(
                    orderID: words.orderID, delegationID: delegationID, text: words.text,
                    reason: "\(who) ended before it could be told this."))
        }
    }

    // MARK: - A session gone quiet

    /// The King keeps waiting for a session SARATHI flagged: the flag is
    /// lifted and its silence counted again from now.
    func keepWaiting(orderID: String, delegationID: String?) {
        guard let flag = supervisor.flags.first(where: { $0.orderID == orderID && $0.delegationID == delegationID }),
            supervisor.noteEvent(key: delegationID ?? Supervisor.orchestratorKey, at: moment())
        else { return }
        emit(.stallsChanged(supervisor.flags))
        note(
            .sarathi,
            "The King gave it more time: \(name(flag.persona)). SARATHI counts its silence again from now.",
            orderID: orderID, delegationID: delegationID)
        refreshCourt()
    }
}

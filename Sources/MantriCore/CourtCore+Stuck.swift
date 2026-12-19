import CourtContract
import Foundation

/// Tasks the court stops trying by itself, and says so plainly.
///
/// A task whose session ends with an error is tried again a few times
/// (`turnRetryDelays`). Once those tries are used, the court no longer
/// fails it: it holds it, its work so far kept, and the King is told which
/// tool, what it said last, and what can be done: move the task to another
/// tool, wait a while and try again on the same one, or stop it.
///
/// A member whose session ends abruptly, without the tool's answer, several
/// times in a short span (`CrashLoop`) is held at once, rather than started
/// again and again. Crashes are counted for each member on each tool, so a
/// task moved to another tool starts there with a clean count.
///
/// A reply the tool cut off at its length limit is named as that, wherever
/// the error is told, and not as an error in general.
///
/// Holds live as long as the app: at the next launch a held task is taken up
/// again like any other unfinished task.
extension CourtCore {
    /// How many abrupt ends of one member's sessions on one tool, within how
    /// many seconds, hold its task rather than start it again.
    public struct CrashLoop: Sendable {
        public var count: Int
        public var within: TimeInterval

        public init(count: Int, within: TimeInterval) {
            self.count = count
            self.within = within
        }

        public static let standard = CrashLoop(count: 3, within: 180)
    }

    /// How long a held task waits, at the King's word, before it is tried again on its tool.
    public static let standardStuckWait: TimeInterval = 5 * 60

    /// A task the court has stopped trying, as it is held.
    struct StuckHold {
        var orderID: String
        var persona: PersonaID
        var backend: BackendID
        var why: StuckTask.Why
        var lastError: String
        var tries: Int
        /// How many of the member's sessions on the tool ended abruptly within the span, when that is why.
        var crashes: Int?
        var since: Date
        /// When it tries again, once the King chose to wait, and the wait itself.
        var triesAgainAt: Date?
        var wait: Task<Void, Never>?
    }

    // MARK: - Telling how a session ended

    /// Whether the tool's words say it cut a reply off, or refused a prompt,
    /// at a length limit: the most it writes in one reply, or the most the
    /// conversation can hold. Matched on the words the tools are known to
    /// use; anything else is an error in general.
    static func isLengthLimit(_ text: String) -> Bool {
        let said = text.lowercased()
        return [
            "output token maximum", "max_tokens", "max output tokens", "maximum output tokens", "prompt is too long",
            "context_length_exceeded", "context length exceeded", "maximum context length", "context window",
            "input is too long",
        ].contains { said.contains($0) }
    }

    /// The tool's error, as the King reads it: one sentence, closed.
    static func errorSentence(_ reason: String) -> String {
        var error = ClaudeStreamParser.shorten(reason, to: 200)
        if let last = error.last, !".!?…".contains(last) { error += "." }
        return error
    }

    /// What became of a session that ended with an error, in a line for the
    /// task's activity: a reply cut off at a length limit says so.
    func troubleWords(_ reason: String, tool: BackendID) -> String {
        guard Self.isLengthLimit(reason) else { return "The session ended with an error: " }
        return "\(toolDisplayName(tool)) cut the reply off at its length limit: "
    }

    func toolDisplayName(_ id: BackendID) -> String {
        registry.backend(id)?.displayName ?? id.rawValue
    }

    // MARK: - Crashes

    /// Counts one abrupt end of `persona`'s session on `backend`, and
    /// returns how many fell within the last `crashLoop.within` seconds.
    func countCrash(of persona: PersonaID, on backend: BackendID) -> Int {
        let key = Self.crashKey(persona, backend)
        let at = now()
        var times = memberCrashes[key, default: []].filter { at.timeIntervalSince($0) < crashLoop.within }
        times.append(at)
        memberCrashes[key] = times
        return times.count
    }

    static func crashKey(_ persona: PersonaID, _ backend: BackendID) -> String {
        "\(persona.rawValue)|\(backend.rawValue)"
    }

    // MARK: - Holding a task

    /// Stops trying `delegation` by itself, and holds it for the King with
    /// its work so far kept. The King is told on its card, and by a
    /// notification.
    func holdStuck(
        _ delegation: Delegation, on backend: BackendID, why: StuckTask.Why, lastError: String, tries: Int, crashes: Int? = nil
    ) {
        let id = delegation.id
        stuckHolds[id]?.wait?.cancel()
        stuckHolds[id] = StuckHold(
            orderID: delegation.orderID, persona: delegation.persona, backend: backend, why: why, lastError: lastError,
            tries: tries, crashes: crashes, since: now())
        let who = name(delegation.persona)
        let tool = toolDisplayName(backend)
        let error = Self.errorSentence(lastError)
        let what: String
        switch why {
        case .refused:
            what = "\(tool) answered \(who)'s last \(Self.triesWords(tries)) with an error, so the court has stopped trying. It said: \(error)"
        case .lengthLimit:
            what = "\(tool) cut \(who)'s reply off at its length limit on the last of \(Self.triesWords(tries)), so the court has stopped trying. It said: \(error)"
        case .crashing:
            if let crashes {
                what =
                    "\(who)'s sessions on \(tool) ended abruptly \(crashes) times within \(Self.spanWords(crashLoop.within)), counting all its tasks there, so the court holds this task rather than start it again. This task had \(Self.triesWords(tries)). The last end said: \(error)"
            } else {
                what = "\(who)'s session on \(tool) ended abruptly on the last of this task's \(Self.triesWords(tries)), so the court has stopped trying. It said: \(error)"
            }
        }
        note(
            .sarathi, what + " The task waits, with its work so far kept. Move it to another tool, wait and try again, or stop it, from its card.",
            orderID: delegation.orderID, delegationID: id)
        announceStuckTasks()
        refreshCourt()
        let (orderID, title) = (delegation.orderID, Self.stuckTitle(why, who: who, tool: tool, isCrashLoop: crashes != nil))
        Task { await deliverStuck(title: title, orderID: orderID, delegationID: id) }
    }

    /// "1 try", "3 tries".
    static func triesWords(_ tries: Int) -> String { tries == 1 ? "1 try" : "\(tries) tries" }

    /// A span of time in words: "3 minutes", "45 seconds".
    static func spanWords(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        guard whole >= 60, whole % 60 == 0 else { return whole == 1 ? "1 second" : "\(whole) seconds" }
        return whole == 60 ? "1 minute" : "\(whole / 60) minutes"
    }

    /// The notification's title for a held task.
    static func stuckTitle(_ why: StuckTask.Why, who: String, tool: String, isCrashLoop: Bool) -> String {
        switch why {
        case .crashing where !isCrashLoop: "\(who)'s session on \(tool) ended abruptly on its last try"
        case .refused: "\(tool) keeps refusing \(who)'s task"
        case .lengthLimit: "\(tool) keeps cutting \(who)'s reply off at its length limit"
        case .crashing: "\(who) keeps crashing on \(tool)"
        }
    }

    private func deliverStuck(title: String, orderID: String, delegationID: String) async {
        let posted = await dispatch.deliverStuckTask(title: title, orderID: orderID, identifier: "stuck:\(delegationID)")
        note(
            .doot,
            posted ? "Posted a notification: \(title)." : "Could not post a notification; the held task is shown on its card in the window.",
            orderID: orderID)
    }

    /// Every held task, as the window shows it, oldest first.
    func stuckTaskList() -> [StuckTask] {
        stuckHolds.sorted { ($0.value.since, $0.key) < ($1.value.since, $1.key) }.map { id, hold in
            StuckTask(
                orderID: hold.orderID, delegationID: id, persona: hold.persona, backend: hold.backend, why: hold.why,
                lastError: hold.lastError, tries: hold.tries, crashes: hold.crashes,
                crashSpan: hold.crashes == nil ? nil : crashLoop.within, movableTo: toolsToMoveTo(hold.persona, leaving: hold.backend),
                since: hold.since, triesAgainAt: hold.triesAgainAt)
        }
    }

    /// The held tasks, oldest first.
    func stuckDelegations() -> [Delegation] {
        stuckTaskList().compactMap { delegations[$0.delegationID] }
    }

    func announceStuckTasks() {
        emit(.stuckTasksChanged(stuckTaskList()))
    }

    /// Lets go of a held task: it is no longer held, and any wait is called off.
    @discardableResult
    func releaseStuck(_ id: String) -> StuckHold? {
        guard let hold = stuckHolds.removeValue(forKey: id) else { return nil }
        hold.wait?.cancel()
        announceStuckTasks()
        return hold
    }

    /// Why a held task was stopped, as MANTRI reads it after the King's own reason.
    func stuckStopNote(_ id: String) -> String? {
        guard let hold = stuckHolds[id] else { return nil }
        let tool = toolDisplayName(hold.backend)
        let error = Self.errorSentence(hold.lastError)
        switch hold.why {
        case .refused: return "It had been held because \(tool) answered every try with an error: \(error)"
        case .lengthLimit: return "It had been held because \(tool) cut its reply off at its length limit: \(error)"
        case .crashing where hold.crashes != nil:
            return "It had been held because \(name(hold.persona))'s sessions on \(tool) kept ending abruptly: \(error)"
        case .crashing: return "It had been held because its session on \(tool) ended abruptly on its last try: \(error)"
        }
    }

    // MARK: - The King's choices

    /// Whether `id` is a held task that can still be taken up: at work, its order going on, with no session.
    private func isHeldAndFree(_ id: String) -> Delegation? {
        guard takesUpWork, stuckHolds[id] != nil, let delegation = delegations[id], delegation.status == .running,
            endings[delegation.orderID] == nil, tasks[id] == nil, !landing.contains(id)
        else { return nil }
        return delegation
    }

    /// The King chose to wait: the held task tries again on its tool after
    /// `stuckWait`, with as many tries as it had at first.
    func waitOnStuckTask(delegationID id: String) {
        guard let delegation = isHeldAndFree(id), var hold = stuckHolds[id] else {
            emit(.notice("That task is no longer held, so there is nothing to wait for."))
            return
        }
        guard hold.triesAgainAt == nil else { return }
        let delay = stuckWait
        hold.triesAgainAt = now().addingTimeInterval(delay)
        hold.wait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.stuckWaitEnded(id)
        }
        stuckHolds[id] = hold
        let minutes = Int((delay / 60).rounded(.up))
        let when = delay < 60 ? "in a moment" : minutes == 1 ? "in a minute" : "in \(minutes) minutes"
        note(
            .sarathi, "The King chose to wait. \(name(delegation.persona)) tries again on \(toolDisplayName(hold.backend)) \(when).",
            orderID: delegation.orderID, delegationID: id)
        announceStuckTasks()
        refreshCourt()
    }

    private func stuckWaitEnded(_ id: String) {
        guard let delegation = isHeldAndFree(id), let hold = stuckHolds[id], hold.triesAgainAt != nil else { return }
        releaseStuck(id)
        taskRetries[id] = nil
        memberCrashes[Self.crashKey(hold.persona, hold.backend)] = nil
        if let gone = folderGone(for: delegation) {
            closeDelegation(delegation, as: .failed, result: gone, tellMantri: true)
            return
        }
        note(
            delegation.persona, "Trying the task again on \(toolDisplayName(hold.backend)), after the wait the King chose.",
            orderID: delegation.orderID, delegationID: id)
        carryOn(delegation, after: resumable[id], resuming: Self.retryMessage)
        refreshCourt()
    }

    /// Carries a held task on to another tool, at the King's word: afresh
    /// there, with a summary of the work so far.
    func moveStuckTask(delegationID id: String, to backendID: BackendID) {
        guard let delegation = isHeldAndFree(id), let hold = stuckHolds[id] else {
            emit(.notice("That task is no longer held, so it was not moved."))
            return
        }
        guard let persona = court.persona(delegation.persona), let target = registry.backend(backendID) else {
            emit(.notice("There is no tool named \(backendID.rawValue) in this app."))
            return
        }
        guard target.id != hold.backend else {
            emit(.notice("The task is held on \(target.displayName) already. Wait and try again there, or move it to another tool."))
            return
        }
        if let refusal = policyRefusal(for: persona, on: target) {
            emit(.notice(refusal))
            return
        }
        let away = ToolSwitch(from: hold.backend, to: target.id, why: .keptFailing)
        let previous = resumable[id] ?? ResumePoint(sessionID: nil, backend: hold.backend, accountID: nil)
        guard nothingLeft(on: target.id) == nil, let place = resolvePlace(for: persona, on: target, after: previous, away: away)
        else {
            emit(.notice("\(target.displayName) has no account that can take the task now, so \(name(delegation.persona)) is still held."))
            return
        }
        releaseStuck(id)
        taskRetries[id] = nil
        note(.sarathi, "The King moved the task to \(target.displayName).", orderID: delegation.orderID, delegationID: id)
        if let failure = startTask(delegation, after: previous, resuming: Self.retryMessage, chosen: place) {
            closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
        }
        refreshCourt()
    }
}

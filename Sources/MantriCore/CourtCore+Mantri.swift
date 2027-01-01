import CourtContract
import Foundation

/// MANTRI's side of the court: hearing the inbox one turn at a time, and
/// carrying out the court's tools when a turn calls them.
extension CourtCore {
    /// Starts MANTRI's next turn, if there is something to tell and MANTRI is free.
    ///
    /// Called whenever that may have changed. Everything waiting for one
    /// order is told in one turn; orders are heard oldest first.
    func pump() {
        guard turn == nil, !shuttingDown, recovered, readiness.isReady else { return }
        var waiting: [CourtStore.InboxItem] = []
        persist { waiting = try store.waitingInbox() }
        guard
            let first = waiting.first(where: {
                orders[$0.orderID] != nil && endings[$0.orderID] == nil && retryWaits[$0.orderID] == nil
            }),
            let order = orders[first.orderID]
        else { return }
        startTurn(for: order, items: waiting.filter { $0.orderID == order.id }, after: lastConversation(of: order))
    }

    /// Where MANTRI's last conversation in the order's folder was held, if there was one.
    private func lastConversation(of order: Order) -> ResumePoint? {
        var conversation: CourtStore.Conversation?
        persist { conversation = try store.conversation(forWorkspace: order.workspacePath) }
        return conversation.map { ResumePoint(sessionID: $0.sessionID, backend: $0.backend, accountID: $0.accountID) }
    }

    /// Starts MANTRI's turn on the order. `previous` is where MANTRI's last
    /// conversation in the folder was held; `lost` is set when that
    /// conversation turned out not to exist any more, and is replaced on the
    /// same account, with a handoff brief. `toldBefore` is set when a turn
    /// that was told the same ended with an error.
    private func startTurn(
        for order: Order, items: [CourtStore.InboxItem], after previous: ResumePoint?, lost: ResumePoint? = nil,
        why: String = "the earlier conversation could not be found", toldBefore: Bool = false
    ) {
        if let gone = folderGone(order.workspacePath) {
            end(order.id, as: .failed, reason: gone + Self.chooseFolderAgain)
            return
        }
        let resolution: Resolution
        if let lost, let backendID = lost.backend, let backend = registry.backend(backendID),
            let account = account(id: lost.accountID ?? BackendAccount.ordinary(backendID).id)
        {
            resolution = .fresh(
                SessionPlace(backend: backend, account: account),
                handoff: Handoff(
                    fromBackend: backendID, fromAccount: account.id, reason: why))
        } else if let resolved = resolvePlace(for: court.orchestrator, after: previous, mayChangeTool: mayChangeTool(order.id)) {
            resolution = resolved
        } else {
            end(order.id, as: .failed, reason: nobodySignedIn(on: backend(for: .mantri)))
            return
        }
        let place = resolution.place
        if let refusal = policyRefusal(for: court.orchestrator, on: place.backend) {
            end(order.id, as: .failed, reason: "Stopped for safety: \(refusal)")
            return
        }
        var sessionID: String?
        var handoff: CourtStore.HandoffRecord?
        // Said once for the order, the first time MANTRI runs away from its own tool in it.
        let switched = resolution.away.flatMap {
            noteSwitch($0, persona: .mantri, orderID: order.id, key: Self.switchKey(order: order.id))
        }
        switch resolution {
        case .resume(_, let id, _):
            sessionID = id
        case .fresh(_, let wanted?, _):
            handoff = writeMantriHandoff(for: order, handoff: wanted, to: place)
            let why =
                switched.map { "\($0) A new conversation starts there, on \(place.account.label)." }
                ?? "Starting a new conversation on \(place.backend.displayName) (\(place.account.label)): \(wanted.reason)."
            note(.mantri, why + " \(name(.mantri)) is given a summary of the work so far from the court's records.", orderID: order.id)
        case .fresh(_, nil, _):
            break
        }
        if let switched, handoff == nil { note(.mantri, switched, orderID: order.id) }

        var message = items.map(\.text).joined(separator: "\n\n")
        if toldBefore || turnRetries[order.id, default: 0] > 0 {
            // The last turn on this ended with an error, perhaps after it
            // had given out work. What it was told is told again.
            message =
                "[Court note] Your last turn on this ended with an error before it finished, so what it was told is "
                + "told again. Any work you gave out in it still stands, and its results will be brought to you. "
                + "Ask for the court's status before giving anything out again.\n\n"
                + message
        } else if items.contains(where: { $0.delegationID == nil }),
            delegations.values.contains(where: { $0.orderID == order.id })
        {
            // An order is told once. If it is being told again, the turn that
            // first heard it was cut short by a quit after it had given out work.
            message =
                "[Court note] The court was closed while you were handling this order. The work you had already "
                + "given out for it still stands, and its results will be brought to you. Do not give it out again.\n\n"
                + message
        }
        // The King's directions come with each order the King gives, not with what the court hands back.
        if items.contains(where: { $0.delegationID == nil }), let directions = directionsForMantri(in: order.workspacePath) {
            message = directions + "\n\n" + message
        }
        // What the King did in the folder since MANTRI last heard comes last,
        // so it is read after anything older that it changes.
        var news: [CourtStore.FolderNews] = []
        persist { news = try store.waitingNews(inWorkspace: order.workspacePath) }
        if !news.isEmpty { message += "\n\n" + Self.newsWords(news) }
        let attached = attachmentsForMantri(of: order, items: items)
        if let attached { message = attached.words + "\n\n" + message }
        if let handoff { message = handoff.text + "\n\n" + message }
        var request = SessionRequest(
            persona: court.orchestrator, message: message, folder: URL(fileURLWithPath: order.workspacePath),
            resumeSessionID: sessionID, account: place.account, model: chosenModel(on: place.backend.id))
        request.attachments = attached?.files ?? []
        request.attachmentPolicy = .orchestrator
        let run: SessionRun
        do {
            run = try place.backend.run(request)
        } catch {
            end(order.id, as: .failed, reason: "The order could not be sent: \(error)")
            return
        }
        noteUse(of: place.account)
        recordToolUse(on: place, request: request, away: resolution.away, orderID: order.id, delegationID: nil)

        let started = MantriTurn(
            orderID: order.id, items: items, news: news, run: run, backend: place.backend.id, accountID: place.account.id,
            handoffID: handoff?.id, resumed: sessionID != nil)
        turn = started
        supervisor.begin(
            key: Supervisor.orchestratorKey, orderID: order.id, delegationID: nil, persona: .mantri, at: moment())
        let hearsResults = items.contains { $0.delegationID != nil }
        set(
            .mantri, .working, hearsResults ? "Reading what the court handed back" : "Considering the order",
            orderID: order.id)
        refreshCourt()

        let token = started.token
        Task {
            for await event in run.events {
                await self.handleTurn(event, token: token)
            }
        }
    }

    /// Keeps word of what the King did in the folder at `path`, for MANTRI
    /// to hear with its next turn there. It wakes no turn of its own: an
    /// order that is over is not taken up again to hear it.
    func tellMantriLater(_ text: String, in path: String) {
        persist { try store.addNews(CourtStore.FolderNews(id: UUID().uuidString, workspacePath: path, text: text, createdAt: now())) }
    }

    /// How a turn tells MANTRI the news of its folder.
    static func newsWords(_ news: [CourtStore.FolderNews]) -> String {
        "[Court news] Since you last heard from the court, the King has done this in the working folder, oldest first. "
            + "It is how things stand now, whatever an earlier message said:\n"
            + news.map { "- \($0.text)" }.joined(separator: "\n")
    }

    /// Whether MANTRI's part in an order may still go on on another tool: it moves to one once.
    private func mayChangeTool(_ orderID: String) -> Bool {
        !switchedTools.contains(Self.switchKey(order: orderID))
    }

    private func handleTurn(_ event: SessionEvent, token: UUID) async {
        guard var current = turn, current.token == token else { return }
        let orderID = current.orderID
        observe(event, key: Supervisor.orchestratorKey, session: token, persona: .mantri, orderID: orderID, delegationID: nil)

        switch event {
        case .started(let sessionID, let tools, let sandboxed):
            if let failure = confinementFailure(of: court.orchestrator, on: current.backend, tools: tools, sandboxed: sandboxed) {
                current.guardFailure = failure
                turn = current
                current.run.stop()
                return
            }
            if let order = orders[orderID] {
                persist {
                    try store.saveSessionID(
                        sessionID, forWorkspace: order.workspacePath, at: now(), backend: current.backend,
                        accountID: current.accountID)
                }
            }
            if let handoffID = current.handoffID {
                persist { try store.markHandoffConsumed(id: handoffID, at: now()) }
            }

        case .saying(.orchestrator, let text):
            showDraft(text, key: Supervisor.orchestratorKey, persona: .mantri, orderID: orderID)

        case .said(.orchestrator, let text):
            current.lastWords = text
            record(.mantri, .said, text, orderID: orderID)
            endDraft(key: Supervisor.orchestratorKey)

        case .toolCalled(let callID, let tool, let arguments):
            let run = current.run
            carryOut(tool, arguments, orderID: orderID, turn: token) { answer, isError in
                run.answer(callID, answer, isError)
            }

        case .toolUsed(.orchestrator, let tool, _):
            // The court's own tools arrive as `toolCalled`. Anything else
            // means MANTRI has a tool it was never given. Do not carry on.
            let offered = registry.backend(current.backend)?.offeredToolNames(for: court.orchestrator) ?? []
            guard !offered.contains(tool) else { break }
            current.guardFailure = "Stopped for safety: \(name(.mantri)) tried to use \(tool) directly."
            turn = current
            current.run.stop()
            return

        case .delegated, .toolUsed(.delegate, _, _):
            current.guardFailure = "Stopped for safety: \(name(.mantri)) started a helper the court does not know."
            turn = current
            current.run.stop()
            return

        case .toolRefused(_, let reason):
            record(.mantri, .refused, reason, orderID: orderID)

        case .conversationLost:
            current.conversationLost = true

        case .summarised(let tokens):
            note(.mantri, Self.summarisedWords(name(.mantri), tokensBefore: tokens), orderID: orderID)

        case .contextFull:
            current.contextFull = true

        case .signedOut:
            current.signedOut = true

        case .sandboxUnavailable(let said):
            current.guardFailure = Self.unconfinedFailure(said: said)

        case .roomObserved(let room):
            observeRoom(room, accountID: current.accountID)
            if room.limitReached { current.reachedLimit = true }

        case .turnResult(let text, let isError):
            current.lastResult = (text, isError)
            // A stretch that ended part-way through a message never finishes it.
            endDraft(key: Supervisor.orchestratorKey)

        case .ended(let exitCode, let errorOutput):
            turn = current
            endDraft(key: Supervisor.orchestratorKey)
            // A tool the turn called is carried out in full before the
            // turn's end is acted on: a task whose folder git is still
            // making belongs to this turn until it is started or given up.
            for preparation in preparing.values where preparation.turn == token {
                await preparation.work.value
            }
            await finishTurn(exitCode: exitCode, errorOutput: errorOutput)
            return

        case .said(.delegate, _), .saying(.delegate, _), .delegateStarted, .delegateRejected, .delegateFinished, .heartbeat,
            .inputAcknowledged, .toolStarted, .toolReturned, .launched:
            break
        }
        turn = current
    }

    /// MANTRI's session is gone: decide what that means for the order.
    private func finishTurn(exitCode: Int32, errorOutput: String) async {
        guard let ended = turn else { return }
        turn = nil
        stopWatching(key: Supervisor.orchestratorKey)
        let orderID = ended.orderID
        if ended.signedOut { noteSignedOut(accountID: ended.accountID) }

        // Quitting: what the turn was telling MANTRI stays in the inbox for the next launch.
        guard !shuttingDown, let order = orders[orderID] else {
            refreshCourt()
            return
        }
        guard endings[orderID] == nil else {
            settleEnding(of: orderID)
            refreshCourt()
            pump()
            return
        }

        // A conversation that can no longer be continued (its transcript was
        // removed, say) must not block the King: start a fresh one, once.
        if ended.resumed, ended.conversationLost {
            persist { try store.forgetSession(forWorkspace: order.workspacePath) }
            note(.mantri, "The earlier conversation could not be continued, so this order starts a new one.", orderID: orderID)
            startTurn(
                for: order, items: ended.items, after: nil,
                lost: ResumePoint(sessionID: nil, backend: ended.backend, accountID: ended.accountID))
            return
        }
        // Its conversation in this folder is full: it goes on in a new one,
        // from a summary of the court's records, unless this turn already began from one.
        if ended.contextFull, ended.handoffID == nil {
            persist { try store.forgetSession(forWorkspace: order.workspacePath) }
            // Starting it says why, and that MANTRI is given a summary of the work so far.
            startTurn(
                for: order, items: ended.items, after: nil,
                lost: ResumePoint(sessionID: nil, backend: ended.backend, accountID: ended.accountID), why: Self.contextFullReason)
            return
        }
        if let guardFailure = ended.guardFailure {
            end(orderID, as: .failed, reason: guardFailure)
            return
        }
        // Nobody is signed in there any more, which no wait will mend: the
        // turn moves to an account that is signed in, if there is one.
        if ended.signedOut {
            let previous = lastConversation(of: order)
            if resolvePlace(for: court.orchestrator, after: previous, mayChangeTool: mayChangeTool(orderID)) != nil {
                startTurn(for: order, items: ended.items, after: previous, toldBefore: true)
            } else {
                end(orderID, as: .failed, reason: nobodySignedIn(on: backend(for: .mantri), accountID: ended.accountID))
            }
            return
        }
        /// Why a turn that left nothing to go on with ends the order.
        func failure() -> String {
            if let result = ended.lastResult, result.isError, !result.text.isEmpty { return result.text }
            if !errorOutput.isEmpty { return errorOutput }
            let tool = registry.backend(ended.backend)?.displayName ?? ended.backend.rawValue
            return "\(tool) ended without a report (exit code \(exitCode))."
        }
        // Every account of MANTRI's tool is at its limit: the turn goes on at
        // once, and once per order, on another tool that can take it, if the
        // King allows that. What it was telling MANTRI is told again there.
        if ended.reachedLimit, ended.lastResult?.isError != false {
            let previous = lastConversation(of: order)
            if case .fresh(let place, _, _?)? = resolvePlace(
                for: court.orchestrator, after: previous, mayChangeTool: mayChangeTool(orderID)),
                place.backend.id != ended.backend
            {
                startTurn(for: order, items: ended.items, after: previous, toldBefore: true)
                return
            }
        }
        // A turn can fail for reasons that pass in seconds: the service is
        // busy, a limit is reached, the connection drops. It is tried again
        // after a pause; what it was telling MANTRI stays in the inbox.
        guard let result = ended.lastResult, !result.isError else {
            retryOrFail(order, reason: failure())
            return
        }
        // Only the turn that closes the order owes the King words. A turn
        // that gave out work, or heard one result while others are still
        // to come, has ended well even if MANTRI said nothing in it.
        let text = [result.text, ended.lastWords ?? ""].first { !$0.isEmpty }

        // MANTRI has heard these. If that cannot be written down they would
        // be told again without end, so the order stops here instead.
        var stillOwed = false
        let written = persist {
            try store.markDelivered(ended.items, at: now())
            try store.markDelivered(ended.news, at: now())
            stillOwed = try store.waitingInbox().contains { $0.orderID == orderID }
        }
        guard written else {
            end(orderID, as: .failed, reason: "The court's records could not be written, so the order cannot go on.")
            return
        }
        turnRetries[orderID] = nil
        // The order goes on while any of its tasks is at work, or has a result MANTRI has not heard.
        guard tasksAtWork(on: orderID).isEmpty, !stillOwed else {
            refreshCourt()
            pump()
            return
        }
        // Nothing is at work and nothing is left to tell, so no later turn
        // can speak for this one: without words there is no report.
        guard let text else {
            end(orderID, as: .failed, reason: failure())
            return
        }

        // The King hears of work that went on on another tool.
        let told = switchesNote(for: orderID).map { text + "\n\n" + $0 } ?? text
        let report = Report(id: UUID().uuidString, orderID: orderID, text: told, createdAt: now())
        persist { try store.save(report) }
        close(order, as: .reported, failure: nil)
        emit(.reportArrived(report))
        pump()
        await deliver(report, for: order)
    }

    /// Tries a failed turn again after a pause, or fails the order once
    /// every try has been used.
    private func retryOrFail(_ order: Order, reason: String) {
        if let gone = folderGone(order.workspacePath) {
            end(order.id, as: .failed, reason: gone + Self.chooseFolderAgain)
            return
        }
        let tried = turnRetries[order.id, default: 0]
        guard tried < turnRetryDelays.count else {
            turnRetries[order.id] = nil
            let tool = backend(for: .mantri)
            // A reply cut off at a length limit is named as that, not as an error in general.
            var reason = Self.isLengthLimit(reason) ? "\(tool.displayName) cut the reply off at its length limit: \(reason)" : reason
            if let freeAt = everyAccountResting(on: tool.id) {
                if let last = reason.last, !".!?…".contains(last) { reason += "." }
                reason +=
                    " Every \(tool.displayName) account is at its usage limit; the first one frees up "
                    + "\(Self.describeTime(freeAt, from: now())). Give the order again then."
            }
            end(order.id, as: .failed, reason: reason)
            return
        }
        turnRetries[order.id] = tried + 1
        let trouble =
            Self.isLengthLimit(reason)
            ? "\(backend(for: .mantri).displayName) cut this turn's reply off at its length limit: " : "This turn ended with an error: "
        note(.mantri, trouble + retryWords(after: reason, tried: tried), orderID: order.id)
        let orderID = order.id
        retryWaits[orderID] = afterPause(tried: tried) { await $0.retryWaitEnded(orderID) }
        refreshCourt()
        // Another order's turn need not wait for this one's pause.
        pump()
    }

    static let chooseFolderAgain = " Choose it again, then give the order again."

    /// What went wrong and when it is tried again, as the King reads it
    /// when `tried` tries have been used already.
    func retryWords(after reason: String, tried: Int) -> String {
        let delay = turnRetryDelays[tried]
        let when = delay < 1 ? "in a moment" : "in \(Int(delay.rounded(.up))) seconds"
        // The tool's own words seldom end a sentence; this one is closed before the next begins.
        var error = ClaudeStreamParser.shorten(reason, to: 200)
        if let last = error.last, !".!?…".contains(last) { error += "." }
        return "\(error) Trying again \(when) (\(tried + 1) of \(turnRetryDelays.count))."
    }

    /// Runs `next` once the pause before the next try is over, unless the wait is cancelled first.
    func afterPause(tried: Int, _ next: @escaping @Sendable (CourtCore) async -> Void) -> Task<Void, Never> {
        let delay = turnRetryDelays[tried]
        return Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            await next(self)
        }
    }

    private func retryWaitEnded(_ orderID: String) {
        guard retryWaits.removeValue(forKey: orderID) != nil else { return }
        pump()
        refreshCourt()
    }

    // MARK: - The court's tools

    /// What MANTRI is told when a tool it called has been carried out.
    typealias ToolAnswer = @Sendable (_ text: String, _ isError: Bool) -> Void

    private static let orderStoppedAnswer = "This order has been stopped. No more work can be given out for it."

    /// Carries out a tool that MANTRI called in the turn `token`, and tells
    /// MANTRI the outcome through `answer`. Every tool answers before this
    /// returns, except a `delegate` that needs a folder made first: that
    /// one answers when git has made it.
    private func carryOut(
        _ tool: CourtTool, _ arguments: [String: String], orderID: String, turn token: UUID, answer: @escaping ToolAnswer
    ) {
        func argument(_ name: String) -> String {
            (arguments[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        switch tool {
        case .delegate:
            delegate(
                to: argument("to"), summary: argument("summary"), brief: argument("brief"), orderID: orderID, turn: token,
                answer: answer)
        case .courtStatus:
            answer(courtStatus(), false)
        case .steer:
            let (text, isError) = steer(taskID: argument("task"), instruction: argument("instruction"), orderID: orderID)
            answer(text, isError)
        case .report, .ask, .propose:
            answer("That tool is for the members of the court, not for \(name(.mantri)).", true)
        case .github:
            answer(
                "That tool is for the members of the court, not for \(name(.mantri)). Give the GitHub work to a member: "
                    + "they can ask the King to run it.", true)
        }
    }

    private func delegate(
        to: String, summary: String, brief: String, orderID: String, turn token: UUID, answer: @escaping ToolAnswer
    ) {
        guard let order = orders[orderID], endings[orderID] == nil else {
            return answer(Self.orderStoppedAnswer, true)
        }
        guard let personaID = court.agent(named: to), let persona = court.persona(personaID) else {
            let members = court.agents.map(\.info.id.rawValue).joined(separator: ", ")
            return answer("There is no court member \"\(to)\" to give work to. Give it to one of: \(members).", true)
        }
        if let refusal = addressedRefusal(for: order, to: personaID) {
            return answer(refusal, true)
        }
        guard !brief.isEmpty else {
            return answer("The brief is empty. \(persona.info.name) sees only the brief, so it must say what is wanted.", true)
        }
        if let refusal = taskLimitRefusal(for: orderID) {
            return answer(refusal, true)
        }

        let id = newTaskID()
        // Named now, while MANTRI's tasks are given out one after another, so the numbers follow that order.
        var key: String?
        persist { key = try store.takeTaskKey(in: order.workspacePath) }
        let delegation = Delegation(
            id: id, orderID: orderID, persona: personaID,
            summary: summary.isEmpty ? ClaudeStreamParser.shorten(brief, to: 80) : summary, brief: brief,
            status: .running, folder: order.workspacePath, startedAt: now(), key: key)

        guard persona.worksInOwnCopy else {
            let (text, isError) = begin(delegation, in: nil, with: persona)
            return answer(text, isError)
        }
        // Git makes the folder off the actor, so the court carries on
        // meanwhile and MANTRI is answered when the folder is there.
        let stop = GitStop()
        let work = Task {
            await self.giveOwnCopy(to: delegation, with: persona, of: order, turn: token, stop: stop, answer: answer)
        }
        preparing[id] = Preparation(orderID: orderID, turn: token, work: work, stop: stop)
    }

    /// Why no more work may be given out now, if a task limit says so.
    /// What MANTRI is told; the King is told once per order and limit.
    private func taskLimitRefusal(for orderID: String) -> String? {
        let given =
            delegations.values.filter { $0.orderID == orderID }.count
            + preparing.values.filter { $0.orderID == orderID }.count
        let atWork = tasks.count + preparing.count + taskRetryWaits.count
        let refusal: String
        let notice: String
        let key: String
        if given >= taskLimits.perOrder {
            key = "\(orderID):perOrder"
            refusal =
                "Refused: this order has already given out \(given) tasks, the most one order may. No more work can be "
                + "given out for it. Wait for the tasks still at work, then report to the King what was done and what is left undone."
            notice =
                "This order reached the limit of \(taskLimits.perOrder) tasks, so \(name(.mantri)) can give out no more for it. "
                + "MANTRI_MAX_TASKS_PER_ORDER changes the limit."
        } else if atWork >= taskLimits.atOnce {
            key = "\(orderID):atOnce"
            let next =
                tasksAtWork(on: orderID).isEmpty && !preparing.values.contains { $0.orderID == orderID }
                ? "None of them is this order's, so tell the King this work could not be started now and can be given "
                    + "again once the court is less busy."
                : "Give it out again when a result of this order's is brought to you, or tell the King what is left undone."
            refusal =
                "Refused: \(atWork) tasks are already at work across the court, the most that may run at once, so this task "
                + "was not started. " + next
            notice =
                "\(atWork) tasks are at work at once, the limit, so a task \(name(.mantri)) gave out was refused. "
                + "MANTRI_MAX_TASKS_AT_ONCE changes the limit."
        } else {
            return nil
        }
        if limitsNoted.insert(key).inserted {
            emit(.notice(notice))
            note(.sarathi, notice, orderID: orderID)
        }
        return refusal
    }

    /// Makes the task's own copy of the King's folder, then starts the task
    /// in it. `token` is the turn of MANTRI's that gave it out; `nil` for a
    /// part of a plan, which starts only while it is still waiting.
    func giveOwnCopy(
        to delegation: Delegation, with persona: CourtDefinition.Persona, of order: Order, turn token: UUID?,
        stop: GitStop, answer: ToolAnswer
    ) async {
        let (id, orderID) = (delegation.id, delegation.orderID)
        let workspace = Workspace(url: URL(fileURLWithPath: order.workspacePath))
        let (folder, git) = (worktreesFolder, git)
        // A later task of an order whose earlier work waits for the King builds on it.
        let held = heldWorkToBuildOn(for: order)
        let base = held.map { HeldBase(branch: $0.merge.branch, startedFrom: $0.startedFrom.map(CheckedOut.init(recorded:))) }
        // Told as it happens, and in order: the first commit of a large folder takes long.
        let (news, teller) = AsyncStream<Workspace.FirstCommitNews>.makeStream()
        async let making = offActor {
            defer { teller.finish() }
            return Result {
                try workspace.prepareWorktree(taskID: id, under: folder, git: git, stop: stop, buildingOn: base) { teller.yield($0) }
            }
        }
        for await item in news { note(.sarathi, Self.words(for: item), orderID: orderID) }
        let made = await making
        // Still this task's until the function returns: see `Preparation`.
        defer { preparing[id] = nil }

        let worktree: TaskWorktree
        do {
            worktree = try made.get()
        } catch is GitStop.Stopped {
            return answer(Self.orderStoppedAnswer, true)
        } catch {
            // An order that ended meanwhile has its last word already.
            if orders[orderID] != nil {
                note(.mantri, "\(persona.info.name) could not be given a folder to work in: \(error)", orderID: orderID)
            }
            return answer("\(persona.info.name) could not be given a folder to work in: \(error)", true)
        }
        // While git worked the order may have been stopped or the court may
        // have begun to close. Then the task is not started, and the copy,
        // which nothing has been written to, is taken away again.
        let stillWanted = token.map { turn?.token == $0 } ?? (delegations[id]?.status == .waiting)
        guard stillWanted, orders[orderID] != nil, endings[orderID] == nil, !shuttingDown else {
            await offActor { workspace.abandon(worktree.root, branch: worktree.branch, git: git) }
            return answer(Self.orderStoppedAnswer, true)
        }

        var delegation = delegation
        delegation.folder = worktree.url.path
        delegation.branch = worktree.branch
        let builtOn = held.flatMap { held in
            worktree.builtOn.map { BuiltOn(delegationID: held.merge.delegationID, commit: $0) }
        }
        // Held work it could not start from, so MANTRI does not take it for there.
        let missed = held.flatMap { worktree.builtOn == nil ? $0.merge.delegationID : nil }
        let (text, isError) = begin(
            delegation, in: worktree, builtOn: builtOn, notBuiltOn: missed, with: persona, tellsMantriOfFailure: token == nil)
        answer(text, isError)
    }

    /// What the King is told of the first use of the working folder.
    private static func words(for news: Workspace.FirstCommitNews) -> String {
        switch news {
        case .began(let makingRepository):
            return (makingRepository
                ? "The working folder is not a git repository, so it is being made one, with a first commit of what is in it."
                : "The working folder's git repository has no commit yet, so a first one is being made of what is in it.")
                + " This can take a while for a large folder."
        case .made(let madeRepository, let leftOut):
            let made =
                madeRepository
                ? "The working folder is now a git repository, with a first commit of what was in it."
                : "The working folder's git repository now has a first commit of what was in it."
            guard !leftOut.isEmpty else { return made }
            let names = leftOut.prefix(8).joined(separator: ", ") + (leftOut.count > 8 ? ", and \(leftOut.count - 8) more" : "")
            return made
                + " Left out, as commonly secret or generated: \(names). They are still in the folder, but tasks do not see "
                + "them, except for installed dependencies. The repository's .git/info/exclude holds the rules."
        case .copying:
            return "The task's own copy of the working folder is being made. This too can take a while for a large folder."
        }
    }

    /// What the King is told of the installed dependencies in a task's copy; `nil` if there are none to tell of.
    static func words(for dependencies: CopiedDependencies) -> String? {
        func list(_ names: [String]) -> String {
            names.prefix(8).joined(separator: ", ") + (names.count > 8 ? ", and \(names.count - 8) more" : "")
        }
        var sentences: [String] = []
        if !dependencies.copied.isEmpty {
            sentences.append("Installed dependencies made available in the task's copy: \(list(dependencies.copied)).")
        }
        if !dependencies.secrets.isEmpty {
            sentences.append("Left out of them, as commonly secret: \(list(dependencies.secrets)).")
        }
        if !dependencies.leftOut.isEmpty {
            sentences.append(
                "Not available in the task's copy: \(list(dependencies.leftOut.map { "\($0.folder), because \($0.reason)" })).")
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// Puts a task on record and starts its session. Returns what MANTRI is
    /// told. With `tellsMantriOfFailure`, for a task no call of MANTRI's is
    /// waiting on, a task that cannot start ends telling MANTRI so.
    func begin(
        _ delegation: Delegation, in worktree: TaskWorktree?, builtOn: BuiltOn? = nil, notBuiltOn missed: String? = nil,
        with persona: CourtDefinition.Persona, tellsMantriOfFailure: Bool = false
    ) -> (String, isError: Bool) {
        let (id, orderID, personaID) = (delegation.id, delegation.orderID, delegation.persona)
        guard
            persist({
                try store.save(
                    delegation, worktreeRoot: worktree?.root.path, startedFrom: worktree?.startedFrom?.recorded,
                    builtOn: builtOn?.recorded)
            })
        else {
            return ("The task could not be written to the court's records, so it was not started.", true)
        }
        delegations[id] = delegation
        worktreeRoots[id] = worktree?.root.path
        startPoints[id] = worktree?.startedFrom
        builtOns[id] = builtOn
        if builtOn != nil, let count = worktree?.commitsNotInCopy, count > 0 { commitsNotInCopy[id] = count }
        if let empty = worktree?.repositoriesLeftEmpty, !empty.isEmpty { repositoriesLeftEmpty[id] = empty }
        dependencies[id] = worktree?.dependencies
        emit(.delegationChanged(delegation))
        record(personaID, .assigned, delegation.summary, orderID: orderID, delegationID: id)

        if let failure = startTask(delegation, after: nil) {
            closeDelegation(delegation, as: .failed, result: failure, tellMantri: tellsMantriOfFailure)
            return ("\(persona.info.name) could not be started on the task: \(failure)", true)
        }

        var answer =
            "Task \(id)\(Self.kingsName(delegation)) is with \(persona.info.name), who works on it alone from here. "
            + "The result will be brought to you as a message when it is ready; there is no need to wait or to check."
        if let hold = roomHolds[id] {
            answer += " It waits for room on this Mac before it starts (\(hold.wait.short)), and starts by itself once there is room."
        }
        if let count = commitsNotInCopy[id], let below = builtOn?.delegationID {
            answer += " Its copy starts from task \(below)'s work, which waits for the King. " + Self.commitsNotInCopySentence(count)
        }
        if let missed {
            answer +=
                " Task \(missed)'s work, which waits for the King, is not in this task's copy: what is checked out in the "
                + "King's folder is no longer what it started from."
        }
        if worktree?.leftUncommittedChangesBehind == true {
            let warning =
                "The working folder has changes that are not committed. This task starts from the last commit and does not see them."
            note(personaID, warning, orderID: orderID, delegationID: id)
            answer += " Tell the King: \(warning)"
        }
        if let empty = repositoriesLeftEmpty[id] {
            let warning =
                "The working folder holds git repositories of their own (\(Workspace.examples(of: empty))). Their files are not in "
                + "the task's copy, so this task cannot see or change them. To work on one, choose it as the working folder."
            note(personaID, warning, orderID: orderID, delegationID: id)
            answer += " Tell the King: \(warning)"
        }
        if let words = dependencies[id].flatMap(Self.words(for:)) {
            note(personaID, words, orderID: orderID, delegationID: id)
        }
        return (answer, false)
    }

    /// The name the King sees a task by, as MANTRI is told it beside the task's id, since the King may use it.
    static func kingsName(_ delegation: Delegation) -> String {
        delegation.key.map { " (known to the King as \($0))" } ?? ""
    }

    private func courtStatus() -> String {
        let atWork = tasks.values
            .compactMap { delegations[$0.delegationID] }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let beingBroughtIn = landing.compactMap { delegations[$0] }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let betweenTries = tasksBetweenTries()
        let parked = delegations.values.filter { isParked($0.id) }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let signingIn = tasksWaitingForSignIn()
        let interrupted = delegations.values.filter { isInterrupted($0.id) }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let held = stuckDelegations()
        let waitingParts = delegations.values.filter { $0.status == .waiting }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        guard
            !atWork.isEmpty || !beingBroughtIn.isEmpty || !betweenTries.isEmpty || !parked.isEmpty || !signingIn.isEmpty
                || !interrupted.isEmpty || !held.isEmpty || !waitingParts.isEmpty
        else {
            return "No task is running."
        }

        let flagged = Dictionary(
            supervisor.flags.compactMap { flag in flag.delegationID.map { ($0, flag) } }, uniquingKeysWith: { first, _ in first })
        var lines = ["Running now:"]
        for delegation in beingBroughtIn {
            lines.append("- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", work being brought in")
        }
        for delegation in betweenTries {
            lines.append(
                "- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", about to be tried again after an error")
        }
        for delegation in parked {
            lines.append(
                "- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", waiting for the King's answer to "
                    + "\"\(openQuestion(of: delegation.id)?.title ?? "")\"; it carries on once the King answers")
        }
        for delegation in signingIn {
            let tool = signInHolds[delegation.id].flatMap { registry.backend($0.backend)?.displayName } ?? "its tool"
            lines.append(
                "- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", waiting for the King to sign in to "
                    + "\(tool), with no session at work; it carries on once the King signs in or moves it to another tool")
        }
        for delegation in held {
            let tool = stuckHolds[delegation.id].map { toolDisplayName($0.backend) } ?? "its tool"
            lines.append(
                "- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", held because "
                    + "\(tool) kept failing it, with no session at work; the King decides whether it moves to another tool, waits "
                    + "and tries again, or stops")
        }
        for delegation in interrupted {
            lines.append(
                "- task \(delegation.id): \(name(delegation.persona)), \"\(delegation.summary)\", interrupted by the King, with no "
                    + "session at work; it carries on at the King's word")
        }
        for delegation in waitingParts {
            lines.append(
                "- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", a step of "
                    + "an approved plan, not started: it starts by itself once \(waitWords(delegation) ?? "what it waits for") is merged")
        }
        for delegation in atWork {
            var line =
                "- task \(delegation.id)\(Self.kingsName(delegation)): \(name(delegation.persona)), \"\(delegation.summary)\", "
                + "at work for \(Int(now().timeIntervalSince(delegation.startedAt))) seconds"
            if let order = orders[delegation.orderID] {
                line += ", for the order \"\(ClaudeStreamParser.shorten(order.text, to: 80))\""
            }
            if let question = openQuestion(of: delegation.id) {
                line += ". It is waiting for the King's answer to \"\(question.title)\", asked on its card"
            } else if let flag = flagged[delegation.id] {
                line += ". \(name(.sarathi)) has flagged it: no word for \(flag.quietSeconds) seconds"
            } else if let latest = latestLine[delegation.id], latest != delegation.summary {
                line += ". Latest: \(latest)"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Sends `instruction` to a running task, for MANTRI's turn on `orderID`.
    private func steer(taskID: String, instruction: String, orderID: String) -> (String, isError: Bool) {
        guard !instruction.isEmpty else {
            return ("The instruction is empty.", true)
        }
        // An order the King gave to one member alone cannot reach another member through a task already at work.
        if let order = orders[orderID], let part = delegations[taskID],
            let refusal = addressedRefusal(for: order, to: part.persona)
        {
            return (refusal, true)
        }
        guard !landing.contains(taskID) else {
            return ("Task \(taskID) has already finished its work. Its result is on its way to you.", true)
        }
        if roomHolds[taskID] != nil, taskRetryWaits[taskID] != nil {
            return (
                "Task \(taskID) has not started yet: it waits for room on this Mac. It is told its brief when it starts; "
                    + "send the instruction again then.", true)
        }
        guard taskRetryWaits[taskID] == nil else {
            return ("Task \(taskID) is about to be tried again after an error. Send the instruction again in a minute.", true)
        }
        if isParked(taskID), let question = openQuestion(of: taskID) {
            return (
                "Task \(taskID) is waiting for the King's answer to \"\(question.title)\", with no session at work. It "
                    + "carries on once the King answers on its card; send the instruction again then.", true)
        }
        if let hold = stuckHolds[taskID] {
            return (
                "Task \(taskID) is held because \(toolDisplayName(hold.backend)) kept failing it, with no session at work. "
                    + "The King decides on its card whether it moves to another tool, waits and tries again, or stops.", true)
        }
        if signInHolds[taskID] != nil {
            return (
                "Task \(taskID) is waiting for the King to sign in to its tool, with no session at work. It carries on once "
                    + "the King signs in or moves it to another tool; send the instruction again then.", true)
        }
        // The King interrupted it, so the King says when it goes on, not MANTRI.
        if delegations[taskID]?.status == .running, delegations[taskID]?.interruptedAt != nil {
            return (
                "Task \(taskID) was interrupted by the King and waits for the King's word. It carries on once the King "
                    + "tells it something on its card; send the instruction again then.", true)
        }
        if let part = delegations[taskID], part.status == .waiting {
            return (
                "Task \(taskID) has not started: it waits for \(waitWords(part) ?? "earlier steps") to be merged. It is told "
                    + "its brief when it starts; send the instruction again then.", true)
        }
        guard let session = tasks[taskID], let delegation = delegations[taskID], endings[delegation.orderID] == nil else {
            return ("No running task has the id \"\(taskID)\". \(courtStatus())", true)
        }
        guard session.run.send("A new instruction from \(name(.mantri)), while you work:\n\n\(instruction)") else {
            return ("Task \(taskID) has already finished its work. Its result is on its way to you.", true)
        }
        record(delegation.persona, .steered, instruction, orderID: delegation.orderID, delegationID: taskID)
        return ("\(name(delegation.persona)) has been sent the instruction and will take it in at the next step of the work.", false)
    }

    /// A short id that no task has had.
    func newTaskID() -> String {
        while true {
            let id = String(UUID().uuidString.prefix(8)).lowercased()
            var taken = delegations[id] != nil || preparing[id] != nil
            persist { taken = try taken || store.delegationExists(id) }
            if !taken { return id }
        }
    }
}

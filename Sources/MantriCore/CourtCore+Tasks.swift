import CourtContract
import Foundation

/// The court members' side: each task as a session of its own, what
/// becomes of its work when it ends, and taking work up again after a quit.
extension CourtCore {
    /// What a task is told when it is taken up again after the app was closed.
    static let resumeMessage =
        "The court was closed while you were at work on this task, and has now reopened. "
        + "Carry on from where you stopped. When the work is done, hand it back with the report tool."

    /// What a task is told when its last session ended with an error and it is tried again.
    static let retryMessage =
        "Your last session on this task ended with an error before the work was handed back. What you had done still "
        + "stands. Carry on from where you stopped. When the work is done, hand it back with the report tool."

    /// Why a task the King stopped on its own did not finish, as MANTRI and the King read it.
    static let stoppedByKingReason = "The King stopped this task before it finished."
    /// The same, when the King hands the task back to MANTRI from its card.
    static let handedBackReason =
        "The King stopped this task before it finished and hands it back to you. Give it out again, as it was or "
        + "changed, if the work is still needed."
    /// The same, when the King discards the task from its card.
    static let discardedReason =
        "The King stopped this task before it finished and does not want it done. Do not give it out again."

    /// The same, when the task was waiting for a sign-in that nobody could give.
    static func signInNeededReason(tool: String) -> String {
        "This task was stopped before it finished because nobody is signed in to \(tool), the tool it runs on, and nobody "
            + "can sign in now. Do not give it out again until the King has signed in to \(tool)."
    }

    static func stopReason(_ intent: TaskStopIntent?, tool: String = "its tool") -> String {
        switch intent {
        case nil: stoppedByKingReason
        case .giveBack: handedBackReason
        case .discard: discardedReason
        case .signInNeeded: signInNeededReason(tool: tool)
        }
    }

    /// Stops one task at the King's word and leaves the rest of its order at
    /// work. Once its session is gone MANTRI is told it did not finish, and
    /// what the King wants done about it when `intent` says.
    func stopTask(delegationID id: String, intent: TaskStopIntent? = nil) {
        // A court that only looks is not the one running the task. A task
        // whose work is being brought in has already finished.
        if takesUpWork, let part = delegations[id], part.status == .waiting, orders[part.orderID] != nil,
            endings[part.orderID] == nil
        {
            return dropWaitingPart(part)
        }
        guard takesUpWork, let delegation = delegations[id], delegation.status == .running,
            orders[delegation.orderID] != nil, endings[delegation.orderID] == nil, !landing.contains(id)
        else { return }
        guard var session = tasks[id] else {
            // Recorded as at work but with no session yet (left by the last
            // launch and not yet taken up): there is nothing to wait for.
            // Or waiting for a sign-in, or between tries.
            note(.sarathi, "Stopping the task.", orderID: delegation.orderID, delegationID: id)
            let tool = signInHolds[id].flatMap { registry.backend($0.backend)?.displayName } ?? backend(for: delegation.persona).displayName
            // One the court had stopped trying: MANTRI hears why, after the King's own reason.
            let result = [Self.stopReason(intent, tool: tool), stuckStopNote(id)].compactMap { $0 }.joined(separator: " ")
            closeDelegation(delegation, as: .stopped, result: result, tellMantri: true)
            return
        }
        guard !session.stoppedByKing else { return }
        note(.sarathi, "Stopping the task.", orderID: delegation.orderID, delegationID: id)
        session.stoppedByKing = true
        session.stopIntent = intent
        tasks[id] = session
        session.run.stop()
    }

    /// What a task is told when the King has it tried again after it failed or was stopped.
    static let kingRetryMessage =
        "The King asked for this task to be tried again. What you had done before still stands in your folder. Carry "
        + "on from where you stopped, or begin again where that is better. When the work is done, hand it back with the "
        + "report tool."

    /// What MANTRI is told a task handed back when the King closed it as
    /// done before its member did. `lastWords` is what the member last
    /// said, when it said anything.
    static func closedAsDoneResult(lastWords: String?) -> String {
        let closed =
            "The King closed this task as done before it was handed back. Whatever it had written is brought in as it stands."
        guard let lastWords, !lastWords.isEmpty else { return closed }
        return closed + " Its last words were:\n\n" + lastWords
    }

    /// Ends one running task as done at the King's word. Its session is
    /// stopped, and once it is gone what it wrote is brought in as if it had
    /// handed the work back; MANTRI is told the King closed it. A task with
    /// no session now (between tries, or waiting for the King's answer after
    /// a relaunch) is brought in at once.
    func closeTaskAsDone(delegationID id: String) {
        guard takesUpWork, let delegation = delegations[id], delegation.status == .running,
            let order = orders[delegation.orderID], endings[delegation.orderID] == nil, !landing.contains(id)
        else { return }
        guard var session = tasks[id] else {
            note(.sarathi, "Closing the task as done, at the King's word.", orderID: order.id, delegationID: id)
            // At once, so that a try that was due cannot start it again while its work is brought in.
            landing.insert(id)
            taskRetryWaits.removeValue(forKey: id)?.cancel()
            // Nor can a sign-in, or a move to another tool, or the end of a wait the King chose.
            if signInHolds.removeValue(forKey: id) != nil { announceSignInWaits() }
            releaseStuck(id)
            let result = Self.closedAsDoneResult(lastWords: nil)
            persist { try store.saveHandedBack(result, forDelegation: id) }
            Task { await bringInAndClose(delegation, of: order, result: result) }
            return
        }
        guard !session.stoppedByKing, !session.closedByKing else { return }
        note(.sarathi, "Closing the task as done, at the King's word.", orderID: order.id, delegationID: id)
        session.closedByKing = true
        tasks[id] = session
        session.run.stop()
    }

    /// Starts a task of a running order again that failed or that the King
    /// stopped, in the folder it worked in, at the King's word. It carries
    /// on the conversation it was in where it can. Says why not, as a
    /// notice, when it cannot.
    func retryTask(delegationID id: String) {
        guard takesUpWork else { return }
        // An order that has ended keeps its tasks only in the records.
        guard let delegation = delegations[id], let order = orders[delegation.orderID], endings[order.id] == nil else {
            emit(.notice("That task's order has ended, so the task cannot start again. Follow the order up instead."))
            return
        }
        guard delegation.status == .failed || delegation.status == .stopped, tasks[id] == nil, !landing.contains(id) else {
            return
        }
        if let gone = folderGone(for: delegation) {
            emit(.notice("\(name(delegation.persona)) cannot try \"\(delegation.summary)\" again: \(gone)"))
            return
        }
        let atWork = tasks.count + preparing.count + taskRetryWaits.count
        guard atWork < taskLimits.atOnce else {
            emit(
                .notice(
                    "\(atWork) tasks are at work at once, the limit, so \"\(delegation.summary)\" cannot start again now. "
                        + "Try again once one of them has ended."))
            return
        }
        var again = delegation
        again.status = .running
        again.result = nil
        again.endedAt = nil
        again.outcome = nil
        guard persist({ try store.save(again) }) else { return }
        delegations[id] = again
        retriedByKing.insert(id)
        emit(.delegationChanged(again))
        // Its folder is in use again, so it is no longer one kept aside.
        if worktreeRoots[id] != nil { announceKeptWorktrees() }
        note(
            again.persona,
            delegation.status == .failed ? "Trying the task again, at the King's word." : "Starting the task again, at the King's word.",
            orderID: order.id, delegationID: id)
        carryOn(again, after: resumable[id], resuming: Self.kingRetryMessage)
    }

    /// Starts a session on `delegation`. Returns why it could not, if it could not.
    ///
    /// `previous` is where the task's last session ran, for a task taken up
    /// again; `lost` is set when that session's conversation turned out
    /// not to exist any more, and is replaced on the same account. A session
    /// that starts fresh in place of one it cannot continue is opened with
    /// a handoff brief. One that continues is told `resuming`. A task whose
    /// member's tool has nothing left may go on on another tool, once: see
    /// `resolvePlace`. `chosen` is where the King moved it, for a task that
    /// waited for a sign-in.
    ///
    /// A task whose member runs commands does not start while this Mac is
    /// short of room, while another waits for room ahead of it, or just
    /// after another started: it waits, and starts once there is room again
    /// (see `CourtCore+Room`). That is not a failure, so `nil` is returned.
    func startTask(
        _ delegation: Delegation, after previous: ResumePoint?, lost: ResumePoint? = nil, why: String = CourtCore.lostReason,
        resuming: String = CourtCore.resumeMessage, chosen: Resolution? = nil
    ) -> String? {
        let start = TaskStart(previous: previous, lost: lost, why: why, resuming: resuming, chosen: chosen)
        if let short = roomShortage(for: delegation) {
            return holdForRoom(delegation, short: short, start: start)
        }
        tookRoom(delegation)
        return startTaskNow(delegation, start)
    }

    /// Why a task starts afresh in place of a conversation it was to continue, by default.
    static let lostReason = "its earlier conversation could not be found"
    /// Why a session starts afresh in place of one whose conversation filled up.
    static let contextFullReason = "its conversation came to hold as much as its model can take"
    /// How many times one task may go on in a new session after its
    /// conversation filled up. Past that the task fails as any other error does.
    static let mostFreshStarts = 3

    /// The note the King sees when a session's conversation was summarised.
    static func summarisedWords(_ who: String, tokensBefore tokens: Int?) -> String {
        let size = tokens.map { " (about \(Self.roughly($0)) tokens)" } ?? ""
        return "\(who)'s conversation had grown long\(size), so it was summarised to make room. The work carries on."
    }

    /// 182,400 as "182,000"; small numbers as they are.
    static func roughly(_ count: Int) -> String {
        let rounded = count >= 10_000 ? (count / 1_000) * 1_000 : count
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: rounded)) ?? String(rounded)
    }

    /// How a task is to start, as `startTask` was asked.
    struct TaskStart {
        var previous: ResumePoint?
        var lost: ResumePoint?
        var why: String
        var resuming: String
        var chosen: Resolution?
    }

    /// Starts a session on `delegation` now, whatever the room on this Mac.
    func startTaskNow(_ delegation: Delegation, _ start: TaskStart) -> String? {
        let (previous, lost, resuming, chosen) = (start.previous, start.lost, start.resuming, start.chosen)
        guard let persona = court.persona(delegation.persona), let folder = delegation.folder else {
            return "The task has no court member or no folder."
        }
        let resolution: Resolution
        if let chosen {
            resolution = chosen
        } else if let lost, let backendID = lost.backend, let backend = registry.backend(backendID),
            let account = account(id: lost.accountID ?? BackendAccount.ordinary(backendID).id)
        {
            resolution = .fresh(
                SessionPlace(backend: backend, account: account),
                handoff: Handoff(fromBackend: backendID, fromAccount: account.id, reason: start.why))
        } else if let resolved = resolvePlace(for: persona, after: previous, mayChangeTool: mayChangeTool(delegation)) {
            resolution = resolved
        } else {
            return nobodySignedIn(on: backend(for: persona.info.id))
        }
        let place = resolution.place
        // Whatever the tool: in WSL2 a command that can start a Windows
        // program can act outside any sandbox. Checked when a session would
        // start, not when a tool is chosen, so the King's choices still stand.
        if persona.changesFiles, let refusal = windowsPrograms.refusal(for: persona.info.name) {
            return "Stopped for safety: \(refusal)"
        }
        if let refusal = policyRefusal(for: persona, on: place.backend) {
            return "Stopped for safety: \(refusal)"
        }
        warnOnce(for: persona, on: place.backend, orderID: delegation.orderID)

        var sessionID: String?
        var handoff: CourtStore.HandoffRecord?
        var message = openingMessage(for: delegation)
        // Said once for the task, the first time it runs away from its member's own tool.
        let switched = resolution.away.flatMap {
            noteSwitch($0, persona: delegation.persona, orderID: delegation.orderID, key: Self.switchKey(task: delegation.id))
        }
        switch resolution {
        case .resume(_, let id, _):
            sessionID = id
            message = resuming
        case .fresh(_, let wanted?, _):
            handoff = writeTaskHandoff(for: delegation, handoff: wanted, to: place)
            if let handoff { message = handoff.text + "\n\n" + message }
            let why =
                switched.map { "\($0) It starts afresh there, on \(place.account.label)." }
                ?? "Starting the task in a new session on \(place.backend.displayName) (\(place.account.label)): \(wanted.reason)."
            note(
                delegation.persona, why + " It is given a summary of the work so far from the court's records.",
                orderID: delegation.orderID, delegationID: delegation.id)
        case .fresh(_, nil, _):
            break
        }
        if let switched, handoff == nil {
            note(delegation.persona, switched, orderID: delegation.orderID, delegationID: delegation.id)
        }
        if sessionID == nil, let given = standingNote(for: delegation) {
            note(delegation.persona, given, orderID: delegation.orderID, delegationID: delegation.id)
        }
        // The King's answer to a question its last session could not be told.
        if let answer = takePendingAnswer(for: delegation.id) { message += "\n\n" + answer }
        // What the King wrote on its card while it had no session.
        if let held = heldWordsMessage(for: delegation) { message += "\n\n" + held }
        var request = SessionRequest(
            persona: persona, message: message, folder: URL(fileURLWithPath: folder), resumeSessionID: sessionID,
            account: place.account, model: chosenModel(on: place.backend.id))
        if let kingsFolder = orders[delegation.orderID]?.workspacePath, kingsFolder != folder {
            request.kingsFolder = URL(fileURLWithPath: kingsFolder)
        }
        // A session that continues its conversation has been handed them already.
        if sessionID == nil { request.attachments = attachmentsForTask(delegation) }
        let run: SessionRun
        do {
            run = try place.backend.run(request)
        } catch {
            return "\(error)"
        }
        commitHeldWords(for: delegation)
        noteUse(of: place.account)
        recordToolUse(
            on: place, request: request, away: resolution.away, orderID: delegation.orderID, delegationID: delegation.id)
        // Written now, so a task taken up again returns to this account even
        // if its session never got as far as starting a conversation.
        persist { try store.savePlace(backend: place.backend.id, accountID: place.account.id, forDelegation: delegation.id) }
        resumable[delegation.id] = ResumePoint(sessionID: sessionID, backend: place.backend.id, accountID: place.account.id)

        let session = TaskSession(
            delegationID: delegation.id, run: run, backend: place.backend.id, accountID: place.account.id,
            handoffID: handoff?.id, resumed: sessionID != nil)
        tasks[delegation.id] = session
        // A task with a session at work is no longer interrupted, however
        // that session came to start: taken up at the King's word, or with
        // the King's answer to a question.
        if var current = delegations[delegation.id], current.interruptedAt != nil {
            current.interruptedAt = nil
            delegations[delegation.id] = current
            persist { try store.save(current) }
            emit(.delegationChanged(current))
        }
        supervisor.begin(
            key: delegation.id, orderID: delegation.orderID, delegationID: delegation.id, persona: delegation.persona,
            at: moment())
        latestLine[delegation.id] = delegation.summary
        lastActiveTask[delegation.persona] = delegation.id
        refreshCourt()

        let (id, token) = (delegation.id, session.token)
        Task {
            for await event in run.events {
                await self.handleTask(event, id: id, token: token)
            }
        }
        return nil
    }

    /// Whether a task may still go on on another tool: it moves to one once.
    func mayChangeTool(_ delegation: Delegation) -> Bool {
        !switchedTools.contains(Self.switchKey(task: delegation.id))
    }

    /// What a task's session is first told: for a member that works in a
    /// copy of the King's folder, where it is and what that means for the
    /// paths in the brief and in its answer; the folder's rules and the
    /// King's directions (see `standingForTask`); and the brief.
    func openingMessage(for delegation: Delegation) -> String {
        ([placeNote(for: delegation)].compactMap { $0 } + standingForTask(delegation) + [delegation.brief])
            .joined(separator: "\n\n")
    }

    /// Where a task in its own copy works, and how its work is handed back. `nil` for a task in the King's folder.
    private func placeNote(for delegation: Delegation) -> String? {
        guard court.persona(delegation.persona)?.worksInOwnCopy == true, let folder = delegation.folder,
            let kingsFolder = orders[delegation.orderID]?.workspacePath, folder != kingsFolder
        else { return nil }
        let handingBack =
            asksBeforeMerging(in: kingsFolder)
            ? "When you hand back, the court commits your changes on your own branch, and the King reviews them before "
                + "they are merged into the King's folder. In your answer name files by their path inside the folder, not "
                + "by the copy's full path. " + Self.checksAsked
            : "When you hand back, the court moves your changes into the King's folder and removes the copy, so in your "
                + "answer name files by their path inside the folder, not by the copy's full path. " + Self.checksAsked
        let builtOn =
            builtOns[delegation.id] == nil
            ? ""
            : " Your copy starts from the work of an earlier task of this order, or of an order it follows up, which waits "
                + "for the King to merge it: that work is in your copy, but not yet in the King's folder."
                + (commitsNotInCopy[delegation.id].map { " " + Self.commitsNotInCopySentence($0) } ?? "")
        return """
            [Court note] You are working in \(folder). It is your own copy of the King's working folder, \(kingsFolder), \
            made for this task.\(builtOn) Where the brief names a file in the King's folder, use the same file in your copy. \
            \(handingBack)\
            \(repositoriesLeftEmpty[delegation.id].map { " " + Self.emptyRepositoriesNote($0) } ?? "")\
            \(dependencies[delegation.id].flatMap(Self.words(for:)).map { " " + $0 } ?? "")
            """
    }

    /// What a member that works in a copy is asked to end its answer with,
    /// for the King to read on its Merge card, or on the note of its
    /// delivery when its work is merged without one.
    static let checksAsked =
        "End your answer with a line that starts \"Checked:\" and names what you ran or looked at to be sure the work is "
        + "right, such as tests or a build, and a line that starts \"Not checked:\" and names what you did not or could not "
        + "check. Separate several with semicolons. If the work could go wrong in a way the King should weigh before merging, "
        + "add a line that starts \"Risks:\" and names each, with low, medium or high before it and why after a dash, such as "
        + "\"Risks: high: changes how saved dates are read - older entries may show the wrong day\"."

    /// What is said of the commits the King's folder gained since the held
    /// work a copy was made from began.
    static func commitsNotInCopySentence(_ count: Int) -> String {
        "The King's folder has \(count) \(count == 1 ? "commit" : "commits") made since that work began that \(count == 1 ? "is" : "are") "
            + "not in this copy; they come together when the King merges."
    }

    /// What SENAPATI is told of the folders that are repositories of their own.
    private static func emptyRepositoriesNote(_ folders: [String]) -> String {
        "These folders are git repositories of their own, and their files are not in your copy: \(folders.joined(separator: ", ")). "
            + "Do not write in them: the court cannot bring that into the King's folder. If the work needs them, say so when you hand back."
    }

    private func handleTask(_ event: SessionEvent, id: String, token: UUID) async {
        guard var session = tasks[id], session.token == token, let delegation = delegations[id],
            let persona = court.persona(delegation.persona)
        else { return }
        let orderID = delegation.orderID
        observe(event, key: id, session: token, persona: delegation.persona, orderID: orderID, delegationID: id)
        noteMovedOn(event, task: id, token: token)

        func stopForSafety(_ failure: String) {
            session.guardFailure = failure
            tasks[id] = session
            session.run.stop()
        }

        switch event {
        case .started(let sessionID, let tools, let sandboxed):
            if let failure = confinementFailure(of: persona, on: session.backend, tools: tools, sandboxed: sandboxed) {
                stopForSafety(failure)
                return
            }
            persist { try store.saveSessionID(sessionID, forDelegation: id) }
            resumable[id]?.sessionID = sessionID
            if let handoffID = session.handoffID {
                persist { try store.markHandoffConsumed(id: handoffID, at: now()) }
            }

        case .saying(.orchestrator, let text):
            showDraft(text, key: id, persona: delegation.persona, orderID: orderID, delegationID: id)

        case .said(.orchestrator, let text):
            record(delegation.persona, .said, text, orderID: orderID, delegationID: id)
            endDraft(key: id)

        case .toolCalled(let callID, .github, let arguments):
            tasks[id] = session
            askForGitHubAction(arguments, callID: callID, task: id, session: session, persona: persona)
            return

        case .toolCalled(let callID, let tool, let arguments):
            let result = (arguments["result"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if tool == .ask || tool == .propose {
                tasks[id] = session
                askKing(tool, arguments, callID: callID, delegation: delegation, session: session)
                return
            } else if tool != .report {
                session.run.answer(callID, "That tool is \(name(.mantri))'s, not yours.", true)
            } else if result.isEmpty {
                session.run.answer(callID, "The result is empty. Say what you found or did.", true)
            } else {
                session.reported = result
                // Written at once: from here the task is finished, and a crash
                // before its work is brought in must not lose what it said.
                persist { try store.saveHandedBack(result, forDelegation: id) }
                session.run.answer(callID, "Received. Your work is handed back. End your turn now.", false)
            }

        case .toolUsed(.orchestrator, let tool, let detail):
            // The court's own tools are handled as `toolCalled`.
            let backend = registry.backend(session.backend)
            guard backend?.courtToolNames(for: persona).contains(tool) != true else { break }
            guard backend?.offeredToolNames(for: persona).contains(tool) == true else {
                stopForSafety("Stopped for safety: \(persona.info.name) tried to use \(tool), which it was not given.")
                return
            }
            // Paths inside the task's folder read better without it in front.
            let shown = delegation.folder.map { detail.replacingOccurrences(of: $0 + "/", with: "") } ?? detail
            let named = tool == ContextMode.searchTool ? ContextMode.searchToolShortName : tool
            let text = shown.isEmpty ? named : "\(named): \(shown)"
            record(delegation.persona, .tool, text, orderID: orderID, delegationID: id)
            // The status line stays one short line, however long the command is.
            latestLine[id] = ClaudeStreamParser.shorten(text, to: 200)
            lastActiveTask[delegation.persona] = id
            refreshCourt()

        case .delegated, .toolUsed(.delegate, _, _):
            stopForSafety("Stopped for safety: \(persona.info.name) started a helper the court does not know.")
            return

        case .toolRefused(_, let reason):
            record(delegation.persona, .refused, reason, orderID: orderID, delegationID: id)

        case .conversationLost:
            session.conversationLost = true

        case .summarised(let tokens):
            note(
                delegation.persona, Self.summarisedWords(name(delegation.persona), tokensBefore: tokens), orderID: orderID,
                delegationID: id, lane: .working)

        case .contextFull:
            session.contextFull = true

        case .signedOut:
            session.signedOut = true

        case .sandboxUnavailable(let said):
            session.guardFailure = Self.unconfinedFailure(said: said)

        case .roomObserved(let room):
            observeRoom(room, accountID: session.accountID)
            if room.limitReached { session.reachedLimit = true }

        case .turnResult(let text, let isError):
            session.lastResult = (text, isError)
            // A stretch that ended part-way through a message never finishes it.
            endDraft(key: id)

        case .ended(let exitCode, let errorOutput):
            tasks[id] = session
            endDraft(key: id)
            await finishTask(id, exitCode: exitCode, errorOutput: errorOutput)
            return

        case .launched(let processID, let startTime):
            // Sessions are started leading a group of their own; the group is asked, not assumed, since
            // what is left in it is taken for the task's (`ProcessStatus`).
            let launched = ProcessTree.Entry(pid: processID, parent: 0, group: ProcessTree.group(of: processID), startTime: startTime)
            session.process = launched
            seenProcesses[id, default: []].append(launched)
            if launched.group == processID { seenGroups[id, default: [:]][processID] = ProcessTree.now() }

        case .said(.delegate, _), .saying(.delegate, _), .delegateStarted, .delegateRejected, .delegateFinished, .heartbeat,
            .inputAcknowledged, .toolStarted, .toolReturned:
            break
        }
        tasks[id] = session
    }

    /// The task's session is gone: decide what became of the task.
    private func finishTask(_ id: String, exitCode: Int32, errorOutput: String) async {
        guard let session = tasks.removeValue(forKey: id) else { return }
        withdrawGitHubActions(ofTask: id)
        stopWatching(key: id)
        latestLine[id] = nil
        if session.signedOut { noteSignedOut(accountID: session.accountID) }
        guard let delegation = delegations[id], let order = orders[delegation.orderID] else {
            refreshCourt()
            return
        }

        // The King set the order aside: the task stays on record as at work,
        // with its copy, its conversation and anything it handed back, and
        // goes on from there when the order is taken up again.
        if endings[order.id]?.status == .setAside {
            settleEnding(of: order.id)
            return
        }
        // The King stopped the order, or it failed: nothing more is brought in.
        guard endings[order.id] == nil else {
            closeDelegation(delegation, as: .stopped, result: nil, tellMantri: false)
            settleEnding(of: order.id)
            return
        }
        // The King stopped this task alone. MANTRI hears that it did not
        // finish, as of a task that failed, and the order goes on.
        if session.stoppedByKing, session.reported == nil {
            closeDelegation(delegation, as: .stopped, result: Self.stopReason(session.stopIntent), tellMantri: true)
            return
        }
        // The King closed it as done: what it wrote is brought in as if it had handed the work back.
        if session.closedByKing, session.reported == nil {
            let spoken = session.lastResult.flatMap { $0.isError ? nil : $0.text }
            let result = Self.closedAsDoneResult(lastWords: spoken)
            persist { try store.saveHandedBack(result, forDelegation: id) }
            await bringInAndClose(delegation, of: order, result: result)
            return
        }
        // Quitting before the work was handed back: the task stays recorded
        // as running and is taken up again at the next launch.
        if shuttingDown, session.reported == nil {
            refreshCourt()
            return
        }
        if let guardFailure = session.guardFailure {
            closeDelegation(delegation, as: .failed, result: guardFailure, tellMantri: true)
            return
        }
        // The King interrupted it: the task waits for the King's word, with
        // its conversation and its folder as they are. Nothing is tried again.
        if session.interruptedByKing, session.reported == nil {
            interruptedSessionEnded(session)
            return
        }
        // The conversation it was to continue is gone: start the task over, once.
        if session.reported == nil, session.resumed, session.conversationLost {
            persist { try store.saveSessionID(nil, forDelegation: id) }
            note(
                delegation.persona, "The earlier conversation could not be continued, so the task starts again from its brief.",
                orderID: order.id, delegationID: id)
            let lost = ResumePoint(sessionID: nil, backend: session.backend, accountID: session.accountID)
            if let failure = startTask(delegation, after: nil, lost: lost) {
                closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
            }
            return
        }

        // Its conversation holds as much as the model can take: the task goes
        // on in a new session on the same account, from a summary of the
        // court's records, in the same folder, with what the King said to it.
        if session.reported == nil, session.contextFull, freshStarts[id, default: 0] < Self.mostFreshStarts {
            freshStarts[id, default: 0] += 1
            persist { try store.saveSessionID(nil, forDelegation: id) }
            // Starting it says why, and that it is given a summary of the work so far.
            let full = ResumePoint(sessionID: nil, backend: session.backend, accountID: session.accountID)
            if let failure = startTask(delegation, after: nil, lost: full, why: Self.contextFullReason) {
                closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
            }
            return
        }
        // It filled up again after as many new sessions as it may have. Trying
        // the same full conversation again cannot help, nor can holding it for
        // a wait: the task fails, and MANTRI hears why.
        if session.reported == nil, session.contextFull {
            let said = session.lastResult.flatMap { $0.text.isEmpty ? nil : $0.text }
            closeDelegation(
                delegation, as: .failed, result: said ?? "Its conversation \(Self.contextFullReason).", tellMantri: true)
            return
        }

        // Nobody is signed in to its account any more: the task goes on on
        // one that is signed in, if there is one, and is not tried again there.
        if session.reported == nil, session.signedOut {
            let previous = ResumePoint(sessionID: resumable[id]?.sessionID, backend: session.backend, accountID: session.accountID)
            carryOn(delegation, after: previous)
            return
        }

        // Its account reached its limit before the work was handed back:
        // start the task again, once, on another account that can take it.
        if session.reported == nil, session.reachedLimit, !movedForLimit.contains(id),
            AccountPicker.isCooling(accountUsage[session.accountID], now: now()),
            let next = pickAccount(on: backend(for: delegation.persona).id, for: delegation.persona), next.id != session.accountID, isUsable(next)
        {
            movedForLimit.insert(id)
            let from = account(id: session.accountID)?.label ?? session.accountID
            note(
                delegation.persona,
                "The account the task ran on, \(from), reached its usage limit before the work was handed back, so the "
                    + "task starts again on \(next.label).",
                orderID: order.id, delegationID: id)
            let previous = ResumePoint(sessionID: resumable[id]?.sessionID, backend: session.backend, accountID: session.accountID)
            if let failure = startTask(delegation, after: previous) {
                closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
            }
            return
        }

        // Every account of its tool is at its limit: the task goes on, once,
        // on another tool that can take it, if the King allows that. It
        // starts afresh there, with a handoff brief.
        if session.reported == nil, session.reachedLimit, let persona = court.persona(delegation.persona) {
            let previous = ResumePoint(sessionID: resumable[id]?.sessionID, backend: session.backend, accountID: session.accountID)
            if case .fresh(let place, _, _?)? = resolvePlace(for: persona, after: previous, mayChangeTool: mayChangeTool(delegation)),
                place.backend.id != session.backend
            {
                if let failure = startTask(delegation, after: previous) {
                    closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
                }
                return
            }
        }

        // Only what the member handed back with `report` is a finished task.
        guard let result = session.reported else {
            let reason: String
            if let spoken = session.lastResult, spoken.isError, !spoken.text.isEmpty {
                reason = spoken.text
            } else if !errorOutput.isEmpty {
                reason = errorOutput
            } else {
                reason = "The session ended without handing its work back with the report tool (exit code \(exitCode))."
            }
            // Ended abruptly: the tool never answered the turn, and its process failed. A member that does
            // that again and again in a short time is held, not started again (`CourtCore+Stuck`).
            let crashed = session.lastResult == nil && exitCode != 0
            let crashes = crashed ? countCrash(of: delegation.persona, on: session.backend) : 0
            if crashes >= crashLoop.count {
                if let gone = folderGone(for: delegation) {
                    closeDelegation(delegation, as: .failed, result: gone, tellMantri: true)
                } else {
                    holdStuck(
                        delegation, on: session.backend, why: .crashing, lastError: reason, tries: taskRetries[id, default: 0] + 1,
                        crashes: crashes)
                }
                return
            }
            let mayTryAgain = session.lastResult?.isError != false && !session.reachedLimit
            if mayTryAgain, retry(delegation, reason: reason, on: session.backend) { return }
            // Every try is used: the court stops trying, and holds the task for the King, when the tool
            // refused it or the session ended abruptly. One that simply ended without a word has failed.
            if mayTryAgain, crashed || session.lastResult?.isError == true {
                let why: StuckTask.Why = crashed ? .crashing : Self.isLengthLimit(reason) ? .lengthLimit : .refused
                holdStuck(delegation, on: session.backend, why: why, lastError: reason, tries: taskRetries[id, default: 0] + 1)
                return
            }
            closeDelegation(delegation, as: .failed, result: reason, tellMantri: true)
            return
        }

        await bringInAndClose(delegation, of: order, result: result)
    }

    /// Where the long answers of the court's tools to one task are kept,
    /// beside the court's records, until the task ends. See `LongAnswer`.
    func longAnswerFolder(of delegationID: String) -> URL {
        store.url.deletingLastPathComponent().appendingPathComponent("long-answers", isDirectory: true)
            .appendingPathComponent(delegationID, isDirectory: true)
    }

    /// A court tool's answer to a task, as its session is given it: a long
    /// one is put in a file, if the member can read files. See `LongAnswer`.
    func fitted(_ text: String, for delegationID: String, name: String) -> String {
        guard let persona = delegations[delegationID].flatMap({ court.persona($0.persona) }),
            persona.abilities.contains(.read)
        else { return text }
        return LongAnswer.fit(text, writingTo: longAnswerFolder(of: delegationID).appendingPathComponent(name + ".txt"))
    }

    /// Brings a task's work in and records the task as ended with what it
    /// handed back. `again` is for a task that had handed back when the
    /// last launch ended: see `recover`.
    private func bringInAndClose(_ delegation: Delegation, of order: Order, result: String, again: HandBack? = nil) async {
        // Git does this off the actor, so the court carries on meanwhile.
        // Until it is done the task is neither at work nor ended: `landing`
        // keeps its order from being closed underneath it.
        landing.insert(delegation.id)
        // Taken up again after a quit, the note that says so marks it already.
        if again == nil, worktree(of: delegation) != nil {
            note(
                delegation.persona, "Bringing in the work it handed back.", orderID: order.id, delegationID: delegation.id,
                lane: .merging)
        }
        let (outcome, held, delivery) = await bringIn(delegation, for: order, result: result, again: again)
        landing.remove(delegation.id)
        // The King may have stopped the order while git was at work. The
        // work is where git left it all the same, so the task is recorded
        // as it ended; only MANTRI is no longer told.
        // An order being set aside is still told, when it is taken up again.
        let orderEnding = endings[order.id] != nil
        let orderStopping = orderEnding && endings[order.id]?.status != .setAside
        closeDelegation(delegation, as: .completed, result: result, outcome: outcome, delivery: delivery, tellMantri: !orderStopping)
        // The King stopped the order meanwhile: MANTRI hears where the work went with its next turn in the folder.
        if endings[order.id]?.status == .stopped {
            tellMantriLater(
                "Task \(delegation.id) (\"\(delegation.summary)\") had handed its work back as the King stopped the order \""
                    + ClaudeStreamParser.shorten(order.text, to: 200) + "\", and that work was not stopped: "
                    + (outcome ?? "it had no files of its own to bring in."),
                in: order.workspacePath)
        }
        // Once the task is on record as ended, with what it handed back.
        if held {
            announceWaitingMerges()
            if let merge = waitingMerges().first(where: { $0.delegationID == delegation.id }) {
                Task { await deliverMerge(merge) }
            }
        }
        if orderEnding { settleEnding(of: order.id) }
        // A folder that has held work reviewed has ACHARYA read it now, while it waits for the King.
        if held, reviewsBeforeMerging(in: order.workspacePath) {
            await reviewWork(delegationID: delegation.id, byFolder: true)
        }
    }

    /// Waits, then tries a task again whose session ended with an error: the
    /// service busy, the connection dropped. As for MANTRI's turns, the
    /// waits are `turnRetryDelays`, counted over the whole task. Where the
    /// folder is gone the task ends here instead. Returns `false` when every
    /// try has been used, and the task is then for the caller to end.
    private func retry(_ delegation: Delegation, reason: String, on backend: BackendID) -> Bool {
        let id = delegation.id
        if let gone = folderGone(for: delegation) {
            closeDelegation(delegation, as: .failed, result: gone, tellMantri: true)
            return true
        }
        let tried = taskRetries[id, default: 0]
        guard tried < turnRetryDelays.count else { return false }
        taskRetries[id] = tried + 1
        note(
            delegation.persona, troubleWords(reason, tool: backend) + retryWords(after: reason, tried: tried),
            orderID: delegation.orderID, delegationID: id, lane: .queued)
        taskRetryWaits[id] = afterPause(tried: tried) { await $0.taskRetryWaitEnded(id) }
        refreshCourt()
        return true
    }

    private func taskRetryWaitEnded(_ id: String) {
        // A task that was ended while it waited has no wait any more. One
        // whose order is being wound up is ended with it.
        guard taskRetryWaits.removeValue(forKey: id) != nil, let delegation = delegations[id],
            endings[delegation.orderID] == nil
        else { return }
        if let gone = folderGone(for: delegation) {
            closeDelegation(delegation, as: .failed, result: gone, tellMantri: true)
            return
        }
        note(delegation.persona, "Trying the task again.", orderID: delegation.orderID, delegationID: id, lane: .working)
        carryOn(delegation, after: resumable[id], resuming: Self.retryMessage)
    }

    /// Starts a task's next session, wherever it can run now, or ends the
    /// task if it cannot.
    ///
    /// With nobody signed in to its tool the task waits for the King, its
    /// work kept, until the King signs in or moves it to another tool (see
    /// `holdForSignIn`). Unless MANTRI's own tool is the one signed out:
    /// then nobody can hear of the task, and the order fails with it.
    func carryOn(_ delegation: Delegation, after previous: ResumePoint?, resuming: String = CourtCore.resumeMessage) {
        guard let persona = court.persona(delegation.persona),
            resolvePlace(for: persona, after: previous, mayChangeTool: mayChangeTool(delegation)) == nil
        else {
            if let failure = startTask(delegation, after: previous, resuming: resuming) {
                closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
            }
            return
        }
        if case .notSignedIn = readiness {
            let reason = nobodySignedIn(on: backend(for: delegation.persona), accountID: previous?.accountID)
            closeDelegation(delegation, as: .failed, result: reason, tellMantri: false)
            end(delegation.orderID, as: .failed, reason: reason)
            return
        }
        holdForSignIn(delegation, after: previous, resuming: resuming)
    }

    /// Why a task cannot be tried again where it was working, if it cannot:
    /// the King's folder is gone, or the task's own copy of it.
    func folderGone(for delegation: Delegation) -> String? {
        if let kingsFolder = orders[delegation.orderID]?.workspacePath, let gone = folderGone(kingsFolder) { return gone }
        guard let folder = delegation.folder, FileManager.default.fileExists(atPath: folder) else { return Self.taskFolderGone }
        return nil
    }

    static let taskFolderGone = "The folder this task was working in is gone."

    /// Records a finished task's files and brings them into the King's
    /// working folder. Returns what happened, in words; `nil` for a task
    /// that works in the folder itself and has nothing to bring in. In a
    /// folder that asks before merging the files are committed and held on
    /// the task's branch instead, with `held` set (see `CourtCore+Merges`).
    ///
    /// What became of the files is written to the records before the
    /// task's copy is removed, so that a crash while git removes it leaves
    /// the task to be recorded as it was brought in. `again` goes on from
    /// how far the last launch got: see `Workspace.landAgain`.
    ///
    /// Work merged or kept aside on its own, without a Merge card, comes
    /// back with its `Delivery`, for the King to see what was delivered.
    ///
    /// The git work runs off the actor. Nothing here reads the court's
    /// state after the wait; the caller does.
    private func bringIn(
        _ delegation: Delegation, for order: Order, result: String, again: HandBack? = nil
    ) async -> (outcome: String?, held: Bool, delivery: Delivery?) {
        guard let worktree = worktree(of: delegation) else { return (nil, false, nil) }
        let workspace = Workspace(url: URL(fileURLWithPath: order.workspacePath))
        let git = git
        if let broughtIn = again?.broughtIn {
            // Only a folder the court made is ever deleted by hand.
            let ours = worktree.root.standardizedFileURL.path.hasPrefix(worktreesFolder.standardizedFileURL.path + "/")
            await offActor { ours ? workspace.removeWhatIsLeft(of: worktree, git: git) : workspace.remove(worktree, git: git) }
            return (broughtIn, false, nil)
        }
        let message = Self.commitMessage(
            summary: delegation.summary, taskID: delegation.id, by: name(delegation.persona), order: order.text)
        let resuming = again != nil
        let asks = asksBeforeMerging(in: order.workspacePath)
        let (leftOut, landed, files, baseWaits) = await offActor {
            // Asked first: bringing the work in removes the copy these are in.
            let leftOut = workspace.filesLeftOut(of: worktree, git: git)
            // Work built on held work that is not in the folder holds it too: it is not merged without the King's word.
            let baseWaits = worktree.builtOn.map { !workspace.holds($0, git: git) } ?? false
            let landed = Result {
                if asks || baseWaits { return try workspace.hold(worktree, message: message, git: git, again: resuming) }
                return resuming
                    ? try workspace.landAgain(worktree, message: message, git: git)
                    : try workspace.land(worktree, message: message, git: git, removing: false)
            }
            // What held work changes, for the King to see before it is merged; what other work changed, once it is.
            let landing = try? landed.get()
            let files =
                landing?.heldCommit != nil
                ? (try? workspace.changes(of: worktree, git: git)) ?? []
                : landing?.delivered != nil ? (try? workspace.delivered(worktree, git: git)) ?? [] : []
            return (leftOut, landed, files, baseWaits)
        }
        let landing: Landing
        do {
            landing = try landed.get()
        } catch let gone as Workspace.CopyGone {
            return (gone.description, false, nil)
        } catch {
            return ("The work could not be recorded (\(error)). The files are kept in \(worktree.root.path).", false, nil)
        }
        var outcome = Self.describe(landing, of: worktree, leftOut: leftOut)
        if let commit = landing.heldCommit {
            recordWaitingMerge(of: delegation, commit: commit, files: files, result: result)
            if let below = builtOns[delegation.id], baseWaits {
                if let earlier = waitingMergeRecords().first(where: { $0.merge.delegationID == below.delegationID }) {
                    outcome +=
                        " It was built on the work of task \(below.delegationID) (\(earlier.merge.summary)), which waits too: "
                        + "merging this brings both in, and discarding that one discards this as well."
                } else {
                    outcome +=
                        " It was built on the work of task \(below.delegationID), which was not merged into the King's folder, and "
                        + "this branch holds that work too: merging this brings it in as well."
                }
                if !asks {
                    outcome +=
                        " The folder no longer asks before merging, but this is held all the same, so that work is not merged "
                        + "without the King's word."
                }
            }
        }
        if landing.removesCopy {
            persist { try store.saveBroughtIn(outcome, forDelegation: delegation.id) }
            await offActor { workspace.remove(worktree, git: git) }
        }
        let notes = MergeNotes(reading: result)
        let delivery = landing.delivered.map { way, commit in
            Delivery(
                way: way, byKing: false, workspacePath: order.workspacePath, branch: worktree.branch, commit: commit, files: files,
                checked: notes.checked, notChecked: notes.notChecked, at: now())
        }
        return (outcome, landing.heldCommit != nil, delivery)
    }

    /// What became of a task's files, in words. `leftOut` are those the
    /// King's ignore rules keep out of every commit.
    static func describe(_ landing: Landing, of worktree: TaskWorktree, leftOut: [String]) -> String {
        var ignored = ""
        if !leftOut.isEmpty {
            ignored = " Not brought in, because the folder's ignore rules leave them out: \(Workspace.examples(of: leftOut)). "
        }
        let gone = "They went with the task's copy; if they matter, they must be made again in a place that is not ignored."
        switch landing {
        case .unchanged:
            return "No files were changed." + (ignored.isEmpty ? "" : ignored + gone)
        case .landed(let commit, let target):
            return landedText(commit, target) + (ignored.isEmpty ? "" : ignored + gone)
        case .kept(let commit, let reason):
            return
                "The work is recorded as commit \(commit) on branch \(worktree.branch), but it could not be brought into "
                + "the King's working folder (\(reason)). It is kept in \(worktree.root.path)."
        case .held(let commit):
            return
                "The work is recorded as commit \(commit) on branch \(worktree.branch) and has not been merged into the "
                + "King's working folder: the folder asks before merging, so it waits on a Merge card for the King to merge "
                + "or discard it. It is kept in \(worktree.root.path) until then. Until it is merged, and while the folder asks, "
                + "the next task you give out for this order starts from the newest work of this order that waits like "
                + "this, so it builds on it, and so does a task of a follow-up the King adds to this order; tasks of other "
                + "orders start from the King's folder and do not see it."
        case .leftInCopy(let folders, let rest):
            let apart =
                "Changes were made in \(Workspace.examples(of: folders)), which is or holds a separate git repository, so they "
                + "could not be recorded or brought in. They are kept only in the task's copy, \(worktree.url.path): "
                + "copy them from there by hand if they are wanted."
            switch rest {
            case .unchanged:
                return apart + " No other files were changed." + (ignored.isEmpty ? "" : ignored + "They are in the copy too.")
            case .landed(let commit, let target):
                return landedText(commit, target) + " But not all of it: " + apart
                    + (ignored.isEmpty ? "" : ignored + "They are in the copy too.")
            case .kept, .held, .leftInCopy: return describe(rest, of: worktree, leftOut: leftOut) + " " + apart
            }
        }
    }

    private static func landedText(_ commit: String, _ target: CheckedOut) -> String {
        "The work is recorded as commit \(commit) and is now in the King's working folder, on \(target.description)."
    }

    func worktree(of delegation: Delegation) -> TaskWorktree? {
        guard let root = worktreeRoots[delegation.id], let folder = delegation.folder, let branch = delegation.branch else {
            return nil
        }
        return TaskWorktree(
            url: URL(fileURLWithPath: folder), root: URL(fileURLWithPath: root), branch: branch,
            leftUncommittedChangesBehind: false, startedFrom: startPoints[delegation.id], builtOn: builtOns[delegation.id]?.commit)
    }

    /// Writes a task's end to the records. With `tellMantri`, what became of
    /// it goes into the inbox, so MANTRI hears of it in a turn of its own.
    func closeDelegation(
        _ delegation: Delegation, as status: DelegationStatus, result: String?, outcome: String? = nil, delivery: Delivery? = nil,
        tellMantri: Bool
    ) {
        taskApprovals[delegation.id] = nil
        var delegation = delegation
        delegation.status = status
        delegation.result = result
        delegation.endedAt = now()
        delegation.outcome = outcome
        delegation.delivery = delivery
        delegation.interruptedAt = nil
        // Unfinished work in a task's own copy is never thrown away.
        if outcome == nil, status != .completed, let worktree = worktree(of: delegation),
            FileManager.default.fileExists(atPath: worktree.root.path)
        {
            delegation.outcome = "Whatever was written is kept in \(worktree.root.path), on branch \(worktree.branch)."
        }
        delegations[delegation.id] = delegation
        withdrawQuestions(of: delegation)
        returnWordsNotGiven(to: delegation)
        handedBack[delegation.id] = nil
        taskRetries[delegation.id] = nil
        taskRetryWaits.removeValue(forKey: delegation.id)?.cancel()
        forgetWaits(of: delegation.id)
        try? FileManager.default.removeItem(at: longAnswerFolder(of: delegation.id))
        persist { try store.save(delegation) }
        emit(.delegationChanged(delegation))
        if worktreeRoots[delegation.id] != nil { announceKeptWorktrees() }

        let (persona, orderID, id) = (delegation.persona, delegation.orderID, delegation.id)
        switch status {
        case .completed: record(persona, .finished, "Handed the work back to \(name(.mantri)).", orderID: orderID, delegationID: id)
        case .failed: record(persona, .refused, result ?? "The work did not finish.", orderID: orderID, delegationID: id)
        case .stopped: note(persona, "Stopped before finishing: \(delegation.summary)", orderID: orderID, delegationID: id)
        case .running, .waiting: break
        }
        if let outcome = delegation.outcome {
            note(persona, outcome, orderID: orderID, delegationID: id)
        }

        if tellMantri, let order = orders[orderID] {
            persist {
                try store.enqueue(
                    CourtStore.InboxItem(
                        id: UUID().uuidString, orderID: orderID, delegationID: id,
                        text: inboxMessage(for: delegation, under: order), createdAt: now()))
            }
        }
        refreshCourt()
        // A part of a plan that waited for this one may start now, or ask the King.
        startReadyParts()
        if tellMantri { pump() }
    }

    /// What MANTRI is told when a task ends.
    private func inboxMessage(for delegation: Delegation, under order: Order) -> String {
        let who = name(delegation.persona)
        let task = "task \(delegation.id) (\"\(delegation.summary)\")"
        let orderText = "the King's order \"\(ClaudeStreamParser.shorten(order.text, to: 200))\""
        var parts: [String]
        if delegation.status == .completed {
            parts = [
                "[Court inbox] \(who) has handed back \(task), given under \(orderText).",
                "\(who)'s words:\n\(delegation.result ?? "")",
            ]
        } else {
            parts = [
                "[Court inbox] \(who) did not finish \(task), given under \(orderText): \(delegation.result ?? "no reason was given.")"
            ]
        }
        if let outcome = delegation.outcome {
            parts.append("What became of the files: \(outcome)")
        }
        if retriedByKing.remove(delegation.id) != nil {
            parts.append("The King had \(who) try this task again after it had ended without finishing, so this is how the new try ended.")
        }
        if let plan = planWords(for: delegation) { parts.append(plan) }
        if let told = toldWords(for: delegation) { parts.append(told) }
        if let asked = askedWords(for: delegation) { parts.append(asked) }
        // The copy is gone once its work is in the King's folder, and the member's words may still name it.
        if delegation.branch != nil, let folder = delegation.folder, !FileManager.default.fileExists(atPath: folder) {
            parts.append(
                "\(who) worked in a copy of the King's folder at \(folder), which the court has now removed. "
                    + "A path under it in \(who)'s words is the same path under \(order.workspacePath).")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - After a quit

    /// Takes up the work the last launch left unfinished. Runs once, when
    /// Claude Code is first known to be ready.
    ///
    /// A task that was at work is continued in the conversation it was in.
    /// One that had handed its work back is not run again: bringing its work
    /// in is finished from where it stopped. What MANTRI had not heard is
    /// still in the inbox and is told by `pump`.
    func recover() {
        guard !recovered, readiness.isReady else { return }
        recovered = true

        takeUp(
            delegations.values.filter { $0.status == .running && tasks[$0.id] == nil },
            after: .appClosed)

        // An order with nothing at work and nothing for MANTRI to hear can never finish.
        var waiting: [CourtStore.InboxItem] = []
        persist { waiting = try store.waitingInbox() }
        let stranded = orders.values
            .filter { order in tasksAtWork(on: order.id).isEmpty && !waiting.contains { $0.orderID == order.id } }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        for order in stranded {
            end(order.id, as: .failed, reason: "The app closed while this order was running.")
        }
        // Parts of plans whose tasks were merged while the app was closed start now.
        startReadyParts()
        // A task waiting on the King's answer shows so.
        refreshCourt()
    }

    /// Why a task's sessions stopped before it is taken up again, in the words its notes use.
    enum Pause {
        /// The app was closed while it was at work.
        case appClosed
        /// The King set its order aside.
        case setAside

        /// When the task stopped, as in "when the app closed".
        var when: String {
            switch self {
            case .appClosed: "when the app closed"
            case .setAside: "when the order was set aside"
            }
        }

        /// After what it goes on, as in "after the app was closed".
        var after: String {
            switch self {
            case .appClosed: "after the app was closed"
            case .setAside: "after the order was set aside"
            }
        }

        /// What its session is told when it continues its conversation.
        var resuming: String {
            switch self {
            case .appClosed: CourtCore.resumeMessage
            case .setAside: CourtCore.setAsideResumeMessage
            }
        }
    }

    /// Takes up tasks whose sessions stopped while they were at work: each
    /// goes on in its own copy, in the conversation it was in. One that had
    /// handed its work back is not run again: bringing its work in is
    /// finished from where it stopped.
    func takeUp(_ stopped: [Delegation], after pause: Pause) {
        let unfinished = stopped.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        for delegation in unfinished {
            guard delegations[delegation.id]?.status == .running, orders[delegation.orderID] != nil,
                endings[delegation.orderID] == nil
            else { continue }
            if let handBack = handedBack[delegation.id], let order = orders[delegation.orderID] {
                note(
                    delegation.persona,
                    "The work had been handed back \(pause.when), so the task is not run again. Bringing it in is "
                        + "finished from where it stopped.",
                    orderID: order.id, delegationID: delegation.id, lane: .merging)
                // At once, so that nothing takes the task for one at work meanwhile.
                landing.insert(delegation.id)
                Task { await bringInAndClose(delegation, of: order, result: handBack.result, again: handBack) }
                continue
            }
            guard let folder = delegation.folder, FileManager.default.fileExists(atPath: folder) else {
                closeDelegation(delegation, as: .failed, result: Self.taskFolderGone, tellMantri: true)
                continue
            }
            // The King had interrupted it: it goes on at the King's word.
            if delegation.interruptedAt != nil {
                note(
                    delegation.persona,
                    "The King had interrupted this task \(pause.when). It carries on at the King's word on its card.",
                    orderID: delegation.orderID, delegationID: delegation.id, lane: .waiting)
                continue
            }
            // It was waiting for the King's answer: it goes on once the King answers.
            if let question = openQuestion(of: delegation.id) {
                note(
                    delegation.persona,
                    "The task was waiting for the King's answer to \"\(question.title)\" \(pause.when). It carries on "
                        + "once the King answers on its card.",
                    orderID: delegation.orderID, delegationID: delegation.id, lane: .waiting)
                continue
            }
            let previous = resumable[delegation.id]
            note(
                delegation.persona,
                previous?.sessionID == nil
                    ? "Starting the task again \(pause.after)." : "Taking the task up again \(pause.after).",
                orderID: delegation.orderID, delegationID: delegation.id, lane: .working)
            carryOn(delegation, after: previous, resuming: pause.resuming)
        }
    }
}

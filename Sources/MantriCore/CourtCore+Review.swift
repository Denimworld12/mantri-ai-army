import CourtContract
import Foundation

/// A careful second read of held work before the King merges it. ACHARYA,
/// the member who changes nothing, reads the task's own copy and what the
/// work changes, and gives its word: whether the work is fit to merge, and
/// each thing it found. The word shows on the work's Merge card. It only
/// advises: nothing is merged, discarded or changed by a review.
///
/// The King asks for one from the Merge card, or a folder asks for one of
/// all its held work as it is held (`setReviewBeforeMerging`). A review is
/// a session of its own, outside any order's tasks: MANTRI is not told of
/// it, and it gives no work out.
extension CourtCore {
    /// The member that reviews held work.
    static let reviewer: PersonaID = .acharya

    /// How much of the changes a review's brief carries, in characters. The
    /// reviewer reads the rest in the copy.
    static let reviewBriefChangesLimit = 60_000

    // MARK: - The folder's rule

    /// Whether the folder at `path` has its held work reviewed as soon as it is held.
    func reviewsBeforeMerging(in path: String) -> Bool {
        var reviews = false
        persist { reviews = try store.reviewsBeforeMerging(in: path) }
        return reviews
    }

    func workspaceReviewsBeforeMerging() -> Bool {
        workspace.map { reviewsBeforeMerging(in: $0.path) } ?? false
    }

    func setReviewBeforeMerging(_ reviews: Bool) {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot change a setting."))
            return
        }
        guard let workspace else {
            emit(.notice("Choose a working folder first."))
            return
        }
        persist { try store.setReviewsBeforeMerging(reviews, in: workspace.path) }
        emit(.reviewBeforeMergingChanged(reviews: reviews))
    }

    // MARK: - A review

    /// Starts ACHARYA's review of held work, in place of any review it had.
    /// `byFolder` when the folder's rule asked for it rather than the King.
    func reviewWork(delegationID id: String, byFolder: Bool = false) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot start a review."))
            return
        }
        guard !reviewing.contains(id), !merging.contains(id), !shuttingDown else { return }
        guard let record = waitingMergeRecords().first(where: { $0.merge.delegationID == id }) else {
            announceWaitingMerges()
            return
        }
        reviewing.insert(id)
        let merge = record.merge
        let begun = now()
        func unfinished(_ problem: String) {
            reviewing.remove(id)
            let review = MergeReview(
                state: .unfinished, reviewer: Self.reviewer, commit: merge.commit, problem: problem, byFolder: byFolder, startedAt: begun,
                endedAt: now())
            persist { try store.saveMergeReview(review, forDelegation: id) }
            note(Self.reviewer, "The review of the work could not start: \(problem)", orderID: merge.orderID, delegationID: id)
            announceWaitingMerges()
        }
        guard let persona = court.persona(Self.reviewer) else {
            return unfinished("The court has no member to review the work.")
        }
        guard FileManager.default.fileExists(atPath: record.folder) else {
            return unfinished("The task's copy is no longer at \(record.folder).")
        }

        // What the work changes, read off the actor as the Merge card reads it.
        let workspace = Workspace(url: URL(fileURLWithPath: merge.workspacePath))
        let worktree = Self.worktree(of: record)
        let git = git
        let read = await offActor { Result { try workspace.heldChanges(of: worktree, git: git) } }
        // The work may have been merged or discarded, or the court begun to close, meanwhile.
        guard !shuttingDown, !merging.contains(id), waitingMergeRecords().contains(where: { $0.merge.delegationID == id }) else {
            reviewing.remove(id)
            return
        }

        guard let place = resolvePlace(for: persona, after: nil, mayChangeTool: false)?.place else {
            return unfinished(nobodySignedIn(on: backend(for: Self.reviewer)))
        }
        if let refusal = policyRefusal(for: persona, on: place.backend) {
            return unfinished("Stopped for safety: \(refusal)")
        }
        warnOnce(for: persona, on: place.backend, orderID: merge.orderID)
        let brief = Self.reviewBrief(
            of: merge, in: record.folder, by: name(merge.persona), reviewer: persona.info.name,
            changes: (try? read.get()).map { (files: $0.files, isCut: $0.isCut) })
        var request = SessionRequest(
            persona: persona, message: brief, folder: URL(fileURLWithPath: record.folder), account: place.account,
            model: chosenModel(on: place.backend.id))
        request.kingsFolder = URL(fileURLWithPath: merge.workspacePath)
        let run: SessionRun
        do {
            run = try place.backend.run(request)
        } catch {
            return unfinished("\(error)")
        }
        noteUse(of: place.account)

        let review = MergeReview(state: .underway, reviewer: Self.reviewer, commit: merge.commit, byFolder: byFolder, startedAt: begun)
        let session = ReviewSession(
            run: run, backend: place.backend.id, accountID: place.account.id, orderID: merge.orderID, review: review)
        reviewSessions[id] = session
        persist { try store.saveMergeReview(review, forDelegation: id) }
        let why = byFolder ? ", as this folder asks of all its held work" : ""
        note(
            Self.reviewer,
            "Reviewing the work of task \(id) (\(merge.summary)) before it is merged\(why). \(persona.info.name) only reads; "
                + "nothing is merged by the review.",
            orderID: merge.orderID, delegationID: id, lane: .review)
        announceWaitingMerges()

        let token = session.token
        Task {
            for await event in run.events {
                await self.handleReview(event, id: id, token: token)
            }
        }
    }

    /// Whether held work waits on ACHARYA before it may be merged: its folder
    /// asks for a review before merging, and none has passed the work.
    func awaitsReview(_ merge: WaitingMerge) -> Bool {
        guard reviewsBeforeMerging(in: merge.workspacePath) else { return false }
        // A word on an earlier commit than the one held is no word on this work.
        return !(merge.review?.state == .given && merge.review?.verdict == .sound && merge.review?.commit == merge.commit)
    }

    /// Why held work was not merged for want of ACHARYA's word. `carried`
    /// when it is the earlier work this was built on that has not passed.
    func unpassedWords(_ merge: WaitingMerge, carried: Bool) -> String {
        let reviewer = name(merge.review?.reviewer ?? Self.reviewer)
        let what = carried ? "the work this was built on, which would come in with it" : "it"
        let why: String
        switch merge.review?.state {
        case nil: why = "\(reviewer) has not reviewed \(what)"
        case .underway?: why = "\(reviewer) is still reviewing \(what)"
        case .unfinished?: why = "\(reviewer)'s review of \(what) did not finish"
        case .given? where merge.review?.verdict == .sound:
            why = "\(reviewer)'s word on \(what) was on an earlier commit"
        case .given?:
            why = merge.review?.verdict == nil ? "\(reviewer) gave no clear word on \(what)" : "\(reviewer) did not find \(what) fit to merge as it is"
        }
        return "This folder asks for \(reviewer)'s word before merging, and \(why). Not merged: you may merge without its word."
    }

    /// Stops a review under way at the King's word. The work stays held.
    func stopReview(delegationID id: String) {
        guard takesUpWork, var session = reviewSessions[id], !session.stoppedByKing else { return }
        session.stoppedByKing = true
        reviewSessions[id] = session
        session.run.stop()
    }

    /// Ends the review of work that is no longer held: it was merged or discarded.
    func dropReview(of id: String) {
        reviewSessions[id]?.run.stop()
    }

    private func handleReview(_ event: SessionEvent, id: String, token: UUID) async {
        guard var session = reviewSessions[id], session.token == token, let persona = court.persona(Self.reviewer) else { return }

        func stopForSafety(_ failure: String) {
            session.guardFailure = failure
            reviewSessions[id] = session
            session.run.stop()
        }

        switch event {
        case .started(_, let tools, let sandboxed):
            if let failure = confinementFailure(of: persona, on: session.backend, tools: tools, sandboxed: sandboxed) {
                return stopForSafety(failure)
            }

        case .toolCalled(let callID, .report, let arguments):
            let result = (arguments["result"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isEmpty {
                session.run.answer(callID, "The result is empty. Give your findings and your verdict.", true)
            } else {
                session.reported = result
                session.run.answer(callID, "Received. Your review is on the King's Merge card. End your turn now.", false)
            }

        case .toolCalled(let callID, _, _):
            session.run.answer(
                callID,
                "In a review you only read, then hand back your word with the report tool. Put what you would ask in a finding.",
                true)

        case .toolUsed(.orchestrator, let tool, _):
            let backend = registry.backend(session.backend)
            guard backend?.courtToolNames(for: persona).contains(tool) != true else { break }
            guard backend?.offeredToolNames(for: persona).contains(tool) == true else {
                return stopForSafety("Stopped for safety: \(persona.info.name) tried to use \(tool), which it was not given.")
            }

        case .delegated, .toolUsed(.delegate, _, _):
            return stopForSafety("Stopped for safety: \(persona.info.name) started a helper the court does not know.")

        case .sandboxUnavailable(let said):
            session.guardFailure = Self.unconfinedFailure(said: said)

        case .signedOut:
            session.signedOut = true

        case .roomObserved(let room):
            observeRoom(room, accountID: session.accountID)

        case .turnResult(let text, let isError):
            session.lastResult = (text, isError)

        case .launched(let processID, let startTime):
            // Kept so that a review the app was killed in the middle of is ended at the next launch.
            persist {
                try store.save(
                    CourtStore.SessionProcess(
                        id: token.uuidString, pid: processID, startTime: startTime, orderID: session.orderID, delegationID: id))
            }

        case .ended(let exitCode, let errorOutput):
            reviewSessions[id] = nil
            reviewing.remove(id)
            persist { try store.forgetSessionProcess(id: token.uuidString) }
            return finishReview(session, of: id, exitCode: exitCode, errorOutput: errorOutput)

        case .said, .saying, .toolUsed, .delegateStarted, .delegateRejected, .delegateFinished, .toolStarted, .toolReturned, .toolRefused,
            .inputAcknowledged, .heartbeat, .conversationLost, .summarised, .contextFull:
            break
        }
        reviewSessions[id] = session
    }

    /// The review's session is gone: puts its word, or why it has none, on the Merge card.
    private func finishReview(_ session: ReviewSession, of id: String, exitCode: Int32, errorOutput: String) {
        if session.signedOut { noteSignedOut(accountID: session.accountID) }
        // Work merged or discarded meanwhile has no card to put it on.
        guard let merge = waitingMerges().first(where: { $0.delegationID == id }) else { return }
        var review = session.review
        review.endedAt = now()
        let reviewer = name(Self.reviewer)
        if session.guardFailure == nil, let reported = session.reported {
            let notes = ReviewNotes(reading: reported)
            review.state = .given
            review.verdict = notes.verdict
            review.findings = notes.findings
            review.note = notes.note
        } else {
            review.state = .unfinished
            if let failure = session.guardFailure {
                review.problem = failure
            } else if session.stoppedByKing {
                review.problem = "You stopped the review."
            } else if shuttingDown {
                review.problem = "The app was closed during the review."
            } else if let said = session.lastResult, said.isError, !said.text.isEmpty {
                review.problem = said.text
            } else if !errorOutput.isEmpty {
                review.problem = errorOutput
            } else {
                review.problem = "\(reviewer) ended without handing back its word (exit code \(exitCode))."
            }
        }
        persist { try store.saveMergeReview(review, forDelegation: id) }
        // The work waits for the King again, whatever the review said.
        note(Self.reviewer, Self.reviewWords(review, by: reviewer), orderID: merge.orderID, delegationID: id, lane: .waiting)
        announceWaitingMerges()
    }

    /// A finished review, in a line for the order's activity.
    static func reviewWords(_ review: MergeReview, by reviewer: String) -> String {
        guard review.state == .given else {
            return "The review of the work did not finish: \(review.problem ?? "it ended early.")"
        }
        let found = review.findings.isEmpty ? "nothing to put right" : "\(review.findings.count) \(review.findings.count == 1 ? "finding" : "findings")"
        let word: String
        switch review.verdict {
        case .sound?: word = "fit to merge"
        case .needsChanges?: word = "fit to merge once changed"
        case .doNotMerge?: word = "not to be merged"
        case nil: word = "without a clear word on merging"
        }
        return "\(reviewer) reviewed the work: \(word), with \(found). The work still waits for the King."
    }

    /// Held work's stored review, as it stands now: one recorded as under
    /// way with no session reading it was cut off when the app last closed.
    func standing(_ review: MergeReview?, of id: String) -> MergeReview? {
        guard var review, review.state == .underway, reviewSessions[id] == nil else { return review }
        review.state = .unfinished
        review.problem = "The app was closed during the review."
        return review
    }

    // MARK: - The brief

    /// What the reviewer is told: the order, what the member handed back,
    /// what it says it checked, and the changes, as far as they fit.
    static func reviewBrief(
        of merge: WaitingMerge, in folder: String, by member: String, reviewer: String,
        changes: (files: [FileChanges], isCut: Bool)?
    ) -> String {
        func list(_ items: [String]) -> String { items.isEmpty ? "nothing said" : items.joined(separator: "; ") }
        var diff = ""
        var cut = changes?.isCut ?? false
        for file in changes?.files ?? [] {
            let part: String
            if let lines = file.lines {
                part = "--- \(file.path)\n\(lines)\n"
            } else {
                part = "--- \(file.path): \(file.isBinary ? "not told in lines" : "too long to show here")\n"
            }
            guard diff.count + part.count <= reviewBriefChangesLimit else {
                cut = true
                break
            }
            diff += part
        }
        let changesPart: String
        if changes == nil {
            changesPart = "The changes could not be read for you: compare the files in the folder against the order."
        } else if diff.isEmpty {
            changesPart = "No file is changed against where the work began."
        } else {
            changesPart =
                "The changes, as git tells them against where the work began:\n\n```diff\n\(diff)```"
                + (cut ? "\n\nNot all of it fits here: read the rest of the changed files in the folder." : "")
        }
        let files = merge.files.map(\.path).joined(separator: ", ")
        return """
            [Court note] The King asks you for a careful review of finished work before deciding whether to merge it. \
            You are in \(folder): a copy of the King's working folder, \(merge.workspacePath), holding the work on branch \
            \(merge.branch). Read whatever you need there. Change nothing, and ask nothing of anyone: your word goes \
            straight to the King, on the work's Merge card, and the King decides.

            The King's order: \(merge.orderText)

            The task given to \(member): \(merge.summary)

            What \(member) handed back:
            \(merge.why.isEmpty ? "(nothing in words)" : merge.why)

            What \(member) says it checked: \(list(merge.checked)). What it says it did not check: \(list(merge.notChecked)).

            Files changed: \(files.isEmpty ? "none" : files).

            \(changesPart)

            Review it as a careful second reader. Does it do what the order asks? Is anything wrong, unsafe or missing? \
            Would merging it break something in the King's folder? Hand back your word once, with the report tool. Put \
            each problem on a line of its own that starts "Finding:", most serious first, naming the file and saying what \
            is wrong and why it matters. Then a few plain sentences, if they help. End with one line that starts \
            "Verdict:" followed by exactly one of the words sound, needs changes or do not merge, and nothing else on that \
            line (sound: \(ReviewNotes.soundGloss); needs changes: fit once the findings are put right; do not merge: not \
            fit to merge). Give one Verdict line only. A verdict in other words, more on the line, or lines that disagree are \
            taken as no clear word, and the work is not taken as sound.
            """
    }
}

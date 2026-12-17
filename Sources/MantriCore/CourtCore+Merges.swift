import CourtContract
import Foundation

/// Asking before merging: a working folder that asks has its tasks'
/// finished work committed on their branches and held there, each as a
/// `WaitingMerge`, until the King merges it or discards it. The records
/// keep it across relaunches. A folder that does not ask has work merged
/// as soon as it is handed back, as before.
extension CourtCore {
    /// Whether the folder at `path` asks before merging. A folder this was
    /// never decided for is decided now, once: it asks if the court has had
    /// no order in it yet and new folders ask (`newFoldersAskBeforeMerging`),
    /// so a folder already in use goes on as it did.
    func asksBeforeMerging(in path: String) -> Bool {
        var asks = false
        persist {
            asks = try Self.decideAsksBeforeMerging(
                in: path, store: store, newFoldersAsk: newFoldersAskBeforeMerging, recording: takesUpWork)
        }
        return asks
    }

    /// See `asksBeforeMerging(in:)`. A court that only looks writes nothing.
    static func decideAsksBeforeMerging(in path: String, store: CourtStore, newFoldersAsk: Bool, recording: Bool) throws -> Bool {
        if let decided = try store.asksBeforeMerging(in: path) { return decided }
        let asks = try newFoldersAsk && store.orders(inWorkspace: path).isEmpty
        if recording { try store.setAsksBeforeMerging(asks, in: path) }
        return asks
    }

    /// Whether the working folder, if one is chosen, asks before merging.
    func workspaceAsksBeforeMerging() -> Bool {
        workspace.map { asksBeforeMerging(in: $0.path) } ?? false
    }

    func setAskBeforeMerging(_ asks: Bool) {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot change a setting."))
            return
        }
        guard let workspace else {
            emit(.notice("Choose a working folder first."))
            return
        }
        persist { try store.setAsksBeforeMerging(asks, in: workspace.path) }
        emit(.askBeforeMergingChanged(asks: asks))
    }

    // MARK: - Held work

    func waitingMergeRecords() -> [CourtStore.WaitingMergeRecord] {
        var records: [CourtStore.WaitingMergeRecord] = []
        persist { records = try store.waitingMerges() }
        return records
    }

    func waitingMerges() -> [WaitingMerge] {
        waitingMergeRecords().map(\.merge)
    }

    func announceWaitingMerges() {
        emit(.waitingMergesChanged(waitingMerges()))
    }

    /// DOOT carries word of work ready to merge out of the window, as of a report.
    func deliverMerge(_ merge: WaitingMerge) async {
        let posted = await dispatch.deliverMerge(merge, from: name(merge.persona))
        note(
            .doot,
            posted
                ? "Posted a notification that \(name(merge.persona))'s work is ready to merge."
                : "Could not post a notification; the work to merge is on its card in the window.",
            orderID: merge.orderID)
    }

    /// Holds what a task handed back for the King's word: what it changes,
    /// and what its member said it checked and did not.
    func recordWaitingMerge(of delegation: Delegation, commit: String, files: [ChangedFile], result: String) {
        let notes = MergeNotes(reading: result)
        persist {
            try store.saveWaitingMerge(
                delegationID: delegation.id, orderID: delegation.orderID, commit: commit, files: files, checked: notes.checked,
                notChecked: notes.notChecked, at: now())
        }
    }

    /// Merges held work into its folder, the way work that does not wait is
    /// merged: only when the folder is in the middle of nothing, has the
    /// branch the task started from checked out, and still holds the commit
    /// it started from, and only if git merges it cleanly. Otherwise the
    /// folder is left as it is and the work stays held, saying why.
    ///
    /// Work that is already in the folder (merged by hand, or by a merge the
    /// app was killed in the middle of) is taken as merged.
    func mergeWork(delegationID id: String) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot merge anything."))
            return
        }
        guard let record = waitingMergeRecords().first(where: { $0.merge.delegationID == id }) else {
            announceWaitingMerges()
            return
        }
        guard !merging.contains(id) else { return }
        merging.insert(id)
        defer { merging.remove(id) }
        let merge = record.merge
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: merge.workspacePath, isDirectory: &isFolder), isFolder.boolValue else {
            keepWaiting(merge, problem: "The working folder is no longer at \(merge.workspacePath).")
            return
        }
        let workspace = Workspace(url: URL(fileURLWithPath: merge.workspacePath))
        let worktree = TaskWorktree(
            url: URL(fileURLWithPath: record.folder), root: URL(fileURLWithPath: record.worktreeRoot), branch: merge.branch,
            leftUncommittedChangesBehind: false, startedFrom: record.startedFrom.map(CheckedOut.init(recorded:)))
        let message = Self.commitMessage(summary: merge.summary, taskID: id, by: name(merge.persona), order: merge.orderText)
        let git = git
        let landed = await offActor { Result { try workspace.landAgain(worktree, message: message, git: git) } }
        let landing: Landing
        do {
            landing = try landed.get()
        } catch {
            keepWaiting(merge, problem: "\(error)")
            return
        }
        if let reason = landing.keptReason {
            keepWaiting(merge, problem: reason)
            return
        }
        let outcome = Self.describe(landing, of: worktree, leftOut: [])
        persist { try store.removeWaitingMerge(delegationID: id) }
        if landing.removesCopy {
            await offActor { workspace.remove(worktree, git: git) }
        }
        setOutcome(outcome, ofTask: id)
        note(merge.persona, "The King merged the work. \(outcome)", orderID: merge.orderID, delegationID: id)
        announceWaitingMerges()
        announceKeptWorktrees()
    }

    /// Leaves held work unmerged at the King's word. Its folder and branch
    /// stay, with the folders other tasks kept aside, until they are removed.
    func discardWork(delegationID id: String) {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot change anything."))
            return
        }
        guard let record = waitingMergeRecords().first(where: { $0.merge.delegationID == id }) else {
            announceWaitingMerges()
            return
        }
        guard !merging.contains(id) else {
            emit(.notice("That work is being merged, so it cannot be discarded."))
            return
        }
        let merge = record.merge
        persist { try store.removeWaitingMerge(delegationID: id) }
        let outcome =
            "The King chose not to merge this work. It is kept as commit \(merge.commit) on branch \(merge.branch), in "
            + "\(record.worktreeRoot), with the kept folders, until it is removed."
        setOutcome(outcome, ofTask: id)
        note(merge.persona, outcome, orderID: merge.orderID, delegationID: id)
        announceWaitingMerges()
        announceKeptWorktrees()
    }

    /// The work is still held: says why it did not go through.
    private func keepWaiting(_ merge: WaitingMerge, problem: String) {
        persist { try store.setMergeProblem(problem, forDelegation: merge.delegationID) }
        note(
            merge.persona, "The work could not be merged, and is still waiting: \(problem)", orderID: merge.orderID,
            delegationID: merge.delegationID)
        announceWaitingMerges()
    }

    /// Writes what became of a task's files, once it has ended.
    private func setOutcome(_ outcome: String, ofTask id: String) {
        var recorded: Delegation?
        persist { recorded = try store.delegation(id: id) }
        guard var delegation = delegations[id] ?? recorded else { return }
        delegation.outcome = outcome
        persist { try store.save(delegation) }
        if delegations[id] != nil { delegations[id] = delegation }
        emit(.delegationChanged(delegation))
    }

    /// The message a task's work is committed with.
    static func commitMessage(summary: String, taskID: String, by member: String, order: String) -> String {
        "\(summary)\n\nTask \(taskID), carried out by \(member) for the order:\n\(order)"
    }
}

extension Landing {
    /// The commit held for the King, if the work was held.
    var heldCommit: String? {
        switch self {
        case .held(let commit): commit
        case .leftInCopy(_, let rest): rest.heldCommit
        case .unchanged, .landed, .kept: nil
        }
    }

    /// Why the work could not be brought in, if it could not.
    var keptReason: String? {
        switch self {
        case .kept(_, let reason): reason
        case .leftInCopy(_, let rest): rest.keptReason
        case .unchanged, .landed, .held: nil
        }
    }
}

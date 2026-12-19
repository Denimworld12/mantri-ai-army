import CourtContract
import Foundation

/// Asking before merging: a working folder that asks has its tasks'
/// finished work committed on their branches and held there, each as a
/// `WaitingMerge`, until the King merges it or discards it. The records
/// keep it across relaunches. A folder that does not ask has work merged
/// as soon as it is handed back, as before.
///
/// While an order's work waits, a later task of the same order starts from
/// the newest of it, so that it builds on it, and its branch holds that work
/// too: held work stacks. Merging work brings in the work it was built on;
/// discarding work discards the work built on it, which holds it. Tasks of
/// other orders start from the King's folder and do not see it.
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

    /// Every piece of held work, oldest first, each with the held work it
    /// was built on, while that is held too.
    func waitingMergeRecords() -> [CourtStore.WaitingMergeRecord] {
        var records: [CourtStore.WaitingMergeRecord] = []
        var reviews: [String: MergeReview] = [:]
        persist {
            records = try store.waitingMerges()
            reviews = try store.mergeReviews()
        }
        let held = Set(records.map(\.merge.delegationID))
        for index in records.indices {
            let id = records[index].merge.delegationID
            records[index].merge.builtOn = records[index].builtOn.flatMap(BuiltOn.init(recorded:))
                .map(\.delegationID).flatMap { held.contains($0) ? $0 : nil }
            records[index].merge.review = standing(reviews[id], of: id)
            records[index].merge.awaitsReview = awaitsReview(records[index].merge)
            records[index].merge.risks = risks(of: records[index].merge)
        }
        // Held work below comes in with a piece, so the piece waits while any of it does.
        let own = records
        for index in records.indices where !records[index].merge.awaitsReview {
            records[index].merge.awaitsReview = Self.held(under: own[index], in: own).contains { $0.merge.awaitsReview }
        }
        return records
    }

    /// What could go wrong once `merge` is merged, read from what it changes
    /// and from its member's report, for its Merge card.
    func risks(of merge: WaitingMerge) -> [MergeRisk] {
        let said = MergeNotes(reading: merge.why)
        let notes = MergeNotes(checked: merge.checked, notChecked: merge.notChecked, risks: said.risks)
        return MergeRisks.read(files: merge.files, notes: notes, member: name(merge.persona))
    }

    /// The held work a new task of `order` is to start from, while its folder
    /// asks before merging: the newest of the order's own, else of the order
    /// it follows up, and so on back. `nil` when there is none, and the task
    /// starts from the King's folder.
    func heldWorkToBuildOn(for order: Order) -> CourtStore.WaitingMergeRecord? {
        guard asksBeforeMerging(in: order.workspacePath) else { return nil }
        let held = waitingMergeRecords().filter { $0.merge.workspacePath == order.workspacePath }
        for earlier in ordersFollowedUp(by: order) {
            if let newest = held.last(where: { $0.merge.orderID == earlier.id }) { return newest }
        }
        return nil
    }

    /// The held work `record` was built on, and what that was built on in
    /// turn, nearest first. Merging `record` brings all of it in.
    static func held(under record: CourtStore.WaitingMergeRecord, in records: [CourtStore.WaitingMergeRecord])
        -> [CourtStore.WaitingMergeRecord]
    {
        var below: [CourtStore.WaitingMergeRecord] = []
        var next = record.merge.builtOn
        while let id = next, let lower = records.first(where: { $0.merge.delegationID == id }),
            !below.contains(where: { $0.merge.delegationID == id })
        {
            below.append(lower)
            next = lower.merge.builtOn
        }
        return below
    }

    /// The held work built on `id`, directly or on work built on it.
    static func held(over id: String, in records: [CourtStore.WaitingMergeRecord]) -> [CourtStore.WaitingMergeRecord] {
        records.filter { record in held(under: record, in: records).contains { $0.merge.delegationID == id } }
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
    /// The held work it was built on comes in with it, being on its branch,
    /// and is then taken as merged too. Held work built on it stays held,
    /// and is then told against the folder with this work in it.
    ///
    /// Work that is already in the folder (merged by hand, or by a merge the
    /// app was killed in the middle of) is taken as merged.
    func mergeWork(delegationID id: String, withoutReview: Bool = false) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot merge anything."))
            return
        }
        let records = waitingMergeRecords()
        guard let record = records.first(where: { $0.merge.delegationID == id }) else {
            announceWaitingMerges()
            return
        }
        let below = Self.held(under: record, in: records)
        let ids = [id] + below.map(\.merge.delegationID)
        guard merging.isDisjoint(with: ids) else { return }
        // A folder that asks for ACHARYA's word holds the work until a review
        // passes it, or the King chooses to merge without it.
        if !withoutReview, let unpassed = ([record] + below).first(where: { awaitsReview($0.merge) }) {
            keepWaiting(record.merge, problem: unpassedWords(unpassed.merge, carried: unpassed.merge.delegationID != id))
            return
        }
        merging.formUnion(ids)
        defer { merging.subtract(ids) }
        guard await merge(record, carriedBy: nil) else { return }
        for lower in below {
            guard await merge(lower, carriedBy: record.merge) else { break }
        }
        await retell(Self.held(over: id, in: records).filter { !ids.contains($0.merge.delegationID) })
        announceWaitingMerges()
        announceKeptWorktrees()
    }

    /// Merges one piece of held work, as `mergeWork` says. `carriedBy` is
    /// the work built on it, already merged, that brought it in. Whether it
    /// was merged.
    private func merge(_ record: CourtStore.WaitingMergeRecord, carriedBy above: WaitingMerge?) async -> Bool {
        let merge = record.merge
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: merge.workspacePath, isDirectory: &isFolder), isFolder.boolValue else {
            keepWaiting(merge, problem: "The working folder is no longer at \(merge.workspacePath).")
            return false
        }
        let id = merge.delegationID
        let workspace = Workspace(url: URL(fileURLWithPath: merge.workspacePath))
        let worktree = worktree(of: record)
        let message = Self.commitMessage(summary: merge.summary, taskID: id, by: name(merge.persona), order: merge.orderText)
        let git = git
        let landed = await offActor { Result { try workspace.landAgain(worktree, message: message, git: git) } }
        let landing: Landing
        do {
            landing = try landed.get()
        } catch {
            keepWaiting(merge, problem: "\(error)")
            return false
        }
        if let reason = landing.keptReason {
            keepWaiting(merge, problem: reason)
            return false
        }
        let outcome = Self.describe(landing, of: worktree, leftOut: [])
        persist { try store.removeWaitingMerge(delegationID: id) }
        dropReview(of: id)
        if landing.removesCopy {
            await offActor { workspace.remove(worktree, git: git) }
        }
        setOutcome(outcome, ofTask: id, delivery: Self.delivery(of: merge, as: .merged, at: now()))
        let how =
            above.map { "The King merged the work of task \($0.delegationID) (\($0.summary)), which was built on this, and so this. " }
            ?? "The King merged the work. "
        note(merge.persona, how + outcome, orderID: merge.orderID, delegationID: id)
        tellMantriLater(about: merge, how + outcome)
        return true
    }

    /// Tells held work again what it changes, against the folder as it is now:
    /// what it was built on may have been merged since.
    private func retell(_ records: [CourtStore.WaitingMergeRecord]) async {
        guard !records.isEmpty else { return }
        let git = git
        let told = await offActor {
            records.map { record in
                let workspace = Workspace(url: URL(fileURLWithPath: record.merge.workspacePath))
                let worktree = Self.worktree(of: record)
                return (record.merge.delegationID, try? workspace.changes(of: worktree, git: git))
            }
        }
        for case (let id, let files?) in told {
            persist { try store.setWaitingMergeFiles(files, forDelegation: id) }
        }
    }

    private func worktree(of record: CourtStore.WaitingMergeRecord) -> TaskWorktree {
        Self.worktree(of: record)
    }

    /// The task's copy, as its records say it was made.
    static func worktree(of record: CourtStore.WaitingMergeRecord) -> TaskWorktree {
        TaskWorktree(
            url: URL(fileURLWithPath: record.folder), root: URL(fileURLWithPath: record.worktreeRoot), branch: record.merge.branch,
            leftUncommittedChangesBehind: false, startedFrom: record.startedFrom.map(CheckedOut.init(recorded:)),
            builtOn: record.builtOn.flatMap(BuiltOn.init(recorded:))?.commit)
    }

    /// Leaves held work unmerged at the King's word. Its folder and branch
    /// stay, with the folders other tasks kept aside, until they are removed.
    ///
    /// Held work built on it holds it too, so it is not merged either: a
    /// merge of it would bring this work in all the same.
    func discardWork(delegationID id: String) {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot change anything."))
            return
        }
        let records = waitingMergeRecords()
        guard let record = records.first(where: { $0.merge.delegationID == id }) else {
            announceWaitingMerges()
            return
        }
        let over = Self.held(over: id, in: records)
        guard merging.isDisjoint(with: [id] + over.map(\.merge.delegationID)) else {
            emit(.notice("That work is being merged, so it cannot be discarded."))
            return
        }
        discard(record, because: nil)
        for higher in over { discard(higher, because: record.merge) }
        // Tasks still at work on what was discarded hold it too, and their cards will count it.
        let gone = Set([id] + over.map(\.merge.delegationID))
        let atWork = builtOns.filter { gone.contains($0.value.delegationID) && delegations[$0.key]?.status == .running }.keys.sorted()
        for task in atWork.compactMap({ delegations[$0] }) {
            let warning =
                "Task \(task.id) (\(task.summary)), still at work, was built on work the King chose not to merge, so its branch "
                + "holds that work too. It waits on a Merge card when it is handed back, and merging it would bring that work in."
            emit(.notice(warning))
            note(task.persona, warning, orderID: task.orderID, delegationID: task.id)
        }
        announceWaitingMerges()
        announceKeptWorktrees()
    }

    private func discard(_ record: CourtStore.WaitingMergeRecord, because below: WaitingMerge?) {
        let merge = record.merge
        persist { try store.removeWaitingMerge(delegationID: merge.delegationID) }
        dropReview(of: merge.delegationID)
        let why =
            below.map {
                "The King chose not to merge the work of task \($0.delegationID) (\($0.summary)), and this work was built on it, "
                    + "so it was not merged either."
            } ?? "The King chose not to merge this work."
        let outcome =
            why + " It is kept as commit \(merge.commit) on branch \(merge.branch), in \(record.worktreeRoot), with the kept "
            + "folders, until it is removed."
        setOutcome(outcome, ofTask: merge.delegationID, delivery: Self.delivery(of: merge, as: .kept, at: now()))
        note(merge.persona, outcome, orderID: merge.orderID, delegationID: merge.delegationID)
        tellMantriLater(about: merge, outcome)
    }

    /// Keeps word of what became of held work for MANTRI, who last heard that it waits on its Merge card.
    private func tellMantriLater(about merge: WaitingMerge, _ what: String) {
        let order = ClaudeStreamParser.shorten(merge.orderText, to: 200)
        tellMantriLater(
            "Task \(merge.delegationID) (\"\(merge.summary)\"), given under the order \"\(order)\": \(what)", in: merge.workspacePath)
    }

    /// Puts the work of a kept task folder back on its Merge card, at the
    /// King's word: work that could not be merged on its own, or that the
    /// King chose not to merge. It is held again, as if just handed back, so
    /// it is merged from its card the way any held work is (`mergeWork`):
    /// with the same checks on the folder and the same review, and nothing
    /// is merged here. Only work `isMergeable` goes back.
    ///
    /// What it changes and its commit are told again from its branch as it
    /// is now. Work built on other work that is not in the folder, and not
    /// held either, brings that in too when it is merged, and its card counts it.
    func putBackOnMergeCard(delegationID id: String) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot change anything."))
            return
        }
        guard let task = keptTasks().first(where: { $0.kept.delegationID == id }) else {
            announceKeptWorktrees()
            return
        }
        var recorded: Delegation?
        persist { recorded = try store.delegation(id: id) }
        guard task.kept.mergeable, let delegation = recorded, let delivery = delegation.delivery else {
            emit(.notice("Only the work of a task that finished can go on a Merge card. This folder can be looked at or removed."))
            announceKeptWorktrees()
            return
        }
        // Held first, so that its record says where the task began and what it was built on.
        persist {
            try store.saveWaitingMerge(
                delegationID: id, orderID: delegation.orderID, commit: delivery.commit, files: delivery.files, checked: delivery.checked,
                notChecked: delivery.notChecked, at: now())
        }
        guard let record = waitingMergeRecords().first(where: { $0.merge.delegationID == id }) else {
            persist { try store.removeWaitingMerge(delegationID: id) }
            announceKeptWorktrees()
            return
        }
        let workspace = Workspace(url: URL(fileURLWithPath: record.merge.workspacePath))
        let worktree = worktree(of: record)
        let git = git
        // Work it was built on that is neither held nor in the folder comes in with it.
        let below = record.merge.builtOn == nil ? record.builtOn.flatMap(BuiltOn.init(recorded:)) : nil
        let told = await offActor {
            Result {
                let tip = try git.run(["rev-parse", "--short", "refs/heads/\(worktree.branch)"], in: workspace.url)
                let files = try workspace.changes(of: worktree, git: git)
                return (tip, files, below.flatMap { workspace.holds($0.commit, git: git) ? nil : $0 })
            }
        }
        let tip: String
        let files: [ChangedFile]
        let carried: BuiltOn?
        do {
            (tip, files, carried) = try told.get()
        } catch {
            persist { try store.removeWaitingMerge(delegationID: id) }
            emit(.notice("The work could not be put back on a Merge card: its branch \(worktree.branch) could not be read (\(error))."))
            announceKeptWorktrees()
            return
        }
        // Merged or discarded from a card meanwhile: that stands.
        guard waitingMergeRecords().contains(where: { $0.merge.delegationID == id }) else { return }
        persist {
            try store.saveWaitingMerge(
                delegationID: id, orderID: delegation.orderID, commit: tip, files: files, checked: delivery.checked,
                notChecked: delivery.notChecked, at: now())
        }
        var words = "The King put this work back on a Merge card, from the kept folders. It waits there to be merged or discarded."
        if let carried {
            words +=
                " It was built on the work of task \(carried.delegationID), which is not in the King's folder, and this branch holds "
                + "that work too: merging this brings it in as well."
        }
        // How it was last delivered stays on record until it is merged or discarded again.
        var updated = delegations[id] ?? delegation
        updated.outcome = words
        persist { try store.save(updated) }
        if delegations[id] != nil { delegations[id] = updated }
        emit(.delegationChanged(updated))
        note(delegation.persona, words, orderID: delegation.orderID, delegationID: id)
        announceWaitingMerges()
        announceKeptWorktrees()
        // A folder that has held work reviewed has ACHARYA read it, as when work is first held.
        if reviewsBeforeMerging(in: record.merge.workspacePath) {
            await reviewWork(delegationID: id, byFolder: true)
        }
    }

    /// Held work, delivered at the King's word, with the facts its Merge card showed.
    private static func delivery(of merge: WaitingMerge, as way: Delivery.Way, at date: Date) -> Delivery {
        Delivery(
            way: way, byKing: true, workspacePath: merge.workspacePath, branch: merge.branch, commit: merge.commit, files: merge.files,
            checked: merge.checked, notChecked: merge.notChecked, at: date)
    }

    /// Reads what held work changes, line by line, for its Merge card, and
    /// sends it as `heldChangesRead`. Git only reads: see `Workspace.heldChanges`.
    /// Work no longer held is told by the list of what is.
    func readHeldChanges(delegationID id: String) async {
        guard let record = waitingMergeRecords().first(where: { $0.merge.delegationID == id }) else {
            announceWaitingMerges()
            return
        }
        let workspace = Workspace(url: URL(fileURLWithPath: record.merge.workspacePath))
        let worktree = worktree(of: record)
        let git = git
        let read = await offActor { Result { try workspace.heldChanges(of: worktree, git: git) } }
        let commit = record.merge.commit
        switch read {
        case .success(let told):
            emit(.heldChangesRead(HeldChanges(delegationID: id, commit: commit, files: told.files, isCut: told.isCut)))
        case .failure(let error):
            emit(.heldChangesRead(HeldChanges(delegationID: id, commit: commit, files: [], problem: "\(error)")))
        }
    }

    /// Reads what a task's work changes, line by line, for the Files page of
    /// its record, and sends it as `taskChangesRead`: for a task at work, what
    /// it has written in its own copy so far; for held work, what merging it
    /// would bring; for work merged or kept, what its own commits changed.
    /// Git only reads: see `Workspace.lineChanges`. A task whose member works
    /// without a copy of its own is told as `noCopy`, and one at work whose
    /// copy is still being made as having changed nothing yet. A task with
    /// nothing left to read (it changed no file, or its copy and records are
    /// gone) is told with a `problem` that says so.
    func readTaskChanges(delegationID id: String) async {
        let git = git
        let readAt = now()
        func told(_ source: TaskChanges.Source, _ read: Result<Workspace.LineChanges, Error>) {
            switch read {
            case .success(let changes):
                emit(.taskChangesRead(
                    TaskChanges(delegationID: id, source: source, counts: changes.counts, files: changes.files, isCut: changes.isCut, readAt: readAt)))
            case .failure(let error):
                emit(.taskChangesRead(TaskChanges(delegationID: id, source: source, counts: [], files: [], problem: "\(error)", readAt: readAt)))
            }
        }
        // At work: its own copy, as it is now.
        if let delegation = delegations[id], delegation.status == .running, let copy = worktree(of: delegation),
            let order = orders[delegation.orderID]
        {
            let workspace = Workspace(url: URL(fileURLWithPath: order.workspacePath))
            told(.soFar, await offActor { Result { try workspace.changesSoFar(of: copy, git: git) } })
            return
        }
        let noCopy = TaskChanges(delegationID: id, source: .noCopy, counts: [], files: [], readAt: readAt)
        // At work, with no copy: its member works without one, or its copy is still being made.
        if let delegation = delegations[id], delegation.status == .running {
            emit(.taskChangesRead(
                court.persona(delegation.persona)?.worksInOwnCopy == true
                    ? TaskChanges(delegationID: id, source: .soFar, counts: [], files: [], readAt: readAt) : noCopy))
            return
        }
        // Held for the King's word: what merging it would bring.
        if let record = waitingMergeRecords().first(where: { $0.merge.delegationID == id }) {
            let workspace = Workspace(url: URL(fileURLWithPath: record.merge.workspacePath))
            let copy = worktree(of: record)
            told(.held, await offActor { Result { try workspace.heldLineChanges(of: copy, git: git) } })
            return
        }
        // Merged or kept: what its own commits changed, from what its copy was made from to the tip it was delivered at.
        var task: CourtStore.TaskRecord?
        persist {
            guard let delegation = try store.delegation(id: id) else { return }
            task = try store.tasks(ofOrder: delegation.orderID).first { $0.delegation.id == id }
        }
        if let task, task.delegation.delivery == nil, court.persona(task.delegation.persona)?.worksInOwnCopy != true {
            emit(.taskChangesRead(noCopy))
            return
        }
        guard let task, let delivery = task.delegation.delivery,
            let base = task.builtOn.flatMap(BuiltOn.init(recorded:))?.commit ?? task.startedFrom.map(CheckedOut.init(recorded:))?.commit
        else {
            emit(.taskChangesRead(
                TaskChanges(
                    delegationID: id, source: .delivered, counts: [], files: [],
                    problem: "Nothing of its work is left to read: it changed no file, or its records are from before this was kept.",
                    readAt: readAt)))
            return
        }
        let workspace = Workspace(url: URL(fileURLWithPath: delivery.workspacePath))
        told(.delivered, await offActor { Result { try workspace.deliveredChanges(from: base, to: delivery.commit, git: git) } })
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
    private func setOutcome(_ outcome: String, ofTask id: String, delivery: Delivery) {
        var recorded: Delegation?
        persist { recorded = try store.delegation(id: id) }
        guard var delegation = delegations[id] ?? recorded else { return }
        delegation.outcome = outcome
        delegation.delivery = delivery
        persist { try store.save(delegation) }
        if delegations[id] != nil { delegations[id] = delegation }
        emit(.delegationChanged(delegation))
        // A part of a plan that waited for this work may start now, or ask the King.
        startReadyParts()
    }

    /// The message a task's work is committed with.
    static func commitMessage(summary: String, taskID: String, by member: String, order: String) -> String {
        "\(summary)\n\nTask \(taskID), carried out by \(member) for the order:\n\(order)"
    }
}

/// The held work of an earlier task that a task's copy was made from.
struct BuiltOn: Sendable, Equatable {
    var delegationID: String
    /// The tip of that work's branch when the copy was made.
    var commit: String

    init(delegationID: String, commit: String) {
        self.delegationID = delegationID
        self.commit = commit
    }

    /// As it is kept in the records: the commit, a space, then the task's id.
    var recorded: String { "\(commit) \(delegationID)" }

    init?(recorded: String) {
        let parts = recorded.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        self.init(delegationID: parts[1], commit: parts[0])
    }
}

extension Landing {
    /// How the work was delivered, with its commit, once it was merged or
    /// kept aside. `nil` while it is held, and when nothing was changed.
    var delivered: (way: Delivery.Way, commit: String)? {
        switch self {
        case .landed(let commit, _): (.merged, commit)
        case .kept(let commit, _): (.kept, commit)
        case .leftInCopy(_, let rest): rest.delivered
        case .unchanged, .held: nil
        }
    }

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

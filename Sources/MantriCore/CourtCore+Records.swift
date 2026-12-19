import CourtContract
import Foundation

/// The records as the King looks after them: reading one order in full,
/// the task folders kept aside, and removing what is no longer wanted.
extension CourtCore {
    /// Sends one order's whole record, its activity included.
    func loadOrder(orderID: String) {
        var record: OrderRecord?
        persist { record = try store.loadRecord(orderID: orderID) }
        if let record { emit(.orderLoaded(withAttachments([record])[0])) }
    }

    // MARK: - Kept task folders

    /// A kept task folder, with what is needed to take it away.
    struct KeptTask {
        var kept: KeptWorktree
        var worktree: TaskWorktree
        /// The King's folder the copy was made from.
        var workspace: Workspace
    }

    /// Every task folder that is still there after its task ended, oldest
    /// first. Work held for the King's merge is not among them: it waits on
    /// its Merge card instead, until it is merged or discarded.
    func keptTasks() -> [KeptTask] {
        var ended: [CourtStore.EndedTaskFolder] = []
        persist { ended = try store.endedTasksWithOwnFolder() }
        let held = Set(waitingMergeRecords().map(\.merge.delegationID))
        return ended.compactMap { record in
            let delegation = record.delegation
            guard let branch = delegation.branch, !held.contains(delegation.id),
                FileManager.default.fileExists(atPath: record.worktreeRoot)
            else {
                return nil
            }
            let root = URL(fileURLWithPath: record.worktreeRoot)
            return KeptTask(
                kept: KeptWorktree(
                    delegationID: delegation.id, orderID: delegation.orderID, persona: delegation.persona,
                    summary: delegation.summary, status: delegation.status, path: record.worktreeRoot, branch: branch,
                    endedAt: delegation.endedAt, mergeable: Self.isMergeable(delegation)),
                worktree: TaskWorktree(
                    url: delegation.folder.map(URL.init(fileURLWithPath:)) ?? root, root: root, branch: branch,
                    leftUncommittedChangesBehind: false),
                workspace: Workspace(url: URL(fileURLWithPath: record.workspacePath)))
        }
    }

    /// Whether a kept task's work can go back on a Merge card: the task
    /// finished, and its work was committed on its branch and kept there,
    /// not merged. The work of a task that was stopped or failed was never
    /// committed, and work that was merged has nothing left to merge.
    static func isMergeable(_ delegation: Delegation) -> Bool {
        delegation.status == .completed && delegation.delivery?.way == .kept
    }

    func keptWorktrees() -> [KeptWorktree] {
        keptTasks().map(\.kept)
    }

    func announceKeptWorktrees() {
        emit(.keptWorktreesChanged(keptWorktrees()))
    }

    /// Removes one kept task folder and its branch, at the King's word.
    func removeKeptWorktree(delegationID id: String) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot remove anything."))
            return
        }
        guard let task = keptTasks().first(where: { $0.kept.delegationID == id }) else {
            announceKeptWorktrees()
            return
        }
        if let problem = await discard(task) {
            emit(.notice(problem))
        } else {
            note(
                task.kept.persona, "The kept folder and the branch \(task.kept.branch) were removed.",
                orderID: task.kept.orderID, delegationID: id)
        }
        announceKeptWorktrees()
    }

    /// Takes a kept folder and its branch away. Returns why it could not, if it could not.
    private func discard(_ task: KeptTask) async -> String? {
        let id = task.kept.delegationID
        // Only a folder the court made is ever removed.
        let inside = worktreesFolder.standardizedFileURL.path + "/"
        guard task.worktree.root.standardizedFileURL.path.hasPrefix(inside) else {
            return "\(task.kept.path) is not one of the court's task folders, so it was left alone."
        }
        guard !discarding.contains(id) else { return "The folder \(task.kept.path) is already being removed." }
        discarding.insert(id)
        defer { discarding.remove(id) }
        let (workspace, worktree, git) = (task.workspace, task.worktree, git)
        return await offActor { workspace.discard(worktree, git: git) }
    }

    // MARK: - Deleting an order

    /// Removes an order that has ended from the records, with the folders
    /// and branches its tasks left kept aside. If one of those cannot be
    /// removed the order stays, so that nothing kept is lost track of.
    func deleteOrder(orderID: String) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot delete anything."))
            return
        }
        guard orders[orderID] == nil else {
            emit(.notice("An order cannot be deleted while it is running. Stop it first."))
            return
        }
        guard !deleting.contains(orderID) else { return }
        guard !waitingMergeRecords().contains(where: { $0.merge.orderID == orderID }) else {
            emit(.notice("This order's work is waiting to be merged. Merge it or discard it first."))
            return
        }
        var order: Order?
        persist { order = try store.order(id: orderID) }
        guard let order else { return }
        // Its tasks' copies and conversations are kept for when it is taken up again.
        guard order.status != .setAside else {
            emit(.notice("A set-aside order cannot be deleted. Take it up again and stop it first."))
            return
        }
        deleting.insert(orderID)
        defer { deleting.remove(orderID) }

        for task in keptTasks() where task.kept.orderID == orderID {
            if let problem = await discard(task) {
                emit(.notice("The order was not deleted. \(problem)"))
                announceKeptWorktrees()
                return
            }
        }
        if persist({ try store.deleteOrder(id: orderID) }) {
            forgetGitHubActions(ofOrder: orderID)
            attachments.remove(for: orderID)
            emit(.orderDeleted(orderID: orderID))
        }
        announceKeptWorktrees()
    }
}

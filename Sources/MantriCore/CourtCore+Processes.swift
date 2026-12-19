import CourtContract
import Darwin
import Foundation

/// The processes each task has running, for the King to see and, once the
/// task has stopped, to end.
///
/// What runs under a task's session is looked at every few seconds while
/// it runs, so that a command which slipped out from under it can still be
/// found once the task has stopped; so is anything working in the task's own
/// copy of the folder. See `ProcessStatus`.
extension CourtCore {
    /// How often what runs under each session is looked at.
    static let processLookInterval: TimeInterval = 5

    /// Reads what `id` has running now, and tells the clients.
    func readTaskProcesses(delegationID id: String) async {
        emit(.taskProcessesRead(await taskProcesses(id)))
    }

    /// Ends what a task that has stopped left running, at the King's word.
    func endTaskProcesses(delegationID id: String) async {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot end anything."))
            return
        }
        guard tasks[id] == nil, !landing.contains(id) else {
            emit(.notice("That task is still at work. Stop the task to end what it runs."))
            return
        }
        let before = await taskProcesses(id)
        let left = before.processes.map(\.pid)
        let entries = (seenProcesses[id] ?? []).filter { left.contains($0.pid) }
        let grace = LineProcess.killGrace
        let stubborn = await Task.detached { ProcessStatus.end(entries, grace: grace) }.value
        if let delegation = await knownDelegation(id) {
            note(
                .sarathi,
                stubborn == 0
                    ? "The King ended \(entries.count == 1 ? "a process" : "\(entries.count) processes") the task had left running."
                    : "\(stubborn) of the processes the task left running could not be ended.",
                orderID: delegation.orderID, delegationID: id)
        }
        let problem = stubborn == 0 ? nil : "\(stubborn) could not be ended. They may belong to someone else, or have ended already."
        emit(.taskProcessesRead(await taskProcesses(id, problem: problem)))
    }

    /// Finds a task's processes, and remembers them for later.
    private func taskProcesses(_ id: String, problem: String? = nil) async -> TaskProcesses {
        let session = tasks[id]?.process
        let seen = seenProcesses[id] ?? []
        let folder = await ownFolder(of: id)
        let found = await Task.detached { ProcessStatus.find(session: session, seen: seen, folder: folder) }.value
        seenProcesses[id] = found.entries.isEmpty ? nil : found.entries
        return TaskProcesses(
            delegationID: id, isAtWork: tasks[id] != nil, processes: found.processes, readAt: now(),
            problem: problem ?? found.problem)
    }

    /// A task as this court has it, or as the records keep it once its order has ended.
    private func knownDelegation(_ id: String) async -> Delegation? {
        if let delegation = delegations[id] { return delegation }
        var stored: Delegation?
        persist { stored = try store.delegation(id: id) }
        return stored
    }

    /// The task's own copy of the folder: `nil` for a task that works in
    /// the King's folder itself, where the King's own commands run too.
    private func ownFolder(of id: String) async -> String? {
        guard let delegation = await knownDelegation(id), let folder = delegation.folder else { return nil }
        var kings = orders[delegation.orderID]?.workspacePath
        if kings == nil { persist { kings = try store.order(id: delegation.orderID)?.workspacePath } }
        return folder == kings ? nil : folder
    }

    /// Looks at what runs under each session now, every `processLookInterval`, so that what slips out from
    /// under a session is known. Called from the ticker.
    func lookAtSessionProcesses() {
        guard !tasks.isEmpty, now().timeIntervalSince(lastProcessLook) >= Self.processLookInterval else { return }
        lastProcessLook = now()
        let all = ProcessTree.all()
        for (id, session) in tasks {
            guard let root = session.process else { continue }
            let under = ProcessTree.descendants(of: root.pid, in: all)
            guard !under.isEmpty else { continue }
            var seen = seenProcesses[id] ?? []
            for entry in under where !seen.contains(where: { $0.pid == entry.pid && abs($0.startTime - entry.startTime) < 0.001 }) {
                seen.append(entry)
            }
            // The newest few hundred are plenty to find what was left.
            seenProcesses[id] = Array(seen.suffix(256))
        }
    }
}

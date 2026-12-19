import CourtContract
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// The processes each task has running, for the King to see and, once the
/// task has stopped, to end.
///
/// What runs under a task's session is looked at every few seconds while
/// it runs, so that a command which slipped out from under it can still be
/// found once the task has stopped. Only what the court started for the task
/// is listed or ended, never a process merely working in the task's folder.
/// See `ProcessStatus`.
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
        let groups = seenGroups[id] ?? [:]
        let found = await Task.detached { ProcessStatus.find(session: session, seen: seen, groupsSeen: groups) }.value
        seenProcesses[id] = found.remembered.isEmpty ? nil : found.remembered
        seenGroups[id] = found.groupsSeen.isEmpty ? nil : found.groupsSeen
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

    /// Looks at what runs under each session now, every `processLookInterval`, so that what slips out from
    /// under a session is known. Called from the ticker.
    func lookAtSessionProcesses() {
        guard !tasks.isEmpty, now().timeIntervalSince(lastProcessLook) >= Self.processLookInterval else { return }
        lastProcessLook = now()
        let all = ProcessTree.all()
        for (id, session) in tasks {
            guard let root = session.process else { continue }
            let under = ProcessTree.descendants(of: root.pid, in: all)
            var seen = seenProcesses[id] ?? []
            // The session itself too: what is left in its group once it has ended is the task's.
            for entry in [root] + under where !seen.contains(where: { $0.pid == entry.pid && abs($0.startTime - entry.startTime) < 0.001 }) {
                seen.append(entry)
            }
            // The newest few hundred are plenty to find what was left.
            seenProcesses[id] = Array(seen.suffix(256))
            // The groups they lead have something in them now: the leaders.
            let lookedAt = Date().timeIntervalSince1970
            for entry in [root] + under where entry.group == entry.pid { seenGroups[id, default: [:]][entry.pid] = lookedAt }
        }
    }
}

import CourtContract
import Foundation

/// An approved plan whose steps say what they wait for is split into tasks:
/// one for each step the member can do, each waiting until the tasks of the
/// steps it waits for have been merged, then starting by itself. A part
/// whose task it waits for is dropped (stopped, failed, or not merged)
/// starts only at the King's word, or is dropped too.
extension CourtCore {
    /// One task of a split plan: the step it does and the steps whose tasks
    /// it waits for, both counted from 0.
    struct PlanPart: Equatable, Sendable {
        var step: Int
        var waits: [Int]
    }

    /// How a plan splits into tasks, or `nil` when it is carried out whole
    /// by the member who proposed it: the member said of no step what it
    /// waits for, or fewer than two steps are left once the King's own are
    /// taken out. The King's own steps are not given out; a step that waits
    /// for one waits for what that step waits for instead.
    static func parts(of steps: [PlanStep]) -> [PlanPart]? {
        guard steps.contains(where: { $0.after != nil }) else { return nil }
        var waits: [[Int]] = []
        for (index, step) in steps.enumerated() {
            let named = step.after.map { $0.map { $0 - 1 } } ?? (index > 0 ? [index - 1] : [])
            var through: Set<Int> = []
            for earlier in named where earlier >= 0 && earlier < index {
                if steps[earlier].byKing { through.formUnion(waits[earlier]) } else { through.insert(earlier) }
            }
            waits.append(through.sorted())
        }
        let parts = steps.indices.filter { !steps[$0].byKing }.map { PlanPart(step: $0, waits: waits[$0]) }
        return parts.count > 1 ? parts : nil
    }

    // MARK: - Splitting

    /// Gives each part of an approved plan to a task of its own, all waiting
    /// at first, for the member who proposed it. Returns them, in the plan's
    /// order; none when the plan is carried out whole.
    func split(_ plan: CourtQuestion, of proposer: Delegation) -> [Delegation] {
        guard let shapes = Self.parts(of: plan.steps), let order = orders[proposer.orderID] else { return [] }
        let given =
            delegations.values.filter { $0.orderID == order.id }.count
            + preparing.values.filter { $0.orderID == order.id }.count
        guard given + shapes.count <= taskLimits.perOrder else {
            note(
                .sarathi,
                "The plan was not split into tasks: \(shapes.count) more would pass the limit of \(taskLimits.perOrder) tasks "
                    + "for one order. \(name(proposer.persona)) carries it out as one task.",
                orderID: order.id, delegationID: proposer.id)
            return []
        }
        var made: [Delegation] = []
        var idOfStep: [Int: String] = [:]
        for shape in shapes {
            let id = newTaskID()
            var key: String?
            persist { key = try store.takeTaskKey(in: order.workspacePath) }
            idOfStep[shape.step] = id
            made.append(
                Delegation(
                    id: id, orderID: order.id, persona: proposer.persona, summary: plan.steps[shape.step].title, brief: "",
                    status: .waiting, folder: order.workspacePath, startedAt: now(), key: key, partOf: proposer.id,
                    waitsFor: shape.waits.compactMap { idOfStep[$0] }))
        }
        for index in made.indices {
            made[index].brief = Self.partBrief(plan, step: shapes[index].step, of: made, steps: shapes.map(\.step), under: proposer)
        }
        var saved: [Delegation] = []
        for part in made {
            guard persist({ try store.save(part) }) else { break }
            delegations[part.id] = part
            saved.append(part)
            emit(.delegationChanged(part))
            if let waits = waitWords(part) {
                note(part.persona, "Given out with the plan. It waits for \(waits), and starts once that is merged.", orderID: order.id, delegationID: part.id,
                    lane: .queued)
            }
        }
        return saved
    }

    /// What a part's member is told: the brief the plan was made for, the
    /// whole plan, and which step is this task's.
    static func partBrief(_ plan: CourtQuestion, step: Int, of parts: [Delegation], steps: [Int], under proposer: Delegation) -> String {
        func label(_ index: Int) -> String {
            if index == step { return " (this task)" }
            if plan.steps[index].byKing { return " (the King's own)" }
            return steps.firstIndex(of: index).flatMap { parts[$0].key }.map { " (task \($0))" } ?? ""
        }
        let listed = plan.steps.indices.map { "\($0 + 1). \(plan.steps[$0].title)\(label($0))" }.joined(separator: "\n")
        let this = plan.steps[step]
        let waits = steps.firstIndex(of: step).map { parts[$0].waitsFor ?? [] } ?? []
        let after =
            waits.isEmpty
            ? "It starts from the King's working folder as it is."
            : "It starts once the work of the steps it waits for has been merged into the King's working folder, so that work is in your copy."
        return proposer.brief + "\n\n---\n\n"
            + "The King approved the plan \"\(plan.title)\" for this work, and the court gave each of its steps to a task of its own. "
            + "This task is step \(step + 1): \(this.title)." + (this.detail.map { " \($0)" } ?? "")
            + "\n\nThe whole plan:\n\(listed)\n\n"
            + "Do only this step: the others are done by their own tasks, or by the King. \(after) "
            + "Hand back with the report tool when this step is done."
    }

    /// What the member who proposed the plan is told once it is split: to do none of it.
    static func splitWords(_ plan: CourtQuestion, _ answer: QuestionAnswer, parts: [Delegation]) -> String {
        let named = parts.map { part in "\(part.key ?? part.id) (\(part.summary))" }
        return "The King approved your plan \"\(plan.title)\"."
            + (answer.note.map { " The King adds: \($0)" } ?? "")
            + " The court has given each of its steps to a task of its own: \(named.joined(separator: ", ")). Each starts once "
            + "the steps it waits for are merged. Do not carry out any step yourself: hand back now with the report tool, "
            + "saying the plan was approved and given out."
            + (plan.steps.contains(where: \.byKing) ? " Say in your report what the King must do for the steps that are the King's own." : "")
    }

    // MARK: - Starting

    /// How a waiting part stands: ready to start, still waiting, or waiting
    /// for tasks that were dropped and will never be merged.
    enum PartStanding: Equatable {
        case ready
        case waiting
        case dropped([String])
    }

    /// `held` is the work that waits for the King's merge, by task id.
    func standing(of part: Delegation, held: Set<String>) -> PartStanding {
        var dropped: [String] = []
        var waiting = false
        for id in part.waitsFor ?? [] {
            guard let earlier = delegations[id] else {
                dropped.append(id)
                continue
            }
            switch earlier.status {
            case .running, .waiting:
                waiting = true
            case .failed, .stopped:
                dropped.append(id)
            case .completed:
                if earlier.delivery?.way == .kept {
                    dropped.append(id)
                } else if held.contains(id) || landing.contains(id) {
                    waiting = true
                }
            }
        }
        if !dropped.isEmpty { return .dropped(dropped) }
        return waiting ? .waiting : .ready
    }

    /// Starts every waiting part whose tasks are all merged, while the court
    /// has room, and asks the King about each whose task was dropped. Called
    /// whenever a task ends or its work is merged or kept.
    func startReadyParts() {
        guard takesUpWork, recovered, !shuttingDown else { return }
        let waiting = delegations.values
            .filter { $0.status == .waiting && orders[$0.orderID] != nil && endings[$0.orderID] == nil && preparing[$0.id] == nil }
            .sorted { ($0.startedAt, $0.key?.count ?? 0, $0.key ?? "", $0.id) < ($1.startedAt, $1.key?.count ?? 0, $1.key ?? "", $1.id) }
        guard !waiting.isEmpty else { return }
        let held = Set(waitingMergeRecords().map(\.merge.delegationID))
        for part in waiting {
            switch standing(of: part, held: held) {
            case .waiting:
                continue
            case .dropped(let gone):
                askAboutDropped(part, gone)
            case .ready:
                guard tasks.count + preparing.count + taskRetryWaits.count < taskLimits.atOnce else { continue }
                startPart(part, anyway: false)
            }
        }
    }

    /// Says once, on the part's record, that a task it waits for was dropped and the choice is the King's.
    private func askAboutDropped(_ part: Delegation, _ gone: [String]) {
        guard partsAskedAbout.insert(part.id).inserted else { return }
        let names = gone.map { id in delegations[id].map { "\($0.key ?? $0.id) (\($0.summary))" } ?? "task \(id)" }
        let which = names.count == 1 ? "\(names[0]), which it waits for, was" : "\(names.joined(separator: ", ")), which it waits for, were"
        note(
            part.persona,
            "\(which) not merged: stopped, failed or kept aside. It does not start by itself. Start it anyway, from the folder "
                + "as it is, or drop it too.",
            orderID: part.orderID, delegationID: part.id, lane: .waiting)
        refreshCourt()
    }

    /// Starts a waiting part: in a copy of its own made now, from the King's
    /// folder with the work it waited for merged in. `anyway` when the King
    /// started it before that.
    private func startPart(_ part: Delegation, anyway: Bool) {
        guard let order = orders[part.orderID], let persona = court.persona(part.persona) else { return }
        partsAskedAbout.remove(part.id)
        var part = part
        part.status = .running
        part.startedAt = now()
        note(
            part.persona,
            anyway
                ? "Starting at the King's word, before what it waits for was merged."
                : (part.waitsFor ?? []).isEmpty ? "Starting." : "Starting: what it waits for is merged.",
            orderID: order.id, delegationID: part.id, lane: .working)
        guard persona.worksInOwnCopy else {
            _ = begin(part, in: nil, with: persona, tellsMantriOfFailure: true)
            return
        }
        let id = part.id
        let answer: ToolAnswer = { [weak self] text, isError in
            guard isError, let self else { return }
            Task { await self.partDidNotStart(id, because: text) }
        }
        let stop = GitStop()
        let work = Task { await self.giveOwnCopy(to: part, with: persona, of: order, turn: nil, stop: stop, answer: answer) }
        preparing[id] = Preparation(orderID: order.id, turn: nil, work: work, stop: stop)
    }

    /// A part whose copy could not be made ends, and MANTRI hears why. One
    /// that was dropped or whose order ended meanwhile is left as that made it.
    private func partDidNotStart(_ id: String, because reason: String) {
        guard let part = delegations[id], part.status == .waiting, orders[part.orderID] != nil, endings[part.orderID] == nil else {
            return
        }
        closeDelegation(part, as: .failed, result: reason, tellMantri: true)
    }

    /// Starts a waiting part now at the King's word, without waiting for what it waits for.
    func startWaitingTask(delegationID id: String) {
        guard takesUpWork, let part = delegations[id], part.status == .waiting, orders[part.orderID] != nil,
            endings[part.orderID] == nil, preparing[id] == nil
        else { return }
        let atWork = tasks.count + preparing.count + taskRetryWaits.count
        guard atWork < taskLimits.atOnce else {
            emit(
                .notice(
                    "\(atWork) tasks are at work at once, the limit, so \"\(part.summary)\" cannot start now. It starts by "
                        + "itself once one of them has ended and what it waits for is merged."))
            return
        }
        startPart(part, anyway: true)
    }

    /// Why a part the King dropped did not finish, as MANTRI and the King read it.
    static let droppedByKingReason = "The King dropped this task before it started."

    /// Drops a waiting part at the King's word. The parts that wait for it
    /// then ask the King too.
    func dropWaitingPart(_ part: Delegation) {
        preparing[part.id]?.stop.request()
        note(.sarathi, "Dropping the task before it started.", orderID: part.orderID, delegationID: part.id)
        closeDelegation(part, as: .stopped, result: Self.droppedByKingReason, tellMantri: true)
    }

    // MARK: - Words

    /// What a part waits for and has not yet been merged, in words, such as
    /// "MAA-2 (Build it)". `nil` when it waits for nothing.
    func waitWords(_ part: Delegation) -> String? {
        let names = (part.waitsFor ?? []).map { id in delegations[id].map { "\($0.key ?? $0.id) (\($0.summary))" } ?? "task \(id)" }
        guard !names.isEmpty else { return nil }
        return names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// What MANTRI is told of the plan a task's end belongs to: the parts it
    /// was split into, or the plan it is a part of. `nil` for neither.
    func planWords(for delegation: Delegation) -> String? {
        if let proposer = delegation.partOf {
            return "This task is one step of the plan task \(proposer) proposed and the King approved; the court gave each step to a task of its own."
        }
        let parts = delegations.values.filter { $0.partOf == delegation.id }
            .sorted { ($0.startedAt, $0.key?.count ?? 0, $0.key ?? "", $0.id) < ($1.startedAt, $1.key?.count ?? 0, $1.key ?? "", $1.id) }
        guard !parts.isEmpty else { return nil }
        let lines = parts.map { part in
            "- task \(part.id)\(Self.kingsName(part)): \"\(part.summary)\"" + (waitWords(part).map { ", waits for \($0) to be merged" } ?? ", starts at once")
        }
        return "The King approved its plan, and the court gave each step to a task of its own, which starts once the steps it "
            + "waits for are merged. Each is brought to you as it ends:\n" + lines.joined(separator: "\n")
    }
}

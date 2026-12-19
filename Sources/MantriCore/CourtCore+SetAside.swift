import CourtContract
import Foundation

/// Setting an order aside to come back to later, and taking it up again.
///
/// Setting aside is a quit for one order: its sessions stop, and each task
/// stays on record as at work, with its own copy of the folder, its
/// conversation, anything it had handed back and any question it put to the
/// King. Taking it up again carries each task on from there, as reopening
/// the app does, and MANTRI hears what it had not heard yet.
extension CourtCore {
    /// What a task is told when its order is taken up again after the King set it aside.
    static let setAsideResumeMessage =
        "The King set this order aside while you were at work on this task, and has now taken it up again. "
        + "Carry on from where you stopped. When the work is done, hand it back with the report tool."

    /// Stops every session of a running order and keeps its work as it stands.
    func setOrderAside(orderID: String) {
        // A court that only looks is not the one running the order.
        guard takesUpWork, orders[orderID] != nil, endings[orderID] == nil else { return }
        // What MANTRI's turn was told would be told again on taking up, and
        // work it gave out in this turn could be given out twice.
        guard turn?.orderID != orderID else {
            emit(
                .notice(
                    "\(name(.mantri)) is in the middle of a turn on this order. Set it aside once that turn is over, so "
                        + "no work is given out twice."))
            return
        }
        // Each task at work waits in line from here, until it is taken up again.
        note(
            .sarathi, "Setting the order aside. Each task keeps its copy of the folder and its conversation.",
            orderID: orderID, lane: .queued)
        end(orderID, as: .setAside, reason: "")
    }

    /// Records an order as set aside once none of its sessions is left, and
    /// forgets its work in progress. Its tasks stay on record as at work.
    func shelve(_ order: Order) {
        var order = order
        order.status = .setAside
        persist { try store.save(order) }
        let taskIDs = Set(delegations.values.filter { $0.orderID == order.id }.map(\.id))
        // Its open questions stay open on record, and are asked again when it is taken up.
        for question in questions.values where taskIDs.contains(question.delegationID) {
            questions[question.id] = nil
            askCalls[question.id] = nil
        }
        forget(order.id)
        emit(.orderChanged(order))
        refreshCourt()
        pump()
    }

    /// Takes up a set-aside order again, in the folder it was given in.
    func takeUpOrder(orderID: String) {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot take an order up again."))
            return
        }
        guard orders[orderID] == nil, !shuttingDown else { return }
        var found: Order?
        persist { found = try store.order(id: orderID) }
        guard var order = found, order.status == .setAside else { return }
        if let reason = newOrderRefusal() {
            emit(.notice("The order was not taken up again. " + reason))
            return
        }
        guard workspace?.path == order.workspacePath else {
            emit(
                .notice(
                    "This order was given in \(order.workspacePath). Choose that folder as the working folder to take it "
                        + "up again."))
            return
        }
        var records: [CourtStore.TaskRecord] = []
        var open: [CourtQuestion] = []
        var held: [HeldWords] = []
        guard
            persist({
                records = try store.tasks(ofOrder: orderID)
                open = try store.openQuestions().filter { $0.orderID == orderID }
                held = try store.heldWords().filter { $0.orderID == orderID }
            })
        else { return }
        order.status = .running
        guard persist({ try store.save(order) }) else { return }
        orders[orderID] = order
        for record in records { remember(record) }
        for question in open where delegations[question.delegationID]?.status == .running {
            questions[question.id] = question
        }
        for words in held where delegations[words.delegationID]?.status == .running {
            heldWords[words.delegationID, default: []].append(words)
        }
        if !held.isEmpty { emit(.heldWordsChanged(heldWordList())) }
        emit(.orderChanged(order))
        note(.sarathi, "Taking the order up again.", orderID: orderID)
        takeUp(tasksAtWork(on: orderID).filter { tasks[$0.id] == nil }, after: .setAside)

        // Nothing is at work and nothing is left to tell: no turn could ever finish it.
        var waiting: [CourtStore.InboxItem] = []
        persist { waiting = try store.waitingInbox() }
        if orders[orderID] != nil, endings[orderID] == nil, tasksAtWork(on: orderID).isEmpty,
            !landing.contains(where: { delegations[$0]?.orderID == orderID }),
            !waiting.contains(where: { $0.orderID == orderID })
        {
            end(orderID, as: .failed, reason: "Nothing of this order was left to take up again.")
            return
        }
        startReadyParts()
        pump()
        refreshCourt()
    }
}

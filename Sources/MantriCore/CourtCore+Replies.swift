import CourtContract
import Foundation

/// What the King writes on a card: words for one running task, which go
/// straight into its session, and a follow-up to an order that has ended,
/// which MANTRI hears as a new order.
extension CourtCore {
    /// Tells one running task what the King wrote on its card. Nothing waits
    /// for MANTRI: the words reach the task's session at once, and MANTRI
    /// hears of them with the task's result (see `toldWords(for:)`).
    func tellTask(delegationID id: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !shuttingDown else { return }
        let orderID = delegations[id]?.orderID ?? ""
        func refuse(_ reason: String) {
            emit(.replyRefused(orderID: orderID, delegationID: id, text: text, reason: reason))
        }
        guard takesUpWork else {
            return refuse("This court is only looking at the records, so it cannot tell a task anything.")
        }
        guard let delegation = delegations[id], delegation.status == .running, endings[delegation.orderID] == nil else {
            return refuse("This task is no longer at work, so it cannot be told anything.")
        }
        let who = name(delegation.persona)
        guard !landing.contains(id) else {
            return refuse("\(who) has already handed this work back. Its result is on its way to \(name(.mantri)).")
        }
        guard taskRetryWaits[id] == nil else {
            return refuse("\(who) is about to start this task again after an error. Say it again in a minute.")
        }
        if isParked(id), let question = openQuestion(of: id) {
            return refuse("\(who) is waiting for your answer to \"\(question.title)\". Answer it on the card; you can tell it more once it carries on.")
        }
        guard let session = tasks[id] else {
            return refuse("\(who) has no session at work on this task right now. Say it again in a moment.")
        }
        let message =
            "A message from the King, written on this task's card while you work. It comes straight from the King, "
            + "not through \(name(.mantri)), and where it differs from your brief the King's word stands:\n\n\(text)"
        guard session.run.send(message) else {
            return refuse("\(who) has already finished this work. Its result is on its way to \(name(.mantri)).")
        }
        record(delegation.persona, .told, text, orderID: delegation.orderID, delegationID: id)
    }

    /// Gives MANTRI what the King wrote on the card of an order that has
    /// ended, as a new order that follows it up in the same conversation.
    func followUp(orderID: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !shuttingDown else { return }
        func refuse(_ reason: String) {
            emit(.replyRefused(orderID: orderID, delegationID: nil, text: text, reason: reason))
        }
        var earlier: Order?
        persist { earlier = try store.order(id: orderID) }
        guard let earlier else {
            return refuse("That order is no longer in the records, so it cannot be followed up. Give a new order instead.")
        }
        guard earlier.status != .running else {
            return refuse(
                "This order is still at work. Tell one of its tasks from the task's card, or follow it up once \(name(.mantri)) has reported.")
        }
        guard earlier.status != .setAside else {
            return refuse("This order is set aside. Take it up again to go on with it, or give a new order.")
        }
        if let reason = newOrderRefusal() { return refuse(reason) }
        guard let folder = chosenFolder, folder == earlier.workspacePath else {
            return refuse(
                "This order was given in \(earlier.workspacePath), and the working folder is now another. "
                    + "Choose that folder again to follow it up, or give a new order here.")
        }
        let ended =
            switch earlier.status {
            case .reported: "which you reported on"
            case .failed: "which failed"
            case .stopped: "which the King stopped"
            case .running: "which is still at work"
            case .setAside: "which the King set aside"
            }
        let heard =
            "[Follow-up from the King] This follows up the King's earlier order \"\(ClaudeStreamParser.shorten(earlier.text, to: 300))\", "
            + "\(ended). The King wrote it on that order's card:\n\n\(text)"
        startOrder(text: text, in: folder, heardAs: heard, followUpOf: orderID)
    }

    /// What MANTRI is told, with a task's result, of what the King told the
    /// task from its card while it worked. `nil` when the King told it nothing.
    func toldWords(for delegation: Delegation) -> String? {
        var lines: [String] = []
        persist { lines = try store.toldLines(delegationID: delegation.id) }
        guard !lines.isEmpty else { return nil }
        let quoted = lines.map { "- \"\(ClaudeStreamParser.shorten($0, to: 400))\"" }.joined(separator: "\n")
        return "While it worked, the King told \(name(delegation.persona)) this from the task's card, straight into its session:\n"
            + quoted
    }
}

import CourtContract
import Foundation

/// Taking back an order the King has only just given.
///
/// For a few seconds after it is given, and only while no court member has
/// been given work for it, an order can be taken back as if it had never
/// been given: MANTRI's turn on it is stopped, and it leaves the records
/// with everything that was kept for it. Nothing in the King's folder has
/// changed by then, since only a court member works there. If MANTRI had
/// begun to hear it, its next turn in that folder is told to let it go,
/// since MANTRI's conversation there goes on from one order to the next.
extension CourtCore {
    func takeBackOrder(orderID: String) {
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it cannot take an order back."))
            return
        }
        if let refusal = takeBackRefusal(orderID) {
            emit(.notice(refusal))
            return
        }
        guard let order = orders[orderID] else { return }
        let wasHeard = turn?.orderID == orderID || turnRetries[orderID] != nil || retryWaits[orderID] != nil
        if wasHeard { takenBackHeard[order.workspacePath, default: []].append(order.text) }
        endings[orderID] = Ending(status: .stopped, reason: "Taken back.", takesBack: true)
        if turn?.orderID == orderID { turn?.run.stop() }
        settleEnding(of: orderID)
    }

    /// Why an order cannot be taken back now, or nil when it can.
    func takeBackRefusal(_ orderID: String) -> String? {
        guard let order = orders[orderID], endings[orderID] == nil else {
            return "That order has already ended, so there is nothing to take back."
        }
        let seconds = Int(takeBackWindow.rounded())
        if now().timeIntervalSince(order.createdAt) > takeBackWindow {
            return "That order can no longer be taken back: an order can be taken back only in the first \(seconds) seconds. Stop it instead."
        }
        let isGivenOut =
            delegations.values.contains { $0.orderID == orderID } || preparing.values.contains { $0.orderID == orderID }
        if isGivenOut {
            return "That order can no longer be taken back: \(name(.mantri)) has already given out work for it. Stop it instead."
        }
        return nil
    }

    /// Removes a taken-back order from the records, once nothing is at work on it.
    func withdraw(_ order: Order) {
        forget(order.id)
        if persist({ try store.deleteOrder(id: order.id) }) {
            forgetGitHubActions(ofOrder: order.id)
            attachments.remove(for: order.id)
            emit(.orderDeleted(orderID: order.id))
        }
        refreshCourt()
        pump()
    }

    /// What MANTRI's next turn in `folder` is told first about orders taken back after it began to
    /// hear them, or nil when there are none. Said once: the next turn has it.
    func takenBackNote(for folder: String) -> String? {
        guard let texts = takenBackHeard.removeValue(forKey: folder), !texts.isEmpty else { return nil }
        let quoted = texts.map { "\"\($0)\"" }.joined(separator: ", ")
        let them = texts.count == 1 ? "that order" : "those orders"
        return "[Court note] The King took back \(texts.count == 1 ? "the order" : "the orders") \(quoted) before any work "
            + "was given out. Do nothing more about \(them), and do not bring \(texts.count == 1 ? "it" : "them") up unless the King does."
    }
}

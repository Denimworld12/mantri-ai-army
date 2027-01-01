import CourtContract
import Foundation

/// Taking back an order the King has only just given.
///
/// For a few seconds after it is given, and only while no court member has
/// been given work for it, an order can be taken back as if it had never
/// been given: MANTRI's turn on it is stopped, and it leaves the records
/// with everything that was kept for it. Nothing in the King's folder has
/// changed by then, since only a court member works there. If MANTRI had
/// begun to hear it, the folder's news tells MANTRI to let it go, since its
/// conversation there goes on from one order to the next. The news is kept
/// in the records until a turn that carries it ends well, so a turn that is
/// tried again, or a quit, does not lose it.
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
        if wasHeard { tellMantriLater(Self.takenBackNews(order.text), in: order.workspacePath) }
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

    /// What MANTRI is told of an order it began to hear before the King took it back.
    ///
    /// The news comes after the order it is heard with, under words saying it
    /// outweighs what came before. Changing an order often gives it again in the
    /// same words, so the line is bound to the one giving taken back: an order
    /// given after it, word for word the same or not, is not touched by it.
    static func takenBackNews(_ text: String) -> String {
        "Took back an earlier giving of the order \"\(ClaudeStreamParser.shorten(text, to: 200))\", "
            + "before any work was given out for it: let that giving go, and do not bring it up unless the King does. "
            + "This touches only that giving. An order the King gave after it, even in the very same words, "
            + "is a new order and stands: carry it out."
    }
}

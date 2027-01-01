import CourtContract
import Foundation

/// DOOT's engine: carries word of what waits on the King to the King outside
/// the window. Each notification's title says what its card asks of the King,
/// and for which folder ("Ready to merge · almanac"); its body says what about.
struct Dispatch: Sendable {
    /// Supplied by the shell. `nil` means there is nowhere to post to.
    var poster: (any NotificationPosting)?

    static let bodyLimit = 180

    /// What a card asks of the King, and the folder it is for: a notification's title.
    static func title(_ ask: String, in folder: String) -> String {
        guard !folder.isEmpty else { return ask }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return name.isEmpty || name == "/" ? ask : "\(ask) · \(name)"
    }

    /// Posts a notification for `report`. Returns `true` if the system took it.
    /// A report that ends on a question says that question, so the King reads
    /// what is asked, and not the report's first lines.
    func deliver(_ report: Report, for order: Order, from orchestrator: PersonaInfo) async -> Bool {
        guard let poster else { return false }
        if let asks = report.asks {
            return await poster.post(
                title: Self.title("\(orchestrator.name) asks you", in: order.workspacePath), body: "“\(Self.body(for: asks))” Open it to answer.",
                identifier: report.id, orderID: order.id)
        }
        return await poster.post(
            title: Self.title("Report to read", in: order.workspacePath),
            body: "\(orchestrator.name): \(Self.body(for: report.text))",
            identifier: report.id,
            orderID: order.id)
    }

    /// Posts a notification that `order` failed, and why. Returns `true` if the system took it.
    func deliverFailure(of order: Order, reason: String) async -> Bool {
        guard let poster else { return false }
        return await poster.post(
            title: Self.title("Order failed", in: order.workspacePath),
            body: "“\(ClaudeStreamParser.shorten(order.text, to: 80))”: \(Self.body(for: reason))",
            identifier: order.id,
            orderID: order.id)
    }

    /// Posts a notification that a member waits on the King's answer. Returns `true` if the system took it.
    func deliverQuestion(_ question: CourtQuestion, from asker: String, in folder: String) async -> Bool {
        guard let poster else { return false }
        let isPlan = question.kind == .plan
        let picks = question.items.count > 1 ? "\(question.items.count) questions to answer" : "choose an answer"
        return await poster.post(
            title: Self.title(isPlan ? "Plan to approve" : "Decision needed", in: folder),
            body: isPlan
                ? "\(asker) proposes “\(Self.body(for: question.title))”. Approve it, send it back or let it go on its card."
                : "\(asker) asks “\(Self.body(for: question.title))”: \(picks) on its card.",
            identifier: question.id,
            orderID: question.orderID)
    }

    /// Posts a notification that a task's finished work waits for the King
    /// to merge or discard it. Returns `true` if the system took it.
    func deliverMerge(_ merge: WaitingMerge, from member: String) async -> Bool {
        guard let poster else { return false }
        let files = merge.files.count == 1 ? "1 file" : "\(merge.files.count) files"
        return await poster.post(
            title: Self.title("Ready to merge", in: merge.workspacePath),
            body: "\(member)'s work on “\(Self.body(for: merge.summary))” changes \(files). Merge or discard it on its card.",
            identifier: "merge:\(merge.delegationID)",
            orderID: merge.orderID)
    }

    /// Posts a notification that a member's task waits for a sign-in to its tool. Returns `true` if the system took it.
    func deliverSignInWait(who: String, tool: String, orderID: String, identifier: String) async -> Bool {
        guard let poster else { return false }
        return await poster.post(
            title: "\(who) needs a sign-in to \(tool)",
            body: "Nobody is signed in to \(tool), so \(who)'s task waits, with its work kept. Sign in or move it on its card.",
            identifier: identifier,
            orderID: orderID)
    }

    /// Word that the court has stopped trying a task, and holds it for the King.
    func deliverStuckTask(title: String, orderID: String, identifier: String) async -> Bool {
        guard let poster else { return false }
        return await poster.post(
            title: title,
            body: "The task waits, with its work kept. Move it to another tool, wait and try again, or stop it, on its card.",
            identifier: identifier,
            orderID: orderID)
    }

    /// A text cut down to notification size: plain sentences, one paragraph.
    static func body(for text: String) -> String {
        let plain = PlainText.reading(text)
        guard plain.count > bodyLimit else { return plain }
        return String(plain.prefix(bodyLimit - 1)) + "…"
    }
}

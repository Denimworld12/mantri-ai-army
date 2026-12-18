import CourtContract
import Foundation

/// DOOT's engine: carries MANTRI's report, or word that an order failed, to
/// the King outside the window.
struct Dispatch: Sendable {
    /// Supplied by the shell. `nil` means there is nowhere to post to.
    var poster: (any NotificationPosting)?

    static let bodyLimit = 180

    /// Posts a notification for `report`. Returns `true` if the system took it.
    /// A report that ends on a question says that question, so the King reads
    /// what is asked, and not the report's first lines.
    func deliver(_ report: Report, for order: Order, from orchestrator: PersonaInfo) async -> Bool {
        guard let poster else { return false }
        if let asks = report.asks {
            return await poster.post(
                title: "\(orchestrator.name) has a question", body: "“\(Self.body(for: asks))” Open it to answer.",
                identifier: report.id, orderID: order.id)
        }
        return await poster.post(
            title: "Report from \(orchestrator.name)",
            body: Self.body(for: report.text),
            identifier: report.id,
            orderID: order.id)
    }

    /// Posts a notification that `order` failed, and why. Returns `true` if the system took it.
    func deliverFailure(of order: Order, reason: String) async -> Bool {
        guard let poster else { return false }
        return await poster.post(
            title: "An order failed",
            body: "“\(ClaudeStreamParser.shorten(order.text, to: 80))”: \(Self.body(for: reason))",
            identifier: order.id,
            orderID: order.id)
    }

    /// Posts a notification that a member waits on the King's answer. Returns `true` if the system took it.
    func deliverQuestion(_ question: CourtQuestion, from asker: String) async -> Bool {
        guard let poster else { return false }
        return await poster.post(
            title: question.kind == .plan ? "\(asker) proposes a plan" : "\(asker) has a question",
            body: "“\(Self.body(for: question.title))”. Answer it on its card.",
            identifier: question.id,
            orderID: question.orderID)
    }

    /// A text cut down to notification size: plain sentences, one paragraph.
    static func body(for text: String) -> String {
        let plain = PlainText.reading(text)
        guard plain.count > bodyLimit else { return plain }
        return String(plain.prefix(bodyLimit - 1)) + "…"
    }
}

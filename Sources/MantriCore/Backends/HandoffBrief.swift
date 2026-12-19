import CourtContract
import Foundation

/// What a session that starts fresh in place of another is told of the
/// work so far: a short summary in four parts (the goal, the decisions
/// made, where things stand, what is left), built from the court's own
/// records and given as the new session's opening words.
///
/// A conversation cannot move from one tool to another, or from one
/// account to another, and sometimes cannot be continued at all. Rather
/// than replay it, the court tells the new session what it wrote down: the
/// orders, the work given out, the instructions sent, what was handed back.
/// This is not the old session's memory. Reasoning that was never recorded
/// as a decision or a result is not in it, and the brief says so.
enum HandoffBrief {
    static let marker = "[Court handoff]"
    /// How much of a long result or report goes into a brief.
    static let resultLimit = 400
    /// How many recent lines of a task's activity go into its brief.
    static let activityLimit = 12
    /// How many earlier orders in the folder are listed.
    static let earlierOrderLimit = 5

    /// MANTRI's brief, for a new conversation in a working folder.
    ///
    /// - Parameters:
    ///   - current: the order the new turn is for, with its tasks and activity.
    ///   - earlier: other orders given in the same folder, oldest first.
    ///   - reason: why the earlier conversation could not be continued.
    ///   - name: a persona's name.
    static func forMantri(
        current: OrderRecord, earlier: [OrderRecord], reason: String, name: (PersonaID) -> String
    ) -> String {
        let mantri = name(.mantri)
        var parts = [
            "\(marker) \(mantri), your earlier conversation in this folder cannot be continued (\(reason)), so this one "
                + "starts from the court's records instead. They hold what was ordered, given out, instructed and handed "
                + "back; reasoning that was never written down is not in them."
        ]

        parts.append(section("Goal", ["The King's order you are working on: \"\(shorten(current.order.text, to: 600))\""]))

        var decisions: [String] = []
        for delegation in current.delegations {
            decisions.append("Gave task \(delegation.id) to \(name(delegation.persona)): \"\(delegation.summary)\"")
            for steer in current.activity
            where [.steered, .told, .asked, .answered, .interrupted].contains(steer.kind) && steer.delegationID == delegation.id {
                switch steer.kind {
                case .interrupted: decisions.append("The King interrupted task \(delegation.id) while it worked")
                case .told: decisions.append("The King told task \(delegation.id), from its card: \"\(shorten(steer.text, to: 300))\"")
                case .asked: decisions.append("Task \(delegation.id) asked the King: \"\(shorten(steer.text, to: 300))\"")
                case .answered: decisions.append("The King answered task \(delegation.id): \(shorten(steer.text, to: 300))")
                default: decisions.append("Sent task \(delegation.id) a new instruction: \"\(shorten(steer.text, to: 300))\"")
                }
            }
        }
        parts.append(section("Decisions so far", decisions, empty: "No work has been given out for this order yet."))

        var status: [String] = []
        var atWork = 0
        for delegation in current.delegations {
            let task = "Task \(delegation.id) (\(name(delegation.persona)), \"\(delegation.summary)\")"
            switch delegation.status {
            case .running:
                atWork += 1
                status.append("\(task): still at work.")
            case .completed:
                status.append("\(task): handed back. \(name(delegation.persona)) said: \(shorten(delegation.result ?? "", to: resultLimit))")
            case .failed:
                status.append("\(task): did not finish: \(shorten(delegation.result ?? "no reason was given", to: resultLimit))")
            case .stopped:
                status.append("\(task): stopped before it finished.")
            case .waiting:
                atWork += 1
                status.append("\(task): one step of an approved plan, not started: it waits for earlier steps to be merged.")
            }
            if let outcome = delegation.outcome, delegation.status != .running, delegation.status != .waiting {
                status.append("  What became of its files: \(shorten(outcome, to: 300))")
            }
        }
        parts.append(section("Current status", status, empty: "Nothing has been handed back yet."))

        var left: [String] = []
        if atWork > 0 {
            left.append("\(atWork) task\(atWork == 1 ? " is" : "s are") still at work; the results will be brought to you. Do not give that work out again.")
        }
        left.append("Whatever follows this summary is what you are being told now; act on it.")
        left.append("When the order is done, report to the King.")
        parts.append(section("What is left", left))

        let shown = earlier.suffix(earlierOrderLimit).map { record -> String in
            let order = "\"\(shorten(record.order.text, to: 200))\""
            switch record.order.status {
            case .reported: return "\(order): reported. \(shorten(record.report?.text ?? "", to: 300))"
            case .running: return "\(order): still running."
            case .stopped: return "\(order): stopped by the King."
            case .setAside: return "\(order): set aside by the King, to be taken up later."
            case .failed: return "\(order): failed. \(shorten(record.order.failure ?? "", to: 200))"
            }
        }
        if !shown.isEmpty {
            parts.append(section("Earlier orders in this folder, oldest first", shown))
        }
        return parts.joined(separator: "\n\n")
    }

    /// A court member's brief, for a task that starts over in a new session.
    /// The task's own brief follows it in the opening message, unchanged.
    ///
    /// - Parameters:
    ///   - activity: the task's recorded activity, oldest first.
    static func forTask(
        _ delegation: Delegation, activity: [Activity], reason: String, name: (PersonaID) -> String
    ) -> String {
        let mine = activity.filter { $0.delegationID == delegation.id }
        var parts = [
            "\(marker) You are taking over task \(delegation.id), which was begun in an earlier session that cannot be "
                + "continued (\(reason)). This summary from the court's records stands in for that session; reasoning "
                + "that was never written down is not in it."
        ]
        parts.append(section("Goal", ["The brief below, as you were first given it: \"\(delegation.summary)\"."]))

        let steers = mine.filter { [.steered, .told, .asked, .answered, .interrupted].contains($0.kind) }.map { line -> String in
            switch line.kind {
            case .interrupted: "The King interrupted your work here, then let it go on."
            case .asked: "You asked the King: \"\(shorten(line.text, to: 400))\""
            case .answered: "The King answered: \(shorten(line.text, to: 400))"
            default:
                "Instruction from \(line.kind == .told ? "the King" : name(.mantri)) while the work went on: \"\(shorten(line.text, to: 400))\""
            }
        }
        parts.append(section("Decisions so far", steers, empty: "No instruction beyond the brief was recorded."))

        var status: [String] = []
        let work = mine.filter { $0.kind == .tool || $0.kind == .refused }.suffix(activityLimit)
        for line in work {
            status.append(line.kind == .refused ? "Refused or failed: \(shorten(line.text, to: 200))" : "Did: \(shorten(line.text, to: 200))")
        }
        if let said = mine.last(where: { $0.kind == .said }) {
            status.append("Last words recorded: \"\(shorten(said.text, to: resultLimit))\"")
        }
        parts.append(section("Current status", status, empty: "Nothing was recorded as done before the session ended."))

        parts.append(
            section(
                "What is left",
                [
                    "Look at the folder as it is now first: earlier work may already be there, partly done.",
                    "Finish the work the brief asks for, following any instruction above, and hand it back with the report tool.",
                ]))
        return parts.joined(separator: "\n\n")
    }

    private static func section(_ title: String, _ lines: [String], empty: String? = nil) -> String {
        let body = lines.isEmpty ? (empty.map { ["- \($0)"] } ?? []) : lines.map { $0.hasPrefix("  ") ? $0 : "- \($0)" }
        return ([title + ":"] + body).joined(separator: "\n")
    }

    /// `text` on one line, cut to `limit` characters.
    static func shorten(_ text: String, to limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }
}

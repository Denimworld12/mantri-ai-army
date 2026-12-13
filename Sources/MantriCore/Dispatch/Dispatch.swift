import CourtContract
import Foundation

/// DOOT's engine: carries MANTRI's report to the King outside the window.
struct Dispatch: Sendable {
    /// Supplied by the shell. `nil` means there is nowhere to post to.
    var poster: (any NotificationPosting)?

    static let bodyLimit = 180

    /// Posts a notification for `report`. Returns `true` if the system took it.
    func deliver(_ report: Report, for order: Order, from orchestrator: PersonaInfo) async -> Bool {
        guard let poster else { return false }
        return await poster.post(
            title: "Report from \(orchestrator.name)",
            body: Self.body(for: report.text),
            identifier: report.id)
    }

    /// The report cut down to notification size: plain text, one paragraph.
    static func body(for text: String) -> String {
        let plain = text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard plain.count > bodyLimit else { return plain }
        return String(plain.prefix(bodyLimit - 1)) + "…"
    }
}

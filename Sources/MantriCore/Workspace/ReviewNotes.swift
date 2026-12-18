import CourtContract
import Foundation

/// What a reviewer of held work said, read for the Merge card: its one-word
/// advice (a `Verdict:` line), each thing it found (a `Finding:` line each),
/// and the rest of its words as they are.
///
/// Labels are read as `MergeNotes` reads its own: at the start of a line,
/// in any case, after a list mark or bold marks. A finding is one item to a
/// line, so it may hold semicolons. When several `Verdict:` lines are given,
/// the last one stands.
struct ReviewNotes: Equatable, Sendable {
    var verdict: MergeReview.Verdict?
    var findings: [String] = []
    /// What is left once the labelled lines are taken out.
    var note: String = ""

    init(verdict: MergeReview.Verdict? = nil, findings: [String] = [], note: String = "") {
        self.verdict = verdict
        self.findings = findings
        self.note = note
    }

    init(reading report: String) {
        var rest: [Substring] = []
        for raw in report.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let finding = Self.after("finding", in: line) {
                if !finding.isEmpty { findings.append(finding) }
            } else if let words = Self.after("verdict", in: line) {
                verdict = Self.verdict(in: words)
            } else {
                rest.append(raw)
            }
        }
        note = rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The words after `label:` at the start of `line`, if it starts so.
    private static func after(_ label: String, in line: String) -> String? {
        var text = Substring(line)
        for mark in ["- ", "* ", "• "] where text.hasPrefix(mark) {
            text = text.dropFirst(mark.count)
            break
        }
        let digits = text.prefix { $0.isNumber }
        if !digits.isEmpty, text.dropFirst(digits.count).hasPrefix(". ") || text.dropFirst(digits.count).hasPrefix(") ") {
            text = text.dropFirst(digits.count + 2)
        }
        text = text.drop { $0 == "*" || $0 == "_" || $0 == " " }
        guard text.lowercased().hasPrefix(label) else { return nil }
        var rest = text.dropFirst(label.count).drop { $0 == "*" || $0 == "_" || $0 == " " }
        guard rest.first == ":" else { return nil }
        rest = rest.dropFirst()
        return rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*_")))
    }

    /// Which of the three a verdict line names. "Do not merge" is looked
    /// for first: it holds the word "merge", as "sound to merge" does.
    private static func verdict(in words: String) -> MergeReview.Verdict? {
        let said = words.lowercased().replacingOccurrences(of: "’", with: "'")
        if said.contains("do not merge") || said.contains("don't merge") || said.contains("not fit") { return .doNotMerge }
        if said.contains("needs changes") || said.contains("need changes") || said.contains("changes first")
            || said.contains("after changes")
        {
            return .needsChanges
        }
        if said.hasPrefix("sound") || said.contains("fit to merge") { return .sound }
        return nil
    }
}

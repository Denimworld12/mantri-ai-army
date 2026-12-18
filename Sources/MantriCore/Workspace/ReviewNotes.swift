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

    /// Which of the three a verdict line names, read strictly: the line must
    /// begin with one of the words the brief asks for, standing alone or
    /// followed only by a stop or a reason ("sound.", "needs changes: …").
    /// Anything else, a paraphrase such as "unfit to merge" or "it isn't fit
    /// to merge" among them, is no clear word, and so never taken as sound.
    ///
    /// "Sound" passes work, so it is read the strictest: alone, or followed by
    /// a full stop or "!" and words that name no other verdict and hold no
    /// negation or hedge ("sound. Nothing to put right."). "Sound - but do not
    /// merge", "sound (not really)" or "sound if it is tested" is no clear word.
    private static func verdict(in words: String) -> MergeReview.Verdict? {
        let said = words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let named: [(String, MergeReview.Verdict)] = [
            ("do not merge", .doNotMerge), ("don't merge", .doNotMerge),
            ("needs changes", .needsChanges), ("need changes", .needsChanges),
            ("sound", .sound),
        ]
        for (phrase, verdict) in named where said.hasPrefix(phrase) {
            let rest = said.dropFirst(phrase.count)
            guard let next = rest.first else { return verdict }
            if verdict == .sound { return soundStandsAlone(rest) ? .sound : nil }
            return ".,;:!-\u{2013}\u{2014}(".contains(next) || (next == " " && rest.dropFirst().first.map { "-\u{2013}\u{2014}(".contains($0) } == true)
                ? verdict : nil
        }
        return nil
    }

    /// Words after "sound" that leave it sound: a full stop or "!", then
    /// nothing that names another verdict, negates or hedges.
    private static func soundStandsAlone(_ rest: Substring) -> Bool {
        guard let stop = rest.first, stop == "." || stop == "!" else { return false }
        let after = rest.dropFirst()
        for phrase in ["do not merge", "don't merge", "needs changes", "need changes", "n't"] where after.contains(phrase) {
            return false
        }
        let words = after.split { !$0.isLetter }
        return !words.contains { ["not", "no", "never", "but", "unless", "if", "unfit", "unsound"].contains($0) }
    }
}

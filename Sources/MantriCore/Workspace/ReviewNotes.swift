import CourtContract
import Foundation

/// What a reviewer of held work said, read for the Merge card: its one-word
/// advice (a `Verdict:` line), each thing it found (a `Finding:` line each),
/// and the rest of its words as they are.
///
/// Labels are read as `MergeNotes` reads its own: at the start of a line,
/// in any case, after a list mark or bold marks, and also after a heading's
/// or a quote's marks. A finding is one item to a
/// line, so it may hold semicolons. When several `Verdict:` lines are given,
/// they stand only if every one of them names the same verdict: lines that
/// differ, or one that is no clear word, leave no clear word, never sound.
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
        var verdicts: [MergeReview.Verdict?] = []
        for raw in report.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let finding = Self.after("finding", in: line) {
                if !finding.isEmpty { findings.append(finding) }
            } else if let words = Self.after("verdict", in: line) {
                verdicts.append(Self.verdict(in: words))
            } else {
                rest.append(raw)
            }
        }
        note = rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = verdicts.first, verdicts.allSatisfy({ $0 == first }) { verdict = first }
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
        // Bold marks, and a heading's or a quote's marks: a verdict in either is still a verdict.
        text = text.drop { $0 == "*" || $0 == "_" || $0 == " " || $0 == "#" || $0 == ">" }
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
    /// "Sound" passes work, so it is read the strictest: alone on its line,
    /// with at most a full stop or "!", or with the very words the brief gives
    /// for it ("sound (fit to merge as it is)"). Anything more on the line,
    /// "sound - but do not merge", "sound. Hold off" or "sound. Nothing to put
    /// right." alike, is no clear word: what follows "sound" is not weighed.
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

    /// What may follow "sound" on its line and leave it sound: a stop, or the
    /// brief's own gloss for it, and nothing else.
    private static func soundStandsAlone(_ rest: Substring) -> Bool {
        var after = rest.trimmingCharacters(in: .whitespaces)
        if after.hasSuffix(".") || after.hasSuffix("!") { after.removeLast() }
        return after.isEmpty || after == "." || after == "!" || after == "(\(soundGloss))"
    }

    /// The words the brief gives for "sound", which a reviewer may copy.
    static let soundGloss = "fit to merge as it is"
}

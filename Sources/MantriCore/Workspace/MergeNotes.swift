import Foundation

/// What a member said it checked, what it did not, and what it said could
/// go wrong, read from the words it handed back. A member whose work waits
/// for the King's merge is asked to end its report with a line `Checked: …`
/// and a line `Not checked: …`, and may add a line `Risks: …`; the Merge
/// card shows them (the risks through `MergeRisks`).
///
/// Each line may name several things, split by semicolons, or be followed
/// by a list, one thing to an item. Markdown emphasis around the label and a
/// list mark in front of it are allowed. Nothing else in the report is read.
struct MergeNotes: Equatable, Sendable {
    var checked: [String] = []
    var notChecked: [String] = []
    var risks: [String] = []

    init(checked: [String] = [], notChecked: [String] = [], risks: [String] = []) {
        self.checked = checked
        self.notChecked = notChecked
        self.risks = risks
    }

    init(reading report: String) {
        var current: WritableKeyPath<MergeNotes, [String]>?
        for raw in report.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let (part, rest) = Self.labelled(line) {
                current = part
                self[keyPath: part] += Self.items(rest)
            } else if let part = current, let item = Self.listItem(line) {
                self[keyPath: part] += Self.items(item)
            } else if !line.isEmpty || current == nil {
                current = nil
            }
        }
    }

    /// The part a label at the start of `line` names, and what follows it.
    private static func labelled(_ line: String) -> (WritableKeyPath<MergeNotes, [String]>, String)? {
        var text = Substring(line)
        if let item = listItem(line) { text = Substring(item) }
        text = text.drop { $0 == "*" || $0 == "_" }
        let labels: [(String, WritableKeyPath<MergeNotes, [String]>)] = [
            ("not checked", \.notChecked), ("unchecked", \.notChecked), ("checked", \.checked), ("risks", \.risks), ("risk", \.risks),
        ]
        for (label, part) in labels where text.lowercased().hasPrefix(label) {
            var rest = text.dropFirst(label.count).drop { $0 == "*" || $0 == "_" || $0 == " " }
            guard rest.first == ":" else { continue }
            rest = rest.dropFirst().drop { $0 == "*" || $0 == "_" || $0 == " " }
            return (part, String(rest))
        }
        return nil
    }

    /// What a list item says, without its mark: `- `, `* `, `• ` or `1. `.
    private static func listItem(_ line: String) -> String? {
        for mark in ["- ", "* ", "• "] where line.hasPrefix(mark) {
            return String(line.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
        }
        let digits = line.prefix { $0.isNumber }
        let after = line.dropFirst(digits.count)
        guard !digits.isEmpty, after.hasPrefix(". ") || after.hasPrefix(") ") else { return nil }
        return String(after.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }

    private static func items(_ text: String) -> [String] {
        text.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*_")) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

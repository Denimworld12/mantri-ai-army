import Foundation

/// The question a report ends on, if it ends on one.
///
/// MANTRI often closes a report by asking the King something: "Please confirm
/// this is the right repo", "tell me to go ahead", "Shall I start?". Nothing
/// else records that question, so the window reads it from the report itself.
/// A report's last paragraphs are read from the end. Each paragraph that asks
/// is taken, up to two, and the reading stops at the first that does not ask.
/// A paragraph asks when one of its sentences ends in a question mark, or when
/// it asks for a go-ahead or a confirmation in so many words.
///
/// Its only use is to put the question, and a quick way to answer it, in
/// front of the King. It never answers anything itself.
public enum ClosingQuestion {
    /// At most this many of the last paragraphs are taken.
    public static let paragraphLimit = 2
    /// The question is cut to this many characters.
    public static let lengthLimit = 600

    /// The question `markdown` ends on, as plain words, or nil when it ends on none.
    public static func of(_ markdown: String) -> String? {
        var taken: [String] = []
        for paragraph in paragraphs(of: markdown).reversed() {
            guard let words = paragraph, asks(words), taken.count < paragraphLimit else { break }
            taken.insert(words, at: 0)
        }
        guard !taken.isEmpty else { return nil }
        let question = taken.joined(separator: " ")
        guard question.count > lengthLimit else { return question }
        return String(question.prefix(lengthLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Whether plain words ask the King something.
    static func asks(_ words: String) -> Bool {
        let range = NSRange(words.startIndex..., in: words)
        return askings.contains { $0.firstMatch(in: words, range: range) != nil }
    }

    private static let askings: [NSRegularExpression] = [
        // A sentence that ends in a question mark.
        #"\?(?=["'”’)\]]*(\s|$))"#,
        // A go-ahead or a confirmation asked for in so many words.
        #"\b(please confirm|confirm (that|this|whether|which|if)|tell me (to|if|whether|which)|say "?(go|yes|go ahead)"?(\s|[.,!]|$)|"#
            + #"shall i|should i|do you want|would you like|want me to|let me know (if|whether|which|what|how)|"#
            + #"(waiting|wait) (for|on) your (go-ahead|answer|word|ok|okay|reply|decision)|your go-ahead)"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// The paragraphs of `markdown` as plain words. A code block, a table or a rule
    /// is a paragraph with no words (nil), so that reading backwards stops at it.
    static func paragraphs(of markdown: String) -> [String?] {
        var found: [String?] = []
        var lines: [String] = []
        var fence: String?
        func close() {
            if !lines.isEmpty { found.append(plain(lines)) }
            lines = []
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if line.hasPrefix(open) { fence = nil }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                close()
                fence = String(line.prefix(3))
                found.append(nil)
                continue
            }
            if line.isEmpty {
                close()
                continue
            }
            if line.hasPrefix("|") || line.allSatisfy({ "-*_ ".contains($0) }) {
                close()
                found.append(nil)
                continue
            }
            // A new list item starts a paragraph of its own.
            if isListItem(line) { close() }
            lines.append(line)
        }
        close()
        return found
    }

    private static func isListItem(_ line: String) -> Bool {
        line.range(of: #"^([-*+]|\d+[.)])\s"#, options: .regularExpression) != nil
    }

    /// Lines of one paragraph as plain words on one line: no heading, list or quote
    /// marks, no emphasis or code marks, and a link as its words.
    private static func plain(_ lines: [String]) -> String {
        var text = lines.map { line in
            line.replacingOccurrences(of: #"^(#{1,6}\s+|>\s*|[-*+]\s+(\[[ xX]\]\s+)?|\d+[.)]\s+)"#, with: "", options: .regularExpression)
        }.joined(separator: " ")
        text = text.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        text = text.replacingOccurrences(of: #"(^|[^\w*])[*_]([^*_]+)[*_](?!\w)"#, with: "$1$2", options: .regularExpression)
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}

import Foundation

/// The question a report ends on, if it ends on one.
///
/// MANTRI often closes a report by asking the King something: "Please confirm
/// this is the right repo", "tell me to go ahead", "Shall I start?". Nothing
/// else records that question, so the window reads it from the report itself.
/// A report's last paragraphs are read from the end. Each paragraph that asks
/// is taken, up to two, and the reading stops at the first that does not ask.
/// A paragraph asks when its last sentence ends in a question mark, or when one
/// of its sentences asks for a go-ahead or a confirmation in so many words. A
/// question answered in place ("Why did it fail? The token had expired.") and
/// a sign-off ("Let me know if you have any questions.") ask nothing.
///
/// Its only use is to put the question, and a quick way to answer it, in
/// front of the King. It never answers anything itself.
public enum ClosingQuestion {
    /// At most this many of the last paragraphs are taken.
    public static let paragraphLimit = 2
    /// The question is cut to this many characters.
    public static let lengthLimit = 600

    /// What a report ends on asking.
    public struct Asking: Equatable, Sendable {
        /// The question, as plain words.
        public var words: String
        /// Whether a plain yes or no answers it: a go-ahead, a confirmation or a
        /// yes/no question, with no choice between things and nothing to name.
        /// Only then can "Go ahead" or "No" be its answer.
        public var isYesNo: Bool
    }

    /// The question `markdown` ends on, as plain words, or nil when it ends on none.
    public static func of(_ markdown: String) -> String? { reading(markdown)?.words }

    /// What `markdown` ends on asking, or nil when it ends on no question.
    public static func reading(_ markdown: String) -> Asking? {
        var taken: [String] = []
        var asked: [String] = []
        for paragraph in paragraphs(of: markdown).reversed() {
            guard let words = paragraph, taken.count < paragraphLimit else { break }
            let sentences = askingSentences(of: words)
            guard !sentences.isEmpty else { break }
            taken.insert(words, at: 0)
            asked += sentences
        }
        guard !taken.isEmpty else { return nil }
        let isYesNo = asked.allSatisfy { !matches(choosing, $0) }
        let question = taken.joined(separator: " ")
        guard question.count > lengthLimit else { return Asking(words: question, isYesNo: isYesNo) }
        return Asking(words: String(question.prefix(lengthLimit - 1)).trimmingCharacters(in: .whitespaces) + "…", isYesNo: isYesNo)
    }

    /// Whether plain words ask the King something.
    static func asks(_ words: String) -> Bool { !askingSentences(of: words).isEmpty }

    /// The sentences of one paragraph that ask: each that asks for a go-ahead in so many
    /// words, and the last, if it is a question. A sign-off is neither.
    static func askingSentences(of words: String) -> [String] {
        let all = sentences(of: words)
        var found = all.filter { matches(goAhead, $0) && !isSignOff($0) }
        if let last = all.last, matches(endsInQuestion, last), !isSignOff(last), found.last != last { found.append(last) }
        return found
    }

    /// Whether a sentence only signs off ("Would you like me to do anything else?"), and so
    /// waits on nothing. One that asks for a confirmation or a go-ahead never only signs off.
    private static func isSignOff(_ sentence: String) -> Bool {
        matches(signOff, sentence) && !matches(confirming, sentence)
    }

    /// Plain words cut into sentences, at a full stop, a question or an exclamation mark
    /// that is followed by a space. A question mark inside a link is not an end.
    static func sentences(of words: String) -> [String] {
        words.replacingOccurrences(of: #"([.!?…]["'”’)\]]*)\s+"#, with: "$1\n", options: .regularExpression)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func matches(_ pattern: NSRegularExpression, _ words: String) -> Bool {
        pattern.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)) != nil
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// A sentence that ends in a question mark.
    private static let endsInQuestion = regex(#"\?["'”’)\]]*$"#)

    /// A go-ahead or a confirmation asked for in so many words.
    private static let goAhead = regex(
        #"\b(please confirm|confirm (that|this|whether|which|if)|tell me (to|if|whether|which)|say "?(go|yes|go ahead)"?(\s|[.,!]|$)|"#
            + #"shall i|should i|do you want|would you like|want me to|"#
            + #"let me know (which|how|what(?! you think)|(if|whether) (i|we) should)|"#
            + #"(waiting|wait) (for|on) your (go-ahead|answer|word|ok|okay|reply|decision)|your go-ahead)"#)

    /// A closing question that only signs off, and waits on nothing: it offers more ("anything
    /// else", "any other questions") as its last words, or asks whether that helped.
    private static let signOff = regex(
        #"\b(anything else|any (other |more |further )?questions)( (i|we) can (help( you)?|do)( with| for you)?| for (me|us)| (on|about) (this|that|it))?\s*[.?!]*["'”’)\]]*$"#
            + #"|^(is there )?(anything else|any (other |more |further )?questions)\b|^(does (that|this)|that) (help|make sense)"#)

    /// A confirmation or a go-ahead asked for in so many words, which a sign-off never is.
    private static let confirming = regex(#"\b(please confirm|confirm (that|this|whether|which|if)|go[- ]ahead|tell me to)\b"#)

    /// A question that asks the King to choose between things or to name something, which
    /// a plain yes or no does not answer: "which one", "what name", "this or that". A
    /// wh-word asks for a choice only where it leads the question, or right after "tell me",
    /// "let me know" or "confirm"; inside a clause ("update the README with what changed")
    /// it does not.
    private static let choosing = regex(
        #"^((and|so|also|then|but|now|ok|okay),?\s+)?(which|what|where|when|who|whom|whose|how|why)\b"#
            + #"|\b(tell me|let me know|confirm)\s+(which|what|where|when|who|whom|whose|how|why)\b|\bor\b(?!\s+not\b)"#)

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

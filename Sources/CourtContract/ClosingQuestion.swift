import Foundation

/// The question a report ends on, if it ends on one.
///
/// MANTRI often closes a report by asking the King something: "Please confirm
/// this is the right repo", "tell me to go ahead", "Shall I start?". Nothing
/// else records that question, so the window reads it from the report itself.
/// A report's last paragraphs are read from the end. Sign-off paragraphs at the
/// very end ("Would you like me to do anything else?") are passed over. Then each
/// paragraph that asks is taken, up to two, and the reading stops at the first
/// that does not ask. A paragraph asks when its last sentence, after any sign-off
/// sentences at its end, ends in a question mark, or when one of its sentences asks
/// for a go-ahead or a confirmation in so many words. A question answered in place
/// ("Why did it fail? The token had expired.") and a sign-off ("Let me know if you
/// have any questions.") ask nothing.
///
/// This only picks the words to show. It never decides what the King may press:
/// a question read from free text is answered in the King's own words, never with
/// a guessed Go ahead or No. Quick answers come only from a court member's `ask`,
/// whose options are written out by the member who asks.
///
/// Its only use is to put the question in front of the King. It never answers
/// anything itself.
public enum ClosingQuestion {
    /// At most this many of the last paragraphs are taken.
    public static let paragraphLimit = 2
    /// The question is cut to this many characters.
    public static let lengthLimit = 600

    /// The question `markdown` ends on, as plain words, or nil when it ends on none.
    public static func of(_ markdown: String) -> String? {
        var taken: [String] = []
        for paragraph in paragraphs(of: markdown).reversed() {
            guard let words = paragraph, taken.count < paragraphLimit else { break }
            // A sign-off at the very end waits on nothing; the question, if any, is above it.
            if taken.isEmpty, signsOffOnly(words) { continue }
            guard asks(words) else { break }
            taken.insert(taken.isEmpty ? withoutSignOff(words) : words, at: 0)
        }
        guard !taken.isEmpty else { return nil }
        let question = taken.joined(separator: " ")
        guard question.count > lengthLimit else { return question }
        return String(question.prefix(lengthLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// A paragraph without the sign-off sentences at its end: "Which branch? Hope this
    /// helps!" is shown as "Which branch?".
    static func withoutSignOff(_ words: String) -> String {
        var all = sentences(of: words)
        guard let last = all.last, isSignOff(last) else { return words }
        while let last = all.last, isSignOff(last) { all.removeLast() }
        return all.joined(separator: " ")
    }

    /// Whether plain words ask the King something.
    static func asks(_ words: String) -> Bool { !askingSentences(of: words).isEmpty }

    /// The sentences of one paragraph that ask: each that asks for a go-ahead in so many
    /// words, and the last, if it is a question. A sign-off is neither, and sign-off
    /// sentences at the end are passed over: in "Which branch? Hope this helps!" the
    /// question is the last sentence.
    static func askingSentences(of words: String) -> [String] {
        var all = sentences(of: words)
        while let last = all.last, isSignOff(last) { all.removeLast() }
        var found = all.filter { matches(goAhead, $0) && !isSignOff($0) }
        if let last = all.last, matches(endsInQuestion, last), !isSignOff(last), found.last != last { found.append(last) }
        return found
    }

    /// Whether a sentence only signs off ("Would you like me to do anything else?"), and so
    /// waits on nothing. One that asks for a confirmation or a go-ahead never only signs off,
    /// and nor does one that asks "Should I…" or "Shall I…" ("Should I delete anything else?").
    private static func isSignOff(_ sentence: String) -> Bool {
        let bare = unaddressed(sentence)
        return matches(signOff, bare) && !matches(confirming, bare) && !matches(shallI, bare)
    }

    /// Whether every sentence of a paragraph only signs off.
    private static func signsOffOnly(_ words: String) -> Bool {
        let all = sentences(of: words)
        return !all.isEmpty && all.allSatisfy(isSignOff)
    }

    /// A sentence without the address or the small word it opens on: "My King, shall I…"
    /// and "So, shall I…" are read as "shall I…".
    static func unaddressed(_ sentence: String) -> String {
        var words = sentence
        while let range = words.range(of: leadIn, options: [.regularExpression, .caseInsensitive]) {
            words.removeSubrange(range)
        }
        return words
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

    /// An address or a small opening word: "My King,", "Sire,", "So,", "Then".
    private static let leadIn =
        #"^\s*((my (king|lord|liege)|sire|your (majesty|highness)|o king|king)\s*[,:—–-]\s*|(and|so|also|then|but|now)\b,?\s+|(ok|okay|alright|right|well)\s*,\s*)"#

    /// "Should I…" or "Shall I…" at the start: a real question, never only a sign-off.
    private static let shallI = regex(#"^(should|shall) (i|we)\b"#)

    /// A closing question that only signs off, and waits on nothing: it offers more ("anything
    /// else", "any other questions") as its last words, or asks whether that helped.
    private static let signOff = regex(
        #"\b(anything else|any (other |more |further )?questions)( (i|we) can (help( you)?|do)( with| for you)?| for (me|us)| (on|about) (this|that|it))?\s*[.?!]*["'”’)\]]*$"#
            + #"|^(is there )?(anything else|any (other |more |further )?questions)\b|^(does (that|this)|that) (help|make sense)"#
            + #"|^let me know what you think\b|^hope (this|that) helps\b"#)

    /// A confirmation or a go-ahead asked for in so many words, which a sign-off never is.
    private static let confirming = regex(#"\b(please confirm|confirm (that|this|whether|which|if)|go[- ]ahead|tell me to)\b"#)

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

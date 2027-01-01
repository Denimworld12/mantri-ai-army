import Foundation

/// Markdown read as plain sentences, for a place that shows only words, such
/// as a notification. Takes any text: one with no markdown comes back as
/// written, on one line.
enum PlainText {
    /// The words of `markdown` in one paragraph. Headings, list items and
    /// table rows become sentences, and a link is shown as its words.
    ///
    /// Linux's and Windows' Foundation cannot read markdown, and nothing
    /// shows a notification there yet, so there the text comes back as
    /// written, on one line.
    static func reading(_ markdown: String) -> String {
        #if os(macOS)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return onOneLine(markdown) }

        var sentences: [Sentence] = []
        var numberedItems: Set<Int> = []
        for run in parsed.runs {
            let blocks = run.presentationIntent?.components ?? []
            // A rule is drawn as a dash and says nothing.
            if blocks.contains(where: { $0.kind == .thematicBreak }) { continue }
            // Blocks come innermost first. A table's cells are read row by row.
            let isCell = blocks.first.map { if case .tableCell = $0.kind { true } else { false } } ?? false
            let block = (isCell ? blocks.dropFirst().first : blocks.first)?.identity
            let cell = isCell ? blocks.first?.identity : nil

            if sentences.isEmpty || sentences.last?.block != block {
                var sentence = Sentence(block: block)
                if let item = blocks.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }) {
                    let isFirstOfItem = numberedItems.insert(blocks[item].identity).inserted
                    sentence.startsItem = isFirstOfItem
                    if isFirstOfItem, case .listItem(let number) = blocks[item].kind, blocks.indices.contains(item + 1),
                        blocks[item + 1].kind == .orderedList
                    {
                        sentence.number = number
                    }
                }
                sentences.append(sentence)
            }
            sentences[sentences.count - 1].append(String(parsed[run.range].characters), cell: cell)
        }

        let texts = sentences.map(\.text).filter { !$0.isEmpty }
        return texts.enumerated().map { index, text in
            index == texts.count - 1 || endsASentence(text) ? text : text + "."
        }.joined(separator: " ")
        #elseif os(Linux) || os(Windows)
        return onOneLine(markdown)
        #else
        #error("Read markdown as plain sentences on this platform, or keep it as written.")
        #endif
    }

    /// One block's words as they are gathered.
    private struct Sentence {
        var block: Int?
        var number: Int?
        var startsItem = false
        /// One part, or one for each cell of a table's row.
        private var parts: [String] = []
        private var cell: Int?

        init(block: Int?) {
            self.block = block
        }

        mutating func append(_ words: String, cell: Int?) {
            if parts.isEmpty || cell != self.cell { parts.append("") }
            self.cell = cell
            parts[parts.count - 1] += words
        }

        var text: String {
            var text = parts.map(PlainText.onOneLine).filter { !$0.isEmpty }.joined(separator: ", ")
            // The box of a task list, which the reader leaves in the words.
            if startsItem, let box = text.prefixMatch(of: /\[[ xX]\]\s/) { text.removeSubrange(box.range) }
            guard let number, !text.isEmpty else { return text }
            return "\(number). \(text)"
        }
    }

    private static func onOneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Whether the text already ends in punctuation, inside a closing quote
    /// or bracket too, so that the next sentence can follow it.
    private static func endsASentence(_ text: String) -> Bool {
        guard let last = text.last(where: { !"\"'”’)]".contains($0) }) else { return true }
        return ".!?…:;,।".contains(last)
    }
}

import SwiftUI

/// Model text shown as formatted blocks: headings, lists, code blocks, quotes,
/// tables and rules, each block keeping its inline formatting (bold, italics,
/// links, inline code) and its line breaks.
struct MarkdownText: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    /// The blocks the text is drawn as.
    var blocks: [MarkdownBlock] { MarkdownBlock.parse(text) }

    var body: some View {
        MarkdownBlocks(blocks: blocks)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One block's text with its inline formatting, line breaks kept.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        return hyphensInCodeDrawnPlain(parsed)
    }

    /// Inline code is drawn in a monospaced face, whose hyphen fills a whole
    /// cell and reads as a minus sign: `--help` looks like "−−help". And a
    /// line may break after any hyphen, parting `--` from `help`.
    ///
    /// So a hyphen in inline code is drawn in the face of the text around
    /// it, and a hyphen that starts a word of code (`--help`, `-v`) is a
    /// non-breaking hyphen (U+2011), which looks the same but holds the
    /// word together. A hyphen inside a word (`claude-501`) stays as written.
    static func hyphensInCodeDrawnPlain(_ text: AttributedString) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            let piece = text[run.range]
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else {
                result.append(piece)
                continue
            }
            var plain = intent
            plain.remove(.code)
            var hyphenAttributes = run.attributes
            hyphenAttributes.inlinePresentationIntent = plain.isEmpty ? nil : plain

            let characters = Array(piece.characters)
            var code = ""
            for (index, character) in characters.enumerated() {
                guard character == "-" else {
                    code.append(character)
                    continue
                }
                if !code.isEmpty {
                    result.append(AttributedString(code, attributes: run.attributes))
                    code = ""
                }
                let before = index > 0 ? characters[index - 1] : nil
                let after = index + 1 < characters.count ? characters[index + 1] : nil
                let startsWord = (before == nil || before!.isWhitespace || before == "-") && after.map { !$0.isWhitespace } == true
                result.append(AttributedString(startsWord ? "\u{2011}" : "-", attributes: hyphenAttributes))
            }
            if !code.isEmpty { result.append(AttributedString(code, attributes: run.attributes)) }
        }
        return result
    }
}

/// One block of markdown. Text inside a block is still inline markdown.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case list([MarkdownListItem])
    case code(language: String?, text: String)
    case quote([MarkdownBlock])
    case table(header: [String], rows: [[String]])
    case rule
}

struct MarkdownListItem: Equatable {
    /// The number and its dot for an ordered item, as written; nil for a bullet.
    var number: String?
    var blocks: [MarkdownBlock]
}

// MARK: - Parsing

extension MarkdownBlock {
    /// Splits text into blocks, line by line. Covers the block markdown
    /// models write: ATX and setext headings, fenced code, bullet and
    /// numbered lists (nested by indenting), quotes, pipe tables and rules.
    /// Anything else is a paragraph, kept as written.
    static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var parser = MarkdownParser(lines: lines)
        return parser.blocks()
    }
}

private struct MarkdownParser {
    let lines: [String]
    var index = 0

    mutating func blocks() -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []

        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            if line.isBlank {
                endParagraph()
                index += 1
                continue
            }
            if !paragraph.isEmpty, let level = Self.setextLevel(line) {
                blocks.append(.heading(level: level, text: paragraph.map { $0.trimmed }.joined(separator: " ")))
                paragraph = []
                index += 1
                continue
            }
            if let fence = Self.fence(line) {
                endParagraph()
                blocks.append(code(fence))
                continue
            }
            if let heading = Self.heading(line) {
                endParagraph()
                blocks.append(heading)
                index += 1
                continue
            }
            if Self.isRule(line) {
                endParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }
            if let table = table() {
                endParagraph()
                blocks.append(table)
                continue
            }
            if Self.quoteContent(line) != nil {
                endParagraph()
                blocks.append(quote())
                continue
            }
            if let item = Self.listItem(line), paragraph.isEmpty || item.canInterruptParagraph {
                endParagraph()
                blocks.append(list())
                continue
            }
            paragraph.append(line)
            index += 1
        }
        endParagraph()
        return blocks
    }

    // MARK: Fenced code

    private struct Fence {
        var marker: Character
        var length: Int
        var indent: Int
        var language: String?
    }

    private static func fence(_ line: String) -> Fence? {
        let indent = line.leadingSpaces
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let marker = rest.first, marker == "`" || marker == "~" else { return nil }
        let length = rest.prefix { $0 == marker }.count
        guard length >= 3 else { return nil }
        let info = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
        if marker == "`" && info.contains("`") { return nil }
        let language = info.split(separator: " ").first.map(String.init)
        return Fence(marker: marker, length: length, indent: indent, language: language)
    }

    private mutating func code(_ fence: Fence) -> MarkdownBlock {
        index += 1
        var body: [String] = []
        while index < lines.count {
            let line = lines[index]
            index += 1
            if Self.closes(fence, line) { break }
            body.append(String(line.dropFirst(min(fence.indent, line.leadingSpaces))))
        }
        return .code(language: fence.language, text: body.joined(separator: "\n"))
    }

    private static func closes(_ fence: Fence, _ line: String) -> Bool {
        let indent = line.leadingSpaces
        guard indent <= 3 else { return false }
        let rest = line.dropFirst(indent)
        let length = rest.prefix { $0 == fence.marker }.count
        return length >= fence.length && rest.dropFirst(length).allSatisfy(\.isWhitespace)
    }

    // MARK: Headings and rules

    private static func heading(_ line: String) -> MarkdownBlock? {
        let indent = line.leadingSpaces
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        let level = rest.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let after = rest.dropFirst(level)
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        // A closing run of #s, set off by a space, is not part of the heading.
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0 {
            let kept = text.dropLast(closing)
            if kept.isEmpty || kept.last == " " || kept.last == "\t" {
                text = kept.trimmingCharacters(in: .whitespaces)
            }
        }
        return .heading(level: level, text: text)
    }

    /// `===` or `---` under a line of text makes that text a heading.
    private static func setextLevel(_ line: String) -> Int? {
        guard line.leadingSpaces <= 3 else { return nil }
        let marks = line.trimmed
        guard let first = marks.first, first == "=" || first == "-", marks.allSatisfy({ $0 == first }) else { return nil }
        return first == "=" ? 1 : 2
    }

    private static func isRule(_ line: String) -> Bool {
        guard line.leadingSpaces <= 3 else { return false }
        let marks = line.filter { !$0.isWhitespace }
        guard let first = marks.first, "-*_".contains(first), marks.count >= 3 else { return false }
        return marks.allSatisfy { $0 == first }
    }

    // MARK: Quotes

    private static func quoteContent(_ line: String) -> String? {
        let indent = line.leadingSpaces
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard rest.first == ">" else { return nil }
        let content = rest.dropFirst()
        return String(content.first == " " ? content.dropFirst() : content)
    }

    private mutating func quote() -> MarkdownBlock {
        var body: [String] = []
        while index < lines.count, let content = Self.quoteContent(lines[index]) {
            body.append(content)
            index += 1
        }
        var inner = MarkdownParser(lines: body)
        return .quote(inner.blocks())
    }

    // MARK: Lists

    private struct ListItem {
        var number: String?
        /// The bullet, or the character after the number; a list changing it starts a new list.
        var delimiter: Character
        /// Where the item's text starts; lines indented this far belong to it.
        var contentColumn: Int
        var firstLine: String

        var canInterruptParagraph: Bool {
            guard let number else { return !firstLine.isBlank }
            return number.hasPrefix("1") && number.count == 2 && !firstLine.isBlank
        }
    }

    private static func listItem(_ line: String) -> ListItem? {
        let indent = line.leadingSpaces
        let rest = line.dropFirst(indent)
        var number: String?
        var markerLength: Int
        let delimiter: Character
        if let first = rest.first, "-*+".contains(first) {
            markerLength = 1
            delimiter = first
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count) else { return nil }
            let after = rest.dropFirst(digits.count)
            guard let dot = after.first, dot == "." || dot == ")" else { return nil }
            number = String(digits) + String(dot)
            delimiter = dot
            markerLength = digits.count + 1
        }
        let afterMarker = rest.dropFirst(markerLength)
        if afterMarker.isEmpty {
            return ListItem(number: number, delimiter: delimiter, contentColumn: indent + markerLength + 1, firstLine: "")
        }
        let spaces = afterMarker.prefix { $0 == " " || $0 == "\t" }.count
        guard spaces > 0 else { return nil }
        // Five or more spaces after the marker: the item text starts after one.
        let gap = spaces > 4 ? 1 : spaces
        return ListItem(
            number: number, delimiter: delimiter, contentColumn: indent + markerLength + gap,
            firstLine: String(afterMarker.dropFirst(gap)))
    }

    /// True when the line starts a block other than a list item, which ends a
    /// list item's lazily continued paragraph.
    private static func startsOtherBlock(_ line: String) -> Bool {
        fence(line) != nil || heading(line) != nil || isRule(line) || quoteContent(line) != nil
    }

    private mutating func list() -> MarkdownBlock {
        var items: [MarkdownListItem] = []
        guard let first = Self.listItem(lines[index]) else { return .list([]) }
        while index < lines.count, let item = Self.listItem(lines[index]), item.delimiter == first.delimiter {
            index += 1
            var body = [item.firstLine]
            while index < lines.count {
                let line = lines[index]
                if line.isBlank {
                    // A blank line keeps the item open only if what follows is indented into it.
                    var next = index + 1
                    while next < lines.count && lines[next].isBlank { next += 1 }
                    guard next < lines.count, lines[next].leadingSpaces >= item.contentColumn else { break }
                    body.append(contentsOf: Array(repeating: "", count: next - index))
                    index = next
                    continue
                }
                if line.leadingSpaces >= item.contentColumn {
                    body.append(String(line.dropFirst(item.contentColumn)))
                } else if Self.listItem(line) == nil, !Self.startsOtherBlock(line), !(body.last ?? "").isBlank {
                    body.append(line.trimmed)
                } else {
                    break
                }
                index += 1
            }
            var inner = MarkdownParser(lines: body)
            items.append(MarkdownListItem(number: item.number, blocks: inner.blocks()))
            // Items are siblings when blank lines between them are all there is.
            var next = index
            while next < lines.count && lines[next].isBlank { next += 1 }
            guard next < lines.count, Self.listItem(lines[next])?.delimiter == first.delimiter else { break }
            index = next
        }
        return .list(items)
    }

    // MARK: Tables

    private mutating func table() -> MarkdownBlock? {
        guard index + 1 < lines.count, lines[index].contains("|") else { return nil }
        let header = Self.cells(lines[index])
        let delimiter = Self.cells(lines[index + 1])
        guard !header.isEmpty, delimiter.count == header.count, delimiter.allSatisfy(Self.isDelimiterCell) else {
            return nil
        }
        index += 2
        var rows: [[String]] = []
        while index < lines.count, !lines[index].isBlank, lines[index].contains("|") {
            var row = Self.cells(lines[index])
            if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
            rows.append(Array(row.prefix(header.count)))
            index += 1
        }
        return .table(header: header, rows: rows)
    }

    private static func isDelimiterCell(_ cell: String) -> Bool {
        var body = Substring(cell)
        if body.first == ":" { body = body.dropFirst() }
        if body.last == ":" { body = body.dropLast() }
        return !body.isEmpty && body.allSatisfy { $0 == "-" }
    }

    /// A table row's cells, split on pipes that are not escaped.
    private static func cells(_ line: String) -> [String] {
        var row = line.trimmed
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in row {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell.trimmed)
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmed)
        return cells
    }
}

private extension StringProtocol {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
    /// Leading spaces, with a tab counted as four.
    var leadingSpaces: Int {
        var count = 0
        for character in self {
            if character == " " { count += 1 } else if character == "\t" { count += 4 } else { break }
        }
        return count
    }
}

// MARK: - Drawing

struct MarkdownBlocks: View {
    var blocks: [MarkdownBlock]
    var depth = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, depth: depth)
            }
        }
    }
}

private struct MarkdownBlockView: View {
    var block: MarkdownBlock
    var depth: Int

    var body: some View {
        switch block {
        case .paragraph(let text):
            Text(MarkdownText.inline(text))
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(MarkdownText.inline(text))
                .font(Self.font(level))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 4 : 0)
                .accessibilityAddTraits(.isHeader)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.number ?? (depth == 0 ? "•" : "◦"))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 12, alignment: .trailing)
                        MarkdownBlocks(blocks: item.blocks, depth: depth + 1)
                    }
                }
            }
        case .code(_, let text):
            Text(verbatim: text)
                .font(.callout.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        case .quote(let blocks):
            MarkdownBlocks(blocks: blocks, depth: depth)
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.tertiary).frame(width: 3)
                }
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(MarkdownText.inline(cell)).fontWeight(.semibold)
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MarkdownText.inline(cell))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        case .rule:
            Divider()
        }
    }

    private static func font(_ level: Int) -> Font {
        switch level {
        case 1: .title3.weight(.semibold)
        case 2: .headline
        default: .subheadline.weight(.semibold)
        }
    }
}

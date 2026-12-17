import Foundation
import Testing

/// MANTRI shows its own words. Labels the reference app uses word for word
/// (listed in Tests/reference-phrases.txt) must not appear in what the window
/// can show: the page's scripts and markup, and the Swift sources whose
/// strings reach the window (the court's lines, refusals and records).
struct OwnWordsTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// One listed phrase and how it matches: several words in any case, one word
    /// only as written; either way as whole words.
    struct Phrase {
        let text: String
        let pattern: NSRegularExpression

        init(_ text: String) throws {
            self.text = text
            let isOneWord = !text.contains(" ")
            // A word boundary only where the phrase starts or ends with a letter,
            // so a phrase ending in a mark ("picked ·") still matches.
            let edge = { (c: Character?) in c.map { $0.isLetter || $0.isNumber } == true ? "\\b" : "" }
            pattern = try NSRegularExpression(
                pattern: edge(text.first) + NSRegularExpression.escapedPattern(for: text) + edge(text.last),
                options: isOneWord ? [] : [.caseInsensitive])
        }

        func isIn(_ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    static func phrases() throws -> [Phrase] {
        let list = try String(contentsOf: root.appendingPathComponent("Tests/reference-phrases.txt"), encoding: .utf8)
        return try list.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map(Phrase.init)
    }

    /// The page (Web/*.js and index.html, not the bundled terminal library) and every Swift source.
    static func shownFiles() throws -> [URL] {
        let web = root.appendingPathComponent("Sources/MantriAppUI/Web")
        let page = try FileManager.default.contentsOfDirectory(at: web, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "js" || $0.lastPathComponent == "index.html" }
        let walker = FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
        let swift = (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        return (page + swift).sorted { $0.path < $1.path }
    }

    @Test func noLabelOfTheReferenceAppIsShownInTheWindow() throws {
        let phrases = try Self.phrases()
        #expect(phrases.count == 16)
        let files = try Self.shownFiles()
        // The scan reaches the page and the court, or it proves nothing.
        for name in ["cards.js", "draw.js", "settings.js", "allowance.js", "index.html", "CourtCore+Questions.swift", "main.swift"] {
            #expect(files.contains { $0.lastPathComponent == name }, "\(name) is not scanned")
        }
        var found: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for phrase in phrases where phrase.isIn(text) {
                found.append("\(file.path.replacingOccurrences(of: Self.root.path + "/", with: "")): \(phrase.text)")
            }
        }
        #expect(found.isEmpty, "Say these in the court's own words: \(found.joined(separator: "; "))")
    }

    /// The matching itself: a label is found however it is written, but not
    /// inside a longer word, and a one-word label leaves the wire names alone.
    @Test func theScanFindsALabelButNotTheWordsAroundIt() throws {
        let waiting = try Phrase("Waiting on you")
        #expect(waiting.isIn("<span class=\"caps\">Waiting on you</span>"))
        #expect(waiting.isIn("asking ? \"waiting on you\" : word"))
        #expect(!waiting.isIn("Open it, waiting on your answer"))
        let critique = try Phrase("Critique")
        #expect(critique.isIn("`Critique${k(2)}`"))
        #expect(!critique.isIn("verdict === \"critique\""))
        #expect(!critique.isIn("Critiqued the plan"))
        let fresh = try Phrase("NEW")
        #expect(fresh.isIn("`${fresh} NEW`"))
        #expect(!fresh.isIn("1 new. Open the first"))
        let counter = try Phrase("picked ·")
        #expect(counter.isIn("`${picked} of ${n} picked · ${plural(d, \"default\")}`"))
        #expect(!counter.isIn("`${picked} of ${n} chosen, ${d} as the member set it`"))
    }
}

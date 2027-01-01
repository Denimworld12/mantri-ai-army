import Foundation
import Testing

@testable import MantriCore

@Suite(.removesItsFolders) struct PlainTextTests {
    @Test(arguments: [
        // The two reports of issue 67.
        (
            "## Report\n\n- ACHARYA has handed back task 1\n- SENAPATI is at work",
            "Report. ACHARYA has handed back task 1. SENAPATI is at work"
        ),
        (
            "see [the guide](https://example.com/guide)\n\n| File | Lines |\n|---|---|\n| a.swift | 3 |\n| | 4 |\n\n~~old~~ *new*",
            "see the guide. File, Lines. a.swift, 3. 4. old new"
        ),
        ("My King, **it** is `done`.\nAll of it.\n\nTruly!", "My King, it is done. All of it. Truly!"),
        ("What is left:\n1. Test it\n2. Ship it\n\n   Then rest", "What is left: 1. Test it. 2. Ship it. Then rest"),
        ("- [x] Built\n- [ ] Shipped\n  * [notes](n.md)", "Built. Shipped. notes"),
        ("Done\n===\n> \"It works.\"\n\n---\n\n```sh\nswift build\nswift test\n```\nEnd", "Done. \"It works.\" swift build swift test. End"),
        ("![The plan](plan.png) is drawn", "The plan is drawn"),
    ])
    func markdownIsReadAsSentences(markdown: String, plain: String) {
        #if os(macOS)
        #expect(PlainText.reading(markdown) == plain)
        #else
        // Linux's Foundation has no markdown reader: the words stay as written.
        #expect(PlainText.reading(markdown) == markdown.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        #endif
    }

    @Test(arguments: [
        "The app closed while this order was running.",
        "Could not read snake_case_name.swift in ~/code: 3 * 4 - 2 (exit 1)",
        "Vec<String> & #3 cost 5 | 6",
        "",
    ])
    func textWithNoMarkdownStaysAsWritten(text: String) {
        #expect(PlainText.reading(text) == text)
    }

    @Test func aLongTextIsCutAfterItsMarksAreTakenOut() {
        let link = "[word](https://example.com/\(String(repeating: "x", count: 300)))"
        #if os(macOS)
        #expect(Dispatch.body(for: "# Report\n\(link)") == "Report. word")
        #endif
        let long = Dispatch.body(for: "- " + String(repeating: "word ", count: 100))
        #expect(long.count == Dispatch.bodyLimit)
        #expect(long.hasSuffix("…"))
        #if os(macOS)
        #expect(long.hasPrefix("word word"))
        #endif
    }
}

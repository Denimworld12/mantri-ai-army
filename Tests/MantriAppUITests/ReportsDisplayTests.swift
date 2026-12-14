import AppKit
import CourtContract
import Foundation
import SwiftUI
import Testing

@testable import MantriAppUI

/// A report written the way models write them: a heading, a list, a code block.
private let report = """
    ## What was built
    The **parser** now reads `config.toml`.

    - Added `Parser.swift`
    - Changed `main.swift`
      - kept the old flag

    1. Run the tests:
    2. Ship it

    ```sh
    swift build
    swift test
    ```

    | File | Change |
    | --- | :-: |
    | a.swift | new |
    """

@Suite struct MarkdownBlockTests {
    @Test func headingsListsAndCodeAreBlocksNotRawMarkup() {
        let blocks = MarkdownBlock.parse(report)
        #expect(
            blocks == [
                .heading(level: 2, text: "What was built"),
                .paragraph("The **parser** now reads `config.toml`."),
                .list([
                    MarkdownListItem(number: nil, blocks: [.paragraph("Added `Parser.swift`")]),
                    MarkdownListItem(
                        number: nil,
                        blocks: [
                            .paragraph("Changed `main.swift`"),
                            .list([MarkdownListItem(number: nil, blocks: [.paragraph("kept the old flag")])]),
                        ]),
                ]),
                .list([
                    MarkdownListItem(number: "1.", blocks: [.paragraph("Run the tests:")]),
                    MarkdownListItem(number: "2.", blocks: [.paragraph("Ship it")]),
                ]),
                .code(language: "sh", text: "swift build\nswift test"),
                .table(header: ["File", "Change"], rows: [["a.swift", "new"]]),
            ])
    }

    @Test func plainTextStaysOneParagraphWithItsLineBreaks() {
        #expect(MarkdownBlock.parse("My King,\nit is done.") == [.paragraph("My King,\nit is done.")])
        #expect(MarkdownBlock.parse("One.\n\nTwo.") == [.paragraph("One."), .paragraph("Two.")])
    }

    @Test func inlineFormattingIsKeptInsideBlocks() {
        let inline = MarkdownText.inline("**bold** and [a link](https://example.com)")
        #expect(String(inline.characters) == "bold and a link")
        #expect(inline.runs.contains { $0.link == URL(string: "https://example.com") })
        #expect(inline.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    @Test func listsInterruptAParagraphAndBlankLinesBetweenItemsKeepOneList() {
        #expect(
            MarkdownBlock.parse("Files:\n- a\n\n- b")
                == [
                    .paragraph("Files:"),
                    .list([
                        MarkdownListItem(number: nil, blocks: [.paragraph("a")]),
                        MarkdownListItem(number: nil, blocks: [.paragraph("b")]),
                    ]),
                ])
    }

    @Test func fencedCodeInsideAListItemIsCode() {
        #expect(
            MarkdownBlock.parse("1. Run:\n   ```\n   make\n   ```")
                == [.list([MarkdownListItem(number: "1.", blocks: [.paragraph("Run:"), .code(language: nil, text: "make")])])])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(MarkdownBlock.parse("```\n# not a heading") == [.code(language: nil, text: "# not a heading")])
    }

    @Test func otherBlocks() {
        #expect(MarkdownBlock.parse("Title\n===") == [.heading(level: 1, text: "Title")])
        #expect(MarkdownBlock.parse("### Done ###") == [.heading(level: 3, text: "Done")])
        #expect(MarkdownBlock.parse("#hashtag") == [.paragraph("#hashtag")])
        #expect(MarkdownBlock.parse("a\n\n---\n\nb") == [.paragraph("a"), .rule, .paragraph("b")])
        #expect(MarkdownBlock.parse("> quoted\n> - item") == [
            .quote([.paragraph("quoted"), .list([MarkdownListItem(number: nil, blocks: [.paragraph("item")])])])
        ])
        #expect(MarkdownBlock.parse("a | b\nnot a table") == [.paragraph("a | b\nnot a table")])
    }
}

/// Lays views out the way the window does, to measure and, when
/// MANTRI_UI_PICTURES names a folder, to draw them there for a look.
@MainActor
private func fittingHeight(_ view: some View, width: CGFloat = 520) -> CGFloat {
    let hosting = NSHostingView(rootView: view.frame(width: width))
    return hosting.fittingSize.height
}

@MainActor
private func savePicture(_ view: some View, named name: String, width: CGFloat = 620) {
    guard let folder = ProcessInfo.processInfo.environment["MANTRI_UI_PICTURES"] else { return }
    _ = NSApplication.shared
    let hosting = NSHostingView(
        rootView: view.frame(width: width).padding(12).background(Color(nsColor: .windowBackgroundColor)))
    hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try? bitmap.representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
}

@Suite @MainActor struct ReportViewTests {
    private let at = Date(timeIntervalSince1970: 1000)

    private func state(_ record: OrderRecord) -> CourtState {
        var state = CourtState()
        state.apply(
            .snapshot(
                CourtSnapshot(
                    court: [PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator)],
                    personas: [], readiness: .ready(version: "1", path: "/c"), workspacePath: "/work",
                    orders: [record], runningOrderIDs: [], stalls: [])))
        return state
    }

    private var delegation: Delegation {
        Delegation(
            id: "d", orderID: "o", persona: .senapati, summary: "Build it", brief: "Build it",
            status: .completed, result: report, startedAt: at)
    }

    /// Drawn as blocks, each block on its own lines, the report stands
    /// taller than the same text drawn inline as one paragraph would.
    @Test func theReportAndATaskResultAreDrawnAsBlocks() {
        let record = OrderRecord(
            order: Order(id: "o", text: "Build the parser", workspacePath: "/work", status: .reported, createdAt: at),
            delegations: [delegation],
            report: Report(id: "r", orderID: "o", text: report, createdAt: at))
        let state = state(record)

        // Both views draw their text through MarkdownText, so both get the blocks.
        let reportBlocks = MarkdownText(record.report?.text ?? "").blocks
        let resultBlocks = MarkdownText(delegation.result ?? "").blocks
        let heading = MarkdownBlock.heading(level: 2, text: "What was built")
        let code = MarkdownBlock.code(language: "sh", text: "swift build\nswift test")
        #expect(reportBlocks.contains(heading) && reportBlocks.contains(code))
        #expect(resultBlocks.contains(heading) && resultBlocks.contains(code))

        let asBlocks = fittingHeight(MarkdownText(report))
        let asOneParagraph = fittingHeight(MarkdownBlocks(blocks: [.paragraph(report)]))
        #expect(asBlocks > 0 && asOneParagraph > 0)
        #expect(asBlocks != asOneParagraph)

        #expect(fittingHeight(DelegationCard(delegation: delegation, name: "SENAPATI")) > asBlocks)
        savePicture(OrderDetail(state: state, stop: { _ in }).frame(height: 1100), named: "report")
        savePicture(DelegationCard(delegation: delegation, name: "SENAPATI"), named: "task-result")
    }
}

@Suite struct ReportRowTests {
    @Test func theOpeningOfAReportIsDrawnWithoutItsMarkup() throws {
        let opening = try #require(ReportRow.opening(of: "\nThe file has **2 characters**: `hi`.\nMore."))
        #expect(String(opening.characters) == "The file has 2 characters: hi.")
        #expect(opening.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(String(try #require(ReportRow.opening(of: "## What was **built**\nText")).characters) == "What was built")
        #expect(ReportRow.opening(of: "") == nil)
    }
}

@Suite @MainActor struct ActivityLineTests {
    private let at = Date(timeIntervalSince1970: 1000)

    private func line(_ kind: ActivityKind, _ text: String) -> Activity {
        Activity(id: "a", orderID: "o", persona: .mantri, kind: kind, text: text, at: at)
    }

    @Test func whatAPersonaWroteKeepsItsFormattingAndACommandIsShownAsItRan() {
        let said = ActivityLine.displayed(line(.said, "It has **2 characters** in `a.txt`."))
        #expect(String(said.characters) == "It has 2 characters in a.txt.")
        #expect(said.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(said.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        let command = "grep -n '**' a_b_c.txt"
        #expect(String(ActivityLine.displayed(line(.tool, command)).characters) == command)
    }

    @Test func aClosedLineIsCutAndAnOpenLineIsNot() {
        #expect(ActivityLine.lineLimit(for: .said, expanded: false) == 4)
        #expect(ActivityLine.lineLimit(for: .tool, expanded: false) == 2)
        #expect(ActivityLine.lineLimit(for: .note, expanded: false) == 2)
        for kind in [ActivityKind.said, .tool, .assigned, .finished, .steered, .refused, .note] {
            #expect(ActivityLine.lineLimit(for: kind, expanded: true) == nil)
        }
    }

    @Test func aLongLineOpensToItsFullText() {
        let long = (1...40).map { "Sentence \($0) of what MANTRI said in this turn." }.joined(separator: " ")
        for kind in [ActivityKind.said, .note] {
            let closed = fittingHeight(ActivityLine(entry: line(kind, long), name: "MANTRI"))
            let open = fittingHeight(ActivityLine(entry: line(kind, long), name: "MANTRI", expanded: true))
            #expect(open > closed * 2, "an open \(kind) line shows all of its text")
        }
        let path = "/Users/someone/" + String(repeating: "a-very-long-folder-name/", count: 12) + "task"
        savePicture(
            VStack(alignment: .leading) {
                ActivityLine(entry: line(.said, long), name: "MANTRI")
                ActivityLine(entry: line(.note, "Files kept at " + path), name: "SENAPATI")
                ActivityLine(entry: line(.said, long), name: "MANTRI", expanded: true)
                ActivityLine(entry: line(.said, "Short."), name: "MANTRI")
            }, named: "activity")
    }

    @Test func aShortLineIsTheSameOpenOrClosed() {
        let closed = fittingHeight(ActivityLine(entry: line(.said, "Short."), name: "MANTRI"))
        let open = fittingHeight(ActivityLine(entry: line(.said, "Short."), name: "MANTRI", expanded: true))
        // The open line also shows "Show less", so allow for that one line.
        #expect(open - closed < 24)
    }
}

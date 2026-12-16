import AppKit
import CourtContract
import Foundation
import SwiftUI
import Testing

@testable import MantriAppUI

/// Lays a view out in an offscreen window, as the acceptance tests do: no
/// screen and no screen-recording permission is needed.
@MainActor
private func layOut(_ view: some View, size: CGSize) -> NSView {
    _ = NSApplication.shared
    let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color.white))
    hosting.frame = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    return hosting
}

/// Draws a view offscreen.
@MainActor
private func render(_ view: some View, size: CGSize) -> NSBitmapImageRep {
    let hosting = layOut(view, size: size)
    let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    return bitmap
}

/// The leftmost column in the top `rows` pixel rows that is not white, if any.
private func leftmostInk(_ bitmap: NSBitmapImageRep, rows: Int) -> Int? {
    for x in 0..<bitmap.pixelsWide {
        for y in 0..<min(rows, bitmap.pixelsHigh) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if color.redComponent < 0.8 || color.greenComponent < 0.8 || color.blueComponent < 0.8 { return x }
        }
    }
    return nil
}

@Suite @MainActor struct UIPolishTests {
    private let at = Date(timeIntervalSince1970: 1000)

    private func state(folder: String? = "/work", orders: [OrderRecord] = [], running: [String] = [], waiting: [String] = [])
        -> CourtState
    {
        var state = CourtState()
        state.apply(
            .snapshot(
                CourtSnapshot(
                    court: [PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator)],
                    personas: [], readiness: .ready(version: "1", path: "/c"), workspacePath: folder,
                    orders: orders, runningOrderIDs: running, waitingOrderIDs: waiting, stalls: [])))
        return state
    }

    private func record(_ id: String, _ status: OrderStatus) -> OrderRecord {
        OrderRecord(order: Order(id: id, text: "Order \(id)", workspacePath: "/work", status: status, createdAt: at))
    }

    @Test func theReportsHeadingStaysPutWhenTheFirstOrderArrives() {
        let size = CGSize(width: 300, height: 200)
        let empty = render(ReportList(state: state(), selection: .constant(nil)), size: size)
        let withOrder = render(
            ReportList(state: state(orders: [record("a", .reported)]), selection: .constant(nil)), size: size
        )
        // The heading's row only, above the list or its empty line: 34 points,
        // however many pixels this machine draws to a point.
        let rows = 34 * empty.pixelsHigh / Int(size.height)
        let emptyLeft = leftmostInk(empty, rows: rows)
        let orderLeft = leftmostInk(withOrder, rows: rows)
        #expect(emptyLeft != nil && emptyLeft == orderLeft)
        // And it sits at the left, as "The Court" does, not in the middle of the column.
        #expect((emptyLeft ?? .max) < empty.pixelsWide / 4)
    }

    @Test func withNoFolderTheEmptyPaneAsksForOneAndOffersTheButton() {
        let noFolder = OrderDetail(state: state(folder: nil), stop: { _ in })
        #expect(noFolder.emptyMessage == "Choose a working folder to begin.")
        #expect(noFolder.offersFolderChoice)

        let withFolder = OrderDetail(state: state(), stop: { _ in })
        #expect(withFolder.emptyMessage == "Give MANTRI an order to begin.")
        #expect(!withFolder.offersFolderChoice)

        // The button is drawn: the pane differs from one with the same words and no button.
        let size = CGSize(width: 600, height: 400)
        let drawn = render(noFolder, size: size)
        let wordsOnly = render(Text(noFolder.emptyMessage).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity), size: size)
        #expect(drawn.tiffRepresentation != wordsOnly.tiffRepresentation)
    }

    @Test func theEmptyPanesFolderButtonIsDisabledWhileAnOrderRuns() {
        // The court refuses a folder change then, so the button must not invite one.
        let size = CGSize(width: 600, height: 400)
        func pane(running: [String]) -> Data? {
            var state = state(folder: nil, orders: [record("a", .running)], running: running)
            state.selectedOrderID = nil
            return render(OrderDetail(state: state, stop: { _ in }), size: size).tiffRepresentation
        }
        #expect(pane(running: []) == pane(running: []))
        #expect(pane(running: ["a"]) != pane(running: []))
    }

    @Test func aQueuedOrderShowsWaitingForMantriNotRunning() {
        #expect(OrderBadge(status: .running, waitingFor: "MANTRI").text == "Waiting for MANTRI")
        #expect(OrderBadge(status: .running, waitingFor: nil).text == "Running")
        // An order that has ended says how it ended, whatever was last heard.
        #expect(OrderBadge(status: .reported, waitingFor: "MANTRI").text == "Reported")

        // The waiting order's pane draws differently from the one MANTRI is at work on.
        var queued = state(orders: [record("a", .running), record("b", .running)], running: ["a", "b"], waiting: ["b"])
        let size = CGSize(width: 700, height: 300)
        queued.selectedOrderID = "b"
        let waiting = render(RunningBar(state: queued, record: record("b", .running), stop: {}), size: size)
        let atWork = render(RunningBar(state: queued, record: record("a", .running), stop: {}), size: size)
        #expect(waiting.tiffRepresentation != atWork.tiffRepresentation)
    }

    @Test func manyNoticesOfferDismissAll() {
        #expect(!NoticeList(notices: ["One"], dismiss: { _ in }).showsDismissAll)
        #expect(NoticeList(notices: ["One", "Two"], dismiss: { _ in }).showsDismissAll)
    }

    @Test func hyphensInInlineCodeAreNarrowAndStayAsWritten() {
        let text = MarkdownText.inline("Run `tides.py --help` or `ls -la` in `/tmp/claude-501`.")
        #expect(String(text.characters) == "Run tides.py --help or ls -la in /tmp/claude-501.")
        // No hyphen is drawn in the monospaced face, where it reads as a minus sign.
        for run in text.runs where text[run.range].characters.contains("-") {
            #expect(run.inlinePresentationIntent?.contains(.code) != true)
        }
        // The rest of the code is still code.
        #expect(text.runs.contains { String(text[$0.range].characters) == "help" && $0.inlinePresentationIntent?.contains(.code) == true })
        // Hyphens outside code are left alone.
        #expect(String(MarkdownText.inline("a well-known --flag").characters) == "a well-known --flag")
    }

    @Test(arguments: [
        ("Then run `git commit --no-verify` to finish", "--no-verify"),
        ("Usage is `tool [--dry-run]` and more", "--dry-run"),
        ("Usage is `tool (--help)` and more", "--help"),
        ("Run `curl -fsSL https://claude.ai/install.sh | bash` now", "-fsSL"),
    ])
    func aFlagIsNeverSplitBetweenLinesAndIsCopiedAsWritten(markdown: String, flag: String) throws {
        let plain = markdown.replacingOccurrences(of: "`", with: "")
        var wrapped = false
        // `withUniqueName()` can give two processes the same pasteboard, and
        // another test run then clears the text copied here.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MantriAppUITests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        for width in stride(from: 90.0, through: 400, by: 5) {
            let view = InlineText(MarkdownText.inline(markdown)).fixedSize(horizontal: false, vertical: true)
            let drawn = try #require(textView(in: layOut(view, size: CGSize(width: width, height: 300))))
            let lines = lines(of: drawn)
            #expect(lines.joined() == plain)
            #expect(lines.contains { $0.contains(flag) }, "\(flag) is split at width \(width): \(lines)")
            wrapped = wrapped || lines.count > 1
            // All of the lines are inside the space the view asked for.
            let used = try #require(drawn.textLayoutManager).usageBoundsForTextContainer
            #expect(used.height <= drawn.frame.height + 1)

            pasteboard.clearContents()
            drawn.selectAll(nil)
            #expect(drawn.writeSelection(to: pasteboard, types: drawn.writablePasteboardTypes))
            #expect(pasteboard.string(forType: .string) == plain)
        }
        #expect(wrapped)
    }

    @Test func aLongLineWithAFlagIsStillCutToItsLineLimit() throws {
        let text = MarkdownText.inline("Ran `tool --dry-run` " + String(repeating: "and then some more ", count: 20))
        let drawn = try #require(
            textView(in: layOut(InlineText(text).lineLimit(2).fixedSize(horizontal: false, vertical: true), size: CGSize(width: 200, height: 400))))
        let whole = try #require(
            textView(in: layOut(InlineText(text).fixedSize(horizontal: false, vertical: true), size: CGSize(width: 200, height: 400))))
        #expect(lines(of: drawn).count == 2)
        #expect(drawn.frame.height < whole.frame.height / 2)
    }

    @Test func aCutLineWithAFlagLeavesClicksToTheLineAndAnOpenOneCanBeSelected() async throws {
        func line(expanded: Bool) -> ActivityLine {
            let text = "Ran `tool --dry-run` " + String(repeating: "and then some more ", count: 40)
            let entry = Activity(id: "1", orderID: "a", persona: .mantri, kind: .said, text: text, at: at)
            return ActivityLine(entry: entry, name: "MANTRI", expanded: expanded)
        }
        for expanded in [false, true] {
            let hosting = layOut(line(expanded: expanded), size: CGSize(width: 420, height: 400))
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer { window.close() }
            // The line learns that it is cut once it has been laid out.
            try await Task.sleep(for: .milliseconds(100))
            hosting.layoutSubtreeIfNeeded()
            let drawn = try #require(textView(in: hosting))
            let point = drawn.convert(CGPoint(x: 20, y: 8), to: hosting.superview)
            let hit = try #require(hosting.hitTest(point))
            #expect((hit is NSTextView) == expanded)
        }
    }

    @Test func textWithAFlagIsLightOnASelectedRow() throws {
        func brightness(_ prominence: BackgroundProminence) throws -> CGFloat {
            let view = InlineText(MarkdownText.inline("Ran `tool --dry-run`"), isSecondary: true, isSelectable: false)
                .environment(\.backgroundProminence, prominence)
            let drawn = try #require(textView(in: layOut(view, size: CGSize(width: 300, height: 60))))
            let color = try #require(drawn.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
            var brightness: CGFloat = 0
            drawn.effectiveAppearance.performAsCurrentDrawingAppearance {
                brightness = color.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
            }
            return brightness
        }
        #expect(try brightness(.increased) > 0.9)
        #expect(try brightness(.standard) < 0.5)
    }

    private func textView(in view: NSView) -> NSTextView? {
        (view as? NSTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private func lines(of view: NSTextView) -> [String] {
        var lines: [String] = []
        view.textLayoutManager?.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments {
                lines.append((line.attributedString.string as NSString).substring(with: line.characterRange))
            }
            return true
        }
        return lines
    }

    @Test func aToolsVersionIsShownWithoutTheNameBesideIt() {
        #expect(BackendReadiness.ready(version: "2.1.348 (Claude Code)", path: "/c").shortDescription == "ready (2.1.348)")
        #expect(BackendReadiness.ready(version: "codex-cli 0.46.0", path: "/c").shortDescription == "ready (codex-cli 0.46.0)")
        #expect(BackendReadiness.shortVersion("(Claude Code)") == "(Claude Code)")
    }

    @Test func aBadProgramSettingNamesTheSettingAndHowToMendIt() {
        let model = CourtViewModel(client: NoCourt())
        model.apply(.readinessChanged(.badProgramSetting(variable: "MANTRI_CLAUDE_PATH", path: "/no/claude")))
        let setup = SetupView(model: model)
        #expect(setup.title == "MANTRI_CLAUDE_PATH does not point to Claude Code")
        #expect(setup.explanation.contains("/no/claude"))
        let steps = setup.steps.joined(separator: "\n")
        #expect(steps.contains("`MANTRI_CLAUDE_PATH`"))
        #expect(steps.contains("read only when the app starts"))
        // Not the steps for a program that is there but broken.
        #expect(!steps.contains("--version"))
        #expect(!steps.contains("Check again"))

        model.apply(.readinessChanged(.unusable(reason: "It crashed.")))
        #expect(SetupView(model: model).steps.joined().contains("--version"))
    }
}

/// A court that is never heard from.
private actor NoCourt: CourtClient {
    func send(_ command: CourtCommand) async {}
    func events() async -> AsyncStream<CourtEvent> { AsyncStream { _ in } }
}

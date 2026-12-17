import AppKit
import CourtContract
import Foundation
import ObjectiveC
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

/// Runs `body` while this process takes `style` for the Mac's own scroll bar
/// style, as a Mac set to always show them (legacy) or to show them when
/// scrolling (overlay) does. AppKit works the Mac's setting out a moment after
/// the process starts and then gives every scroll view that style, so a style
/// set on one scroll view alone does not hold.
@MainActor
private func withMacScrollers<T>(_ style: NSScroller.Style, _ body: () async throws -> T) async throws -> T {
    let getter = try #require(class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)))
    let fixed: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
    let original = method_setImplementation(getter, imp_implementationWithBlock(fixed))
    defer { method_setImplementation(getter, original) }
    return try await body()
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

@Suite(.serialized) @MainActor struct UIPolishTests {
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

    @Test func aLineWithAFlagCanBeSelectedWhetherCutOrOpen() async throws {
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
            #expect(hit is NSTextView)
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

    private func line(_ id: String, _ persona: PersonaID, _ kind: ActivityKind, _ text: String) -> Activity {
        Activity(id: id, orderID: "a", persona: persona, kind: kind, text: text, at: at)
    }

    @Test func theReportIsNotRepeatedAsALineOfActivity() {
        var answered = record("a", .reported)
        answered.report = Report(id: "r", orderID: "a", text: "My King, it is done.\n", createdAt: at)
        answered.activity = [
            // The same words in an earlier turn were not the report.
            line("1", .mantri, .said, "My King, it is done."),
            line("2", .acharya, .said, "My King, it is done."),
            line("3", .mantri, .said, "My King, it is done."),
            line("4", .doot, .note, "Posted a notification for the report."),
        ]
        #expect(answered.shownActivity.map(\.id) == ["1", "2", "4"])
        // The records themselves are left whole.
        #expect(answered.activity.count == 4)

        // A last line that differs from the report is shown, and so is everything while there is no report.
        answered.activity[2].text = "My King, it is done. One thing more."
        #expect(answered.shownActivity == answered.activity)
        answered.report = nil
        answered.activity[2].text = "My King, it is done."
        #expect(answered.shownActivity == answered.activity)
    }

    @Test func aStoppedOrFailedOrderSaysSoOnceAndKeepsALineForEachTask() {
        var stopped = record("a", .stopped)
        stopped.order.failure = "Stopped before it finished."
        stopped.activity = [
            line("1", .mantri, .said, "My King, both are at work."),
            line("2", .sarathi, .note, "Stopping the order."),
            line("3", .acharya, .note, "Stopped before finishing: Plan it"),
            line("4", .senapati, .note, "Stopped before finishing: Build it"),
            line("5", .mantri, .note, "Stopped before it finished."),
        ]
        #expect(stopped.shownActivity.map(\.id) == ["1", "2", "3", "4"])

        // With one task stopped and the order going on, every line stands.
        stopped.order.status = .running
        stopped.order.failure = nil
        stopped.activity = [
            line("1", .sarathi, .note, "Stopping the task."), line("2", .senapati, .note, "Stopped before finishing: Build it"),
        ]
        #expect(stopped.shownActivity == stopped.activity)

        // A failed order gives its reason once too, and only MANTRI's closing note is left out.
        let reason = "The app closed while this order was running."
        var failed = record("a", .failed)
        failed.order.failure = reason
        failed.activity = [
            line("1", .mantri, .said, reason),
            line("2", .acharya, .note, reason),
            line("3", .mantri, .note, "The app closed."),
            line("4", .mantri, .note, reason),
        ]
        #expect(failed.shownActivity.map(\.id) == ["1", "2", "3"])
    }

    @Test(arguments: [NSScroller.Style.legacy, .overlay])
    func theOrderKeepsItsWidthWhenItBeginsToScroll(style: NSScroller.Style) async throws {
        let size = CGSize(width: 600, height: 400)
        let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        /// The right edge of the order's content, in points from the left of the pane.
        func rightEdge(paragraphs: Int) async throws -> CGFloat {
            var record = record("a", .reported)
            let text = Array(repeating: "A line of the report.", count: paragraphs).joined(separator: "\n\n")
            record.report = Report(id: "r", orderID: "a", text: text, createdAt: at)
            let hosting = layOut(OrderDetail(state: state(orders: [record]), stop: { _ in }, scrollerStyle: style), size: size)
            let scroll = try #require(scrollView(in: hosting))
            let overflows = paragraphs > 1
            let expectedWidth = overflows && style == .legacy ? size.width - gutter : size.width
            // AppKit gives the scroll view the Mac's style, now the one under test.
            try await waitUntil("the scroll view to be laid out for its scroll bars") {
                hosting.layoutSubtreeIfNeeded()
                return scroll.scrollerStyle == style && scroll.contentSize.width == expectedWidth
            }
            #expect(scroll.scrollerStyle == style)
            #expect(scroll.contentSize.width == expectedWidth)
            #expect(((scroll.documentView?.frame.height ?? 0) > scroll.contentSize.height) == overflows)

            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            // The heading's row, with its badge and button, short of where a scroll bar is drawn.
            for x in stride(from: Int((size.width - gutter) * scale) - 1, through: 0, by: -1) {
                for y in 0..<Int(45 * scale) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.redComponent < 0.95 { return CGFloat(x) / scale }
                }
            }
            return 0
        }
        // The style under test, whatever this Mac is set to.
        let (short, long) = try await withMacScrollers(style) {
            (try await rightEdge(paragraphs: 1), try await rightEdge(paragraphs: 60))
        }
        #expect(short > size.width / 2)
        #expect(short == long)
        // Room is set aside only for a scroll bar that takes it.
        #expect(abs(short - (size.width - 20 - (style == .legacy ? gutter : 0))) <= 2)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// The Tools and Accounts sheet, opened lines and scroll positions all
    /// hang off the court's views, so those must be the same ones afterwards.
    @Test func aLaterCheckKeepsTheCourtsViews() async throws {
        func orderBox(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { orderBox(in: $0) }.first
        }
        let model = CourtViewModel(client: NoCourt())
        model.apply(
            .snapshot(
                CourtSnapshot(
                    court: [], personas: [], readiness: .ready(version: "1", path: "/c"), workspacePath: "/work", orders: [],
                    runningOrderIDs: [], stalls: [])))
        let hosting = layOut(CourtWindow(model: model), size: CGSize(width: 1000, height: 700))
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(100))
            hosting.layoutSubtreeIfNeeded()
        }
        try await settle()
        let before = try #require(orderBox(in: hosting))

        model.apply(.readinessChanged(.checking))
        try await settle()
        #expect(orderBox(in: hosting) === before)
        model.apply(.readinessChanged(.ready(version: "1", path: "/c")))
        try await settle()
        #expect(orderBox(in: hosting) === before)

        model.apply(.readinessChanged(.notInstalled))
        try await settle()
        #expect(orderBox(in: hosting) == nil)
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

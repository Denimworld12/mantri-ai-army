import AppKit
import CourtContract
import Foundation
import SwiftUI
import Testing

@testable import MantriAppUI

/// An order's page in a window that is never shown, driven as the user would:
/// by scrolling it and by pressing its buttons.
@MainActor
private final class Page<Content: View> {
    let window: NSWindow
    let hosting: NSHostingView<AnyView>
    private let size: CGSize

    private let reads: Bool

    /// `reads` is for a test that reads the page's buttons throughout: SwiftUI builds what
    /// VoiceOver reads only once something asks for it, which makes every layout heavier.
    /// Without it they are there only while the page waits for one or presses it.
    init(_ view: Content, size: CGSize, reads: Bool = true) {
        self.reads = reads
        Self.setAccessibility(reads)
        self.size = size
        hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.frame = CGRect(origin: .zero, size: size)
        window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        show(view)
    }

    private static func setAccessibility(_ on: Bool) {
        NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on, with: "AXEnhancedUserInterface")
    }

    /// Ends the page, and the heavier layout it asked for.
    func close() {
        window.close()
        Self.setAccessibility(false)
    }

    func show(_ view: Content) {
        hosting.rootView = AnyView(view.frame(width: size.width, height: size.height, alignment: .topLeading).background(Color.white))
        hosting.layoutSubtreeIfNeeded()
    }

    /// Lets the page take in what has just happened to it.
    /// It is taken in once the page has stopped moving for a few rounds.
    func settle() async throws {
        var still = 0
        var last = (CGFloat(-1), CGFloat(-1))
        for _ in 0..<50 where still < 5 {
            try await Task.sleep(for: .milliseconds(20))
            hosting.layoutSubtreeIfNeeded()
            let now = (offset, scroll?.documentView?.frame.height ?? 0)
            still = now == last ? still + 1 : 0
            last = now
        }
    }

    /// The page's own scroll view, which is the outermost.
    var scroll: NSScrollView? { Self.first(NSScrollView.self, in: hosting) }
    var offset: CGFloat { scroll?.contentView.bounds.minY ?? -1 }
    var bottom: CGFloat { (scroll?.documentView?.frame.height ?? 0) - (scroll?.contentView.bounds.height ?? 0) }

    /// The last line is in view. Only the page's margin may be out of it.
    var isAtBottom: Bool { abs(bottom - offset) <= 21 }
    var isAtTop: Bool { abs(offset) <= 21 }

    func scroll(to y: CGFloat) {
        guard let scroll else { return }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The page's buttons as VoiceOver finds them, in its order.
    var buttons: [NSObject] {
        func all(_ element: Any) -> [NSObject] {
            guard let element = element as? NSObject else { return [] }
            let children = element.value(forKey: "accessibilityChildren") as? [Any] ?? []
            // A button drawn as a link, as "Show all" is, is read as a link.
            let isButton = ["AXButton", "AXLink", "AXDisclosureTriangle"].contains(element.value(forKey: "accessibilityRole") as? String)
            return (isButton ? [element] : []) + children.flatMap(all)
        }
        return all(hosting)
    }
    var buttonLabels: [String] { buttons.map(Self.label) }

    /// Presses the button once the page has made it, which may take a few moments.
    func press(_ label: String) async throws {
        try await press(where: { $0 == label })
    }

    func waitForButton(_ matches: @escaping (String) -> Bool) async throws {
        Self.setAccessibility(true)
        defer { Self.setAccessibility(reads) }
        for _ in 0..<750 where !buttonLabels.contains(where: matches) {
            try await Task.sleep(for: .milliseconds(20))
            hosting.layoutSubtreeIfNeeded()
        }
        #expect(buttonLabels.contains(where: matches), "no such button in \(buttonLabels)")
    }

    func press(where matches: @escaping (String) -> Bool) async throws {
        Self.setAccessibility(true)
        defer { Self.setAccessibility(reads) }
        for _ in 0..<750 where !buttonLabels.contains(where: matches) {
            try await Task.sleep(for: .milliseconds(20))
            hosting.layoutSubtreeIfNeeded()
        }
        let button = try #require(buttons.first { matches(Self.label($0)) }, "no such button in \(buttonLabels)")
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private static func label(_ button: NSObject) -> String {
        button.value(forKey: "accessibilityLabel") as? String ?? ""
    }

    /// The lowest button in view, which is the toggle of the last line when that line is
    /// there and is cut or open. It is found as a view, since what VoiceOver reads can
    /// take SwiftUI seconds to bring up to date after a scroll.
    var lowestToggle: NSButton? {
        func all(in view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        guard let clip = scroll?.contentView else { return nil }
        func place(_ button: NSButton) -> CGRect { button.convert(button.bounds, to: clip) }
        return all(in: clip).filter { clip.bounds.intersects(place($0)) }.max { place($0).midY < place($1).midY }
    }

    static func first<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        (view as? V) ?? view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }
}

private let at = Date(timeIntervalSince1970: 1000)

/// One page at a time: what makes SwiftUI build the buttons VoiceOver reads is
/// a switch for the whole process, and each page turns it off as it closes.
@Suite(.serialized) struct OrderPageTests {}

extension OrderPageTests {
    @Suite(.serialized) @MainActor struct OrderPageScrollingTests {
        private let size = CGSize(width: 600, height: 600)

        private func page(
            lines: Int, status: OrderStatus = .running, report: String? = nil, longLine: Int? = nil, sentences: Int = 150, brief: String = "Build it"
        ) -> OrderDetail {
            let activity = (0..<lines).map {
                Activity(
                    id: "\($0)", orderID: "a", persona: .senapati, kind: .note,
                    text: "Line \($0) of the work." + ($0 == longLine ? String(repeating: " And then some more.", count: sentences) : ""),
                    at: at)
            }
            // A code block scrolls sideways in a scroll view of its own, inside the page's.
            let task = Delegation(
                id: "d", orderID: "a", persona: .senapati, summary: "Build it", brief: brief, status: .completed,
                result: "```\nswift build\n```", startedAt: at)
            let record = OrderRecord(
                order: Order(id: "a", text: "Build it", workspacePath: "/work", status: status, createdAt: at),
                delegations: [task], activity: activity,
                report: report.map { Report(id: "r", orderID: "a", text: $0, createdAt: at) })
            var state = CourtState()
            state.apply(
                .snapshot(
                    CourtSnapshot(
                        court: [], personas: [], readiness: .ready(version: "1", path: "/c"), workspacePath: "/work",
                        orders: [record], runningOrderIDs: status == .running ? ["a"] : [], stalls: [])))
            state.selectedOrderID = "a"
            state.apply(.orderLoaded(record))
            return OrderDetail(state: state, stop: { _ in })
        }

        @Test func theViewStaysWhereTheUserIsReadingAndFollowsAgainFromTheBottom() async throws {
            let shown = Page(page(lines: 60), size: size, reads: false)
            defer { shown.close() }
            try await shown.settle()
            shown.scroll(to: shown.bottom)
            try await shown.settle()
            shown.show(page(lines: 61))
            try await shown.settle()
            #expect(shown.isAtBottom, "at the bottom, the page follows")

            shown.scroll(to: 200)
            try await shown.settle()
            for lines in 62...64 {
                shown.show(page(lines: lines))
                try await shown.settle()
                #expect(abs(shown.offset - 200) < 2, "scrolled up, the page stays put")
            }

            shown.scroll(to: shown.bottom)
            try await shown.settle()
            for lines in [65, 75, 76] {
                shown.show(page(lines: lines))
                try await shown.settle()
                #expect(shown.isAtBottom, "back at the bottom, the page follows again")
            }
        }

        @Test func aPageThatFillsUpIsFollowedFromTheStart() async throws {
            let shown = Page(page(lines: 1), size: size, reads: false)
            defer { shown.close() }
            try await shown.settle()
            #expect(shown.bottom <= 0)
            for lines in [30, 31] {
                shown.show(page(lines: lines))
                try await shown.settle()
                #expect(shown.bottom > 0 && shown.isAtBottom)
            }
        }

        @Test func whenTheOrderEndsThePageGoesToTheReportUnlessTheUserIsReading() async throws {
            for reading in [false, true] {
                let shown = Page(page(lines: 60), size: size, reads: false)
                defer { shown.close() }
                try await shown.settle()
                shown.scroll(to: shown.bottom)
                try await shown.settle()
                if reading {
                    shown.scroll(to: 200)
                    try await shown.settle()
                }
                shown.show(page(lines: 61, status: .reported, report: "My King, it is done."))
                try await shown.settle()
                #expect(reading ? abs(shown.offset - 200) < 2 : shown.isAtTop)
            }
        }

        @Test func openingALineAtTheBottomStopsFollowingUntilTheUserIsBackThere() async throws {
            let shown = Page(page(lines: 60, longLine: 59), size: size, reads: false)
            defer { shown.close() }
            try await shown.settle()
            // The list learns its full height only once its last lines are in view.
            for _ in 0..<2 {
                shown.scroll(to: shown.bottom)
                try await shown.settle()
            }
            #expect(shown.isAtBottom)
            try #require(shown.lowestToggle).performClick(nil)
            try await shown.settle()
            let reading = shown.offset
            #expect(!shown.isAtBottom)
            for lines in [61, 62] {
                shown.show(page(lines: lines, longLine: 59))
                try await shown.settle()
                #expect(abs(shown.offset - reading) < 2, "the opened line stays where it is")
            }

            shown.scroll(to: shown.bottom)
            try await shown.settle()
            shown.show(page(lines: 72, longLine: 59))
            try await shown.settle()
            #expect(shown.isAtBottom, "back at the bottom, the page follows again")
        }

        @Test func aLineStaysOnThePageWhenItIsOpenedAndClosed() async throws {
            // Open, the line still fits in the pane, with its toggle.
            let shown = Page(page(lines: 200, longLine: 199, sentences: 90), size: size, reads: false)
            defer { shown.close() }
            try await shown.settle()
            shown.scroll(to: shown.bottom)
            try await shown.settle()
            // Only lines near the view are made, so a line the page has left has no button.
            for action in ["opening", "closing"] {
                let height = shown.bottom
                try #require(shown.lowestToggle).performClick(nil)
                try await shown.settle()
                #expect(shown.bottom != height, "\(action) changes the line's height")
                #expect(shown.lowestToggle != nil, "\(action) keeps the line on the page")
            }
        }

        @Test func whenTheOrderEndsAnOpenedLineStaysInView() async throws {
            let shown = Page(page(lines: 60, longLine: 59), size: size, reads: false)
            defer { shown.close() }
            try await shown.settle()
            shown.scroll(to: shown.bottom)
            try await shown.settle()
            try #require(shown.lowestToggle).performClick(nil)
            try await shown.settle()
            let reading = shown.offset
            shown.show(page(lines: 60, status: .reported, longLine: 59))
            try await shown.settle()
            #expect(reading > 200 && !shown.isAtTop)
        }

        @Test func openingABriefStopsFollowingOnlyWhenItRunsPastTheBottom() async throws {
            for isLong in [false, true] {
                let brief = isLong ? String(repeating: "Build it well. ", count: 400) : "Build it"
                let shown = Page(page(lines: 1, brief: brief), size: size, reads: false)
                defer { shown.close() }
                try await shown.settle()
                #expect(shown.bottom <= 0)
                try await shown.press(where: { $0.contains("The brief") })
                try await shown.settle()
                #expect((shown.bottom > 0) == isLong)
                shown.show(page(lines: 40, brief: brief))
                try await shown.settle()
                #expect(isLong ? shown.isAtTop : shown.bottom > 0 && shown.isAtBottom)
            }
        }
    }
}

extension OrderPageTests {
    @Suite(.serialized) @MainActor struct OrderPageButtonTests {
        private let size = CGSize(width: 700, height: 700)
        private let written = "## Done\n\nIt is **built**.\n\n- one\n- two\n"

        private func task(_ id: String, _ summary: String, _ status: DelegationStatus, result: String? = nil) -> Delegation {
            Delegation(
                id: id, orderID: "a", persona: .senapati, summary: summary, brief: "Build it", status: status, result: result,
                startedAt: at)
        }

        @Test func copyTakesTheReportAndATasksResultAsTheyWereWritten() async throws {
            let record = OrderRecord(
                order: Order(id: "a", text: "Build it", workspacePath: "/work", status: .reported, createdAt: at),
                delegations: [task("d", "Build it", .completed, result: "`swift build` **passes**.\n")],
                report: Report(id: "r", orderID: "a", text: written, createdAt: at))
            var state = CourtState()
            state.records = [record]
            state.selectedOrderID = "a"
            var copied: [String] = []
            let shown = Page(OrderDetail(state: state, stop: { _ in }).environment(\.copyText) { copied.append($0) }, size: size)
            defer { shown.close() }
            try await shown.settle()
            try await shown.press("Copy MANTRI's report")
            try await shown.press("Copy SENAPATI's result: Build it")
            #expect(copied == [written, "`swift build` **passes**.\n"])
            try await shown.waitForButton { $0 == "Copied MANTRI's report" }
        }

        @Test func showAllOpensACutLine() async throws {
            let text = String(repeating: "and then some more ", count: 60)
            for kind in [ActivityKind.said, .note, .tool] {
                let entry = Activity(id: "1", orderID: "a", persona: .mantri, kind: kind, text: text, at: at)
                let shown = Page(ActivityLine(entry: entry, name: "MANTRI"), size: size)
                defer { shown.close() }
                try await shown.settle()
                let line = " of MANTRI's line: and then some more"
                let label = try #require(shown.buttonLabels.first { $0.hasPrefix("Show all" + line) })
                try await shown.press(label)
                try await shown.settle()
                #expect(shown.buttonLabels.contains { $0.hasPrefix("Show less" + line) })
            }
        }

        @Test func voiceOverTellsTheButtonsApart() async throws {
            let record = OrderRecord(
                order: Order(id: "a", text: "Build it", workspacePath: "/work", status: .running, createdAt: at),
                delegations: [task("d", "Tidy the parser", .running), task("e", "Write the tests", .running)],
                activity: [
                    Activity(
                        id: "1", orderID: "a", persona: .senapati, kind: .note,
                        text: "Reading the parser " + String(repeating: "and then some more ", count: 60), at: at)
                ])
            var state = CourtState()
            state.court = [PersonaInfo(id: .senapati, name: "SENAPATI", title: "Commander", kind: .orchestrator)]
            state.records = [record]
            state.runningOrderIDs = ["a"]
            state.loadedOrderIDs = ["a"]
            state.selectedOrderID = "a"
            let shown = Page(OrderDetail(state: state, stop: { _ in }), size: size)
            defer { shown.close() }
            try await shown.settle()
            let labels = shown.buttonLabels
            #expect(labels.contains("Stop the order"))
            #expect(labels.contains("Stop SENAPATI's task: Tidy the parser"))
            #expect(labels.contains("Stop SENAPATI's task: Write the tests"))
            #expect(labels.contains { $0.hasPrefix("Show all of SENAPATI's line: Reading the parser") })
            #expect(!labels.contains("Stop") && !labels.contains("Show all"))
        }
    }
}

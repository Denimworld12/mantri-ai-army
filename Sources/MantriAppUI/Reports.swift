import AppKit
import CourtContract
import SwiftUI

/// Every order and its report, newest first.
struct ReportList: View {
    var state: CourtState
    @Binding var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Reports")
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
            if state.records.isEmpty {
                Text("No orders yet.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                Spacer()
            } else {
                List(selection: $selection) {
                    ForEach(state.records.reversed()) { record in
                        ReportRow(record: record, waitingFor: state.isWaiting(record.id) ? state.name(.mantri) : nil)
                            .tag(record.id)
                    }
                }
                .listStyle(.inset)
            }
        }
        // Takes the column's whole width whether it holds a list or not, so
        // the heading stays put when the first order arrives.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("reportList")
    }
}

struct ReportRow: View {
    var record: OrderRecord
    /// MANTRI's name, while the order waits for MANTRI to take it up.
    var waitingFor: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.order.createdAt, format: .dateTime.day().month().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                OrderBadge(status: record.order.status, waitingFor: waitingFor)
            }
            Text(record.order.text)
                .font(.body.weight(.medium))
                .lineLimit(2)
            if let summary {
                InlineText(summary, style: .callout, isSecondary: true, isSelectable: false)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    /// The report's opening, or why there is none.
    private var summary: AttributedString? {
        if let report = record.report { return Self.opening(of: report.text) }
        return record.order.failure.map { AttributedString($0) }
    }

    /// The first line of a report, with its inline formatting drawn as the
    /// report itself draws it, and a heading's marks left off.
    static func opening(of report: String) -> AttributedString? {
        guard let line = report.split(whereSeparator: \.isNewline).first.map(String.init) else { return nil }
        if case .heading(_, let text) = MarkdownBlock.parse(line).first { return MarkdownText.inline(text) }
        return MarkdownText.inline(line)
    }
}

/// One order in full: the order, MANTRI's report, each court member's own
/// words, and the activity as it happened.
struct OrderDetail: View {
    var state: CourtState
    /// Stops the order with this id.
    var stop: (String) -> Void
    /// Stops the task with this id, and only it.
    var stopTask: (String) -> Void = { _ in }
    /// Deletes the order with this id.
    var delete: (String) -> Void = { _ in }
    /// Opens the folder dialog, for when no working folder is chosen yet.
    var chooseFolder: () -> Void = {}
    /// The scroll bar style to lay out for. `nil` follows the Mac's setting.
    var scrollerStyle: NSScroller.Style? = nil
    /// The order on show is asking whether to delete it.
    var confirmsDelete: Binding<Bool> = .constant(false)

    var body: some View {
        if let record = state.selectedRecord {
            ScrollViewReader { proxy in
                SteadyScrollView(style: scrollerStyle) {
                    VStack(alignment: .leading, spacing: 18) {
                        header(record)
                            .id("start")
                        if state.isRunning(record.id) {
                            RunningBar(state: state, record: record) { stop(record.id) }
                        }
                        if let failure = record.order.failure {
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(record.order.status == .failed ? .red : .secondary)
                                .textSelection(.enabled)
                        }
                        if let report = record.report {
                            let title = "\(state.name(.mantri))'s report"
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(title)
                                        .font(.headline)
                                    Spacer()
                                    CopyButton(text: report.text, what: title)
                                        .accessibilityIdentifier("copyReport")
                                }
                                MarkdownText(report.text)
                                    .accessibilityIdentifier("reportText")
                            }
                        }
                        let toolsUsed = state.toolsUsed(in: record)
                        if !toolsUsed.isEmpty {
                            section("Tools used") {
                                ToolsUsedList(lines: toolsUsed, name: state.name)
                            }
                            .accessibilityIdentifier("toolsUsed")
                        }
                        if !record.delegations.isEmpty {
                            section("The court's work") {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(record.delegations) { delegation in
                                        DelegationCard(
                                            delegation: delegation, name: state.name(delegation.persona),
                                            stop: state.isRunning(record.id) && delegation.status == .running
                                                ? { stopTask(delegation.id) } : nil)
                                    }
                                }
                            }
                        }
                        if !state.isLoaded(record.id) {
                            section("Activity") {
                                ProgressView().controlSize(.small)
                            }
                        } else {
                            let activity = record.shownActivity
                            if !activity.isEmpty {
                                section("Activity") {
                                    ActivityLog(activity: activity, state: state)
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .modifier(FollowsOrder(record: record, isRunning: state.isRunning(record.id), proxy: proxy))
                .id(record.id)
            }
            .accessibilityIdentifier("orderDetail")
        } else {
            VStack(spacing: 12) {
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                if offersFolderChoice {
                    Button("Choose Folder…", action: chooseFolder)
                        .controlSize(.large)
                        .disabled(!state.runningOrderIDs.isEmpty)
                        .accessibilityIdentifier("chooseFolderToBegin")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// No order can be given before there is a folder to work in, so with
    /// none chosen the first step is the folder, and it can be taken from here.
    var offersFolderChoice: Bool { state.workspacePath == nil }

    /// What the pane says when no order is on show.
    var emptyMessage: String {
        if offersFolderChoice { return "Choose a working folder to begin." }
        return state.records.isEmpty ? "Give \(state.name(.mantri)) an order to begin." : "Choose a report."
    }

    private func header(_ record: OrderRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Order")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(record.order.createdAt, format: .dateTime.day().month().year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                OrderBadge(
                    status: record.order.status, waitingFor: state.isWaiting(record.id) ? state.name(.mantri) : nil)
                if !state.isRunning(record.id) {
                    Button("Delete…", role: .destructive) { confirmsDelete.wrappedValue = true }
                        .controlSize(.small)
                        .accessibilityIdentifier("deleteOrder")
                }
            }
            .confirmationDialog("Delete this order?", isPresented: confirmsDelete) {
                Button("Delete", role: .destructive) { delete(record.id) }
            } message: {
                let kept = state.keptWorktrees(under: record.id).count
                Text(
                    kept == 0
                        ? "Its report, tasks and activity are removed from the records."
                        : "Its report, tasks and activity are removed from the records, and so are the \(kept) task folders it kept aside, with their branches. Work on them that was never brought in is lost."
                )
            }
            Text(record.order.text)
                .font(.title3.weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(record.order.workspacePath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
    }
}

/// Each member of an order, the tools it ran on, and any switch the court made.
struct ToolsUsedList: View {
    var lines: [ToolsUsed.Line]
    var name: (PersonaID) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lines, id: \.persona) { used in
                VStack(alignment: .leading, spacing: 2) {
                    (Text(name(used.persona)).bold() + Text("  " + used.tools))
                        .textSelection(.enabled)
                    ForEach(used.switches, id: \.self) { said in
                        Text(said)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// A vertical scroll view whose content keeps one width whether or not it
/// overflows. Scroll bars that are always visible take their room from the
/// content only once there is something to scroll, so that room is set aside
/// from the start. Overlay scroll bars take none.
struct SteadyScrollView<Content: View>: View {
    /// The scroll bar style to lay out for. `nil` follows the Mac's setting.
    var style: NSScroller.Style? = nil
    @ViewBuilder var content: Content
    /// Changes when a mouse is plugged in, say, or in System Settings.
    @State private var preferredStyle = NSScroller.preferredScrollerStyle

    private var gutter: CGFloat {
        (style ?? preferredStyle) == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    var body: some View {
        GeometryReader { pane in
            ScrollView {
                content
                    .frame(width: max(0, pane.size.width - gutter), alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            preferredStyle = NSScroller.preferredScrollerStyle
        }
    }
}

extension OrderRecord {
    /// The activity as the order's pane lists it: all of it but the lines the
    /// pane already shows above the list. Those are MANTRI's last words when
    /// they are the report itself, and the note that closes a stopped or
    /// failed order with the reason shown under its heading. The records keep
    /// every line.
    var shownActivity: [Activity] {
        var shown = activity
        if let report, let last = shown.lastIndex(where: { $0.persona == .mantri && $0.kind == .said }),
            shown[last].text.trimmingCharacters(in: .whitespacesAndNewlines)
                == report.text.trimmingCharacters(in: .whitespacesAndNewlines)
        {
            shown.remove(at: last)
        }
        if let reason = order.failure,
            let last = shown.lastIndex(where: { $0.persona == .mantri && $0.kind == .note && $0.text == reason })
        {
            shown.remove(at: last)
        }
        return shown
    }
}

/// What SARATHI knows about a running order, and the way to stop it.
struct RunningBar: View {
    var state: CourtState
    var record: OrderRecord
    var stop: () -> Void

    private var stalls: [StallFlag] { state.stalls(under: record.id) }

    /// Who is at work on this order now, by name, each once.
    private var atWork: String {
        var names: [String] = []
        for delegation in record.delegations where delegation.status == .running {
            let name = state.name(delegation.persona)
            if !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? "\(state.name(.mantri)) has the order" : "At work: \(names.joined(separator: ", "))"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if state.isWaiting(record.id) {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
                Text(
                    "Waiting for \(state.name(.mantri)), who hears one order at a time and is busy with another. "
                        + "This order is taken up as soon as \(state.name(.mantri)) is free."
                )
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("waitingForMantri")
            } else if let stall = stalls.first {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(
                    stalls.count == 1
                        ? "\(state.name(.sarathi)) flagged this order: no word from \(state.name(stall.persona)) for \(stall.quietSeconds) seconds."
                        : "\(state.name(.sarathi)) flagged this order: \(stalls.count) of its sessions have gone quiet."
                )
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("stallFlag")
            } else {
                ProgressView().controlSize(.small)
                Text(atWork)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Stop", role: .destructive, action: stop)
                .accessibilityLabel("Stop the order")
                .accessibilityIdentifier("stopOrder")
        }
        .padding(12)
        .background((stalls.isEmpty ? Color.secondary : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// An order's status as a badge. A running order that MANTRI has not taken
/// up yet says it is waiting, not running.
struct OrderBadge: View {
    var status: OrderStatus
    /// MANTRI's name, while the order waits for MANTRI.
    var waitingFor: String?

    var isWaiting: Bool { status == .running && waitingFor != nil }
    var text: String { isWaiting ? "Waiting for \(waitingFor ?? "")" : status.label }

    var body: some View {
        StatusBadge(text: text, tint: isWaiting ? .orange : status.tint)
    }
}

/// One court member's piece of work, in that member's own words.
struct DelegationCard: View {
    var delegation: Delegation
    var name: String
    /// Stops this task alone, when it can be stopped.
    var stop: (() -> Void)? = nil
    @State private var showsBrief = false
    @Environment(\.hasOpenedText) private var hasOpenedText

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(.body.weight(.semibold))
                Text(delegation.summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let stop {
                    Button("Stop", role: .destructive, action: stop)
                        .controlSize(.small)
                        .accessibilityLabel("Stop \(name)'s task: \(delegation.summary)")
                        .accessibilityIdentifier("stopTask")
                }
                if let result = delegation.result, !result.isEmpty {
                    CopyButton(text: result, what: "\(name)'s result: \(delegation.summary)")
                        .accessibilityIdentifier("copyResult")
                }
                StatusBadge(text: delegation.status.label, tint: delegation.status.tint)
            }
            if let result = delegation.result, !result.isEmpty {
                MarkdownText(result)
            }
            if let outcome = delegation.outcome, !outcome.isEmpty {
                Label(outcome, systemImage: "tray.and.arrow.down")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("delegationOutcome")
            }
            Text(delegation.branch.map { "Task \(delegation.id), on branch \($0)" } ?? "Task \(delegation.id)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            DisclosureGroup(
                "The brief \(name) was given",
                isExpanded: Binding {
                    showsBrief
                } set: {
                    showsBrief = $0
                    if $0 { hasOpenedText.wrappedValue = true }
                }
            ) {
                Text(delegation.brief)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .font(.callout)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("delegation-\(delegation.persona.rawValue)")
    }
}

/// The lines of activity it is given, each under the name it belongs to.
/// Lines are made only as they scroll into view: an order can have thousands.
struct ActivityLog: View {
    var activity: [Activity]
    var state: CourtState

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(activity) { entry in
                ActivityLine(entry: entry, name: state.name(entry.persona))
            }
        }
        .accessibilityIdentifier("activityLog")
    }
}

/// One line of activity. A long line is cut short, and its "Show all" opens it
/// to its full text. Its words are for selecting, so a click on them is left alone.
struct ActivityLine: View {
    var entry: Activity
    var name: String
    @State private var isExpanded: Bool
    @Environment(\.hasOpenedText) private var hasOpenedText
    @Environment(\.showLine) private var showLine
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    init(entry: Activity, name: String, expanded: Bool = false) {
        self.entry = entry
        self.name = name
        _isExpanded = State(initialValue: expanded)
    }

    /// How many lines of a closed line are shown: more for what a persona
    /// said than for the rest. An open line shows all of its text.
    static func lineLimit(for kind: ActivityKind, expanded: Bool) -> Int? {
        if expanded { return nil }
        return kind == .said ? 4 : 2
    }

    /// The text does not fit in the lines a closed line shows.
    private var isCut: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.at, format: .dateTime.hour().minute().second())
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(name)
                .font(.caption.weight(.semibold))
                .frame(width: 76, alignment: .leading)
            Image(systemName: entry.kind.symbol)
                .font(.caption)
                .foregroundStyle(entry.kind == .refused ? .red : .secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                text
                    .lineLimit(Self.lineLimit(for: entry.kind, expanded: isExpanded))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
                    // The whole text, laid out but not drawn, to tell whether the shown text is cut.
                    .background(alignment: .topLeading) {
                        text
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
                    }
                if isExpanded || isCut {
                    Button(isExpanded ? "Show less" : "Show all") {
                        isExpanded.toggle()
                        if isExpanded { hasOpenedText.wrappedValue = true }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityLabel(
                        "\(isExpanded ? "Show less" : "Show all") of \(name)'s line: \(String(Self.displayed(entry).characters.prefix(80)))")
                    .accessibilityIdentifier("activityLineToggle")
                }
            }
        }
        // The list guesses the height of lines it has not made from those it has, so a line
        // that changes height can move the page far away from itself.
        .onChange(of: isExpanded) { showLine(entry.id) }
    }

    @ViewBuilder private var text: some View {
        if entry.kind == .tool {
            Text(Self.displayed(entry)).font(.callout.monospaced())
        } else {
            InlineText(Self.displayed(entry), style: .callout)
        }
    }

    /// A line's text as drawn: what a persona wrote keeps its inline
    /// formatting; a command is shown exactly as it ran.
    static func displayed(_ entry: Activity) -> AttributedString {
        entry.kind == .tool ? AttributedString(entry.text) : MarkdownText.inline(entry.text)
    }
}

extension ActivityKind {
    var symbol: String {
        switch self {
        case .said: "text.bubble"
        case .tool: "wrench.and.screwdriver"
        case .assigned: "arrow.turn.down.right"
        case .finished: "checkmark"
        case .steered: "arrow.uturn.right"
        case .told: "person.wave.2"
        case .asked: "questionmark.bubble"
        case .answered: "checkmark.bubble"
        case .interrupted: "pause.circle"
        case .refused: "xmark.octagon"
        case .note: "info.circle"
        }
    }
}

/// Follows the activity while the order runs, and when it ends goes back up to
/// the report, which is what the King came for. Scrolling up to read stops
/// both, as does opening a text that runs past the bottom, and scrolling back
/// to the bottom starts them again.
private struct FollowsOrder: ViewModifier {
    var record: OrderRecord
    var isRunning: Bool
    var proxy: ScrollViewProxy
    @State private var isFollowing = false
    /// The user has opened a text since the order last changed.
    @State private var hasOpenedText = false

    private struct Position: Equatable {
        /// The order as it was then, to tell its own growth from a text the user opened.
        var record: OrderRecord
        var offset: CGFloat
        var height: CGFloat
        var isAtBottom: Bool
    }

    func body(content: Content) -> some View {
        content
            .environment(\.hasOpenedText, $hasOpenedText)
            .environment(\.showLine) { proxy.scrollTo($0, anchor: .top) }
            .onScrollGeometryChange(for: Position.self) { [record] page in
                // "end" stands above the page's margin, so the bottom is a little short of the page's end.
                Position(
                    record: record,
                    offset: page.contentOffset.y,
                    height: page.contentSize.height,
                    isAtBottom: page.visibleRect.maxY >= page.contentSize.height - 40)
            } action: { old, new in
                // A page that grows is no longer at its bottom, but the user has left it only by moving up or opening a text.
                if new.isAtBottom {
                    isFollowing = true
                } else if new.offset < old.offset || (hasOpenedText && new.record == old.record) {
                    isFollowing = false
                }
            }
            .onChange(of: record) { hasOpenedText = false }
            .onChange(of: record.activity.count) {
                if isRunning, isFollowing { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: record.order.status) {
                if record.order.status != .running, isFollowing { proxy.scrollTo("start", anchor: .top) }
            }
    }
}

/// Copies a text as it was written, markdown and all, and says that it has.
struct CopyButton: View {
    var text: String
    /// What is copied, for VoiceOver and the button's help.
    var what: String
    @Environment(\.copyText) private var copyText
    @State private var copies = 0
    @State private var hasCopied = false

    var body: some View {
        Button(hasCopied ? "Copied" : "Copy") {
            copyText(text)
            hasCopied = true
            copies += 1
        }
        .controlSize(.small)
        .help("Copy \(what)")
        .accessibilityLabel(hasCopied ? "Copied \(what)" : "Copy \(what)")
        .task(id: copies) {
            guard hasCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            hasCopied = false
        }
    }
}

extension EnvironmentValues {
    /// Set when the user opens a line or a brief on an order's page.
    @Entry var hasOpenedText: Binding<Bool> = .constant(false)
    /// Scrolls an order's page to a line of activity, by its id.
    @Entry var showLine: @MainActor @Sendable (String) -> Void = { _ in }
    /// Puts text on the clipboard. Tests put it elsewhere.
    @Entry var copyText: @MainActor @Sendable (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A task's Timeline and History tabs (timeline.js), in the shipped page fed
/// with real court events: one task whose every event, and when it came, is
/// known, so the time in each lane is known to the second.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date(timeIntervalSince1970: 1_790_000_000)
/// A moment `seconds` after the task was given out.
private func at(_ seconds: TimeInterval) -> Date { given.addingTimeInterval(seconds) }

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func snapshot(_ orders: [OrderRecord]) -> CourtEvent {
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [])
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle, readiness: ready, backends: [tool], backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: orders, runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id),
            waitingOrderIDs: [], stalls: [], keptWorktrees: []))
}

/// SENAPATI's task ALM-9, from MANTRI giving it out to the King merging its held work, 3510 seconds later:
///
///     0     given out; at work
///     60    runs `swift build`: testing, until its next step
///     120   edits a file: at work again
///     300   asks the King a question: awaits his word
///     600   the King answers: at work
///     900   its session ends with an error: in line until it is tried again
///     960   tried again: at work
///     1000  the King interrupts it: awaits his word
///     1100  the King tells it to go on: at work
///     1500  the court brings its work in
///     1510  ended, its work held for the King
///     2000  ACHARYA reviews the held work, until 2600
///     3510  the King merges it
private func heldTaskRecord() -> (OrderRecord, OrderRecord) {
    let delivery = Delivery(
        way: .merged, byKing: true, workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234", files: [], at: at(3510))
    let task = Delegation(
        id: "t1", orderID: "a", persona: .senapati, summary: "Add the flag", brief: "Add a --loud flag, and test it.",
        status: .completed, result: "Added --loud.", branch: "mantri/task-t1", startedAt: given, endedAt: at(1510), key: "ALM-9",
        delivery: delivery)
    let order = Order(id: "a", text: "Add a loud flag", workspacePath: "/work/almanac", status: .reported, createdAt: given, endedAt: at(1600))
    let record = OrderRecord(order: order, delegations: [task])
    var number = 0
    func line(
        _ seconds: TimeInterval, _ kind: ActivityKind, _ text: String, by persona: PersonaID = .senapati, lane: TimeLane? = nil
    ) -> Activity {
        number += 1
        return Activity(
            id: "l\(number)", orderID: "a", persona: persona, delegationID: "t1", kind: kind, text: text, at: at(seconds), lane: lane)
    }
    var loaded = record
    loaded.activity = [
        line(0, .assigned, "Add the flag"),
        line(60, .tool, "Bash: swift build"),
        line(120, .tool, "Edit: Sources/Flags.swift"),
        line(200, .said, "Adding the flag."),
        line(250, .steered, "Keep it short."),
        line(300, .asked, "Which name should the flag have?"),
        line(600, .answered, "Use --loud"),
        line(900, .note, "The session ended with an error: API Error: Connection error. Trying again in 60 seconds (1 of 1).", lane: .queued),
        line(960, .note, "Trying the task again.", lane: .working),
        line(1000, .interrupted, "The King interrupted the work."),
        line(1100, .told, "Go on, but keep the old name too."),
        line(1500, .note, "Bringing in the work it handed back.", lane: .merging),
        line(1511, .finished, "Handed the work back to MANTRI."),
        line(1512, .note, "The work is held on branch mantri/task-t1 for the King to merge."),
        line(2000, .note, "Reviewing the work of task t1 (Add the flag) before it is merged.", by: .acharya, lane: .review),
        line(2600, .note, "ACHARYA reviewed the work: fit to merge, with nothing to put right.", by: .acharya, lane: .waiting),
        line(3510, .note, "The King merged the work. It is in the folder.", by: .senapati),
    ]
    return (record, loaded)
}

private extension OpenPage {
    /// Opens the task's record on a tab, with its order's activity loaded.
    func openRecord(_ record: OrderRecord, loaded: OrderRecord, on tab: String) async throws {
        try await say(snapshot([record]))
        try await run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await waitForCommand(.loadOrder(orderID: "a"))
        try await say(.orderLoaded(loaded))
        try await press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        try await press("#task-tab-\(tab)")
    }
    /// The page's own words for a moment, as a stretch says it.
    func clockAt(_ date: Date) async throws -> String {
        try await string("at(new Date(\(date.timeIntervalSince1970 * 1000)))")
    }
}

extension WebCourtTests {
    @Test func aTasksTimelineShowsEachKindOfTimeOnOneClockWithItsTotal() async throws {
        let page = try await OpenPage()
        let (record, loaded) = heldTaskRecord()
        try await page.openRecord(record, loaded: loaded, on: "timeline")

        #expect(try await page.string("$('#task-panel').getAttribute('aria-labelledby')") == "task-tab-timeline")
        // One lane for each kind of time, each with its total: they add up to the 3510 seconds from given out to merged.
        let totals = try await page.string(
            "[...document.querySelectorAll('.timeline .lane')].map((l) => l.querySelector('.lane-name').textContent + '=' + l.querySelector('.lane-total').textContent).join(' | ')"
        )
        #expect(
            totals
                == "At work=16m 20s | Testing=1m 0s | ACHARYA's review=10m 0s | Awaiting your word=30m 0s | In line=1m 0s | Bringing in=10s")
        #expect(try await page.string("taskTimeline(recordOf('a'), recordOf('a').delegations[0]).end - taskTimeline(recordOf('a'), recordOf('a').delegations[0]).start") == "3510000")

        // All lanes stand on one clock: a stretch is placed by when it began and how long it lasted, of the 3510 seconds.
        let review = ".timeline .lane[data-lane=review] .stretch"
        #expect(try await page.string("$('\(review)').style.left") == "56.98%")
        #expect(try await page.string("$('\(review)').style.width") == "17.094%")
        #expect(try await page.string("$('.timeline .lane[data-lane=working] .stretch').style.left") == "0%")
        // The time awaiting the King's word: his answer, his word after the interruption, and his click on held work, before and after the review.
        #expect(try await page.number("document.querySelectorAll('.timeline .lane[data-lane=waiting] .stretch').length") == 4)
        #expect(try await page.text(".timeline .tick:first-child") == (try await page.string("clock(new Date(\(given.timeIntervalSince1970 * 1000)))")))
        #expect(try await page.text(".timeline .tick:last-child") == (try await page.string("clock(new Date(\(at(3510).timeIntervalSince1970 * 1000)))")))
        #expect(try await page.text(".timeline > .note").hasPrefix("58m 30s in all, from "))
    }

    @Test func pointingAtAStretchShowsWhenItBeganAndEndedAndWhy() async throws {
        let page = try await OpenPage()
        let (record, loaded) = heldTaskRecord()
        try await page.openRecord(record, loaded: loaded, on: "timeline")

        let (from, to) = (try await page.clockAt(at(2000)), try await page.clockAt(at(2600)))
        let review = ".timeline .lane[data-lane=review] .stretch"
        let words = "ACHARYA's review, \(from) to \(to) (10m 0s). Reviewing the work of task t1 (Add the flag) before it is merged."
        // A screen reader hears the same words as its name.
        #expect(try await page.string("$('\(review)').ariaLabel") == words)
        try await page.run("document.querySelector(`\(review)`).dispatchEvent(new PointerEvent('pointerover', {bubbles: true}))")
        try await waitUntil("the stretch's tip") { try await page.bool("$('#tip') && !$('#tip').hidden") }
        #expect(try await page.text("#tip") == words)

        // A wait on the King's answer says what was asked.
        let asked = ".timeline .lane[data-lane=waiting] .stretch"
        #expect(
            try await page.string("$('\(asked)').ariaLabel")
                == "Awaiting your word, \(try await page.clockAt(at(300))) to \(try await page.clockAt(at(600))) (5m 0s). "
                + "SENAPATI asked you: Which name should the flag have?")
        // A pause in line says why it began.
        #expect(
            try await page.string("$('.timeline .lane[data-lane=queued] .stretch').ariaLabel").hasSuffix(
                "(1m 0s). The session ended with an error: API Error: Connection error. Trying again in 60 seconds (1 of 1)."))

        // The keyboard reaches a lane's first stretch, and the arrow keys move along the lane.
        #expect(try await page.string("[...document.querySelectorAll('.lane[data-lane=waiting] .stretch')].map((s) => s.tabIndex).join()") == "0,-1,-1,-1")
        try await page.run("$('\(asked)').focus()")
        try await page.press(key: "ArrowRight")
        #expect(try await page.string("document.activeElement.ariaLabel").hasSuffix("You interrupted the work"))
    }

    @Test func aTasksHistoryListsEverythingSaidAndDoneOnItInOrderWithWhoDidIt() async throws {
        let page = try await OpenPage()
        let (record, loaded) = heldTaskRecord()
        try await page.openRecord(record, loaded: loaded, on: "history")

        let events = try await page.string(
            "[...document.querySelectorAll('.history .event')].map((e) => e.querySelector('.doer').textContent + ' ' + e.querySelector('.event-kind').textContent).join(' | ')"
        )
        #expect(
            events
                == "MANTRI Given | SENAPATI Steps | SENAPATI Reply | MANTRI Word | SENAPATI Card | King Decision | Court Note | Court Note | "
                + "King Decision | King Word | Court Note | SENAPATI Report | Court Note | ACHARYA Note | ACHARYA Note | King Decision")
        let said = try await page.string(
            "[...document.querySelectorAll('.history .event .what')].map((e) => e.textContent.replace(/\\s+/g, ' ').trim()).join(' | ')")
        let lines = said.components(separatedBy: " | ")
        #expect(lines.first == "Given Gave SENAPATI the task: Add the flag")
        // A run of its member's steps is one line, with the way to see them one by one.
        #expect(lines[1] == "Steps 2 steps at work, 1 of them testing See them")
        #expect(lines[4] == "Card Asked you: Which name should the flag have?")
        #expect(lines[9] == "Word Told SENAPATI: Go on, but keep the old name too.")
        #expect(lines[11].hasPrefix("Report Handed the work back"))
        // Its report folds open under it.
        #expect(try await page.text(".history .event[data-kind=finished] details summary") == "The report")
        #expect(try await page.text(".history .event[data-kind=finished] details .prose") == "Added --loud.")
        // The King's click on held work is his decision; the court's note of it is not said twice.
        #expect(lines.last == "Decision Merged the work into the folder")
        #expect(!said.contains("The King merged the work."))
        // What the King did stands out, and each line keeps its exact time.
        #expect(try await page.number("document.querySelectorAll('.history .event.by-king').length") == 4)
        #expect(
            try await page.string("$('.history .event time').dataset.tip")
                == (try await page.string("exactTime(new Date(\(given.timeIntervalSince1970 * 1000)))")))

        // Its steps are a click away, in the Activity tab.
        try await page.press(".history [data-action=showTaskTab][data-value=activity]")
        #expect(try await page.string("$('#task-panel').getAttribute('aria-labelledby')") == "task-tab-activity")
    }

    @Test func theKingsWordsEndAWaitStillOpenWhenTheTaskWasTakenUpAgain() async throws {
        let page = try await OpenPage()
        let task = Delegation(
            id: "t1", orderID: "a", persona: .senapati, summary: "Add the flag", brief: "Add it.", status: .completed,
            branch: "mantri/task-t1", startedAt: given, endedAt: at(500), key: "ALM-9")
        let order = Order(id: "a", text: "Add a loud flag", workspacePath: "/work/almanac", status: .reported, createdAt: given, endedAt: at(500))
        let record = OrderRecord(order: order, delegations: [task])
        func line(_ id: String, _ seconds: TimeInterval, _ kind: ActivityKind, _ text: String, lane: TimeLane? = nil) -> Activity {
            Activity(id: id, orderID: "a", persona: .senapati, delegationID: "t1", kind: kind, text: text, at: at(seconds), lane: lane)
        }
        var loaded = record
        loaded.activity = [
            line("l1", 100, .interrupted, "The King interrupted the work."),
            // Its order was set aside, and taken up again: the court's note says the task still waits for the King's word.
            Activity(
                id: "l2", orderID: "a", persona: .sarathi, kind: .note,
                text: "Setting the order aside. Each task keeps its copy of the folder and its conversation.", at: at(150), lane: .queued),
            line(
                "l2b", 200, .note,
                "The King had interrupted this task when the order was set aside. It carries on at the King's word on its card.",
                lane: .waiting),
            line("l3", 300, .told, "Go on."),
            line("l4", 400, .tool, "Bash: ls"),
            // A step that is no more than its command is read whole.
            line("l5", 420, .tool, "pytest"),
        ]
        try await page.openRecord(record, loaded: loaded, on: "timeline")

        // His words at 300 end the wait, not the member's first step after them; the last 80 seconds are testing.
        // Waiting: 100 to 150, and 200 to 300; in line while set aside, 150 to 200.
        let totals = try await page.string(
            "[...document.querySelectorAll('.timeline .lane')].map((l) => l.querySelector('.lane-name').textContent + '=' + l.querySelector('.lane-total').textContent).join(' | ')"
        )
        #expect(
            totals
                == "At work=3m 40s | Testing=1m 20s | ACHARYA's review=none | Awaiting your word=2m 30s | In line=50s | Bringing in=none")
    }

    @Test func aStepOfAPlanIsInLineFromWhenItWasGivenOutUntilItStarts() async throws {
        let page = try await OpenPage()
        // Its start is when it began work; it was given out with the plan five minutes before.
        let task = Delegation(
            id: "t1", orderID: "a", persona: .senapati, summary: "Write two", brief: "Do it.", status: .completed,
            branch: "mantri/task-t1", startedAt: at(300), endedAt: at(500), key: "ALM-10", partOf: "t0", waitsFor: ["t1"])
        let order = Order(id: "a", text: "Ship the release", workspacePath: "/work/almanac", status: .reported, createdAt: given, endedAt: at(500))
        let record = OrderRecord(order: order, delegations: [task])
        func line(_ id: String, _ seconds: TimeInterval, _ kind: ActivityKind, _ text: String, lane: TimeLane? = nil) -> Activity {
            Activity(id: id, orderID: "a", persona: .senapati, delegationID: "t1", kind: kind, text: text, at: at(seconds), lane: lane)
        }
        var loaded = record
        loaded.activity = [
            line("l1", 0, .note, "Given out with the plan. It waits for ALM-9 (Write one), and starts once that is merged.", lane: .queued),
            line("l2", 300, .note, "Starting: what it waits for is merged.", lane: .working),
            line("l3", 400, .tool, "Bash: ls"),
        ]
        try await page.openRecord(record, loaded: loaded, on: "timeline")

        let totals = try await page.string(
            "[...document.querySelectorAll('.timeline .lane')].map((l) => l.querySelector('.lane-name').textContent + '=' + l.querySelector('.lane-total').textContent).join(' | ')"
        )
        #expect(totals == "At work=3m 20s | Testing=none | ACHARYA's review=none | Awaiting your word=none | In line=5m 0s | Bringing in=none")
        #expect(try await page.text(".timeline > .note").contains("8m 20s"))

        // Its history begins when it was given out, before the note that it waits.
        try await page.press("#task-tab-history")
        let kinds = try await page.string("[...document.querySelectorAll('.history .event')].map((e) => e.dataset.kind).join(',')")
        #expect(kinds == "given,note,note,steps")
    }

    @Test func aStepOfAPlanStillWaitingIsInLineUntilNow() async throws {
        let page = try await OpenPage()
        let task = Delegation(
            id: "t1", orderID: "a", persona: .senapati, summary: "Write two", brief: "Do it.", status: .waiting,
            startedAt: Date().addingTimeInterval(-120), key: "ALM-10", partOf: "t0", waitsFor: ["t1"])
        let order = Order(id: "a", text: "Ship the release", workspacePath: "/work/almanac", status: .running, createdAt: task.startedAt)
        let record = OrderRecord(order: order, delegations: [task])
        var loaded = record
        loaded.activity = []
        try await page.openRecord(record, loaded: loaded, on: "timeline")

        // Not ended: its one stretch is in line and still going, to now.
        #expect(try await page.text(".timeline .tick:last-child") == "now")
        #expect(try await page.bool("$('.timeline .lane[data-lane=queued] .stretch.is-open')"))
        #expect(try await page.text(".timeline .lane[data-lane=working] .lane-total") == "none")
        #expect(try await page.text(".timeline > .note").contains("still going"))
    }

    @Test func aTaskAtWorkHasATimelineThatRunsToNow() async throws {
        let page = try await OpenPage()
        let task = Delegation(
            id: "t1", orderID: "a", persona: .senapati, summary: "Add the flag", brief: "Add it.", status: .running,
            branch: "mantri/task-t1", startedAt: Date().addingTimeInterval(-120), key: "ALM-9")
        let order = Order(id: "a", text: "Add a loud flag", workspacePath: "/work/almanac", status: .running, createdAt: task.startedAt)
        let record = OrderRecord(order: order, delegations: [task])
        var loaded = record
        loaded.activity = [
            Activity(
                id: "l1", orderID: "a", persona: .senapati, delegationID: "t1", kind: .asked, text: "Which name?",
                at: Date().addingTimeInterval(-60))
        ]
        try await page.openRecord(record, loaded: loaded, on: "timeline")

        // Its last stretch is still going: it reaches the clock's end, which is now.
        #expect(try await page.text(".timeline .tick:last-child") == "now")
        #expect(try await page.bool("$('.timeline .lane[data-lane=waiting] .stretch.is-open')"))
        #expect(try await page.string("$('.timeline .lane[data-lane=waiting] .stretch').ariaLabel").contains(" to now ("))
        #expect(try await page.text(".timeline > .note").contains("until now, and still going"))
        // Nothing of the kinds it has not had yet.
        #expect(try await page.text(".timeline .lane[data-lane=review] .lane-total") == "none")
    }
}

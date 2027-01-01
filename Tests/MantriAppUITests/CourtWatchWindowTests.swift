import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A tidier activity: edits one member made one after another fold into one
/// line that opens, a merge is one line, and each line tells its exact time
/// (draw.js, thread.js); one page with every member at work, its newest steps
/// and what it has used so far; and a figure and its task's row that light
/// each other (watch.js). In the shipped page, fed with real court events.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: given, endedAt: status == .running ? nil : given)
}

private func task(
    _ id: String, of orderID: String, by persona: PersonaID = .senapati, _ status: DelegationStatus = .running, key: String? = nil,
    summary: String = "Build it"
) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: persona, summary: summary, brief: "Build the flag, and test it.", status: status,
        branch: "mantri/task-\(id)", startedAt: given, endedAt: status == .running ? nil : given.addingTimeInterval(95), key: key)
}

/// One line of a task's work, `seconds` after the order was given.
private func step(
    _ id: String, _ orderID: String, _ taskID: String?, _ kind: ActivityKind, _ text: String, by persona: PersonaID = .senapati,
    at seconds: Double = 0
) -> Activity {
    Activity(id: id, orderID: orderID, persona: persona, delegationID: taskID, kind: kind, text: text, at: given.addingTimeInterval(seconds))
}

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

private let merged =
    "The King merged the work. The work is recorded as commit 4f2a9c1 and is now in the King's working folder, on branch main."

private extension OpenPage {
    /// The exact time the page gives a moment `seconds` after the order was given.
    func exact(_ seconds: Double = 0) async throws -> String {
        try await string("exactTime(new Date(\((given.timeIntervalSince1970 + seconds) * 1000)))")
    }
    /// Each element's words, one to a part, with every run of spaces as one.
    func texts(_ selector: String) async throws -> [String] {
        let joined = try await string(
            "[...document.querySelectorAll(`\(selector)`)].map((el) => el.textContent.replace(/\\s+/g, ' ').trim()).join('\\n')")
        return joined.isEmpty ? [] : joined.components(separatedBy: "\n")
    }
    func point(at selector: String, leaving: Bool = false) async throws {
        try await run(
            "document.querySelector(`\(selector)`).dispatchEvent(new PointerEvent('\(leaving ? "pointerout" : "pointerover")', {bubbles: true}))")
    }
    /// What is lit together: the figures' tasks, then the rows' tasks.
    func lit() async throws -> String {
        try await string(
            """
            [...document.querySelectorAll('#bodies .is-linked')].map((b) => b.dataset.body).join() + ' / ' +
            [...document.querySelectorAll('#orders .is-linked')].map((c) => c.dataset.value).join()
            """)
    }
}

extension WebCourtTests {
    @Test func editsOneMemberMadeOneAfterAnotherFoldIntoOneLineThatOpens() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Add a flag"), delegations: [task("t1", of: "a", key: "ALM-7"), task("t2", of: "a", by: .acharya, key: "ALM-8")])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ui.showsActivity = true; ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        var loaded = record
        loaded.activity = [
            step("1", "a", "t1", .tool, "Read: README.md", at: 1),
            step("2", "a", "t1", .tool, "Edit: Sources/flag.swift", at: 2),
            step("3", "a", "t1", .tool, "Edit: Sources/main.swift", at: 3),
            step("4", "a", "t1", .tool, "Write: Tests/FlagTests.swift", at: 4),
            step("5", "a", "t1", .tool, "Bash: swift test", at: 5),
            step("6", "a", "t1", .tool, "Edit: Sources/flag.swift", at: 6),
            // Another member's edit comes between: the runs are each member's own.
            step("7", "a", "t2", .tool, "Edit: Docs/flag.md", by: .acharya, at: 7),
            step("8", "a", "t1", .tool, "Edit: Sources/main.swift", at: 8),
        ]
        try await page.say(.orderLoaded(loaded))

        // The Activity panel: three edits in a row are one line with a count, folded.
        #expect(try await page.number("document.querySelectorAll('#log > *').length") == 6)
        #expect(try await page.texts("#log .line.is-edits summary") == ["3 edits flag.swift, main.swift and 1 more"])
        #expect(try await page.bool("!$('#log .is-edits details').open"))
        // A single edit stays a line of its own, as does each other member's.
        #expect(try await page.texts("#log .line.is-tool:not(.is-edits) p") == [
            "Read: README.md", "Bash: swift test", "Edit: Sources/flag.swift", "Edit: Docs/flag.md", "Edit: Sources/main.swift",
        ])
        // It opens to show each edit, with its own time.
        try await page.press("#log .is-edits summary")
        #expect(try await page.bool("$('#log .is-edits details').open"))
        #expect(try await page.texts("#log .is-edits .edit-run li") == [
            "Edit: Sources/flag.swift", "Edit: Sources/main.swift", "Write: Tests/FlagTests.swift",
        ])
        #expect(try await page.string("[...document.querySelectorAll('#log .is-edits .edit-run time')].map((t) => t.dataset.tip).join('|')")
            == [try await page.exact(2), try await page.exact(3), try await page.exact(4)].joined(separator: "|"))

        // A new edit by the same member joins the last line: the single edit becomes a run, and the focus on its time
        // goes to the run's time. The run opened earlier stays open.
        try await page.run("$('#log > :last-child .from time').focus()")
        try await page.say(.activity(step("9", "a", "t1", .tool, "apply_patch: Sources/a.swift, Sources/b.swift", at: 9)))
        #expect(try await page.number("document.querySelectorAll('#log > *').length") == 6)
        #expect(try await page.texts("#log .line.is-edits summary") == [
            "3 edits flag.swift, main.swift and 1 more", "2 edits main.swift, a.swift and 1 more",
        ])
        #expect(try await page.bool("document.activeElement === $('#log > :last-child .from time')"))
        // A run that grows takes its new edit where it stands: the focus stays on what had it, and nothing is drawn again.
        try await page.run("const run = $('#log > :last-child'); run.marked = true; run.querySelector('summary').focus()")
        try await page.say(.activity(step("9b", "a", "t1", .tool, "Edit: Sources/a.swift", at: 9.5)))
        #expect(try await page.bool("$('#log > :last-child').marked && document.activeElement === $('#log > :last-child summary')"))
        #expect(try await page.texts("#log .line.is-edits summary").last == "3 edits main.swift, a.swift and 1 more")
        #expect(try await page.texts("#log > :last-child .edit-run li") == [
            "Edit: Sources/main.swift", "apply_patch: Sources/a.swift, Sources/b.swift", "Edit: Sources/a.swift",
        ])
        #expect(try await page.string("$('#log > :last-child .from time').dataset.tip") == (try await page.exact(9.5)))
        try await page.say(.activity(step("10", "a", "t1", .said, "The flag is in.", at: 10)))
        #expect(try await page.number("document.querySelectorAll('#log > *').length") == 7)
        #expect(try await page.bool("$('#log .is-edits details').open"))

        // The task's record: its Activity tab folds its own edits, so the other member's edit no longer comes between.
        try await page.run("ACTIONS.openTask('a|t1'); draw()")
        #expect(try await page.texts("#task-panel .work-step.is-edits summary") == [
            "3 edits flag.swift, main.swift and 1 more", "4 edits flag.swift, main.swift and 2 more",
        ])
        #expect(try await page.number("document.querySelectorAll('#task-panel .work-step').length") == 5)
        #expect(try await page.text("#task-panel .work-step.is-edits .branch") == "└ done")
        try await page.press("#task-panel .work-step.is-edits summary")
        #expect(try await page.texts("#task-panel .work-step.is-edits:nth-child(2) .edit-run li").count == 3)
    }

    @Test func aMergeIsOneLineAndEveryLineTellsItsExactTime() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a", .completed, key: "ALM-7")])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ui.showsActivity = true; ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        var loaded = record
        loaded.activity = [
            step("1", "a", "t1", .tool, "Bash: swift test", at: 61),
            step("2", "a", "t1", .said, "Done.", at: 62),
            step("3", "a", "t1", .note, merged, at: 125),
        ]
        try await page.say(.orderLoaded(loaded))

        // In the panel the merge is one line, marked, with the rest a click away.
        #expect(try await page.string("$('#log .line.is-merge p').className") == "cut-1")
        #expect(try await page.text("#log .line.is-merge .from .cyan") == "merge")
        try await page.press("#log .line.is-merge [data-action=toggleLine]")
        #expect(try await page.string("$('#log .line.is-merge p').className") == "")

        // Each line's time is to the second; its exact day and time are its name and its tip.
        let times = "[...document.querySelectorAll('#log .line .from time')]"
        #expect(try await page.number("\(times).length") == 3)
        let exacts = [try await page.exact(61), try await page.exact(62), try await page.exact(125)].joined(separator: "|")
        #expect(try await page.string("\(times).map((t) => t.dataset.tip).join('|')") == exacts)
        #expect(try await page.string("\(times).map((t) => t.getAttribute('aria-label')).join('|')") == exacts)
        // The log is one Tab stop, however long; the arrow keys go from one line's time to the next, and show it.
        // From the log itself they start at the newest line in sight, where the log sits, not at its oldest.
        #expect(try await page.bool("\(times).every((t) => t.tabIndex === -1) && $('#log').tabIndex === 0"))
        try await page.run("$('#log').focus()")
        let focusedTime = "\(times).indexOf(document.activeElement)"
        try await page.press(key: "ArrowDown")
        #expect(try await page.number(focusedTime) == 2)
        try await waitUntil("the exact time") { try await page.bool("$('#tip') && !$('#tip').hidden") }
        #expect(try await page.text("#tip") == (try await page.exact(125)))
        try await page.press(key: "ArrowUp")
        #expect(try await page.number(focusedTime) == 1)
        try await page.press(key: "Home")
        #expect(try await page.number(focusedTime) == 0)
        try await page.press(key: "ArrowUp")
        #expect(try await page.number(focusedTime) == 0)
        try await page.press(key: "ArrowDown")
        #expect(try await page.number(focusedTime) == 1)
        try await page.press(key: "End")
        #expect(try await page.number(focusedTime) == 2)
        // Scrolled back to its oldest lines, the log starts there: the newest line then in sight.
        try await page.run("$('#log').style.height = '40px'; $('#log').style.flex = 'none'; $('#log').scrollTop = 0; $('#log').focus()")
        try await page.press(key: "ArrowUp")
        #expect(try await page.number(focusedTime) == 0)
        try await page.run("$('#log').style.height = ''; $('#log').style.flex = ''")
        // A line's own button keeps its keys: the arrow keys there do not take the focus away to another line.
        try await page.run("$('#log .line.is-merge [data-action=toggleLine]').focus()")
        try await page.press(key: "ArrowDown")
        try await page.press(key: "Home")
        #expect(try await page.bool("document.activeElement === $('#log .line.is-merge [data-action=toggleLine]')"))
        try await page.run("document.activeElement.blur()")
        #expect(try await page.string("getComputedStyle(\(times)[0], '::before').content")
            == (try await page.string("JSON.stringify(clockWithSeconds(new Date(\((given.timeIntervalSince1970 + 61) * 1000))))")))
        // Resting the pointer on a line's time shows it.
        try await page.point(at: "#log .line:last-child time")
        try await waitUntil("the exact time") { try await page.bool("$('#tip') && !$('#tip').hidden") }
        #expect(try await page.text("#tip") == (try await page.exact(125)))

        // In the task's record, the merge is one line too, opening to the rest; each step has its time.
        try await page.run("ACTIONS.openTask('a|t1'); draw()")
        #expect(try await page.text("#task-panel .work-step.is-merge summary") == "The King merged the work.")
        #expect(try await page.text("#task-panel .work-step.is-merge details p").hasPrefix("The work is recorded as commit 4f2a9c1"))
        #expect(try await page.bool("!$('#task-panel .work-step.is-merge details').open"))
        #expect(try await page.string("[...document.querySelectorAll('#task-panel .work-step > time')].map((t) => t.dataset.tip).join('|')") == exacts)
        // The steps are one Tab stop too, with the arrow keys within.
        #expect(try await page.bool("$('#task-panel .work-steps').tabIndex === 0 && [...document.querySelectorAll('#task-panel .work-step > time')].every((t) => t.tabIndex === -1)"))
        try await page.run("$('#task-panel .work-steps').focus()")
        try await page.press(key: "End")
        #expect(try await page.bool("document.activeElement === $('#task-panel .work-step.is-merge > time')"))
        // A stop inside a task's summary in brackets does not end a merge's first sentence.
        #expect(try await page.string("mergeHeadline('The King merged the work of task t0 (use e.g. v2. tools), which was built on this, and so this. The work is recorded.')")
            == "The King merged the work of task t0 (use e.g. v2. tools), which was built on this, and so this.")
        // The step's words are its own: the clock is drawn by the style, not written into them.
        #expect(try await page.text("#task-panel .work-step.is-said") == "Done.")
    }

    @Test func onePageShowsEveryMemberAtWorkAndFollowsTheWork() async throws {
        let page = try await OpenPage()
        let use = ToolUse(orderID: "a", persona: .senapati, delegationID: "t1", backend: .claude, model: "opus", at: given)
        let a = OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a", key: "ALM-7")], toolUses: [use])
        let b = OrderRecord(
            order: order("b", "Read the notes"), delegations: [task("t2", of: "b", by: .acharya, key: "ALM-9", summary: "Read them")])
        try await page.say(snapshot([a, b]))
        try await page.run("ui.isHeld = true; setStillness(); ui.showsOrders = true; draw()")

        // The Orders panel has a way to the page; the page asks for each order at work, to count what was done.
        try await page.press("#orders [data-key='openPage:watch']")
        #expect(try await page.string("ui.page") == "watch")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        try await page.waitForCommand(.loadOrder(orderID: "b"))
        #expect(try await page.text("#page-body .watch .label") == "2 members at work")
        #expect(try await page.texts("#page-body .watch-entry .watch-lines") == ["Fetching what it has done…", "Fetching what it has done…"])

        var loadedA = a
        loadedA.activity = [
            step("1", "a", "t1", .tool, "Bash: swift build", at: 1),
            step("2", "a", "t1", .tool, "Edit: Sources/flag.swift", at: 2),
            step("3", "a", "t1", .tool, "Edit: Sources/main.swift", at: 3),
            step("4", "a", "t1", .said, "Building it now.", at: 4),
        ]
        var loadedB = b
        loadedB.activity = [step("5", "b", "t2", .tool, "Read: notes.md", by: .acharya, at: 5)]
        try await page.say(.orderLoaded(loadedA), .orderLoaded(loadedB))

        let entry = "#page-body .watch-entry[data-watch='a|t1']"
        #expect(try await page.texts("\(entry) header > :is(b, .key, .clip, .mono:last-child)") == ["SENAPATI", "ALM-7", "Build it", "working"])
        #expect(try await page.text("\(entry) .used").hasPrefix("Used so far: Claude Code (opus) · 3 steps · 2 edits to 2 files · "))
        #expect(try await page.texts("\(entry) .watch-lines li") == [
            "Bash: swift build", "Edit: Sources/flag.swift", "Edit: Sources/main.swift", "Building it now.",
        ])
        #expect(try await page.text("#page-body .watch-entry[data-watch='b|t2'] .used").contains("1 step · no edits"))

        // As the work goes on, the page follows it: the new step is counted and shown, and the words being written.
        try await page.say(
            .activity(step("6", "a", "t1", .tool, "Edit: Sources/help.swift", at: 6)),
            .replyWriting(ReplyDraft(orderID: "b", persona: .acharya, delegationID: "t2", text: "The notes say the year")))
        #expect(try await page.text("\(entry) .used").contains("4 steps · 3 edits to 3 files"))
        #expect(try await page.texts("\(entry) .watch-lines li").last == "Edit: Sources/help.swift")
        #expect(try await page.text("#page-body .watch-entry[data-watch='b|t2'] .watch-lines .is-writing") == "The notes say the year")
        // Each line has its exact time.
        #expect(try await page.string("$(`\(entry) .watch-lines li:last-child time`).dataset.tip") == (try await page.exact(6)))

        // A member that hands its work back leaves the page.
        var done = task("t1", of: "a", .completed, key: "ALM-7")
        done.result = "Added."
        try await page.say(.delegationChanged(done))
        #expect(try await page.text("#page-body .watch .label") == "1 member at work")
        #expect(try await !page.bool("$(`\(entry)`)"))

        // Its way to the work opens the task's own record on its card.
        try await page.press("#page-body .watch-entry[data-watch='b|t2'] [data-action=openWork]")
        #expect(try await page.string("ui.page") == "null")
        #expect(try await page.string("ui.cardTask") == "t2")
    }

    @Test func aFigureAndItsTasksRowLightEachOther() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Add a flag"),
            delegations: [task("t1", of: "a", key: "ALM-7"), task("t2", of: "a", by: .acharya, key: "ALM-8", summary: "Read it")])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ui.showsOrders = true; draw()")
        #expect(try await page.lit() == " / ")

        // Pointing at a figure lights its task's row, and the figure itself.
        try await page.point(at: "#bodies [data-body=t1]")
        #expect(try await page.lit() == "t1 / a|t1")
        #expect(try await page.look("pointed") == "t1")
        try await page.run("document.querySelector('#bodies [data-body=t1]').dispatchEvent(new PointerEvent('pointerout', {bubbles: true}))")
        #expect(try await page.lit() == " / ")
        #expect(try await page.look("pointed") == "null")

        // Pointing at a row lights its figure.
        try await page.point(at: "#orders .task-chip[data-value='a|t2']")
        #expect(try await page.lit() == "t2 / a|t2")
        #expect(try await page.look("pointed") == "t2")
        // Drawn again as the court moves, both stay lit.
        try await page.run("$('#orders').drawnHTML = null; $('#bodies').drawnHTML = null; draw()")
        #expect(try await page.lit() == "t2 / a|t2")
        try await page.point(at: "#orders .task-chip[data-value='a|t2']", leaving: true)
        #expect(try await page.lit() == " / ")

        // The keyboard's focus does both.
        try await page.run("$(\"#orders .task-chip[data-value='a|t1']\").focus()")
        #expect(try await page.lit() == "t1 / a|t1")
        try await page.run("$('#bodies [data-body=t2]').focus()")
        #expect(try await page.lit() == "t2 / a|t2")
        #expect(try await page.look("pointed") == "t2")
        try await page.run("document.activeElement.blur()")
        #expect(try await page.lit() == " / ")
    }

    @Test func aFigureWhoseRowIsPointedAtGlowsOnTheCourt() async throws {
        let page = try await OpenPage()
        try await page.takeTheClock()
        let record = OrderRecord(
            order: order("a", "Add a flag"),
            delegations: [task("t1", of: "a", key: "ALM-7"), task("t2", of: "a", by: .acharya, key: "ALM-8", summary: "Read it")])
        try await page.say(snapshot([record]))
        // Held still, each change is drawn once, at once.
        try await page.run("ui.isHeld = true; setStillness(); ui.showsOrders = true; draw()")
        /// How bright the court is just beside a figure, where its glow is and its lines are not.
        func glow(beside id: String) async throws -> Double {
            try await page.number(
                """
                (() => {
                  const b = Scene.find('\(id)');
                  const sky = $('#sky');
                  const k = sky.width / sky.clientWidth;
                  const [r, g, bl, a] = sky.getContext('2d').getImageData(Math.round((b.x + 27) * k), Math.round(b.y * k), 1, 1).data;
                  return r + g + bl + a;
                })()
                """)
        }
        let before = try await glow(beside: "t1")
        try await page.point(at: "#orders .task-chip[data-value='a|t2']")
        #expect(try await glow(beside: "t1") == before)
        try await page.point(at: "#orders .task-chip[data-value='a|t1']")
        #expect(try await glow(beside: "t1") > before + 20)
        try await page.point(at: "#orders .task-chip[data-value='a|t1']", leaving: true)
        #expect(try await glow(beside: "t1") == before)
    }
}

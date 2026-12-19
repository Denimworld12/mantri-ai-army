import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A task's record with its Info and Activity tabs, the key each task is
/// known by, the summary a row in the Orders panel shows on hover and on the
/// keyboard's focus, and what the King can do with a task (record.js), in the
/// shipped page fed with real court events.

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
        result: status == .failed ? "The tests would not run." : nil, branch: "mantri/task-\(id)", startedAt: given,
        endedAt: status == .running ? nil : given.addingTimeInterval(95), key: key)
}

private func snapshot(_ orders: [OrderRecord], questions: [CourtQuestion] = []) -> CourtEvent {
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

private extension OpenPage {
    /// The tabs of the record on show: each title, with a star on the one shown.
    func tabs() async throws -> String {
        try await string(
            "[...document.querySelectorAll('.task-tabs [role=tab]')].map((t) => t.textContent + (t.ariaSelected === 'true' ? '*' : '')).join()")
    }
    /// The Info tab's facts, as "Name: words" lines.
    func facts() async throws -> [String: String] {
        let joined = try await string(
            """
            [...document.querySelectorAll('.facts dt')].map((dt) =>
              dt.textContent + '=' + dt.nextElementSibling.textContent.replace(/\\s+/g, ' ').trim()).join('\\n')
            """)
        return Dictionary(
            uniqueKeysWithValues: joined.split(separator: "\n").map { line in
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                return (parts[0], parts.count > 1 ? parts[1] : "")
            })
    }
    /// Rests the pointer on a part of the window, as a mouse would.
    func rest(on selector: String) async throws {
        try await run("document.querySelector(`\(selector)`).dispatchEvent(new PointerEvent('pointerover', {bubbles: true}))")
    }
    var summaryIsShown: Bool { get async throws { try await bool("$('#row-facts') && !$('#row-facts').hidden") } }
    /// The summary's facts, as "Name: words", and its tasks, one to a part.
    func summary() async throws -> String {
        try await string(
            """
            [...document.querySelectorAll('#row-facts dt')].map((dt) =>
              dt.textContent + ': ' + dt.nextElementSibling.textContent.replace(/\\s+/g, ' ').trim()).concat(
              [...document.querySelectorAll('#row-facts .fact-tasks li')].map((li) =>
                [...li.children].map((c) => c.textContent.trim()).filter(Boolean).join(' '))).join(' | ')
            """)
    }
}

extension WebCourtTests {
    @Test func aTasksRecordHasAnInfoTabAndAnActivityTab() async throws {
        let page = try await OpenPage()
        let use = ToolUse(orderID: "a", persona: .senapati, delegationID: "t1", backend: .claude, model: "opus", at: given)
        let record = OrderRecord(
            order: order("a", "Add a flag"), delegations: [task("t1", of: "a", key: "ALM-7")], toolUses: [use])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        var loaded = record
        loaded.activity = [Activity(id: "1", orderID: "a", persona: .senapati, delegationID: "t1", kind: .tool, text: "Bash: swift test", at: given)]
        try await page.say(.orderLoaded(loaded))
        try await page.press("#card-tasks details[data-opens=t1] [data-action=openTask]")

        // The record opens on its work; its head names the task by its key.
        #expect(try await page.text(".session-top .key") == "ALM-7")
        #expect(try await page.tabs() == "Info,Activity*,Timeline,History,Cards,Files,Session,Processes")
        #expect(try await page.string("$('[role=tablist]').ariaLabel") == "The record of ALM-7")
        #expect(try await page.string("$('#task-panel').getAttribute('aria-labelledby')") == "task-tab-activity")
        #expect(try await page.text("#task-panel .work-step") == "Bash: swift test └ running…")
        #expect(try await page.bool("!$('#task-panel .facts')"))

        // Info: the facts of the task, one to a line.
        try await page.press("#task-tab-info")
        #expect(try await page.tabs() == "Info*,Activity,Timeline,History,Cards,Files,Session,Processes")
        #expect(try await page.string("$('#task-panel').getAttribute('aria-labelledby')") == "task-tab-info")
        let facts = try await page.facts()
        #expect(facts["Key"] == "ALM-7")
        #expect(facts["Task"] == "Build it")
        #expect(facts["Member"] == "SENAPATI · General")
        #expect(facts["Status"] == "Working")
        #expect(facts["Order"] == "Add a flag")
        #expect(facts["Tool"] == "Claude Code (opus)")
        #expect(facts["Given"] == (try await page.string("exactTime(new Date(\(given.timeIntervalSince1970 * 1000)))")))
        #expect(facts["Branch"] == "mantri/task-t1")
        #expect(facts["Id"] == "t1")
        #expect(facts["For"]?.isEmpty == false)
        #expect(facts["Ended"] == nil)
        #expect(try await page.bool("!$('#task-panel .work-steps')"))
        // The brief folds open under the facts.
        #expect(try await page.text("#task-panel details .brief") == "Build the flag, and test it.")
        // Its order is a way back to it.
        try await page.press("#task-panel .facts [data-action=closeTask]")
        #expect(try await page.string("ui.cardTask") == "null")

        // The tab chosen stays chosen for the next record; the arrow keys move between tabs.
        try await page.press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        #expect(try await page.tabs() == "Info*,Activity,Timeline,History,Cards,Files,Session,Processes")
        try await page.run("$('#task-tab-info').focus()")
        try await page.press(key: "ArrowRight")
        #expect(try await page.tabs() == "Info,Activity*,Timeline,History,Cards,Files,Session,Processes")
        #expect(try await page.string("document.activeElement.id") == "task-tab-activity")
        try await page.press(key: "Home")
        #expect(try await page.tabs() == "Info*,Activity,Timeline,History,Cards,Files,Session,Processes")
        #expect(try await page.string("[...document.querySelectorAll('[role=tab]')].map((t) => t.tabIndex).join()") == "0,-1,-1,-1,-1,-1,-1,-1")
    }

    @Test func aTaskIsKnownByItsKeyWhereverItIsShown() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Add a flag"),
            delegations: [task("t1", of: "a", key: "ALM-7"), task("feedc0ffee", of: "a", by: .acharya, summary: "Read it")])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ui.showsOrders = true; draw()")

        // Under its order in the Orders panel, in the figure's details, and in its fold on the card.
        #expect(try await page.text("#orders .task-chip[data-value='a|t1'] .key") == "ALM-7")
        #expect(try await page.string("$(\"#orders .task-chip[data-value='a|t1']\").ariaLabel").contains("ALM-7, Build it"))
        try await page.run("ACTIONS.showDetails('t1'); draw()")
        #expect(try await page.text("#details-title .mono") == "ALM-7")
        try await page.run("ui.member = null; ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-tasks details[data-opens=t1] summary .key") == "ALM-7")
        #expect(try await page.text("#card-tasks details[data-opens=t1] .path") == "Task ALM-7 (t1), on branch mantri/task-t1")
        // A task the court has not named goes by the start of its id.
        #expect(try await page.text("#card-tasks details[data-opens=feedc0ffee] summary .key") == "feedc0ff")
    }

    @Test func aRowInTheOrdersPanelShowsASummaryOnHoverAndOnFocus() async throws {
        let page = try await OpenPage()
        let use = ToolUse(orderID: "a", persona: .senapati, delegationID: "t1", backend: .claude, model: "opus", at: given)
        let asked = CourtQuestion(
            id: "q1", orderID: "a", delegationID: "t2", persona: .acharya, kind: .choice, title: "Which file?",
            items: [QuestionItem(prompt: "Which file?", options: [QuestionOption(label: "A"), QuestionOption(label: "B")])],
            status: .open, askedAt: given)
        let record = OrderRecord(
            order: order("a", "Add a flag"),
            delegations: [task("t1", of: "a", key: "ALM-7"), task("t2", of: "a", by: .acharya, key: "ALM-8", summary: "Read it")],
            toolUses: [use], questions: [asked])
        // Ended just now, so the panel lists it.
        let readme = Order(id: "b", text: "Write the README", workspacePath: "/work/almanac", status: .reported, createdAt: Date(), endedAt: Date())
        try await page.say(snapshot([record, OrderRecord(order: readme)]))
        try await page.run("ui.isHeld = true; setStillness(); ui.showsOrders = true; draw()")

        // Rest the pointer on an order's row: its summary comes, beside the panel.
        try await page.rest(on: "#orders .row[data-value=a]")
        try await waitUntil("the summary") { try await page.summaryIsShown }
        #expect(try await page.text("#row-facts h3") .hasPrefix("Under way"))
        #expect(try await page.text("#row-facts dl dd") == "Add a flag")
        let since = try await page.string("at(new Date(\(given.timeIntervalSince1970 * 1000)))")
        let exact = try await page.string("exactTime(new Date(\(given.timeIntervalSince1970 * 1000)))")
        let orderSummary = try await page.summary()
        #expect(
            orderSummary
                == "Order: Add a flag | Waiting: ACHARYA waits on your answer to its question · since \(since) | Given: \(exact) | "
                + "ALM-7 SENAPATI Build it working · Claude Code (opus) | ALM-8 ACHARYA Read it awaits your word · Claude Code")
        #expect(try await page.text("#row-facts .label") == "2 tasks")
        #expect(try await page.bool("$('#row-facts').getBoundingClientRect().right <= $('#orders').getBoundingClientRect().left"))
        // Its words are the row's description, so a screen reader hears them; the box is not read twice.
        #expect(try await page.string("$('#orders .row[data-value=a]').getAttribute('aria-describedby')") == "row-facts")
        #expect(try await page.string("$('#row-facts').getAttribute('aria-hidden')") == "true")
        // The row no longer has a tip of its own over the summary.
        #expect(try await page.bool("!$('#orders .row[data-value=a]').dataset.tip"))

        // A task's chip shows that task's facts.
        try await page.rest(on: "#orders .task-chip[data-value='a|t1']")
        try await waitUntil("the task's summary") { try await page.text("#row-facts h3 .mono") == "ALM-7" }
        #expect(try await page.summary() == "Task: Build it | Member: SENAPATI | Now: Build it | Tool: Claude Code (opus) | Branch: mantri/task-t1")

        // The pointer leaves: the summary goes.
        try await page.rest(on: "#bar")
        try await waitUntil("the summary to go") { try await !page.summaryIsShown }

        // The keyboard's focus brings it at once, and Escape puts it away before anything else.
        try await page.run("usesKeys = true; withKey('openCard:b', $('#orders')).focus()")
        #expect(try await page.summaryIsShown)
        #expect(try await page.text("#row-facts dl dd") == "Write the README")
        #expect(try await page.summary().contains("Ended: "))
        try await page.run("ui.card = 'a'; draw(); withKey('openCard:b', $('#orders')).focus()")
        try await page.press(key: "Escape")
        #expect(try await !page.summaryIsShown)
        #expect(try await page.string("ui.card") == "a")
    }

    @Test func aTaskAtWorkCanBeClosedAsDoneAndOneThatEndedTriedAgain() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(
            order: order("a", "Add a flag"),
            delegations: [task("t1", of: "a", key: "ALM-7"), task("t2", of: "a", by: .acharya, .failed, key: "ALM-8", summary: "Read it")])
        let ended = OrderRecord(order: order("b", "Tidy the tests", .stopped), delegations: [task("t3", of: "b", .stopped, key: "ALM-9", summary: "Tidy")])
        try await page.say(snapshot([ended, running]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); ACTIONS.openTask('a|t1'); draw()")

        // A task at work: close it as done, or stop it.
        #expect(try await page.string("[...document.querySelectorAll('.task-actions button')].map((b) => b.textContent).join()") == "Finish it now…,Stop task")
        try await page.press(".task-actions [data-action=askToCloseTask]")
        #expect(try await page.text("#dialog-title") == "Finish ALM-7 now?")
        #expect(try await page.text("#dialog-text").contains("brought into your folder as it stands"))
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.closeTaskAsDone(delegationID: "t1"))
        #expect(try await page.bool("$('#scrim').hidden"))

        // A task that failed while its order is at work is tried again by the court.
        try await page.run("ACTIONS.openTask('a|t2'); draw()")
        #expect(try await page.string("[...document.querySelectorAll('.task-actions button')].map((b) => b.textContent).join()") == "Try again")
        try await page.press(".task-actions [data-action=retryTask]")
        try await page.waitForCommand(.retryTask(delegationID: "t2"))
        // The card's own fold for the task offers the same.
        try await page.run("ACTIONS.closeTask(); draw()")
        #expect(try await page.bool("$('#card-tasks details[data-opens=t2] [data-action=retryTask]')"))
        #expect(try await page.bool("$('#card-tasks details[data-opens=t1] [data-action=askToCloseTask]')"))

        // One whose order has ended is given out again by MANTRI, as a follow-up to the order.
        try await page.run("ACTIONS.openCard('b'); ACTIONS.openTask('b|t3'); draw()")
        #expect(try await page.string("[...document.querySelectorAll('.task-actions button')].map((b) => b.textContent).join()") == "Start again")
        try await page.press(".task-actions [data-action=askAgain]")
        try await page.waitForCommand(
            .followUp(orderID: "b", text: "Give SENAPATI's task ALM-9 out again: “Tidy”. It was stopped before it finished."))
        // A finished task has nothing to do.
        let done = OrderRecord(order: order("c", "Read up", .reported), delegations: [task("t4", of: "c", .completed, key: "ALM-10")])
        try await page.say(snapshot([ended, running, done]))
        try await page.run("ACTIONS.openCard('c'); ACTIONS.openTask('c|t4'); draw()")
        #expect(try await page.bool("!$('.task-actions')"))
    }
}

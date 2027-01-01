import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// Reading an order's card (reading.js), in the shipped page fed with real
/// court events: the card revised in place after a follow-up, Find in this
/// card, the head with its tasks' keys and its model, the past cards, and a copy
/// button on every block of code.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func order(
    _ id: String, _ text: String, _ status: OrderStatus = .reported, in folder: String = "/work/almanac", after seconds: Double = 0,
    followUpOf: String? = nil
) -> Order {
    Order(
        id: id, text: text, workspacePath: folder, status: status, createdAt: start.addingTimeInterval(seconds),
        endedAt: status == .running ? nil : start.addingTimeInterval(seconds + 30), followUpOf: followUpOf)
}

private func report(_ orderID: String, _ text: String, after seconds: Double = 30) -> Report {
    Report(id: "r-\(orderID)", orderID: orderID, text: text, createdAt: start.addingTimeInterval(seconds))
}

private func task(
    _ id: String, of orderID: String, _ status: DelegationStatus = .completed, result: String? = nil, key: String? = nil
) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: .senapati, summary: "Test it", brief: "Do it.", status: status, result: result,
        branch: "mantri/task-\(id)", startedAt: start, key: key)
}

private func snapshot(_ orders: [OrderRecord]) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), stalls: []))
}

/// Which database to use: SQLite (recommended, the default) or Postgres.
private func question(_ id: String, of orderID: String, task: String, _ status: QuestionStatus, chose option: Int? = nil) -> CourtQuestion {
    CourtQuestion(
        id: id, orderID: orderID, delegationID: task, persona: .acharya, kind: .choice, title: "Which database?",
        items: [
            QuestionItem(
                prompt: "Where should the records live?",
                options: [
                    QuestionOption(label: "SQLite", detail: "One file", isRecommended: true, isDefault: true),
                    QuestionOption(label: "Postgres", detail: "A server"),
                ])
        ],
        status: status,
        answer: option.map { QuestionAnswer(choices: [QuestionChoice(option: $0)], answeredAt: start.addingTimeInterval(20)) },
        askedAt: start.addingTimeInterval(10))
}

extension OpenPage {
    /// A key pressed as the page sees it.
    func press(code: String, key: String, command: Bool = false, shift: Bool = false) async throws {
        try await run(
            "(document.activeElement || document).dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', code: '\(code)', metaKey: \(command), shiftKey: \(shift), bubbles: true, cancelable: true})); draw()"
        )
    }
    /// Types into the find field as the King would.
    func find(_ words: String) async throws {
        try await run("const box = $('#card-find-text'); box.value = '\(words)'; box.dispatchEvent(new Event('input', {bubbles: true}))")
    }
    func findCount() async throws -> String { try await text("#card-find-count") }
}

@Suite(.serialized) @MainActor struct CardReadingTests {
    // MARK: C8, a card revised in place

    @Test func aFollowUpRevisesTheCardInPlaceAndMarksWhatIsNew() async throws {
        let page = try await OpenPage()
        let first = "The flag is added.\n\n- It is read at start.\n- It is documented."
        try await page.say(snapshot([OrderRecord(order: order("a", "Add a flag"), report: report("a", first))]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        // One version: the report as it came, nothing marked.
        let parts = "[...document.querySelectorAll('#card-body .prose p')].map((p) => p.textContent).join(' | ')"
        #expect(try await page.string(parts) == "The flag is added. | It is read at start. | It is documented.")
        #expect(try await !page.bool("$('#card-body .revised')"))

        // The follow-up is at work: the card says it will be revised.
        let followUp = order("b", "Test it too.", .running, after: 60, followUpOf: "a")
        try await page.say(.orderChanged(followUp))
        #expect(try await page.text("#card-body .fact").contains("This card is revised when it reports."))

        // Its report revises the card: the newest version, with what is new marked.
        let second = "The flag is added.\n\n- It is read at start.\n- It is tested.\n- It is documented.\n\nRun `swift test` to see."
        var ended = followUp
        ended.status = .reported
        try await page.say(.reportArrived(report("b", second, after: 90)), .orderChanged(ended))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text("#card-body .revised .mono").hasSuffix(" · 2 parts new"))
        #expect(try await page.text("#card-body .revised [data-action=nextChange]") == "Show what changed")
        #expect(try await page.text("#card-body .revised .kind") == "Revised")
        #expect(try await page.text("#card-body .revised-why") == "After your follow-up: “Test it too.”")
        #expect(
            try await page.string("[...document.querySelectorAll('#card-body .part-new')].map((p) => p.textContent).join(' | ')")
                == "It is tested. | Run swift test to see.")
        #expect(try await page.string("$('#toast').textContent") == "MANTRI revised the card: 2 parts new")
        // The New tag and the bar are drawn beside each new part, not in its words.
        #expect(try await page.string("getComputedStyle($('#card-body .part-new'), '::after').content") == "\"New\"")

        // Show what changed brings each new part into view in turn, and round again.
        try await page.press("#card-body [data-action=nextChange]")
        #expect(try await page.bool("document.activeElement === document.querySelectorAll('#card-body .part-new')[0]"))
        try await page.press("#card-body [data-action=nextChange]")
        #expect(try await page.bool("document.activeElement === document.querySelectorAll('#card-body .part-new')[1]"))
        try await page.press("#card-body [data-action=nextChange]")
        #expect(try await page.bool("document.activeElement === document.querySelectorAll('#card-body .part-new')[0]"))

        // Copy report copies the version on show, the newest.
        try await page.press("#card-foot [data-action=copyReport]")
        try await waitUntil("the report to be copied") { page.copied.last == second }
    }

    // MARK: C10, find in a card

    @Test func findInACardCountsStepsAndOpensWhatIsFolded() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Add a flag"), delegations: [task("t1", of: "a", result: "The flag is tested.")],
            report: report("a", "The **flag** is set. The flag is read."))
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await !page.bool("$('#card-tasks details[data-opens=t1]').open"))

        // ⌘F opens the field, with the focus in it.
        try await page.press(code: "KeyF", key: "f", command: true)
        try await waitUntil("the find field to take the focus") { try await page.string("document.activeElement.id") == "card-find-text" }
        try await page.find("FLAG")
        #expect(try await page.findCount() == "1 of 3")
        #expect(try await page.number("CSS.highlights.get('card-find').size") == 3)
        #expect(try await page.number("CSS.highlights.get('card-find-now').size") == 1)

        // Return goes on; the third is in a task's folded details, which open to show it.
        try await page.press(key: "Enter")
        #expect(try await page.findCount() == "2 of 3")
        try await page.press(key: "Enter")
        #expect(try await page.findCount() == "3 of 3")
        #expect(try await page.bool("$('#card-tasks details[data-opens=t1]').open"))
        try await waitUntil("the fold to be remembered open") { try await page.bool("ui.opened.t1") }
        // Shift-Return goes back, ⌘G on and round.
        try await page.run("$('#card-find-text').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', shiftKey: true, bubbles: true, cancelable: true}))")
        #expect(try await page.findCount() == "2 of 3")
        try await page.press(code: "KeyG", key: "g", command: true)
        try await page.press(code: "KeyG", key: "g", command: true)
        #expect(try await page.findCount() == "1 of 3")
        // The marks stay with the card when it is drawn again.
        try await page.run("draw()")
        #expect(try await page.number("CSS.highlights.get('card-find').size") == 3)

        try await page.find("nothing like it")
        #expect(try await page.findCount() == "No match")
        #expect(try await page.number("CSS.highlights.get('card-find').size") == 0)

        // Escape closes the field first, and the card after it.
        try await page.press(key: "Escape")
        #expect(try await page.bool("ui.cardFind === null && !$('#card-find-text')"))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.bool("!CSS.highlights.has('card-find')"))
        try await page.run("$('#card-scroll').focus()")
        try await page.press(key: "Escape")
        #expect(try await page.string("ui.card") == "null")

        // The head's find button opens it too.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-head [data-action=openFind]")
        #expect(try await page.bool("$('#card-find-text')"))
        // In the chronicle, find looks in what the chronicle shows, not in the card it stands in for.
        try await page.run("ACTIONS.showView('chronicle'); draw()")
        try await page.find("flag")
        #expect(try await page.bool("ui.cardFind.count > 0 && ui.cardFind.count === findRanges($('#card-chronicle'), 'flag').length"))
    }

    // MARK: C11, the card's head

    @Test func theHeadShowsItsTasksKeysItsModelAndItsButtons() async throws {
        let page = try await OpenPage()
        let use = ToolUse(orderID: "a", persona: .mantri, backend: .claude, model: "claude-opus-5-5", at: start)
        let records = [
            OrderRecord(order: order("x", "An earlier order", after: -100), report: report("x", "Done.")),
            OrderRecord(
                order: order("y", "Elsewhere", in: "/work/other", after: -50),
                delegations: [task("t2", of: "y", key: "OTH-1"), task("t3", of: "y", key: "OTH-2")], report: report("y", "Done.")),
            OrderRecord(
                order: order("a", "Add a flag", .running), delegations: [task("t1", of: "a", .running, key: "ALM-2")], toolUses: [use],
                questions: [question("q1", of: "a", task: "t1", .open)]),
        ]
        try await page.say(snapshot(records))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")

        // The key is its task's, as the court named it.
        #expect(try await page.text("#card-head .key-chip") == "ALM-2")
        #expect(try await page.string("$('#card-head .key-chip').dataset.tip") == "ALM-2: Add a flag\nUnder way · 1 task")
        // Several tasks: the first key, and how many more; all of them on hover and on focus.
        try await page.run("ACTIONS.openCard('y'); draw()")
        #expect(try await page.text("#card-head .key-chip") == "OTH-1 +1")
        #expect(try await page.string("$('#card-head .key-chip').dataset.tip").hasPrefix("OTH-1, OTH-2: Elsewhere\n"))
        // An order that gave out no work has no task, and so no key.
        try await page.run("ACTIONS.openCard('x'); draw()")
        #expect(try await !page.bool("$('#card-head .key-chip')"))
        try await page.run("ACTIONS.openCard('a'); draw()")

        // The model MANTRI ran on, and in full on hover and on focus.
        #expect(try await page.text("#card-head .model-chip") == "claude-opus-5-5")
        #expect(try await page.string("$('#card-head .model-chip').dataset.tip") == "MANTRI ran on Claude Code (claude-opus-5-5)")
        // An order with no tool recorded shows none.
        try await page.run("ACTIONS.openCard('x'); draw()")
        #expect(try await !page.bool("$('#card-head .model-chip')"))
        try await page.run("ACTIONS.openCard('a'); draw()")

        // Find, put to sleep, set aside for later, grow and close, in that order.
        let buttons = "[...document.querySelectorAll('#card-head .card-top button')].map((b) => b.dataset.action).join()"
        #expect(try await page.string(buttons) == "openFind,askToSleep,putAside,resizeCard,closeCard")
        try await page.press("#card-head [data-action=resizeCard]")
        #expect(try await page.bool("$('#card-room').classList.contains('full')"))
        // Setting it aside takes the card out of the stack until it changes.
        try await page.press("#card-head [data-action=putAside]")
        #expect(try await page.string("ui.aside['task:t1']") == "q1")
        #expect(try await page.string("ui.card") == "null")
    }

    // MARK: C14, past cards

    @Test func pastCardsAreReadAgainReadOnlyWithTheChoiceShown() async throws {
        let page = try await OpenPage()
        let records = [
            OrderRecord(
                order: order("a", "Store the records"), delegations: [task("t1", of: "a")], report: report("a", "Stored in Postgres."),
                questions: [question("q1", of: "a", task: "t1", .answered, chose: 1)]),
            OrderRecord(order: order("b", "Add an index.", after: 60, followUpOf: "a"), report: report("b", "Stored in Postgres, indexed.", after: 90)),
        ]
        try await page.say(snapshot(records))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")

        // The list at the foot of the card: the answered question, then the first version of the report.
        let rows = "[...document.querySelectorAll('#past-cards li')].map((l) => l.querySelector('.kind').textContent + ': ' + l.querySelector('b').textContent).join(' | ')"
        #expect(try await page.string(rows) == "Decision: Which database? | Report: Version 1 of 2")
        #expect(try await page.text("#past-cards li .clip") == "Picked “Postgres”")
        #expect(try await page.bool("$('#card-head [data-action=showPastCards]')"))

        // A past decision card: every option as it was, the King's choice marked, and nothing to press.
        try await page.press("#past-cards [data-value='ask:q1']")
        #expect(try await page.bool("$('#card-body .decision.past')"))
        #expect(try await page.text("#card-body .tile.picked") == "Postgres Your choice A server")
        #expect(try await page.number("document.querySelectorAll('#card-body .decision.past .tile').length") == 2)
        #expect(try await page.number("document.querySelectorAll('#card-body .decision.past button').length") == 0)
        #expect(try await page.text("#card-body .your-answer").hasPrefix("Your answer Picked “Postgres”"))
        // It is read, never answered: ⌘1 to ⌘4 answer nothing while it is shown.
        #expect(try await !page.bool("cardKey({ code: 'Digit1', key: '1', metaKey: true })"))
        // The court's work and the list step aside while it is read.
        #expect(try await page.string("$('#card-tasks').innerHTML + $('#card-past').innerHTML") == "")
        // Escape goes back to the card as it is now, and leaves it open.
        try await page.run("$('#card-scroll').focus()")
        try await page.press(key: "Escape")
        #expect(try await page.string("ui.pastCard") == "null")
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text("#card-body .prose") == "Stored in Postgres, indexed.")

        // An earlier version of the report, read again; Copy report copies it as it was.
        try await page.press("#past-cards [data-value='report:a']")
        #expect(try await page.text("#card-body .prose") == "Stored in Postgres.")
        #expect(try await page.text("#card-body .revised") == "Report Version 1 of 2 · \(try await page.string("clock(new Date(\((start.timeIntervalSince1970 + 30) * 1000)))"))")
        try await page.press("#card-foot [data-action=copyReport]")
        try await waitUntil("the first version to be copied") { page.copied.last == "Stored in Postgres." }
        try await page.press("#card-body [data-action=closePastCard]")
        #expect(try await page.string("ui.pastCard") == "null")

        // The thread's row for the question opens its past card too.
        try await page.press("#thread-rows [data-action=openPastCard]")
        #expect(try await page.string("ui.pastCard") == "ask:q1")
        // From the chronicle, the past card is read on the card, which takes the chronicle's place.
        try await page.run("ui.pastCard = null; ACTIONS.showView('chronicle'); draw()")
        #expect(try await page.bool("readsChronicle()"))
        try await page.run("ACTIONS.openPastCard('ask:q1'); draw()")
        #expect(try await !page.bool("readsChronicle()"))
        #expect(try await page.bool("$('#card-body .decision.past')"))
        // Past cards in the head brings the list into view, with the focus on its first.
        try await page.press("#card-head [data-action=showPastCards]")
        #expect(try await page.string("ui.pastCard") == "null")
        #expect(try await page.string("document.activeElement.dataset.key") == "openPastCard:ask:q1")
    }

    // MARK: C22, copy buttons on code

    @Test func everyBlockOfCodeHasACopyButton() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Build it"), delegations: [task("t1", of: "a", result: "Ran:\n\n```\nswift test --jobs 2\n```")],
            report: report("a", "Build it with:\n\n```sh\nswift build\nswift run MantriApp\n```\n\nThen `open` it."))
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); ui.opened.t1 = true; draw()")

        #expect(try await page.number("document.querySelectorAll('#card-body .code-block .code-copy').length") == 1)
        #expect(try await page.number("document.querySelectorAll('#card-tasks .code-block .code-copy').length") == 1)
        // Inline code is not a block, and gets none.
        #expect(try await page.number("document.querySelectorAll('#card-body .code-copy').length") == 1)
        #expect(try await page.string("$('#card-body .code-copy').getAttribute('aria-label')") == "Copy this code")

        // The button says so at once, and goes back to "Copy" 1.2 s later on the page's own clock. On a loaded
        // machine the copy can take longer than that to come round to the app, so the label is read as it is pressed.
        #expect(try await page.string("(() => { const button = $('#card-body .code-copy'); button.click(); return button.textContent })()") == "Copied")
        try await waitUntil("the code to be copied") { page.copied.last == "swift build\nswift run MantriApp" }
        try await page.press("#card-tasks .code-copy")
        try await waitUntil("the task's code to be copied") { page.copied.last == "swift test --jobs 2" }

        // The markdown itself is drawn as before; the button is added beside it.
        #expect(try await page.string("markdown('```\\na\\n```')") == "<pre><code>a</code></pre>")
    }
}

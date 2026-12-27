import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// Find past work (⇧⌘F), in the window's page as it runs in the app: the
/// shipped files in a web view, fed with real court events.

private actor RecordingCourt: CourtClient {
    private(set) var commands: [CourtCommand] = []
    private var listeners: [AsyncStream<CourtEvent>.Continuation] = []

    func send(_ command: CourtCommand) async { commands.append(command) }

    func events() async -> AsyncStream<CourtEvent> {
        let (stream, continuation) = AsyncStream<CourtEvent>.makeStream()
        listeners.append(continuation)
        return stream
    }

    func say(_ event: CourtEvent) {
        for listener in listeners { listener.yield(event) }
    }
}

private struct TooLate: Error, CustomStringConvertible {
    var description: String
}

@MainActor
private func waitFor(_ what: String, _ isSo: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while try await !isSo() {
        guard ContinuousClock.now < deadline else { throw TooLate(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private final class FinderPage {
    let court = RecordingCourt()
    let web: WebCourt

    init() async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitFor("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    /// Gives the page events and waits until it has taken them all.
    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitFor("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); draw()")
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func number(_ expression: String) async throws -> Double { try await run("return Number(\(expression))") as? Double ?? .nan }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
    }
    func press(_ selector: String) async throws { try await run("document.querySelector(`\(selector)`).click()") }
    func press(key: String) async throws {
        try await run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', bubbles: true, cancelable: true}))")
    }

    /// Opens the finder as the menu bar's Find Past Work does, and waits for its field to have the focus.
    func openFinder() async throws {
        try await waitFor("Find Past Work in the menu") { self.web.canDo(.findPastWork) }
        web.perform(.findPastWork)
        try await waitFor("the finder's field") { try await self.focused() == "finder-text" }
    }

    /// Types into the finder's field, as a person does: the field changes and says so.
    func type(_ words: String) async throws {
        let json = String(decoding: try JSONEncoder().encode(words), as: UTF8.self)
        try await run("const field = $('#finder-text'); field.value = \(json); field.dispatchEvent(new Event('input', {bubbles: true}))")
    }

    /// What was found, in the order it is listed: `kind:id` for each.
    func finds() async throws -> [String] {
        let listed = try await string("[...document.querySelectorAll('#found [data-found]')].map((b) => b.dataset.key.slice(6)).join(' ')")
        return listed.split(separator: " ").map(String.init)
    }

    /// The element with the focus: its `data-key`, or its id.
    func focused() async throws -> String {
        try await string("document.activeElement.dataset.key || document.activeElement.id")
    }
}

// MARK: - Past work to find

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

/// An order given `minutes` after the start, so the newest is always plain.
private func order(_ id: String, _ text: String, _ status: OrderStatus, at minutes: Double, failure: String? = nil, folder: String = "/work/almanac")
    -> Order
{
    Order(id: id, text: text, workspacePath: folder, status: status, createdAt: start.addingTimeInterval(minutes * 60), failure: failure)
}

private func task(
    _ id: String, of orderID: String, by persona: PersonaID = .senapati, _ summary: String, _ status: DelegationStatus,
    brief: String = "Do it well.", result: String? = nil, at minutes: Double
) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: persona, summary: summary, brief: brief, status: status, result: result,
        branch: "mantri/task-\(id)", startedAt: start.addingTimeInterval(minutes * 60))
}

private func snapshot(_ orders: [OrderRecord], readiness: BackendReadiness = ready) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: readiness,
            backends: [
                BackendStatus(
                    id: .claude, displayName: "Claude Code", readiness: readiness,
                    abilities: BackendAbilities(
                        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
                        resumes: true, listsModels: false))
            ],
            workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), stalls: []))
}

/// Four orders, one of each ending, with a report and tasks: "tide" is in some of each.
private let pastWork: [OrderRecord] = [
    OrderRecord(
        order: order("a", "Mend the tide table", .reported, at: 0),
        delegations: [
            task("t1", of: "a", "Fix the tide rounding", .completed, result: "Rounded every tide to the minute.", at: 1)
        ],
        report: Report(
            id: "r1", orderID: "a", text: "## Done\n\nThe **tide** table is mended. See [the notes](https://example.com/notes).\n\n- Tide rounding\n- `tide.json`",
            createdAt: start.addingTimeInterval(5 * 60))),
    OrderRecord(
        order: order("b", "Draw the harbour chart", .stopped, at: 10, failure: "Stopped before it finished.", folder: "/work/harbour"),
        delegations: [task("t2", of: "b", by: .acharya, "Read the chart code", .stopped, at: 11)]),
    OrderRecord(
        order: order("c", "Count the moons", .failed, at: 20, failure: "The tool gave up on the tide data."),
        delegations: [task("t3", of: "c", "Count them again", .failed, at: 21)]),
    OrderRecord(
        order: order("d", "Sort the harbour log", .running, at: 30),
        delegations: [task("t4", of: "d", "Sort the log", .running, brief: "Keep the tide marks in order.", at: 31)]),
]

// MARK: - Tests

@Suite(.serialized) @MainActor struct FindPastWorkTests {
    @Test func itFindsOrdersReportsAndTasksWhateverBecameOfThem() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        try await page.openFinder()
        #expect(try await page.text("#finder-count") == "4 orders on record")
        #expect(try await page.text("#found").hasPrefix("Every order you gave"))

        // Failed, stopped, reported and running orders alike; newest first in each kind.
        try await page.type("tide")
        #expect(try await page.finds() == ["order:c", "order:a", "report:a", "task:t4", "task:t1"])
        #expect(try await page.text("#finder-count") == "5 found")
        #expect(try await page.string("[...document.querySelectorAll('#found h3')].map((h) => h.textContent).join(', ')") == "Orders 2, Reports 1, Tasks 2")
        // Capitals make no difference, and every place found is marked.
        try await page.type("TIDE")
        #expect(try await page.finds() == ["order:c", "order:a", "report:a", "task:t4", "task:t1"])
        #expect(try await page.string("[...new Set([...document.querySelectorAll('#found mark')].map((m) => m.textContent.toLowerCase()))].join()") == "tide")

        // A report reads as words: no markdown marks, and a link as its words.
        let report = try await page.text("#found [data-key='found:report:a']")
        #expect(report.contains("Done: The tide table is mended. See the notes. • Tide rounding • tide.json"))
        #expect(!report.contains("**") && !report.contains("https://"))
        // What a find says of itself: who, how it ended, when and in which folder, and its order.
        #expect(try await page.text("#found [data-key='found:task:t1']").contains("SENAPATI"))
        #expect(try await page.text("#found [data-key='found:task:t1']").contains("Finished"))
        #expect(try await page.text("#found [data-key='found:task:t1']").contains("almanac · Mend the tide table"))
        #expect(try await page.text("#found [data-key='found:order:c']").contains("Failed"))

        // Each word has to be found, in any order; a stopped order and its stopped task are found too.
        try await page.type("chart  harbour")
        #expect(try await page.finds() == ["order:b"])
        #expect(try await page.text("#found [data-key='found:order:b']").contains("Stopped"))
        #expect(try await page.text("#found [data-key='found:order:b']").contains("harbour"))
        try await page.type("chart code")
        #expect(try await page.finds() == ["task:t2"])
        #expect(try await page.text("#found [data-key='found:task:t2']").contains("ACHARYA"))

        try await page.type("narwhal")
        #expect(try await page.finds().isEmpty)
        #expect(try await page.text("#finder-count") == "Nothing found")
        #expect(try await page.text("#found") == "Nothing found for “narwhal”.")

        // What arrives while it is open is found as it arrives.
        try await page.say(.reportArrived(Report(id: "r2", orderID: "d", text: "A narwhal was in the log.", createdAt: start.addingTimeInterval(40 * 60))))
        #expect(try await page.finds() == ["report:d"])
        #expect(try await page.text("#finder-count") == "1 found")
    }

    @Test func theStyleOfQuoteMarksMakesNoDifference() async throws {
        let page = try await FinderPage()
        try await page.say(
            snapshot([
                OrderRecord(order: order("a", "Use the King’s seal", .reported, at: 0)),
                OrderRecord(order: order("b", "Say “hello” twice", .reported, at: 1)),
                OrderRecord(order: order("c", "Read the Queen's letter", .reported, at: 2)),
            ]))
        try await page.openFinder()
        try await page.type("king's")
        #expect(try await page.finds() == ["order:a"])
        #expect(try await page.text("#found mark") == "King’s")
        try await page.type("\"hello\"")
        #expect(try await page.finds() == ["order:b"])
        #expect(try await page.text("#found mark") == "“hello”")
        try await page.type("queen’s")
        #expect(try await page.finds() == ["order:c"])
        try await page.type("‘s")
        #expect(try await page.finds() == ["order:c", "order:a"])
    }

    @Test func escapeEmptiesTheFieldAndASecondEscapeCloses() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        try await page.run("ACTIONS.openCard('b'); draw()")

        // From the bar's button, which the focus goes back to.
        try await page.run("$('#bar-right [data-action=findPastWork]').focus()")
        try await page.press("#bar-right [data-action=findPastWork]")
        try await waitFor("the finder's field") { try await page.focused() == "finder-text" }
        #expect(try await page.bool("!$('#finder').hidden"))
        // What is behind it can be neither reached nor used.
        for part in ["#bar", "#court", "#card-room"] {
            #expect(try await page.bool("$('\(part)').inert"), "\(part)")
        }

        try await page.type("tide")
        try await page.press(key: "Escape")
        #expect(try await page.string("$('#finder-text').value") == "")
        #expect(try await page.bool("!$('#finder').hidden"))
        #expect(try await page.focused() == "finder-text")
        #expect(try await page.text("#finder-count") == "4 orders on record")

        // The card behind it is not closed by the finder's Escape.
        try await page.press(key: "Escape")
        #expect(try await page.bool("$('#finder').hidden"))
        #expect(try await page.string("ui.card") == "b")
        #expect(try await page.bool("!$('#card-room').inert"))
        #expect(try await page.focused() == "findPastWork:")

        // It opens again with what was last looked for, selected, so typing replaces it.
        try await page.openFinder()
        try await page.type("moons")
        try await page.press(key: "Escape")
        try await page.press(key: "Escape")
        try await page.openFinder()
        #expect(try await page.string("$('#finder-text').value") == "")
        try await page.type("moons")
        try await page.run("closeFinder(); draw()")
        try await page.openFinder()
        #expect(try await page.string("$('#finder-text').value") == "moons")
        #expect(try await page.number("$('#finder-text').selectionEnd - $('#finder-text').selectionStart") == 5)
    }

    @Test func aFindOpensItsOrdersCardWithTheTaskOpen() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        try await page.openFinder()
        try await page.type("minute")
        #expect(try await page.finds() == ["task:t1"])

        // The arrow keys go down the finds and back up to the field.
        try await page.type("tide")
        try await page.press(key: "ArrowDown")
        #expect(try await page.focused() == "found:order:c")
        try await page.press(key: "ArrowDown")
        try await page.press(key: "ArrowDown")
        #expect(try await page.focused() == "found:report:a")
        try await page.press(key: "ArrowUp")
        try await page.press(key: "ArrowUp")
        #expect(try await page.focused() == "found:order:c")
        try await page.press(key: "ArrowUp")
        #expect(try await page.focused() == "finder-text")

        try await page.press("#found [data-key='found:task:t1']")
        try await waitFor("the card") { try await page.bool("$('.card')") }
        #expect(try await page.bool("$('#finder').hidden"))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.bool("$('details[data-opens=t1]').open"))
        #expect(try await page.bool("!$('details[data-opens=t1]').closest('[inert]')"))
        #expect(try await page.bool("$('#card-room').contains(document.activeElement)"))

        // Return in the field opens the first find.
        try await page.openFinder()
        try await page.type("moons")
        try await page.press(key: "Enter")
        try await waitFor("the other card") { try await page.string("ui.card") == "c" }
        #expect(try await page.bool("$('#finder').hidden"))
        #expect(try await page.text("#card-title") == "Your order: Count the moons")
    }

    /// Find past work and Find a command sit side by side in the bar, so each has its own picture: the
    /// magnifier is Find a command's, and the finder's heading shows Find past work's own (#276).
    @Test func itsButtonIsToldApartFromFindACommandAtAGlance() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        let picture = { (action: String) in "$('#bar-right [data-action=\(action)] svg').innerHTML" }
        // Drawn from other shapes, not the same magnifier a little larger.
        let shapes = { (action: String) in
            "[...$('#bar-right [data-action=\(action)] svg').children].map((s) => s.tagName).join()"
        }
        #expect(try await page.bool("$('#bar-right [data-action=findPastWork]')"))
        #expect(try await page.string(shapes("findPastWork")) != (try await page.string(shapes("findCommand"))))
        try await page.openFinder()
        #expect(try await page.string("$('#finder header svg').innerHTML") == (try await page.string(picture("findPastWork"))))
    }

    @Test func theMenuOffersItWheneverTheCourtIsOnShow() async throws {
        let page = try await FinderPage()
        #expect(!page.web.canDo(.findPastWork))
        try await page.say(snapshot(pastWork, readiness: .notInstalled))
        try await waitFor("the menu") { page.web.canDo(.tools) }
        #expect(!page.web.canDo(.findPastWork))
        try await page.say(snapshot([]))
        try await page.openFinder()
        #expect(try await page.text("#finder-count") == "Nothing on record yet")

        // Another command from the menu closes it and does what it says.
        page.web.perform(.newOrder)
        try await waitFor("the order box") { try await page.focused() == "order-text" }
        #expect(try await page.bool("$('#finder').hidden"))
        #expect(try await page.bool("!$('#court').inert"))

        // A question being asked comes first.
        try await page.say(snapshot(pastWork))
        try await page.run("ui.dialog = { kind: 'deleteOrder', id: 'a' }; draw()")
        try await waitFor("the menu to follow") { !page.web.canDo(.findPastWork) }
    }

    @Test func aReportThatArrivesWhileFindingWaitsToBeRead() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.openFinder()
        try await page.type("harbour")
        try await page.say(
            .reportArrived(Report(id: "r2", orderID: "d", text: "The log is sorted.", createdAt: start.addingTimeInterval(40 * 60))),
            .orderChanged(order("d", "Sort the harbour log", .reported, at: 30)))
        // No card opens behind the finder; the report waits, and the finder stays as it was.
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("ui.unread") == "d")
        #expect(try await page.bool("!$('#finder').hidden"))
        #expect(try await page.focused() == "finder-text")
        #expect(try await page.text("#found [data-key='found:order:d']").contains("Report"))
        try await page.press(key: "Escape")
        try await page.press(key: "Escape")
        #expect(try await page.text("#lines").contains("The report is ready: Sort the harbour log"))
    }

    @Test func aNotificationClickedWhileFindingBringsItsCardToTheFront() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        try await page.openFinder()
        try await page.type("tide")

        // As a click on the order's notification asks.
        page.web.showOrder("a")
        try await waitFor("the card") { try await page.string("ui.card") == "a" }
        try await waitFor("the finder to close") { try await page.bool("$('#finder').hidden") }
        #expect(try await page.bool("$('.card')"))
        #expect(try await page.bool("!$('#card-room').inert"))
        #expect(try await page.bool("!$('.card').closest('[inert]')"))
        #expect(try await page.bool("!$('#finder').contains(document.activeElement)"))
    }

    @Test func eachTextIsReadOnceAndAgainOnlyWhenItChanges() async throws {
        let page = try await FinderPage()
        try await page.say(snapshot(pastWork))
        try await page.openFinder()
        try await page.type("tide")
        // Four orders, one report and four tasks, each made ready once.
        #expect(try await page.number("finder.parses") == 9)
        // Typing more looks through what is ready and reads nothing again.
        for words in ["tide t", "tide table", "harbour", "moons", "tide"] { try await page.type(words) }
        #expect(try await page.finds() == ["order:c", "order:a", "report:a", "task:t4", "task:t1"])
        #expect(try await page.number("finder.parses") == 9)

        // What changes is read again, and found as it now is.
        try await page.say(.delegationChanged(task("t4", of: "d", "Sort the log", .completed, brief: "Keep it in order.", result: "A kraken was in the log.", at: 31)))
        try await page.type("kraken")
        #expect(try await page.finds() == ["task:t4"])
        try await page.say(.orderChanged(order("c", "Count the moons", .failed, at: 20, failure: "The tool gave up on the star data.")))
        try await page.type("tide")
        #expect(try await page.finds() == ["order:a", "report:a", "task:t1"])
        try await page.say(.reportArrived(Report(id: "r2", orderID: "d", text: "The kraken log is sorted.", createdAt: start.addingTimeInterval(40 * 60))))
        try await page.type("kraken")
        #expect(try await page.finds() == ["report:d", "task:t4"])
        #expect(try await page.number("finder.parses") == 12)

        // A new snapshot brings new records, which are all read afresh.
        try await page.say(snapshot([OrderRecord(order: order("z", "Chart the kraken", .reported, at: 50))]))
        try await page.type("tide")
        #expect(try await page.finds().isEmpty)
        try await page.type("kraken")
        #expect(try await page.finds() == ["order:z"])
        #expect(try await page.number("finder.parses") == 13)
    }

    @Test func whatIsFoundIsShownAsWrittenAndAtMostFortyOfAKind() async throws {
        let page = try await FinderPage()
        var orders = (1...45).map { OrderRecord(order: order("o\($0)", "Tide check \($0)", .reported, at: Double($0))) }
        orders.append(OrderRecord(order: order("x", "Put <b>bold</b> & a tide", .reported, at: 99)))
        try await page.say(snapshot(orders))
        try await page.openFinder()
        try await page.type("tide")
        #expect(try await page.number("document.querySelectorAll('#found [data-found]').length") == 40)
        #expect(try await page.text("#found section p.none") == "6 more. Add a word to narrow the search.")
        #expect(try await page.text("#finder-count") == "46 found")
        #expect(try await page.text("#found [data-key='found:order:x'] .found-title") == "Put <b>bold</b> & a tide")
        #expect(try await page.bool("!$('#found b')"))

        // A long text shows the part around what was found.
        let long = String(repeating: "Before the find. ", count: 20) + "The narwhal surfaced." + String(repeating: " After the find.", count: 20)
        try await page.say(
            snapshot([OrderRecord(order: order("a", "Watch the bay", .reported, at: 0), delegations: [task("t1", of: "a", "Look out", .completed, result: long, at: 1)])]))
        try await page.type("narwhal")
        let shown = try await page.text("#found [data-key='found:task:t1'] .found-text")
        #expect(shown.hasPrefix("…") && shown.hasSuffix("…"))
        #expect(shown.contains("The narwhal surfaced."))
        #expect(shown.count < 170)

        // So does a long order; a long title that holds none of the words shows its start.
        let longOrder = String(repeating: "Look over the bay. ", count: 20) + "Count each narwhal."
        let summary = String(repeating: "Keep watch on the bay ", count: 10)
        try await page.say(
            snapshot([OrderRecord(order: order("a", longOrder, .reported, at: 0), delegations: [task("t1", of: "a", summary, .completed, result: long, at: 1)])]))
        try await page.type("narwhal")
        let title = try await page.text("#found [data-key='found:order:a'] .found-title")
        #expect(title.hasPrefix("…") && title.hasSuffix("Count each narwhal.") && title.count < 170)
        #expect(try await page.text("#found [data-key='found:order:a'] .found-text") == "missing")
        let taskTitle = try await page.text("#found [data-key='found:task:t1'] .found-title")
        #expect(taskTitle.hasPrefix("Keep watch on the bay") && taskTitle.hasSuffix("…"))
        #expect(try await page.text("#found [data-key='found:task:t1'] .found-text").contains("The narwhal surfaced."))
    }
}

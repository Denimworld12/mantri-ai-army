import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The Orders panel in groups, with a mark of its own shape for each state
/// and the reason an order waits (tasks.js), in the shipped page fed with
/// real court events.

private actor PanelCourt: CourtClient {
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
private func waitFor(_ what: String, seconds: Int = 30, _ isSo: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while try await !isSo() {
        guard ContinuousClock.now < deadline else { throw TooLate(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private final class PanelPage {
    let court = PanelCourt()
    let web: WebCourt

    init() async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitFor("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitFor("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        _ = try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); ui.showsOrders = true; draw()")
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
    }
    func press(_ selector: String) async throws { try await run("document.querySelector(`\(selector)`).click()") }

    /// The groups as listed: each title with its count, and the order ids in it.
    func groups() async throws -> String {
        try await string(
            """
            [...document.querySelectorAll('#orders .order-group')].map((g) =>
              g.querySelector('.group-head').textContent.replace(/\\s+/g, ' ').trim() + ': ' +
              [...g.querySelectorAll('.row')].map((r) => r.dataset.value).join(',')).join(' | ')
            """)
    }
    /// The mark and the reason on one order's row.
    func mark(_ id: String) async throws -> String { try await string("$('#orders .row[data-value=\"\(id)\"] .mark')?.dataset.mark") }
    /// The Orders panel head's summary: what it shows, its tip, what is read out, and whether it is cut short.
    func summary() async throws -> String {
        try await string(
            "(e => [e.textContent, [...e.querySelectorAll('.mark')].map(m => m.dataset.mark).join(','), e.dataset.tip ?? '', e.ariaLabel ?? '', e.scrollWidth > e.clientWidth ? 'cut' : 'whole'].join(' | '))($('#orders .panel > .panel-head .mono'))")
    }
    func reason(_ id: String) async throws -> String { try await text("#orders .row[data-value=\"\(id)\"] .why") }
    /// A time as the page writes it, for a date given in seconds since 1970.
    func at(_ date: Date) async throws -> String { try await string("at(new Date(\(date.timeIntervalSince1970 * 1000)))") }
    /// Sets the page's clock, what `new Date()` and `Date.now()` say there, to `date`, where it stays until set again.
    /// A date the page is given, `new Date(when)`, is as it was.
    func setClock(to date: Date) async throws {
        try await run(
            """
            if (!window.TrueDate) {
              window.TrueDate = Date;
              window.Date = class extends TrueDate {
                constructor(...given) { if (given.length) super(...given); else super(window.pretendNow); }
                static now() { return window.pretendNow; }
              };
            }
            window.pretendNow = \(date.timeIntervalSince1970 * 1000);
            """)
    }
}

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let now = Date()
private let longAgo = now.addingTimeInterval(-30 * 86400)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func tool(
    _ id: BackendID = .claude, name: String = "Claude Code", readiness: BackendReadiness = ready, accounts: [AccountStatus] = []
) -> BackendStatus {
    BackendStatus(
        id: id, displayName: name, readiness: readiness,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: accounts)
}

private func account(_ id: String, on backend: BackendID, resting until: Date? = nil, readiness: BackendReadiness = ready) -> AccountStatus {
    AccountStatus(id: id, backend: backend, label: id, configPath: nil, readiness: readiness, coolingUntil: until)
}

private func order(_ id: String, _ status: OrderStatus = .running, at date: Date = now) -> Order {
    Order(id: id, text: "Order \(id)", workspacePath: "/work/almanac", status: status, createdAt: date, endedAt: status == .running ? nil : date)
}

private func task(_ id: String, of orderID: String, by persona: PersonaID = .senapati, _ status: DelegationStatus = .running) -> Delegation {
    Delegation(id: id, orderID: orderID, persona: persona, summary: "Task \(id)", brief: "Do it.", status: status, startedAt: now)
}

private func snapshot(
    backends: [BackendStatus] = [tool()], choice: BackendChoice = BackendChoice(), orders: [OrderRecord],
    waiting: [String] = [], stalls: [StallFlag] = [], personas: [PersonaState] = []
) -> CourtEvent {
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: now) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle.filter { state in !personas.contains { $0.persona == state.persona } } + personas,
            readiness: ready, backends: backends, backendChoice: choice, workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: waiting, stalls: stalls,
            keptWorktrees: []))
}

@Suite(.serialized) @MainActor struct TasksPanelTests {
    @Test func ordersAreListedInGroupsWithCountsAndAMarkOfTheirOwnShape() async throws {
        let page = try await PanelPage()
        let quiet = StallFlag(orderID: "s", delegationID: "t2", persona: .acharya, quietSeconds: 120, flaggedAt: now)
        try await page.say(
            snapshot(
                orders: [
                    OrderRecord(order: order("old", .reported, at: longAgo)),
                    OrderRecord(order: order("x", .stopped)),
                    OrderRecord(order: order("f", .failed)),
                    OrderRecord(order: order("d", .reported)),
                    OrderRecord(order: order("s"), delegations: [task("t2", of: "s", by: .acharya)]),
                    OrderRecord(order: order("w"), delegations: [task("t1", of: "w")]),
                    OrderRecord(order: order("q1")),
                    OrderRecord(order: order("q2")),
                ],
                waiting: ["q1", "q2"], stalls: [quiet]))

        // Under way first, then what ended this week, newest first; the waiting in the order MANTRI will hear them.
        #expect(
            try await page.groups()
                == "Needs you1: s | At work1: w | Waiting2: q1,q2 | Done1last 7 days: d | Stopped or failed2last 7 days: f,x")
        // Each count beside its group's mark, so the head holds them in any window; the words are in its tip.
        #expect(
            try await page.summary()
                == "112 | needs,work,wait | 1 needs you · 1 at work · 2 waiting | 1 needs you · 1 at work · 2 waiting | whole")
        // An order ended a month ago is left to the Orders page, which the panel still leads to.
        #expect(try await page.text("#orders [data-action=openPage].text-button") == "All 8 orders")
        #expect(try await page.string("$('#group-done').ariaLabel") == "Done, 1, last 7 days")

        // Each state has its own shape, not only its own colour.
        var marks: [String] = []
        for id in ["s", "w", "q1", "d", "f", "x"] { marks.append(try await page.mark(id)) }
        #expect(marks == ["needs", "work", "wait", "done", "fail", "stop"])
        #expect(try await page.bool("new Set(Object.values(GROUP_MARK_SHAPES)).size === Object.keys(GROUP_MARK_SHAPES).length"))
        #expect(try await page.bool("[...document.querySelectorAll('#orders .mark')].every((m) => m.getAttribute('aria-hidden') === 'true')"))

        // A row still opens its order.
        try await page.press("#orders .row[data-value=w]")
        #expect(try await page.string("ui.card") == "w")
    }

    @Test func aWaitingOrderSaysWhatHoldsItAndSinceWhen() async throws {
        let page = try await PanelPage()
        let quiet = StallFlag(orderID: "s", delegationID: "t2", persona: .acharya, quietSeconds: 120, flaggedAt: now)
        try await page.say(
            snapshot(
                orders: [
                    OrderRecord(order: order("s"), delegations: [task("t2", of: "s", by: .acharya)]),
                    OrderRecord(order: order("w"), delegations: [task("t1", of: "w")]),
                    OrderRecord(order: order("q1")),
                    OrderRecord(order: order("q2")),
                ],
                waiting: ["q1", "q2"], stalls: [quiet]))
        // A failed order's card is brought at once, not after the letter is seen carried.
        try await page.run("ui.isHeld = true; setStillness()")
        let since = try await page.at(now)
        #expect(try await page.reason("q1") == "Next in line for MANTRI · since \(since)")
        #expect(try await page.reason("q2") == "2nd in line for MANTRI · since \(since)")
        let wentQuiet = try await page.at(now.addingTimeInterval(-120))
        #expect(try await page.reason("s") == "ACHARYA has gone quiet · since \(wentQuiet)")
        #expect(try await page.text("#orders .row[data-value=s]").contains("ACHARYA has gone quiet"))
        #expect(try await page.text("#orders .row[data-value=w] .why") == "missing")

        // A member between tries is still at work, and says so.
        try await page.say(.personaChanged(PersonaState(persona: .senapati, status: .waiting, detail: "Retrying", since: now)))
        #expect(try await page.reason("w") == "SENAPATI is trying again after an error · since \(since)")
        #expect(try await page.mark("w") == "work")

        // A report that came while the King was busy needs reading.
        try await page.say(.stallsChanged([]), .orderChanged(order("s", .reported)))
        try await page.run("ui.unread = ['s']; ui.card = null; draw()")
        #expect(try await page.groups() == "Needs you1: s | At work1: w | Waiting2: q1,q2")
        #expect(try await page.reason("s") == "The report is ready to read · since \(since)")
        try await page.say(.orderChanged(order("w", .failed)))
        try await page.run("ui.unread = ['s', 'w']; ui.card = null; draw()")
        #expect(try await page.reason("w") == "Ended with an error; read what happened · since \(since)")
        #expect(try await page.summary() == "22 | needs,wait | 2 need you · 2 waiting | 2 need you · 2 waiting | whole")
    }

    @Test func anAllowanceAtItsLimitHoldsTheOrderUntilItFreesUp() async throws {
        let page = try await PanelPage()
        // The page's clock is the test's, so the allowance frees up when the test says and not while a loaded
        // machine is still drawing the page: with the wall clock and two seconds to go, the setup alone took longer.
        let clock = Date()
        try await page.setClock(to: clock)
        let freeAt = clock.addingTimeInterval(2)
        try await page.say(
            snapshot(
                backends: [tool(accounts: [account("claude:work", on: .claude, resting: freeAt)])],
                choice: BackendChoice(courtDefault: .claude, overrides: [:], switchesTools: false),
                orders: [OrderRecord(order: order("a"))], waiting: ["a"]))
        #expect(try await page.groups() == "Waiting1: a")
        #expect(try await page.reason("a") == "Waiting for Claude Code allowance · until \(try await page.at(freeAt))")
        // It frees up by the clock, with no event to say so. (A page off the screen is hidden, so its clock is turned by hand.)
        try await page.run("redrawWhenWaitsMove()")
        #expect(try await page.groups() == "Waiting1: a")
        try await page.setClock(to: clock.addingTimeInterval(1.9))
        try await page.run("redrawWhenWaitsMove()")
        #expect(try await page.reason("a") == "Waiting for Claude Code allowance · until \(try await page.at(freeAt))")
        try await page.setClock(to: freeAt.addingTimeInterval(0.1))
        try await waitFor("the allowance to come back") {
            try await page.run("redrawWhenWaitsMove()")
            return try await page.reason("a").hasPrefix("Next in line")
        }
    }

    @Test func anOrderAlreadyAtWorkIsNotSaidToWaitForAnAllowance() async throws {
        let page = try await PanelPage()
        let freeAt = Date().addingTimeInterval(3600)
        try await page.say(
            snapshot(
                backends: [tool(accounts: [account("claude:work", on: .claude, resting: freeAt)])],
                choice: BackendChoice(courtDefault: .claude, overrides: [:], switchesTools: false),
                orders: [OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])]))
        #expect(try await page.groups() == "At work1: a")
    }

    @Test func aMemberWhoseToolIsSignedOutOrRestingSaysSo() async throws {
        let page = try await PanelPage()
        let signedOut = BackendReadiness.notSignedIn(version: "1.0", path: "/bin/codex")
        let noSwitching = BackendChoice(courtDefault: .claude, overrides: [.senapati: .codex], switchesTools: false)
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        try await page.say(
            snapshot(
                backends: [tool(), tool(.codex, name: "Codex", readiness: signedOut, accounts: [account("codex:me", on: .codex, readiness: signedOut)])],
                choice: noSwitching, orders: [record]))
        #expect(try await page.groups() == "Needs you1: a")
        #expect(try await page.reason("a") == "SENAPATI needs a sign-in to Codex")

        // When the court may take the work on to a tool with room, nothing holds it.
        let claude = tool(accounts: [account("claude:me", on: .claude)])
        let codexOut = tool(.codex, name: "Codex", readiness: signedOut, accounts: [account("codex:me", on: .codex, readiness: signedOut)])
        try await page.say(.backendsChanged([claude, codexOut], BackendChoice(courtDefault: .claude, overrides: [.senapati: .codex], switchesTools: true)))
        #expect(try await page.groups() == "At work1: a")

        let freeAt = Date().addingTimeInterval(3600)
        let resting = tool(.codex, name: "Codex", accounts: [account("codex:me", on: .codex, resting: freeAt)])
        try await page.say(.backendsChanged([claude, resting], noSwitching))
        #expect(try await page.groups() == "At work1: a")
        #expect(try await page.reason("a") == "SENAPATI is waiting for Codex allowance · until \(try await page.at(freeAt))")
    }

    @Test func anAccountStillBeingCheckedIsNotSaidToNeedASignIn() async throws {
        let page = try await PanelPage()
        let noSwitching = BackendChoice(courtDefault: .claude, overrides: [:], switchesTools: false)
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        for readiness in [BackendReadiness.checking, .unknown] {
            try await page.say(
                snapshot(
                    backends: [tool(accounts: [account("claude:work", on: .claude, readiness: readiness)])], choice: noSwitching,
                    orders: [record]))
            #expect(try await page.groups() == "At work1: a")
        }
    }

    @Test func aPageOpenOverTheCourtDoesNotRedrawTheWindowEveryTick() async throws {
        let page = try await PanelPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record]))
        #expect(try await page.groups() == "At work1: a")
        // With a page open the panel is not drawn; the order ends meanwhile.
        try await page.run("ui.page = 'folder'; draw()")
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", .reported), delegations: [task("t1", of: "a", .completed)])]))
        let draws = try await page.run(
            "let n = 0; const real = draw; draw = (...a) => { n += 1; return real(...a); }; for (let i = 0; i < 5; i++) redrawWhenWaitsMove(); draw = real; return n")
        #expect((draws as? Int ?? -1) <= 1)
    }

    @Test func aGroupFoldsAwayAndKeepsItsCount() async throws {
        let page = try await PanelPage()
        try await page.say(
            snapshot(orders: [OrderRecord(order: order("d1", .reported)), OrderRecord(order: order("d2", .reported)), OrderRecord(order: order("w"))]))
        try await page.press("#group-done")
        #expect(try await page.groups() == "At work1: w | Done2last 7 days: ")
        #expect(try await page.string("$('#group-done').getAttribute('aria-expanded')") == "false")
        #expect(try await page.text("#orders [data-action=openPage].text-button") == "All 3 orders")
        try await page.press("#group-done")
        #expect(try await page.groups() == "At work1: w | Done2last 7 days: d2,d1")
        // The head counts only what is under way, with the words in its tip.
        #expect(try await page.text("#orders .panel > .panel-head .mono") == "1")
        #expect(try await page.string("$('#orders .panel > .panel-head .mono').dataset.tip") == "1 at work")
    }

    @Test func thePlaceInLineIsWrittenAsPeopleSayIt() async throws {
        let page = try await PanelPage()
        try await page.say(snapshot(orders: []))
        #expect(
            try await page.string("[1, 2, 3, 4, 11, 12, 13, 21, 22, 23, 101, 111].map(inLine).join('|')")
                == "Next in line|2nd in line|3rd in line|4th in line|11th in line|12th in line|13th in line|21st in line|22nd in line|23rd in line|101st in line|111th in line")
        #expect(try await page.text("#orders .none") == "No orders yet.")
        #expect(try await page.summary() == "Nothing under way |  |  |  | whole")
    }

    // MARK: With the other new parts of the window

    @Test func eachTaskAtWorkOpensItsOwnWorkFromThePanelAndAQuestionPutsItsOrderUnderNeedsYou() async throws {
        let page = try await PanelPage()
        let question = CourtQuestion(
            id: "q", orderID: "a", delegationID: "t2", persona: .acharya, kind: .plan, title: "The plan", askedAt: now)
        try await page.say(
            snapshot(orders: [
                OrderRecord(order: order("w"), delegations: [task("t1", of: "w"), task("t0", of: "w", .completed)]),
                OrderRecord(order: order("a"), delegations: [task("t2", of: "a", by: .acharya)], questions: [question]),
            ]))
        #expect(try await page.groups() == "Needs you1: a | At work1: w")
        #expect(try await page.reason("a") == "ACHARYA waits on your answer to its plan · since \(try await page.at(now))")
        // Only a task still at work has a way in, listed as its order is.
        #expect(try await page.string("[...document.querySelectorAll('#orders .task-chip')].map((c) => c.dataset.value).join()") == "a|t2,w|t1")
        #expect(try await page.bool("$('#orders .task-chip[data-value=\"a|t2\"]').classList.contains('is-asking')"))
        try await page.press("#orders .task-chip[data-value=\"w|t1\"]")
        #expect(try await page.string("ui.card") == "w")
        #expect(try await page.string("ui.cardTask") == "t1")
    }
}

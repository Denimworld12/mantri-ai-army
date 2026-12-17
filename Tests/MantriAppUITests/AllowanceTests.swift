import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The allowance in the window: the session and week bars with when each
/// starts over and runs out, the panel on the court, and the card that comes
/// up when work stops because a tool's allowance is spent.

private actor Court: CourtClient {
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

private struct Late: Error, CustomStringConvertible {
    var description: String
}

@MainActor
private func waitUntil(_ what: String, _ isSo: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while try await !isSo() {
        guard ContinuousClock.now < deadline else { throw Late(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// The shipped page in a web view, fed with court events, as in `WebCourtTests`.
@MainActor
private final class Page {
    let court = Court()
    let web: WebCourt

    init() async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitUntil("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitUntil("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        _ = try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); draw()")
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
    func shows(_ selector: String) async throws -> Bool {
        try await bool("(() => { const el = document.querySelector(`\(selector)`); return el && el.checkVisibility({ visibilityProperty: true }); })()")
    }
    func waitForCommand(_ command: CourtCommand) async throws {
        try await waitUntil("\(command)") { await self.court.commands.contains(command) }
    }
}

// MARK: - A court to show

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)
private let hour: TimeInterval = 3600

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func tool(_ id: BackendID, _ name: String, accounts: [AccountStatus]) -> BackendStatus {
    BackendStatus(
        id: id, displayName: name, readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: accounts, signInHint: "In the Terminal, run: \(id.rawValue) login")
}

private func account(
    _ backend: BackendID, _ label: String = "Ordinary", session: AllowanceWindow? = nil, week: AllowanceWindow? = nil,
    restingFor: TimeInterval? = nil, room: Double? = nil
) -> AccountStatus {
    AccountStatus(
        id: "\(backend.rawValue):\(label)", backend: backend, label: label, configPath: nil, readiness: ready, room: room,
        roomMeasuredAt: Date(), coolingUntil: restingFor.map { Date().addingTimeInterval($0) }, session: session, week: week)
}

/// A window `used` full that starts over in `resetsIn`.
private func window(_ used: Double, resetsIn: TimeInterval, length: TimeInterval = AllowanceWindow.sessionLength) -> AllowanceWindow {
    AllowanceWindow(used: used, resetsAt: Date().addingTimeInterval(resetsIn), length: length)
}

private func snapshot(backends: [BackendStatus], orders: [OrderRecord] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, backends: backends, backendChoice: BackendChoice(), workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [], stalls: [],
            keptWorktrees: []))
}

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start)
}

private func task(_ id: String, of orderID: String, _ status: DelegationStatus = .running) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: .senapati, summary: "Add the flag", brief: "Do it well.", status: status,
        branch: "mantri/task-\(id)", startedAt: start)
}

// MARK: - Tests

@Suite(.serialized) @MainActor struct AllowanceTests {
    @Test func theCourtShowsALinePerSignedInAccountWithItsSessionAndWeek() async throws {
        let page = try await Page()
        let work = account(.claude, "Work", session: window(0.42, resetsIn: 2 * hour), week: window(0.09, resetsIn: 50 * hour, length: AllowanceWindow.weekLength))
        let spent = account(.codex, session: window(1, resetsIn: hour), restingFor: hour)
        let unmeasured = account(.claude, "Play")
        try await page.say(snapshot(backends: [tool(.claude, "Claude Code", accounts: [work, unmeasured]), tool(.codex, "Codex", accounts: [spent])]))

        #expect(try await page.shows("#allowance"))
        #expect(try await page.number("document.querySelectorAll('#allowance .allowance-line').length") == 3)
        #expect(try await page.text("#allowance .panel-head") == "Allowance1 account spent")
        #expect(try await page.string("[...document.querySelectorAll('#allowance .tool')].map((t) => t.textContent)") == "Claude Code,Codex")
        let first = "#allowance .allowance-line"
        #expect(try await page.text("\(first) th") == "Work")
        #expect(try await page.string("[...$('\(first)').querySelectorAll('[role=meter]')].map((m) => m.ariaValueNow)") == "42,9")
        #expect(try await page.string("$('\(first) [role=meter]').ariaValueText").hasPrefix("Session: 42% used · starts over at"))
        #expect(try await page.string("$('\(first)').title").hasPrefix("Claude Code, Work. session 42% used"))
        #expect(try await page.text("#allowance tbody:first-of-type .allowance-line:last-child .mono") == "not reported yet")
        #expect(try await page.text("#allowance tbody:last-of-type .allowance-line").contains("out until"))
        #expect(try await page.bool("$('#allowance tbody:last-of-type [role=meter]').classList.contains('red')"))

        // It folds to its heading, and away while the settings or a card are in front.
        try await page.press("#allowance [data-action=toggleAllowance]")
        #expect(try await page.string("$('#allowance .panel-head').getAttribute('aria-expanded')") == "false")
        #expect(try await !page.bool("$('#allowance table')"))
        try await page.press("#allowance [data-action=toggleAllowance]")
        try await page.run("ACTIONS.openPage('accounts'); draw()")
        #expect(try await !page.shows("#allowance"))
        try await page.run("ACTIONS.closePage(); draw()")
        #expect(try await page.shows("#allowance"))

        // With nobody signed in there is nothing to tell.
        try await page.say(.backendsChanged([tool(.claude, "Claude Code", accounts: [])], BackendChoice()))
        #expect(try await !page.shows("#allowance"))
    }

    @Test func aWindowSaysWhenItRunsOutAtThePaceItIsGoing() async throws {
        let page = try await Page()
        try await page.say(snapshot(backends: [tool(.claude, "Claude Code", accounts: [account(.claude)])]))
        func words(_ window: AllowanceWindow) async throws -> String {
            let json = String(decoding: try JSONEncoder().encode(window), as: UTF8.self)
            return try await page.string("windowWords(windowNow(\(json)))")
        }
        // Four of its five hours gone and 60% used: it lasts until it starts over.
        let steady = try await words(window(0.6, resetsIn: hour))
        #expect(steady.hasPrefix("60% used · starts over at "))
        #expect(steady.hasSuffix("(in 1h)"))
        // One hour gone and 80% used: the rest goes in a quarter of an hour.
        let fast = try await words(window(0.8, resetsIn: 4 * hour))
        #expect(fast.hasSuffix("runs out in about 15m at this pace"))
        // Started over since it was reported: nothing used, and the next start is a length on.
        let over = try await words(window(0.9, resetsIn: -hour))
        #expect(over.hasPrefix("Started over; nothing used since"))
        #expect(over.hasSuffix("(in 4h)"))
        // Started over, with no length known: nothing is known of it.
        let unknown = try await words(AllowanceWindow(used: 0.9, resetsAt: Date().addingTimeInterval(-hour)))
        #expect(unknown == "Not reported yet")

        let busy = account(.claude, session: window(0.8, resetsIn: 4 * hour))
        try await page.say(.backendsChanged([tool(.claude, "Claude Code", accounts: [busy])], BackendChoice()))
        #expect(try await page.text("#allowance .allowance-line .mono") == "empty in 15m")
        #expect(try await page.bool("$('#allowance .allowance-line [role=meter]').classList.contains('warm')"))
    }

    @Test func theAccountsPageShowsBothWindowsOfEachAccount() async throws {
        let page = try await Page()
        let measured = account(.claude, session: window(0.42, resetsIn: 2 * hour), week: window(0.09, resetsIn: 50 * hour, length: AllowanceWindow.weekLength))
        let roomOnly = account(.codex, room: 0.7)
        try await page.say(snapshot(backends: [tool(.claude, "Claude Code", accounts: [measured]), tool(.codex, "Codex", accounts: [roomOnly])]))
        try await page.run("ACTIONS.openPage('accounts'); draw()")
        #expect(try await page.number("document.querySelectorAll('#page .window-row').length") == 2)
        #expect(try await page.text("#page .window-row .label") == "Session")
        #expect(try await page.text("#page .window-row .note").hasPrefix("42% used · starts over at"))
        #expect(try await page.text("#page .window-row:nth-child(2) .label") == "Week")
        #expect(try await page.text("#page .window-row:nth-child(2) .note").hasPrefix("9% used"))
        #expect(try await page.text("#page .windows > .note").hasPrefix("Last reported at"))
        // A tool that reports no windows keeps its one bar.
        #expect(try await page.number("document.querySelectorAll('#page .gauge').length") == 1)
    }

    @Test func workThatStopsForASpentAllowanceBringsItsCard() async throws {
        let page = try await Page()
        let claudeAccount = account(.claude, session: window(0.7, resetsIn: 2 * hour))
        let codexAccount = account(.codex, session: window(0.1, resetsIn: 3 * hour))
        let running = OrderRecord(order: order("a", "Ship the release"), delegations: [task("t1", of: "a")])
        try await page.say(
            snapshot(backends: [tool(.claude, "Claude Code", accounts: [claudeAccount]), tool(.codex, "Codex", accounts: [codexAccount])], orders: [running]))

        // A task that fails while its tool has room is no allowance's doing.
        try await page.say(.delegationChanged(task("t1", of: "a", .failed)))
        #expect(try await !page.shows("#allowance-out"))

        // What is read aloud, in order.
        try await page.run("window.said = []; const speak = tell; tell = (text) => { said.push(text); speak(text); }")
        let spent = account(.claude, session: window(1, resetsIn: 2 * hour), restingFor: 2 * hour)
        let both = [tool(.claude, "Claude Code", accounts: [spent]), tool(.codex, "Codex", accounts: [codexAccount])]
        try await page.say(.delegationChanged(task("t2", of: "a")), .backendsChanged(both, BackendChoice()), .delegationChanged(task("t2", of: "a", .failed)))
        #expect(try await page.shows("#allowance-out"))
        #expect(try await page.text("#out-title") == "Claude Code's allowance is spent")
        #expect(try await page.text("#allowance-out p").contains("SENAPATI's task stopped before it handed its work back: “Add the flag”"))
        #expect(try await page.text("#allowance-out p.note").hasPrefix("The first Claude Code account frees up at"))
        #expect(try await page.bool("$('#app').classList.contains('has-out')"))
        // It is what is read aloud, after the word that the task did not finish.
        #expect(
            try await page.string("said.filter((x) => !x.startsWith('seen ')).slice(-2).join(' | ')")
                == "SENAPATI did not finish: Add the flag | Claude Code's allowance is spent. SENAPATI's task stopped before it handed its work back: “Add the flag”")

        // The order failing after it leaves the card about the task.
        try await page.say(.orderChanged(order("a", "Ship the release", .failed)))
        #expect(try await page.text("#allowance-out p").contains("Add the flag"))

        try await page.press("#allowance-out [data-action=recheckAllowance]")
        try await page.waitForCommand(.checkBackendsAgain)
        try await page.press("#allowance-out [data-action=moveToTool]")
        try await page.waitForCommand(.chooseBackend(persona: .senapati, backend: .codex))
        #expect(try await !page.shows("#allowance-out"))
        #expect(try await !page.bool("$('#app').classList.contains('has-out')"))
    }

    @Test func mantriRunningOutNamesTheOrderAndTheCardFollowsTheChecks() async throws {
        let page = try await Page()
        let spent = account(.claude, session: window(1, resetsIn: hour), restingFor: hour)
        let running = OrderRecord(order: order("b", "Tidy the notes"))
        try await page.say(snapshot(backends: [tool(.claude, "Claude Code", accounts: [spent])], orders: [running]))
        try await page.say(.orderChanged(order("b", "Tidy the notes", .failed)))
        #expect(try await page.text("#allowance-out p").contains("The order stopped, because MANTRI could not go on with it: “Tidy the notes”"))
        // No other tool is signed in, so none is offered.
        #expect(try await !page.bool("$('#allowance-out [data-action=moveToTool]')"))

        // A check that finds room again says so.
        try await page.say(.readinessChanged(.checking))
        #expect(try await page.bool("$('#allowance-out [data-action=recheckAllowance]').disabled"))
        try await page.say(.readinessChanged(ready), .backendsChanged([tool(.claude, "Claude Code", accounts: [account(.claude)])], BackendChoice()))
        #expect(try await page.text("#allowance-out p.note") == "Claude Code has room again. Give the order again to carry on.")
        try await page.press("#allowance-out [data-action=closeAllowanceOut]")
        #expect(try await !page.shows("#allowance-out"))
    }
}

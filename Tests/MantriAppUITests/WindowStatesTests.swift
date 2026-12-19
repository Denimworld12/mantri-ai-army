import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A court that remembers what it was asked and says what it is told to say,
/// and can be made to stay busy with one command, as a court whose tool check
/// never ends would.
private actor BusyCourt: CourtClient {
    private(set) var commands: [CourtCommand] = []
    private var listeners: [AsyncStream<CourtEvent>.Continuation] = []
    private let busyWith: CourtCommand?
    private var held: [CheckedContinuation<Void, Never>] = []

    init(busyWith: CourtCommand? = nil) {
        self.busyWith = busyWith
    }

    func send(_ command: CourtCommand) async {
        commands.append(command)
        if command == busyWith { await withCheckedContinuation { held.append($0) } }
    }

    func events() async -> AsyncStream<CourtEvent> {
        let (stream, continuation) = AsyncStream<CourtEvent>.makeStream()
        listeners.append(continuation)
        return stream
    }

    func say(_ event: CourtEvent) {
        for listener in listeners { listener.yield(event) }
    }

    func letGo() {
        for wait in held { wait.resume() }
        held = []
    }

    var refreshes: Int { commands.filter { $0 == .refresh }.count }
}

/// The window's page as the app shows it, fed with court events.
@MainActor
private final class StatesPage {
    let court: BusyCourt
    let web: WebCourt

    init(busyWith: CourtCommand? = nil) async throws {
        court = BusyCourt(busyWith: busyWith)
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

    /// Whether the page now in the web view has been told that the last one stopped. False while a page is loading.
    func isToldOfTheStop() async -> Bool {
        (try? await bool("typeof link === 'object' && link.reopenedAt")) ?? false
    }

    /// The page's clock, turned by hand: timers wait for `runFor`.
    func takeTheClock() async throws {
        try await run(
            """
            window.asked = [];
            window.requestAnimationFrame = (f) => asked.push(f);
            window.now = performance.now();
            Object.defineProperty(performance, "now", { configurable: true, value: () => now });
            const timers = [];
            window.setTimeout = (f, wait = 0) => timers.push({ at: now + wait, f });
            window.runFor = (seconds) => {
              for (let i = Math.round(seconds * 60); i > 0; i--) {
                now += 1000 / 60;
                for (const timer of timers) if (timer.at <= now && !timer.done) { timer.done = true; timer.f(); }
                for (const f of asked.splice(0)) f(now);
              }
            };
            """)
    }
    func runFor(seconds: Double) async throws { try await run("runFor(\(seconds))") }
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

// MARK: - A court to show

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private let claude = BackendStatus(
    id: .claude, displayName: "Claude Code", readiness: ready,
    abilities: BackendAbilities(
        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
        resumes: true, listsModels: false),
    accounts: [], signInHint: "In the Terminal, run: claude")

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start, failure: nil)
}

private func snapshot(folder: String? = "/work/almanac", orders: [OrderRecord] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, backends: [claude], backendChoice: BackendChoice(), workspacePath: folder, orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [], stalls: [],
            keptWorktrees: []))
}

private func isOrder(_ command: CourtCommand) -> Bool {
    if case .issueOrder = command { true } else { false }
}

// MARK: - Tests

@Suite(.serialized) @MainActor struct WindowStatesTests {
    @Test func anEmptyCourtOffersWaysToBeginThatFillTheBoxAndGiveNothing() async throws {
        let page = try await StatesPage()
        try await page.say(snapshot(folder: nil))
        #expect(try await !page.bool("$('#lines .greeting')"))
        #expect(try await page.text("#lines") == "Choose a working folder to begin.Choose Folder…")

        try await page.say(.workspaceChanged(path: "/work/almanac"))
        #expect(try await page.text("#lines .greeting .says") == "The court is assembled. What is your order?")
        #expect(
            try await page.string("[...document.querySelectorAll('#lines .starter')].map((b) => b.textContent).join('|')")
                == "Add a feature|Fix a bug|Explain the code|Write tests")
        #expect(
            try await page.string("$('#lines .starter[data-value=\"1\"]').ariaLabel")
                == "Fix a bug: puts “Find and fix the bug where” in the order box")

        // A starter fills the box, and the King goes on writing where it ends.
        try await page.press("#lines .starter[data-value='1']")
        #expect(try await page.string("$('#order-text').value") == "Find and fix the bug where ")
        #expect(try await page.string("document.activeElement.id") == "order-text")
        #expect(try await page.number("$('#order-text').selectionStart") == 27)
        #expect(try await !page.bool("$('#lines .greeting')"))
        try await page.say()
        #expect(await !page.court.commands.contains(where: isOrder))

        // Written over, the box keeps the King's own words; emptied, the greeting is back.
        try await page.run("const box = $('#order-text'); box.value = 'Mend the clock'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        #expect(try await !page.bool("$('#lines .greeting')"))
        try await page.run("const box = $('#order-text'); box.value = ''; box.dispatchEvent(new Event('input', {bubbles: true}))")
        #expect(try await page.bool("$('#lines .greeting')"))
        try await page.press("#lines .starter[data-value='2']")
        #expect(try await page.string("$('#order-text').value") == "Read the code in this folder and explain how it is put together.")
        try await page.run("const box = $('#order-text'); box.value = ''; box.dispatchEvent(new Event('input', {bubbles: true}))")

        // Not while work is under way, nor while a report waits to be read.
        try await page.say(.orderChanged(order("a", "First")))
        #expect(try await !page.bool("$('#lines .greeting')"))
        try await page.say(.orderChanged(order("a", "First", .reported)))
        try await page.run("ui.unread = ['a']; draw()")
        #expect(try await !page.bool("$('#lines .greeting')"))
        #expect(try await page.text("#lines .says").hasPrefix("The report is ready: First"))
        try await page.run("ui.unread = []; draw()")
        #expect(try await page.bool("$('#lines .greeting')"))
        #expect(await !page.court.commands.contains(where: isOrder))
    }

    @Test func aCourtThatDoesNotAnswerIsSaidToAndCanBeReconnected() async throws {
        let page = try await StatesPage(busyWith: .checkBackends)
        try await waitFor("the tool check") { await page.court.commands.contains(.checkBackends) }
        // The page is lost while the court is busy, and the new page's ask waits behind that command.
        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        try await waitFor("the page loaded again") { await page.isToldOfTheStop() }
        #expect(await page.court.refreshes == 1)
        #expect(try await !page.bool("court.isLoaded"))

        try await page.takeTheClock()
        // The page began its own wait as it loaded, on the real clock, and drew on that clock whenever it was
        // told of the stop or drew itself: a loaded machine can take more than the 1.5 seconds before
        // "Opening the court…" to get this far, and then that is rightly on the page already. The wait
        // begins again here on the test's clock and is drawn at once, as Reconnect does (states.js).
        try await page.run("waitForTheCourt(); drawWindowState()")
        try await page.runFor(seconds: 0.5)
        #expect(try await !page.bool("$('#window-state .opening')"))
        try await page.runFor(seconds: 1.5)
        #expect(try await page.text("#window-state .opening") == "Opening the court…")
        try await page.runFor(seconds: 8.5)
        #expect(try await !page.bool("$('#window-state .opening')"))
        #expect(try await page.text("#window-state .red h2") == "The court is not answering")
        #expect(try await page.text("#window-state .red p").hasPrefix("The window asked for the court"))
        #expect(try await page.string("$('#window-state .red').getAttribute('role')") == "alert")

        // Reconnecting asks again on a new line, past the command the court is still busy with.
        try await page.press("#window-state [data-state=reconnect]")
        try await waitFor("the court to be asked again") { await page.court.refreshes == 2 }
        #expect(try await !page.bool("$('#window-state .red')"))
        try await page.say(snapshot())
        #expect(try await page.text("#bar-left .clip") == "almanac")
        #expect(try await !page.bool("$('#window-state .opening, #window-state .red')"))
        // It hears each event once, on the new stream only.
        try await page.say(.orderChanged(order("a", "First")), .activity(Activity(id: "1", orderID: "a", persona: .mantri, kind: .note, text: "Once", at: start)))
        #expect(try await page.number("recordOf('a').activity.length") == 1)

        // A court that answers in time is never said not to.
        try await page.runFor(seconds: 12)
        #expect(try await !page.bool("$('#window-state .red')"))
        await page.court.letGo()
    }

    @Test func aPageThatStoppedSaysSoAndCanBeLoadedAgain() async throws {
        let page = try await StatesPage()
        try await page.say(snapshot())
        #expect(try await page.bool("$('#window-state').hidden"))

        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        try await waitFor("word of the stop") { await page.isToldOfTheStop() }
        try await page.say(snapshot())
        #expect(try await page.text("#window-state h2") == "The window was opened again")
        #expect(try await page.text("#window-state p").contains("Its page stopped unexpectedly at"))
        #expect(try await page.text("#window-state p").contains("Anything typed in the order box and not given is gone."))
        // The court's own notices go below it.
        try await page.say(.notice("A notice from the court"))
        #expect(try await page.number("$('#notices').getBoundingClientRect().top") > page.number("$('#window-state').getBoundingClientRect().bottom"))
        try await page.press("#window-state [data-state=dismissReopened]")
        #expect(try await page.bool("$('#window-state').hidden"))

        // Reload loads it once more, and that page has nothing to say about it.
        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        try await waitFor("word of the second stop") { await page.isToldOfTheStop() }
        #expect(await page.court.refreshes == 3)
        try await page.run("window.before = true")
        try await page.press("#window-state [data-state=reloadWindow]")
        try await waitFor("the page loaded once more") { await page.court.refreshes == 4 }
        try await waitFor("the new page") { (try? await page.bool("!window.before && typeof link === 'object'")) ?? false }
        #expect(await !page.isToldOfTheStop())

        // A page that keeps stopping is left for the King to try again.
        for count in 5...6 {
            page.web.webViewWebContentProcessDidTerminate(page.web.webView)
            try await waitFor("load \(count)") { await page.court.refreshes == count }
        }
        #expect(page.web.failure == nil)
        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        #expect(page.web.failure == "Its page stopped 3 times within a minute, so it was not loaded again by itself.")
        try await page.say()
        #expect(await page.court.refreshes == 6)
        page.web.tryAgain()
        #expect(page.web.failure == nil)
        try await waitFor("Try Again to load it") { await page.court.refreshes == 7 }
        try await waitFor("the page after Try Again") { (try? await page.bool("typeof link === 'object'")) ?? false }
        #expect(await !page.isToldOfTheStop())
        // Try Again forgives the stops before it: one more is loaded again by itself.
        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        try await waitFor("load 8") { await page.court.refreshes == 8 }
        #expect(page.web.failure == nil)
    }
}

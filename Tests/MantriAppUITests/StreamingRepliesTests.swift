import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A court that says what it is told to say.
private actor SayingCourt: CourtClient {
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

/// The window's page as the app shows it, fed with court events.
@MainActor
private final class RepliesPage {
    let court = SayingCourt()
    let web: WebCourt

    init() async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitFor("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    /// Gives the page events and waits until it has taken them all and drawn them.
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
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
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

// MARK: - A court to show

private let ready = BackendReadiness.ready(version: "2.1.351 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func abilities(streaming: Bool) -> BackendAbilities {
    BackendAbilities(
        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
        resumes: true, listsModels: false, streamsReplies: streaming)
}

private let claude = BackendStatus(
    id: .claude, displayName: "Claude Code", readiness: ready, abilities: abilities(streaming: true), accounts: [],
    signInHint: "In the Terminal, run: claude")

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start, failure: nil)
}

private func task(_ id: String, on orderID: String, _ status: DelegationStatus = .running) -> Delegation {
    Delegation(id: id, orderID: orderID, persona: .acharya, summary: "Read the notes", brief: "Read them.", status: status, startedAt: start)
}

/// A court with MANTRI's turn on order `a`, whose task `t` ACHARYA is at work on.
private func snapshot() -> CourtEvent {
    let records = [OrderRecord(order: order("a", "Explain the almanac"), delegations: [task("t", on: "a")], activity: [])]
    var personas = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) }
    personas[0] = PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start, orderID: "a")
    return .snapshot(
        CourtSnapshot(
            court: members, personas: personas, readiness: ready, backends: [claude], backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: records, runningOrderIDs: ["a"], waitingOrderIDs: [], stalls: [],
            keptWorktrees: []))
}

private func mantriWrites(_ text: String, on orderID: String = "a") -> CourtEvent {
    .replyWriting(ReplyDraft(orderID: orderID, persona: .mantri, text: text))
}

private func acharyaWrites(_ text: String) -> CourtEvent {
    .replyWriting(ReplyDraft(orderID: "a", persona: .acharya, delegationID: "t", text: text))
}

// MARK: - Tests

@Suite(.serialized) @MainActor struct StreamingRepliesTests {
    @Test func mantrisReplyGrowsAboveTheBoxAndInTheCardThenGivesWayToTheWholeMessage() async throws {
        let page = try await RepliesPage()
        try await page.say(snapshot())
        #expect(try await page.text("[data-round='a'] .answer p") == "Considering the order…")

        try await page.say(mantriWrites("My King, the almanac"))
        #expect(try await page.text("[data-round='a'] .answer p") == "My King, the almanac")
        #expect(try await page.bool("$('[data-round=\"a\"] .answer').classList.contains('writing')"))
        try await page.say(mantriWrites("My King, the almanac\n\nIt counts the days **by the moon**"))
        // Above the box, the newest line, as plain words.
        #expect(try await page.text("[data-round='a'] .answer p") == "It counts the days by the moon")

        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#thread-rows [data-row='writing:a'] .who") == "MANTRI")
        #expect(try await page.text("#thread-rows [data-row='writing:a'] time") == "writing")
        // The row is marked as being written, which gives it its caret and its warm time (thread.css).
        #expect(try await page.bool("$('#thread-rows [data-row=\"writing:a\"]').classList.contains('is-writing')"))
        // In the card, all of it so far, never cut short.
        #expect(
            try await page.string("[...document.querySelectorAll(`#thread-rows [data-row='writing:a'] .writing p`)].map((p) => p.textContent).join('|')")
                == "My King, the almanac|It counts the days by the moon")
        #expect(try await page.text("#thread-rows [data-row='writing:a'] .writing b") == "by the moon")
        // The chronicle tells it as being written too, not as a finished message.
        try await page.run("ACTIONS.showView('chronicle'); draw()")
        #expect(try await page.bool("$('#card-chronicle [data-row=\"writing:a\"]').classList.contains('is-writing')"))
        #expect(try await page.text("#card-chronicle [data-row='writing:a'] time") == "writing")
        try await page.run("ACTIONS.showView('card'); draw()")

        // The whole message takes its place.
        try await page.say(
            .activity(
                Activity(id: "s1", orderID: "a", persona: .mantri, kind: .said, text: "My King, the almanac counts by the moon.", at: start)))
        #expect(try await !page.bool("$('#thread-rows [data-row=\"writing:a\"]')"))
        #expect(try await !page.bool("$('[data-round=\"a\"] .answer').classList.contains('writing')"))
        #expect(try await page.text("[data-round='a'] .answer p") == "Considering the order…")
    }

    @Test func aDraftThatIsOverOrComesForWorkThatEndedIsNotShown() async throws {
        let page = try await RepliesPage()
        try await page.say(snapshot(), mantriWrites("Half"))
        #expect(try await page.text("[data-round='a'] .answer p") == "Half")

        // An empty draft: the message will not be finished.
        try await page.say(mantriWrites(""))
        #expect(try await page.text("[data-round='a'] .answer p") == "Considering the order…")

        // Words on an order MANTRI's turn is not on are not shown as its line.
        try await page.say(.orderChanged(order("b", "Another")), mantriWrites("Elsewhere", on: "b"))
        #expect(try await page.text("[data-round='b'] .answer p") == "MANTRI has the order")

        // The order ends: what was being written goes with it, and a late draft is not taken.
        try await page.say(mantriWrites("Nearly"), .orderChanged(order("a", "Explain the almanac", .stopped)))
        #expect(try await page.string("JSON.stringify(court.writing)") == #"{"b|":"Elsewhere"}"#)
        try await page.say(mantriWrites("Too late"))
        #expect(try await !page.bool("writingOf('a')"))
    }

    @Test func aMembersReplyGrowsInItsTaskThreadAndItsWork() async throws {
        let page = try await RepliesPage()
        try await page.say(snapshot(), acharyaWrites("The notes say the year"))
        // Not MANTRI's words: the line above the box stays MANTRI's.
        #expect(try await page.text("[data-round='a'] .answer p") == "Considering the order…")

        try await page.run("THREAD_ACTIONS.openTask('a|t'); draw()")
        #expect(try await page.text("#thread-rows [data-row='writing:t'] .who") == "ACHARYA")
        #expect(try await page.text("#thread-rows [data-row='writing:t'] .msg") == "The notes say the year")
        #expect(try await page.text("#card-body .work-step.is-writing") == "The notes say the year")

        // The task ends: its words being written are gone.
        try await page.say(.delegationChanged(task("t", on: "a", .failed)))
        #expect(try await !page.bool("$('#thread-rows [data-row=\"writing:t\"]')"))
        #expect(try await !page.bool("$('#card-body .work-step.is-writing')"))
        #expect(try await !page.bool("writingOf('a', 't')"))
    }

    @Test func settingsSayWhetherAToolsRepliesAreShownAsTheyAreWritten() async throws {
        let page = try await RepliesPage()
        try await page.say(snapshot())
        #expect(try await page.string("abilityWords(court.backends[0].abilities)").hasSuffix("; replies appear as they are written."))
        let quiet = String(decoding: try JSONEncoder().encode(abilities(streaming: false)), as: UTF8.self)
        #expect(try await page.string("abilityWords(\(quiet))").hasSuffix("; replies appear only once finished."))

        // The same words in the fallback window's settings.
        #expect(abilities(streaming: true).summary.hasSuffix("; replies appear as they are written."))
        #expect(abilities(streaming: false).summary.hasSuffix("; replies appear only once finished."))
    }
}

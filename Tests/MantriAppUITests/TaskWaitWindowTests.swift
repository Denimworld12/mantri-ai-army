import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// What a task waits on, in the shipped page fed with real court events
/// (waits.js): the Stuck card on a task gone quiet, the Sign-in card on a
/// task whose tool has nobody signed in, and the saved line under the thread.

private actor WaitCourt: CourtClient {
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
private final class WaitPage {
    let court = WaitCourt()
    let web: WebCourt

    init() async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        try await waitFor("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitFor("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        _ = try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); draw()")
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    func number(_ expression: String) async throws -> Double { try await run("return Number(\(expression))") as? Double ?? -1 }
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
    }
    func press(_ selector: String) async throws {
        try await run("document.querySelector(`\(selector)`).click(); draw()")
    }
    /// ⌘ and a number, as the keyboard sends it.
    func command(_ n: Int) async throws {
        try await run("document.dispatchEvent(new KeyboardEvent('keydown', { key: '\(n)', code: 'Digit\(n)', metaKey: true, bubbles: true })); draw()")
    }

    /// Waits for a command and takes it off the list, so the next wait is for a new one.
    func waitForCommand(_ command: CourtCommand) async throws {
        try await waitFor("\(command)") { await self.court.commands.contains(command) }
    }
    func lastCommand() async -> CourtCommand? { await court.commands.last }
}

private let ready = BackendReadiness.ready(version: "test", path: "/bin/claude")
private let now = Date()

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func tool(_ id: BackendID, _ name: String, signedIn: Bool, command: String) -> BackendStatus {
    let readiness: BackendReadiness = signedIn ? ready : .notSignedIn(version: "test", path: "/bin/\(id.rawValue)")
    return BackendStatus(
        id: id, displayName: name, readiness: readiness,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [
            AccountStatus(id: "\(id.rawValue):ordinary", backend: id, label: name, configPath: nil, readiness: readiness, signInCommand: command)
        ])
}

private let tools = [
    tool(.claude, "Claude Code", signedIn: true, command: "claude /login"),
    tool(.codex, "Codex", signedIn: false, command: "codex login"),
]

private func order(_ id: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: "Order \(id)", workspacePath: "/work/almanac", status: status, createdAt: now, endedAt: status == .running ? nil : now)
}

private func task(_ id: String, of orderID: String, by persona: PersonaID = .acharya) -> Delegation {
    Delegation(id: id, orderID: orderID, persona: persona, summary: "Task \(id)", brief: "Do it.", status: .running, startedAt: now)
}

private func snapshot(
    orders: [OrderRecord], waiting: [String] = [], stalls: [StallFlag] = [], signInWaits: [SignInWait] = [], heldWords: [HeldWords] = [],
    personas: [PersonaState] = []
) -> CourtEvent {
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: now) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle.filter { state in !personas.contains { $0.persona == state.persona } } + personas,
            readiness: ready, backends: tools, backendChoice: BackendChoice(), workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: waiting, stalls: stalls,
            keptWorktrees: [], signInWaits: signInWaits, heldWords: heldWords))
}

private let codexWait = SignInWait(
    orderID: "a", delegationID: "t1", persona: .acharya, backend: .codex, accountID: "codex:ordinary", movableTo: [.claude], since: now)
private let waitingForCodex = PersonaState(persona: .acharya, status: .waiting, detail: "Waiting for a sign-in to Codex", since: now)

@Suite(.serialized) @MainActor struct TaskWaitWindowTests {
    @Test func aTaskGoneQuietHasAStuckCardThatSaysWhatItWaitsOnAndWhatWasTried() async throws {
        let page = try await WaitPage()
        let flag = StallFlag(orderID: "a", delegationID: "t1", persona: .acharya, quietSeconds: 360, flaggedAt: now)
        let record = OrderRecord(
            order: order("a"), delegations: [task("t1", of: "a")],
            activity: [
                Activity(id: "l1", orderID: "a", persona: .acharya, delegationID: "t1", kind: .tool, text: "Bash: swift test", at: now.addingTimeInterval(-400)),
                Activity(id: "l2", orderID: "a", persona: .sarathi, delegationID: "t1", kind: .note, text: "Flagged: ACHARYA has been quiet for 6 minutes.", at: now),
                Activity(id: "l3", orderID: "a", persona: .acharya, delegationID: "t1", kind: .told, text: "Are you stuck?", at: now),
            ])
        try await page.say(snapshot(orders: [record], stalls: [flag]), .orderLoaded(record))
        // It is in the stack of what waits on the King, and opens on the task's own work.
        #expect(try await page.bool("waitingItems().some((i) => i.key === 'stall:t1')"))
        try await page.run("openWaiting('stall:t1'); draw()")
        #expect(try await page.string("ui.cardTask") == "t1")

        #expect(try await page.text("#card-ask .wait-card.stuck .kind") == "Stuck")
        #expect(try await page.text("#card-ask .wait-card.stuck h3") == "No word from ACHARYA for 6 minutes.")
        let waitsOn = try await page.text("#card-ask .wait-facts dd")
        #expect(waitsOn.hasPrefix("its command Bash: swift test to come back; it began at"))
        let tried = try await page.text("#card-ask .wait-facts dd ul")
        #expect(tried.contains("SARATHI flagged it at"))
        #expect(tried.contains("after 6 minutes without a word."))
        #expect(tried.contains("You prompted it at"))
        #expect(tried.contains("“Are you stuck?”"))
        // Its four ways out, the main one last, each with its key.
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .stuck .decision-foot button')].map((b) => b.textContent.trim()).join(' | ')")
                == "Discard ⌘4 | Hand back to MANTRI ⌘3 | Give it more time ⌘2 | Prompt it ⌘1")

        // Prompt it with nothing written asks where it stands.
        try await page.press("#card-ask .stuck [data-action=promptTask]")
        try await waitFor("a prompt") {
            if case .tellTask(let id, let text) = await page.lastCommand() { return id == "t1" && text.hasPrefix("SARATHI has heard nothing from you for 6 minutes.") }
            return false
        }
        // With the King's own words in the reply box, it sends those.
        try await page.run("ui.replies['task:t1'] = 'Skip the slow tests.'; draw()")
        #expect(try await page.text("#card-ask .stuck .note") == "Prompt it sends what you wrote in the box below the proceedings.")
        try await page.command(1)
        try await page.waitForCommand(.tellTask(delegationID: "t1", text: "Skip the slow tests."))
        #expect(try await page.string("ui.replies['task:t1']") == "")

        try await page.command(2)
        try await page.waitForCommand(.keepWaiting(orderID: "a", delegationID: "t1"))
        try await page.press("#card-ask .stuck [data-action=handBack]")
        try await page.waitForCommand(.stopTask(delegationID: "t1", intent: .giveBack))
        try await page.command(4)
        try await page.waitForCommand(.stopTask(delegationID: "t1", intent: .discard))

        // When the flag is lifted, the card goes.
        try await page.say(.stallsChanged([]))
        #expect(try await page.text("#card-ask .stuck") == "missing")
    }

    @Test func mantriGoneQuietCanBeWaitedOnOrStoppedFromItsCardAndFromItsRow() async throws {
        let page = try await WaitPage()
        let flag = StallFlag(orderID: "a", delegationID: nil, persona: .mantri, quietSeconds: 120, flaggedAt: now)
        try await page.say(snapshot(orders: [OrderRecord(order: order("a"))], stalls: [flag]))
        // MANTRI's row in the court leads to it.
        try await page.press("[data-action=openWaiting][data-value='stall:a']")
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text("#card-ask .stuck h3") == "No word from MANTRI for 2 minutes.")
        #expect(try await page.text("#card-ask .stuck .wait-facts dd") == "MANTRI's next word on this order")
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .stuck .decision-foot button')].map((b) => b.textContent.trim()).join(' | ')")
                == "Stop the order ⌘2 | Give it more time ⌘1")
        try await page.command(1)
        try await page.waitForCommand(.keepWaiting(orderID: "a", delegationID: nil))
        try await page.command(2)
        try await page.waitForCommand(.stopOrder(orderID: "a"))
    }

    @Test func aTaskWaitingForASignInHasACardInPlainWordsThatSignsInOrMovesIt() async throws {
        let page = try await WaitPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record], personas: [waitingForCodex]))
        // The wait arriving brings its card to the front, and says so.
        try await page.say(.signInWaitsChanged([codexWait]))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("ui.front") == "signin:t1")

        #expect(try await page.text("#card-ask .sign-in .kind") == "Sign-in")
        #expect(try await page.text("#card-ask .sign-in h3") == "Nobody is signed in to Codex, so ACHARYA's task waits.")
        let card = try await page.text("#card-ask .sign-in")
        #expect(card.contains("Its work so far is kept. Sign in, and ACHARYA carries on where it stopped."))
        #expect(card.contains("Sign in opens the Terminal with codex login"))
        #expect(card.contains("Or move the task to Claude Code, which is signed in."))
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .sign-in .decision-foot button')].map((b) => b.textContent.trim()).join(' | ')")
                == "Stop the task ⌘3 | Move to Claude Code ⌘2 | Sign in to Codex ⌘1")

        // It is in the stack of what waits on the King, and its order needs the King.
        #expect(try await page.bool("waitingItems().some((i) => i.key === 'signin:t1' && i.pill === 'Sign-in')"))
        #expect(try await page.string("orderWait(recordOf('a')).words") == "ACHARYA needs a sign-in to Codex")

        try await page.command(1)
        try await page.waitForCommand(.signIn(accountID: "codex:ordinary"))
        try await page.command(2)
        try await page.waitForCommand(.moveTask(delegationID: "t1", backend: .claude))
        try await page.press("#card-ask .sign-in [data-action=stopTask]")
        try await page.waitForCommand(.stopTask(delegationID: "t1", intent: nil))

        // Once the wait is over, the card goes.
        try await page.say(.signInWaitsChanged([]))
        #expect(try await page.text("#card-ask .sign-in") == "missing")
    }

    @Test func anInterruptedTaskWaitingForASignInShowsTheSignInAndNoCarryOnUntilItIsOver() async throws {
        let page = try await WaitPage()
        var interrupted = task("t1", of: "a")
        interrupted.interruptedAt = now
        let record = OrderRecord(order: order("a"), delegations: [interrupted])
        try await page.say(snapshot(orders: [record], personas: [waitingForCodex]), .orderLoaded(record))
        try await page.say(.signInWaitsChanged([codexWait]))
        #expect(try await page.string("ui.card") == "a")

        // The thread's live row says what it waits on, with no way to let it carry on that would do nothing.
        let row = "#thread-rows [data-row='working:t1']"
        #expect(try await page.text(row).contains("ACHARYA · waits for a sign-in to Codex. It carries on by itself once you sign in"))
        #expect(!(try await page.text(row).contains("Interrupted")))
        #expect(!(try await page.bool("document.querySelector(\"\(row) [data-action=carryOnTask]\")")))
        // Its record and its state word say the same.
        #expect(try await page.string("taskWait(recordOf('a'), taskOf('t1')).words") == "Needs a sign-in to Codex")
        #expect(try await page.string("taskStanding(recordOf('a'), taskOf('t1')).word") != "Interrupted")
        #expect(try await page.string("taskState(taskOf('t1')).word") != "Interrupted")

        // With the wait over and the task still interrupted, it waits for the King's word again.
        try await page.say(.signInWaitsChanged([]))
        #expect(try await page.bool("document.querySelector(\"\(row) [data-action=carryOnTask]\")"))
        #expect(try await page.string("taskState(taskOf('t1')).word") == "Interrupted")
    }

    @Test func wordsThatCannotBeTakenUpYetAreSavedAndTheLineSaysWhatTheyWaitOn() async throws {
        let page = try await WaitPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        let held = HeldWords(id: "h1", orderID: "a", delegationID: "t1", text: "Keep it to one page.", at: now)
        try await page.say(snapshot(orders: [record, OrderRecord(order: order("q"))], waiting: ["q"], personas: [waitingForCodex]), .orderLoaded(record))
        try await page.run("ACTIONS.openCard('a'); ui.cardTask = 't1'; draw()")

        // The line is there before anything is saved, and keeps its height when it fills.
        #expect(try await page.bool("$('#thread-wait').classList.contains('is-empty')"))
        let empty = try await page.number("$('#thread-wait').offsetHeight")
        #expect(empty > 0)
        // The reply box says the words are kept, and sending them says they are saved.
        try await page.say(.signInWaitsChanged([codexWait]))
        try await page.run("ACTIONS.openCard('a'); ui.cardTask = 't1'; draw()")
        #expect(try await page.string("$('#reply-text').placeholder").hasPrefix("Write to ACHARYA; it reads it when it carries on"))
        try await page.run("ui.replies['task:t1'] = 'Keep it to one page.'; sendReply()")
        try await page.waitForCommand(.tellTask(delegationID: "t1", text: "Keep it to one page."))
        try await page.say(.heldWordsChanged([held]))
        #expect(try await page.text("#thread-wait") == "Saved waits on a sign-in to Codex · ACHARYA reads it first when it carries on")
        #expect(try await page.string("$('#thread-wait').title") == "Saved. Waits on a sign-in to Codex; ACHARYA reads it first when it carries on.")
        #expect(try await page.number("$('#thread-wait').offsetHeight") == empty)
        // The words stand in the thread, marked as saved.
        #expect(try await page.text("#thread-rows [data-row='held:h1'] .tag") == "saved")
        #expect(try await page.text("#thread-rows [data-row='held:h1']").contains("Keep it to one page."))

        // Told: the line empties again.
        try await page.say(.heldWordsChanged([]), .signInWaitsChanged([]))
        #expect(try await page.bool("$('#thread-wait').classList.contains('is-empty')"))
        #expect(try await page.text("#thread-wait") == "")

        // An order still in MANTRI's queue says what it waits on and who reads it next.
        try await page.run("ACTIONS.openCard('q'); ui.cardTask = null; draw()")
        #expect(try await page.text("#thread-wait") == "Saved waits on MANTRI, busy with another order · MANTRI reads it next")
    }

    @Test func wordsForATaskBetweenTriesAreSavedEvenWhileItsMemberWorksOnAnotherTask() async throws {
        let page = try await WaitPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        let held = HeldWords(id: "h1", orderID: "a", delegationID: "t1", text: "Only chapter one.", at: now)
        let working = PersonaState(persona: .acharya, status: .working, detail: "2 tasks at work", since: now)
        try await page.say(snapshot(orders: [record], personas: [working]), .orderLoaded(record))
        try await page.run("ACTIONS.openCard('a'); ui.cardTask = 't1'; draw()")
        #expect(try await page.string("$('#reply-text').placeholder").hasPrefix("Write to ACHARYA; it reads it when it carries on") == false)

        try await page.say(.retryingTasksChanged(["t1"]))
        try await page.run("ACTIONS.openCard('a'); ui.cardTask = 't1'; draw()")
        #expect(try await page.string("$('#reply-text').placeholder").hasPrefix("Write to ACHARYA; it reads it when it carries on"))
        try await page.say(.heldWordsChanged([held]))
        #expect(try await page.text("#thread-wait") == "Saved waits on ACHARYA, starting again after an error · ACHARYA reads it first when it carries on")
    }

    @Test func aTaskWaitingForRoomOnThisMacHasACardThatSaysWhatTheMacIsShortOfAndStartsItAtTheKingsWord() async throws {
        let page = try await WaitPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a", by: .senapati)])
        try await page.say(snapshot(orders: [record]), .orderLoaded(record))
        try await page.run("ACTIONS.openCard('a'); ui.cardTask = 't1'; draw()")
        #expect(try await page.text("#card-ask .room") == "missing")

        let wait = RoomWait(
            orderID: "a", delegationID: "t1", persona: .senapati,
            short: "only 1.2 GB of memory is free, under the 2 GB it waits for", since: now)
        try await page.say(.retryingTasksChanged(["t1"]), .roomWaitsChanged([wait]))
        #expect(try await page.text("#card-ask .room .kind") == "Room")
        #expect(try await page.text("#card-ask .room h3") == "This Mac is short of room, so SENAPATI waits before it starts.")
        #expect(try await page.text("#card-ask .room .wait-facts dd") == "only 1.2 GB of memory is free, under the 2 GB it waits for")
        #expect(try await page.text("#card-ask .room").contains("It starts by itself once there is room, or start it now."))
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .room .decision-foot button')].map((b) => b.textContent.trim()).join(' | ')")
                == "Stop the task ⌘2 | Start now ⌘1")

        // What the King writes meanwhile is saved for when it starts.
        try await page.say(.heldWordsChanged([HeldWords(id: "h1", orderID: "a", delegationID: "t1", text: "Build it small.", at: now)]))
        #expect(try await page.text("#thread-wait") == "Saved waits on room on this Mac for SENAPATI to start · SENAPATI reads it first when it carries on")

        try await page.command(1)
        try await page.waitForCommand(.startWithoutRoom(delegationID: "t1"))
        try await page.command(2)
        try await page.waitForCommand(.stopTask(delegationID: "t1", intent: nil))

        // Once it has started, the card goes.
        try await page.say(.retryingTasksChanged([]), .roomWaitsChanged([]))
        #expect(try await page.text("#card-ask .room") == "missing")
    }
}

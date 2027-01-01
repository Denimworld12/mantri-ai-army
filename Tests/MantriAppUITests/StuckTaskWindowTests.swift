import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A task the court stopped trying, and a task's processes, in the shipped
/// page fed with real court events: the Held card (waits.js) and the
/// Processes tab of a task's record (record.js).

private actor HeldCourt: CourtClient {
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
private final class HeldPage {
    let court = HeldCourt()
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

private func snapshot(orders: [OrderRecord], stuck: [StuckTask] = []) -> CourtEvent {
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: now) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle, readiness: ready, backends: tools, backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: orders, runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id),
            stalls: [], keptWorktrees: [], stuckTasks: stuck))
}

private func held(
    _ why: StuckTask.Why, error: String = "API Error: 529 Overloaded.", tries: Int = 4, crashes: Int? = nil, waitUntil: Date? = nil
) -> StuckTask {
    StuckTask(
        orderID: "a", delegationID: "t1", persona: .acharya, backend: .claude, why: why, lastError: error, tries: tries,
        crashes: crashes, crashSpan: crashes == nil ? nil : 180, movableTo: [.codex], since: now, triesAgainAt: waitUntil)
}

private let facts = "[...document.querySelectorAll('#card-ask .held .wait-facts > *')].map((e) => e.textContent.trim()).join(' | ')"
private let buttons = "[...document.querySelectorAll('#card-ask .held .decision-foot button')].map((b) => b.textContent.trim()).join(' | ')"

@Suite(.serialized) @MainActor struct StuckTaskWindowTests {
    @Test func aHeldTaskHasACardNamingTheToolAndWhatItSaidWithWaitMoveAndStop() async throws {
        let page = try await HeldPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record]))
        // The hold arriving brings its card to the front.
        try await page.say(.stuckTasksChanged([held(.refused)]))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("ui.front") == "held:t1")

        #expect(try await page.text("#card-ask .held .kind") == "Held")
        #expect(try await page.text("#card-ask .held h3") == "Claude Code keeps refusing ACHARYA's task, so the task is held.")
        let card = try await page.text("#card-ask .held")
        #expect(
            try await page.string(facts)
                == "Tool | Claude Code | Last error | API Error: 529 Overloaded. | Tries | 4 tries, each answered with an error.")
        #expect(card.contains("Or move it to Codex: it starts afresh there"))
        #expect(try await page.string(buttons) == "Stop the task ⌘3 | Move to Codex ⌘2 | Wait and try again ⌘1")

        // It waits on the King in the stack, the Orders panel and the task's own record.
        #expect(try await page.bool("waitingItems().some((i) => i.key === 'held:t1' && i.pill === 'Held')"))
        #expect(try await page.string("orderWait(recordOf('a')).words") == "ACHARYA is held: Claude Code keeps failing")
        #expect(try await page.string("taskStanding(recordOf('a'), taskOf('t1')).word") == "Held")
        #expect(try await page.string("taskWait(recordOf('a'), taskOf('t1')).words") == "Held: ACHARYA keeps being refused by Claude Code")

        try await page.command(1)
        try await page.waitForCommand(.waitOnStuckTask(delegationID: "t1"))
        try await page.command(2)
        try await page.waitForCommand(.moveTask(delegationID: "t1", backend: .codex))
        try await page.press("#card-ask .held [data-action=stopTask]")
        try await page.waitForCommand(.stopTask(delegationID: "t1", intent: nil))

        // Waiting: the card says when it tries again, and there is no second wait to ask for.
        try await page.say(.stuckTasksChanged([held(.refused, waitUntil: now.addingTimeInterval(300))]))
        #expect(try await page.text("#card-ask .held").contains("Waiting. It tries again on Claude Code at"))
        #expect(try await page.bool("$('#card-ask .held [data-action=waitOnStuckTask]').hasAttribute('data-off')"))
        #expect(try await page.string("taskWait(recordOf('a'), taskOf('t1')).words") == "Held, tries Claude Code again")

        // Let go: the card goes.
        try await page.say(.stuckTasksChanged([]))
        #expect(try await page.text("#card-ask .held") == "missing")
    }

    @Test func aMemberThatKeepsCrashingAndAReplyCutOffAreEachNamedAsWhatTheyAre() async throws {
        let page = try await HeldPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record], stuck: [held(.crashing, error: "Abort trap: 6", tries: 1, crashes: 3)]))
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-ask .held h3") == "ACHARYA keeps crashing on Claude Code, so its task is held.")
        let crashing = try await page.text("#card-ask .held")
        // Crashes are counted across the member's tasks on the tool, and the card says so.
        #expect(
            try await page.string(facts)
                == "Tool | Claude Code | Last end | Abort trap: 6 | Tries | ACHARYA's sessions on Claude Code ended abruptly, without an answer from the tool, 3 times within 3 minutes, counting all its tasks there. This task had 1 try.")
        #expect(crashing.contains("Abort trap: 6"))
        #expect(try await page.bool("waitingItems().some((i) => i.key === 'held:t1' && i.title === 'keeps crashing on Claude Code')"))

        // A task whose own last try crashed is not said to keep crashing.
        try await page.say(.stuckTasksChanged([held(.crashing, error: "Abort trap: 6", tries: 2)]))
        #expect(try await page.text("#card-ask .held h3") == "ACHARYA's session on Claude Code ended abruptly on its last try, so the task is held.")
        #expect(try await page.string(facts).hasSuffix("Tries | 2 tries; the last ended abruptly, without an answer from the tool."))
        #expect(try await page.string("taskWait(recordOf('a'), taskOf('t1')).words") == "Held: ACHARYA ended abruptly on Claude Code")
        #expect(try await page.bool("waitingItems().some((i) => i.key === 'held:t1' && i.title === 'is held: Claude Code keeps failing')"))

        try await page.say(.stuckTasksChanged([held(.lengthLimit, error: "Claude's response exceeded the 32000 output token maximum.", tries: 2)]))
        #expect(try await page.text("#card-ask .held h3") == "Claude Code keeps cutting ACHARYA's reply off at its length limit, so the task is held.")
        #expect(try await page.text("#card-ask .held").contains("the reply was cut off at the tool's length limit, not refused for another reason."))
        #expect(try await page.string("taskWait(recordOf('a'), taskOf('t1')).words") == "Held: ACHARYA cut off at the length limit of Claude Code")
    }

    @Test func aTasksRecordShowsItsProcessesAndEndsWhatItLeftRunning() async throws {
        let page = try await HeldPage()
        let record = OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record]), .orderLoaded(record))
        try await page.run("ACTIONS.openCard('a'); ui.cardTask = 't1'; draw()")
        try await page.press("#task-tab-processes")
        try await page.waitForCommand(.readTaskProcesses(delegationID: "t1"))
        #expect(try await page.text("#task-panel").contains("Reading what ACHARYA's task has running"))

        let session = TaskProcess(pid: 4100, command: "/usr/local/bin/claude --agent acharya", cpuPercent: 12.5, memoryBytes: 300 * 1024 * 1024, isSession: true)
        let child = TaskProcess(pid: 4107, command: "/bin/sleep 61", cpuPercent: 0, memoryBytes: 600 * 1024)
        try await page.say(.taskProcessesRead(TaskProcesses(delegationID: "t1", isAtWork: true, processes: [session, child], readAt: now)))
        #expect(try await page.text("#task-panel .processes-head .note").hasPrefix("2 processes running for this task, read at"))
        #expect(try await page.number("document.querySelectorAll('#task-panel table.processes tbody tr').length") == 2)
        let first = try await page.string("[...document.querySelectorAll('#task-panel table.processes tbody tr td')].slice(0, 4).map((e) => e.textContent.replace(/\\s+/g, ' ').trim()).join(' | ')")
        #expect(first == "/usr/local/bin/claude --agent acharya · ACHARYA's session | 4100 | 13% | 300 MB")
        // Nothing to end while it is at work.
        #expect(try await page.bool("!$('#task-panel [data-action=endTaskProcesses]')"))
        // Read again at the King's asking.
        let reads = await page.court.commands.filter { $0 == .readTaskProcesses(delegationID: "t1") }.count
        try await page.press("#task-panel [data-action=readTaskProcesses]")
        try await waitFor("a second read") { await page.court.commands.filter { $0 == .readTaskProcesses(delegationID: "t1") }.count > reads }

        // Stopped, with one left running: the King can end it.
        let left = TaskProcess(pid: 4111, command: "node server.js", cpuPercent: 3, memoryBytes: 80 * 1024 * 1024)
        try await page.say(.taskProcessesRead(TaskProcesses(delegationID: "t1", isAtWork: false, processes: [left], readAt: now)))
        #expect(try await page.text("#task-panel .processes-head .note").hasPrefix("The task is not at work, but this process it started is still running"))
        try await page.press("#task-panel [data-action=endTaskProcesses]")
        try await page.waitForCommand(.endTaskProcesses(delegationID: "t1"))
        try await page.say(.taskProcessesRead(TaskProcesses(delegationID: "t1", isAtWork: false, processes: [], readAt: now)))
        #expect(try await page.text("#task-panel .processes-head .note").hasPrefix("Nothing this task started is running"))
        #expect(try await page.bool("!$('#task-panel table.processes')"))
    }
}

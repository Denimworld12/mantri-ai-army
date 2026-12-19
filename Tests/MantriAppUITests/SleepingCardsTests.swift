import AppKit
import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// Cards put to sleep until a chosen time (sleep.js): the choices of when, a
/// card leaving the stack and coming back marked Back with a notification,
/// and what sleeps kept across a restart, with a way to wake one now.

private let start = Date(timeIntervalSince1970: 1_790_000_000)
private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start)
}

private func task(_ id: String, of orderID: String, by persona: PersonaID = .senapati, _ summary: String = "Add the flag") -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: persona, summary: summary, brief: "Do it.", status: .running, branch: "mantri/task-\(id)",
        startedAt: start)
}

private func question(_ id: String, of orderID: String, task taskID: String, by persona: PersonaID = .senapati, _ title: String)
    -> CourtQuestion
{
    CourtQuestion(
        id: id, orderID: orderID, delegationID: taskID, persona: persona, kind: .choice, title: title,
        items: [QuestionItem(prompt: "Which?", options: [QuestionOption(label: "npm"), QuestionOption(label: "pnpm")])],
        askedAt: start.addingTimeInterval(30))
}

private func snapshot(orders: [OrderRecord]) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready,
            backends: [
                BackendStatus(
                    id: .claude, displayName: "Claude Code", readiness: ready,
                    abilities: BackendAbilities(
                        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
                        resumes: true, listsModels: false),
                    accounts: [], signInHint: "")
            ],
            backendChoice: BackendChoice(), workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [], stalls: [],
            keptWorktrees: [], asksBeforeMerging: false, waitingMerges: []))
}

/// Two orders, each with a task that asks the King something.
private let twoAsks = snapshot(orders: [
    OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")], questions: [question("q1", of: "a", task: "t1", "Which manager")]),
    OrderRecord(
        order: order("b", "Read it"), delegations: [task("t2", of: "b", by: .acharya, "Read it")],
        questions: [question("q2", of: "b", task: "t2", by: .acharya, "Which sources")]),
])

/// Takes the window's notifications, in place of the Mac's.
private final class PretendNotifier: NotificationPosting, @unchecked Sendable {
    struct Post: Equatable {
        var title, body, identifier, orderID: String
    }
    private let lock = NSLock()
    private var all: [Post] = []
    var posts: [Post] { lock.withLock { all } }

    func post(title: String, body: String, identifier: String, orderID: String) async -> Bool {
        lock.withLock { all.append(Post(title: title, body: body, identifier: identifier, orderID: orderID)) }
        return true
    }
}

private func memoryFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("sleeping-\(UUID().uuidString).json")
}

/// The page's clock for sleeping cards, set to a day and time of the Mac's own time zone (December 2026).
@MainActor private func clockAt(_ page: OpenPage, day: Int = 19, hour: Int, minute: Int = 0) async throws {
    try await page.run("sleepNow = () => new Date(2026, 11, \(day), \(hour), \(minute))")
}

private let inStack = "stack().some((i) => i.key === 'task:t1')"

@Suite(.serialized) @MainActor struct SleepingCardsTests {
    @Test func theChoicesCountFromNowAndSayWhenEachWakes() async throws {
        let page = try await OpenPage()
        func choices(_ hour: Int, _ minute: Int) async throws -> String {
            try await page.string(
                "sleepChoices(new Date(2026, 11, 19, \(hour), \(minute))).map((c) => `${c.id} ${c.words} ${c.until.getDate()} ${c.until.getHours()}:${c.until.getMinutes()}`).join(' | ')"
            )
        }
        // Early afternoon: an hour, this evening at six, tomorrow at nine.
        #expect(
            try await choices(14, 30)
                == "hour For an hour 19 15:30 | evening Until this evening 19 18:0 | morning Until tomorrow morning 20 9:0")
        // Less than an hour before six, this evening is no longer offered.
        #expect(try await choices(17, 15) == "hour For an hour 19 18:15 | morning Until tomorrow morning 20 9:0")
        // Before dawn, the morning meant is this one.
        #expect(try await choices(3, 0) == "hour For an hour 19 4:0 | evening Until this evening 19 18:0 | morning Until this morning 19 9:0")
        // When each wakes is said from now.
        try await clockAt(page, hour: 14, minute: 30)
        #expect(try await page.string("sleepWhen(new Date(2026, 11, 19, 18, 0))").hasPrefix("today at "))
        #expect(try await page.string("sleepWhen(new Date(2026, 11, 20, 9, 0))").hasPrefix("tomorrow at "))
        #expect(try await page.string("sleepWhen(new Date(2026, 11, 23, 9, 0))").hasSuffix(" at " + (try await page.string("clock(new Date(2026, 11, 23, 9, 0))"))))
        #expect(!(try await page.string("sleepWhen(new Date(2026, 11, 23, 9, 0))").hasPrefix("t")))
    }

    @Test func aCardPutToSleepLeavesTheStackAndComesBackAtItsTimeMarkedBackWithANotification() async throws {
        let notifier = PretendNotifier()
        let page = try await OpenPage(notifier: notifier)
        try await page.say(twoAsks)
        try await page.run("ui.isHeld = true; setStillness(); openWaiting('task:t1'); draw()")
        try await clockAt(page, hour: 14, minute: 30)

        // The card's head puts it to sleep, at one of the usual times.
        try await page.press(".card-top [data-action=askToSleep]")
        #expect(try await page.text("#scrim .dialog h2") == "Put this card to sleep")
        #expect(try await page.text("#scrim .dialog #dialog-text").hasPrefix("Which manager. It leaves the stack"))
        #expect(try await page.number("document.querySelectorAll('#scrim [data-action=sleepUntil]').length") == 3)
        #expect(try await page.text("#scrim [data-action=sleepUntil]").hasPrefix("For an hour today at "))
        try await page.press("#scrim [data-action=sleepUntil]")

        // It leaves the stack; the next card comes to the front.
        #expect(try await page.bool("ui.dialog === null"))
        #expect(try await page.bool("!(\(inStack))"))
        #expect(try await page.string("ui.card") == "b")
        #expect(try await page.string("$('#toast').textContent").hasPrefix("Asleep until today at "))
        // The list says what sleeps, and when it wakes.
        #expect(try await page.text("[data-action=toggleAsleep]") == "1 asleep")
        try await page.press("[data-action=toggleAsleep]")
        #expect(try await page.text(".asleep-row").hasPrefix("Decision Which manager wakes today at "))
        try await page.press("[data-action=toggleAsleep]")

        // Not yet: a minute before its time it still sleeps.
        try await clockAt(page, hour: 15, minute: 29)
        try await page.run("wakeDue()")
        #expect(try await page.bool("!(\(inStack))"))
        #expect(notifier.posts.isEmpty)

        // At its time it is back in the stack, unseen and marked Back, with a chime and a notification.
        let chimes = page.rung.filter { $0 == .waiting }.count
        try await clockAt(page, hour: 15, minute: 30)
        try await page.run("wakeDue()")
        #expect(try await page.bool(inStack))
        #expect(try await page.string("ui.back['task:t1']") == "q1")
        #expect(try await page.string("$('#toast').textContent") == "Back from sleep: Which manager")
        #expect(try await page.text(".wait-row .back-tag") == "Back")
        try await waitUntil("the notification") { !notifier.posts.isEmpty }
        #expect(
            notifier.posts == [
                .init(title: "Back from sleep · almanac", body: "Decision from SENAPATI: Which manager", identifier: "woke:task:t1", orderID: "a")
            ])
        try await waitUntil("the chime") { page.rung.filter { $0 == .waiting }.count > chimes }
        #expect(try await page.number("Object.keys(ui.sleeping).length") == 0)

        // Opened, its card says it is back.
        try await page.run("openWaiting('task:t1'); draw()")
        #expect(try await page.text(".card-top .new-tag") == "Back")
    }

    @Test func theTimerWakesACardWithNobodyTouchingTheWindow() async throws {
        let page = try await OpenPage()
        try await page.say(twoAsks)
        // The clock stands still, and the timer looks again every 50 ms in place of every minute.
        try await clockAt(page, hour: 14, minute: 30)
        try await page.run("sleepCheck = 50")
        #expect(try await page.bool("putToSleep('task:t1', new Date(2026, 11, 19, 15, 30))"))
        // The timer keeps looking, and the card sleeps on while its time has not come.
        try await page.run("await new Promise((done) => setTimeout(done, 200))")
        #expect(try await page.bool("!(\(inStack))"))
        // The clock passes its time (as when the Mac wakes from sleep): with nothing pressed, the card comes back.
        try await clockAt(page, hour: 15, minute: 31)
        try await waitUntil("the card to wake by itself") { try await page.bool(inStack) }
        #expect(try await page.string("ui.back['task:t1']") == "q1")
        // The window was free, so it comes to the front.
        #expect(try await page.string("ui.card") == "a")
    }

    @Test func aTimePickedByTheKingMustStillBeToCome() async throws {
        let page = try await OpenPage()
        try await page.say(twoAsks)
        try await page.run("openWaiting('task:t1'); draw()")
        try await clockAt(page, hour: 14, minute: 30)
        try await page.press(".card-top [data-action=askToSleep]")
        #expect(try await page.string("$('#sleep-time').value") == "2026-12-19T16:00")

        try await page.run("$('#sleep-time').value = '2026-12-19T14:00'")
        try await page.press("#scrim [data-action=sleepAtPicked]")
        #expect(try await page.text("#scrim .dialog [role=alert]") == "Pick a time that is still to come.")
        #expect(try await page.bool(inStack))

        try await page.run("$('#sleep-time').value = '2026-12-21T08:15'")
        try await page.press("#scrim [data-action=sleepAtPicked]")
        #expect(try await page.bool("ui.dialog === null"))
        #expect(try await page.bool("!(\(inStack))"))
        #expect(try await page.bool("ui.sleeping['task:t1'].until === new Date(2026, 11, 21, 8, 15).getTime()"))
    }

    @Test func choicesMadeOnACardSleepWithItAndClosingItAsksNothing() async throws {
        let page = try await OpenPage()
        try await page.say(
            snapshot(orders: [
                OrderRecord(
                    order: order("a", "Build it"), delegations: [task("t1", of: "a")],
                    questions: [question("q1", of: "a", task: "t1", "Which manager")])
            ]))
        try await page.run("openWaiting('task:t1'); draw()")
        try await page.press("[data-action=pickOption][data-value='q1|0|1']")
        #expect(try await page.number("unsentChoices().length") == 1)
        // The only card goes to sleep: it closes without asking, and what was chosen sleeps with it.
        #expect(try await page.bool("putToSleep('task:t1', new Date(Date.now() + 86400000))"))
        try await page.run("draw()")
        #expect(try await page.bool("ui.dialog === null"))
        #expect(try await page.bool("ui.card === null"))
        #expect(try await page.number("ui.answers.q1.picks[0]") == 1)
    }

    @Test func aCardThatChangesWhileItSleepsComesBackAtOnce() async throws {
        let page = try await OpenPage()
        try await page.say(twoAsks)
        #expect(try await page.bool("putToSleep('task:t1', new Date(Date.now() + 86400000))"))
        #expect(try await page.bool("!(\(inStack))"))
        var withdrawn = question("q1", of: "a", task: "t1", "Which manager")
        withdrawn.status = .withdrawn
        try await page.say(.questionChanged(withdrawn), .questionChanged(question("q3", of: "a", task: "t1", "Which manager, again")))
        #expect(try await page.bool("stack().some((i) => i.key === 'task:t1' && i.stamp === 'q3')"))
        // Nothing of it is left asleep.
        #expect(try await page.number("sleepingNow().length") == 0)
        #expect(try await page.bool("!$('[data-action=toggleAsleep]')"))
    }

    @Test func aReportPutToSleepWaitsUnreadAgainWhenItWakes() async throws {
        let page = try await OpenPage()
        let report = Report(id: "r", orderID: "c", text: "Tidied.", createdAt: start)
        try await page.say(snapshot(orders: [OrderRecord(order: order("c", "Tidy it", .reported), report: report)]))
        try await page.run("ui.unread = ['c']; draw()")
        #expect(try await page.bool("putToSleep('order:c', new Date(Date.now() + 86400000))"))
        #expect(try await page.bool("!ui.unread.includes('c')"))
        #expect(try await page.number("sleepingNow().length") == 1)

        // While the King types an order it waits unread, marked Back; with the window free it would open in front.
        try await page.run("ui.draft = 'Now this'; sleepNow = () => new Date(Date.now() + 2 * 86400000); wakeDue()")
        #expect(try await page.bool("ui.unread.includes('c')"))
        #expect(try await page.string("ui.back['order:c']") == "reported:r")
        #expect(try await page.bool("ui.card === null"))
    }

    @Test func whatSleepsIsKeptAcrossARestartAndCanBeWokenNow() async throws {
        let file = memoryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let first = try await OpenPage(memoryFile: file)
            try await first.say(twoAsks)
            #expect(try await first.bool("putToSleep('task:t1', new Date(Date.now() + 86400000))"))
            try await waitUntil("the app to keep what sleeps") { WindowMemory.read(from: file).sleeping["task:t1"] != nil }
            let kept = try #require(WindowMemory.read(from: file).sleeping["task:t1"])
            #expect(kept.stamp == "q1")
            #expect(kept.title == "Which manager")
            #expect(kept.orderID == "a")
        }

        // After a restart it still sleeps, and the list shows it with when it wakes.
        let page = try await OpenPage(memoryFile: file)
        try await page.say(twoAsks)
        #expect(try await page.bool("!(\(inStack))"))
        try await page.press("[data-action=toggleAsleep]")
        #expect(try await page.text(".asleep-row").contains("Which manager wakes tomorrow at "))

        // Woken now, its card opens, marked Back, and the app forgets it.
        try await page.press(".asleep-row [data-action=wakeNow]")
        #expect(try await page.bool(inStack))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text(".card-top .new-tag") == "Back")
        try await waitUntil("the app to forget it") { WindowMemory.read(from: file).sleeping.isEmpty }
    }

    @Test func aCardWhoseTimePassedWhileTheAppWasClosedComesBackOnceTheCourtIsHeard() async throws {
        let file = memoryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let card = SleepingCard(
            stamp: "q1", until: 1_000, title: "Which manager", pill: "Decision", kind: "decision", orderID: "a", persona: "senapati")
        WindowMemory(sleeping: ["task:t1": card]).write(to: file)

        let page = try await OpenPage(memoryFile: file)
        #expect(try await page.bool("ui.sleeping['task:t1'].stamp === 'q1'"))
        try await page.say(twoAsks)
        try await waitUntil("the card to come back") { try await page.bool("ui.back['task:t1'] === 'q1'") }
        #expect(try await page.bool(inStack))
        try await waitUntil("the app to forget it") { WindowMemory.read(from: file).sleeping.isEmpty }
    }
}

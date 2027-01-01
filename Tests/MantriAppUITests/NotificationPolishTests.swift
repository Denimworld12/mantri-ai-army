import AppKit
import CourtContract
import Foundation
import Testing
import UserNotifications

@testable import MantriAppUI

@Suite struct NotificationPresentationTests {
    @Test func inFrontNotificationsPlayTheirSoundOnlyWhenTheWindowDoesNotChime() {
        let chiming = NotificationPresentation.inFront(windowChimes: true)
        #expect(chiming.contains(.banner))
        #expect(chiming.contains(.list))
        #expect(!chiming.contains(.sound))
        #expect(NotificationPresentation.inFront(windowChimes: false).contains(.sound))
    }
}

/// What is new and what the Mac is short of (notify.js): the New mark on a
/// card, what comes while the King is away, the figure that breathes while
/// it waits on the King, and warnings of low disk and memory.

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

private func snapshot(orders: [OrderRecord], kept: [KeptWorktree] = []) -> CourtEvent {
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
            keptWorktrees: kept, asksBeforeMerging: false, waitingMerges: []))
}

/// Disks whose room the test sets, in place of the Mac's own.
private final class PretendDisks: @unchecked Sendable {
    private let lock = NSLock()
    private var rooms: [String: DiskRoom] = [:]
    /// Folders measured, newest last.
    private var asked: [String] = []

    func set(_ folder: String, _ room: DiskRoom) { lock.withLock { rooms[folder] = room } }
    var measured: [String] { lock.withLock { asked } }

    func measure(_ url: URL) -> DiskRoom? {
        lock.withLock {
            asked.append(url.path)
            return rooms[url.path]
        }
    }
}

private let GB: Int64 = 1_000_000_000
private func disk(_ free: Int64, name: String = "Macintosh HD", volume: String = "/") -> DiskRoom {
    DiskRoom(volume: volume, name: name, free: free, total: 500 * GB)
}

@Suite(.serialized) @MainActor struct NotificationPolishTests {
    // MARK: New, and away

    @Test func whatComesWhileTheKingIsAwayStaysNewAndEachCardIsMarkedNewOnce() async throws {
        let page = try await OpenPage()
        let first = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        let second = OrderRecord(order: order("b", "Read it"), delegations: [task("t2", of: "b", by: .acharya, "Read it")])
        try await page.say(snapshot(orders: [first, second]))
        try await page.run("ui.isHeld = true; setStillness()")

        // The app goes to the background.
        page.web.appActivityChanged(isActive: false)
        #expect(page.web.isAway)
        try await waitUntil("the page to hear the King is away") { try await page.bool("ui.isAway") }

        // A question comes to the front, but nobody is there to see it: it stays new, and says so.
        try await page.say(.questionChanged(question("q1", of: "a", task: "t1", "Which manager")))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.bool("!isSeen(waitingItems()[0])"))
        #expect(try await page.text(".card-top .new-tag") == "New")
        // Another waits behind it, new as well.
        try await page.say(.questionChanged(question("q2", of: "b", task: "t2", by: .acharya, "Which sources")))
        #expect(try await page.text(".card-top .new-pill") == "1 unseen")

        // Back: told how many came meanwhile. The card in front is seen now, and still says New while it stays.
        page.web.appActivityChanged(isActive: true)
        try await waitUntil("the page to hear the King is back") { try await page.bool("!ui.isAway") }
        #expect(try await page.string("$('#toast').textContent") == "2 new while you were away")
        #expect(try await page.string("ui.seen['task:t1']") == "q1")
        #expect(try await page.text(".card-top .new-tag") == "New")
        #expect(try await page.text(".card-top .new-pill") == "1 unseen")

        // The N unseen pill shows the next new card, once.
        try await page.press(".card-top .new-pill")
        try await page.run("draw()")
        #expect(try await page.string("ui.card") == "b")
        #expect(try await page.text(".card-top .new-tag") == "New")
        #expect(try await page.bool("!$('.card-top .new-pill')"))
        // Paged back, the first is no longer new.
        try await page.command("[", code: "BracketLeft", shift: true)
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.bool("!$('.card-top .new-tag')"))
        try await page.command("]", code: "BracketRight", shift: true)
        #expect(try await page.bool("!$('.card-top .new-tag')"))

        // Something new on the card in front marks it New again.
        var withdrawn = question("q2", of: "b", task: "t2", by: .acharya, "Which sources")
        withdrawn.status = .withdrawn
        try await page.say(
            .questionChanged(withdrawn), .questionChanged(question("q3", of: "b", task: "t2", by: .acharya, "Which sources, again")))
        #expect(try await page.text(".card-top .new-tag") == "New")
    }

    @Test func aReportThatComesWhileTheKingIsAwayWaitsNewInsteadOfOpening() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("c", "Tidy it"), delegations: [task("t3", of: "c")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        page.web.windowMinimized(true)
        #expect(page.web.isAway)
        try await waitUntil("the page to hear the King is away") { try await page.bool("ui.isAway") }

        try await page.say(.reportArrived(Report(id: "r", orderID: "c", text: "Tidied.", createdAt: start)), .orderChanged(order("c", "Tidy it", .reported)))
        #expect(try await page.bool("ui.card === null"))
        #expect(try await page.string("ui.unread") == "c")
        #expect(try await page.text("#lines .says p").hasPrefix("The report is ready: Tidy it"))

        page.web.windowMinimized(false)
        try await waitUntil("the page to hear the King is back") { try await page.bool("!ui.isAway") }
        #expect(try await page.string("$('#toast').textContent") == "1 new while you were away")
        // Opened, it is marked New.
        try await page.press("#lines .says .button")
        try await page.run("draw()")
        #expect(try await page.text(".card-top .new-tag") == "New")
    }

    @Test func nothingIsSaidOnComingBackWhenNothingCame() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: []))
        try await page.run("$('#toast').textContent = ''")
        page.web.appActivityChanged(isActive: false)
        try await waitUntil("the page to hear the King is away") { try await page.bool("ui.isAway") }
        page.web.appActivityChanged(isActive: true)
        try await waitUntil("the page to hear the King is back") { try await page.bool("!ui.isAway") }
        #expect(try await page.string("$('#toast').textContent") == "")
    }

    // MARK: The breathing ring

    @Test func aFigureThatWaitsOnTheKingBreathesAndItsRowBreathesWithIt() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Build it"), delegations: [task("t1", of: "a"), task("t2", of: "a", by: .acharya, "Read it")],
            questions: [question("q1", of: "a", task: "t1", "Which manager")])
        try await page.say(snapshot(orders: [record]))
        try await page.takeTheClock()

        // SENAPATI waits on the King: its own look, a breathing diamond; ACHARYA works on.
        #expect(try await page.string("cast.find((x) => x.id === 't1').state") == "ask")
        #expect(try await page.string("cast.find((x) => x.id === 't1').word") == "Awaits your word")
        #expect(try await page.lookOf(body: "t1") == "ask")
        #expect(try await page.lookOf(body: "t2") == "work")
        #expect(try await page.string("LOOK_MARKS.ask") == "diamond")
        // Its row in the list of what awaits your word breathes in the same colour.
        #expect(try await page.bool("$('#lines .wait-row .dot').classList.contains('breathes')"))
        #expect(try await page.bool("$('#lines .wait-row .dot').classList.contains('cyan')"))
        #expect(try await page.string("getComputedStyle($('#lines .wait-row .dot')).animationName") == "asks-breath")
        // The court goes on drawing it.
        #expect(try await page.picturesInASecond() > 0)

        // Its details say so, with the mark of a decision.
        try await page.run("ACTIONS.showDetails('t1'); draw()")
        #expect(try await page.string("$('#details [data-mark]').dataset.mark") == "diamond")

        // Held still, nothing breathes.
        try await page.run("ui.isHeld = true; setStillness(); draw()")
        #expect(try await page.string("getComputedStyle($('#lines .wait-row .dot')).animationName") == "none")

        // Answered, it goes back to work.
        var answered = question("q1", of: "a", task: "t1", "Which manager")
        answered.status = .answered
        try await page.say(.questionChanged(answered))
        #expect(try await page.lookOf(body: "t1") == "work")
    }

    // MARK: Disk and memory

    @Test func lowDiskAndMemoryAreToldAboveEverythingAndComeBackOnlyWorse() async throws {
        let disks = PretendDisks()
        disks.set("/records", disk(6 * GB))
        disks.set("/work/almanac", disk(6 * GB))
        let watch = MachineWatch(tasksFolder: URL(fileURLWithPath: "/records"), measure: { disks.measure($0) })
        let kept = KeptWorktree(
            delegationID: "t9", orderID: "a", persona: .senapati, summary: "Write a README", status: .stopped, path: "/kept/t9",
            branch: "mantri/task-t9", endedAt: start)
        let page = try await OpenPage(machine: watch)
        try await page.say(snapshot(orders: [], kept: [kept]))
        // The working folder the court names is measured too; both are on one disk, said once.
        #expect(disks.measured.contains("/work/almanac"))
        try await waitUntil("the warning") { try await page.bool("$('#window-state .machine')") }
        #expect(try await page.number("document.querySelectorAll('#window-state .machine').length") == 1)
        #expect(try await page.text("#window-state .machine h2") == "Macintosh HD is running low on room")
        #expect(
            try await page.text("#window-state .machine p")
                == "6.0 GB free of 500 GB. Each task works in its own copy of your folder, and copies need room. "
                + "Kept folders you no longer need can be removed in Settings.")
        #expect(try await page.bool("!$('#window-state .machine').classList.contains('red')"))
        // It is shown over a card too.
        #expect(try await page.canUse("$('#window-state .machine [data-state=putMachineAway]')"))

        // Kept folders opens them in Settings.
        try await page.press("#window-state .machine [data-state=openKeptFolders]")
        #expect(try await page.string("ui.page") == "kept")
        try await page.run("ACTIONS.closePage(); draw()")

        // Put away, it stays away while it is no worse.
        try await page.press("#window-state .machine [data-state=putMachineAway]")
        #expect(try await page.bool("!$('#window-state .machine')"))
        disks.set("/records", disk(5 * GB))
        disks.set("/work/almanac", disk(5 * GB))
        watch.check()
        try await page.run("draw()")
        #expect(try await page.bool("!$('#window-state .machine')"))

        // Worse, it comes back, red.
        disks.set("/records", disk(GB + GB / 2))
        disks.set("/work/almanac", disk(GB + GB / 2))
        watch.check()
        try await waitUntil("the warning to come back") { try await page.bool("$('#window-state .machine.red')") }
        #expect(try await page.text("#window-state .machine h2") == "Macintosh HD is nearly full")
        #expect(try await page.text("#window-state .machine p").hasPrefix("1.5 GB free of 500 GB. A new task may fail for want of room."))

        // Memory pressed: a warning of its own.
        watch.memoryPressed(.warning)
        try await waitUntil("the memory warning") { try await page.bool("$('[data-machine=memory]')") }
        #expect(try await page.text("[data-machine=memory] h2") == "This Mac is short of memory")
        watch.memoryPressed(.critical)
        try await waitUntil("the memory to be out") { try await page.bool("$('[data-machine=memory].red')") }
        #expect(try await page.text("[data-machine=memory] h2") == "This Mac is out of memory")

        // Room again, and memory eased: the warnings go.
        disks.set("/records", disk(80 * GB))
        disks.set("/work/almanac", disk(80 * GB))
        watch.memoryPressed(.normal)
        try await waitUntil("the warnings to go") { try await page.bool("!$('#window-state .machine')") }
        #expect(try await page.bool("$('#window-state').hidden"))
    }

    @Test func aPageLoadedAgainIsToldWhatTheMacIsShortOf() async throws {
        let disks = PretendDisks()
        disks.set("/records", disk(GB))
        let watch = MachineWatch(tasksFolder: URL(fileURLWithPath: "/records"), measure: { disks.measure($0) })
        let page = try await OpenPage(machine: watch)
        try await waitUntil("the warning") { try await page.bool("$('#window-state .machine.red')") }
        try await page.run("window.isOldPage = true")
        page.web.tryAgain()
        // A new page knows nothing of the old one's warnings: it is told again as soon as it is ready.
        try await waitUntil("the warning on the new page") {
            (try? await page.bool("!window.isOldPage && $('#window-state .machine.red')")) ?? false
        }
        #expect(try await page.text("#window-state .machine h2") == "Macintosh HD is nearly full")
    }

    @Test func eachDiskShortOfRoomIsSaidOnceWithAllItHolds() {
        let rooms: [(DiskRoom, String)] = [
            (disk(3 * GB), "tasks"), (disk(3 * GB), "folder"), (disk(GB, name: "Work", volume: "/Volumes/Work"), "folder"),
            (disk(90 * GB, name: "Big", volume: "/Volumes/Big"), "folder"),
        ]
        let strain = MachineWatch.strain(of: rooms, memory: "warning")
        #expect(
            strain.disks == [
                MachineStrain.Disk(name: "Macintosh HD", free: 3 * GB, total: 500 * GB, isNearlyFull: false, holds: ["tasks", "folder"]),
                MachineStrain.Disk(name: "Work", free: GB, total: 500 * GB, isNearlyFull: true, holds: ["folder"]),
            ])
        #expect(strain.memory == "warning")
        #expect(MachineWatch.strain(of: [(disk(50 * GB), "tasks")], memory: nil) == MachineStrain())
    }

    @Test func theRealDiskIsMeasuredFromAFolderThatIsNotThereYet() throws {
        let room = try #require(MachineWatch.room(at: FileManager.default.temporaryDirectory.appendingPathComponent("not-made-\(UUID())/worktrees")))
        #expect(room.total > 0)
        #expect(room.free > 0 && room.free <= room.total)
        #expect(!room.name.isEmpty)
    }
}

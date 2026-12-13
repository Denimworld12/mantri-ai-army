import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite struct CourtStoreTests {
    private let folder: URL
    private var databaseURL: URL { folder.appendingPathComponent("court.sqlite") }

    init() throws {
        folder = try TestSupport.temporaryFolder()
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func everythingUnderAnOrderSurvivesReopening() throws {
        let order = Order(
            id: "o1", text: "Build \"it\" — सब कुछ", workspacePath: "/work", status: .reported,
            createdAt: date(100), endedAt: date(200))
        let delegation = Delegation(
            id: "d1", orderID: "o1", persona: .acharya, summary: "Plan", brief: "Plan it",
            status: .completed, result: "The plan", startedAt: date(110), endedAt: date(120))
        let activity = Activity(id: "a1", orderID: "o1", persona: .senapati, kind: .tool, text: "Write: a.txt", at: date(130))
        let report = Report(id: "r1", orderID: "o1", text: "My King, it is done.", createdAt: date(200))

        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(order)
            try store.save(delegation)
            try store.save(activity)
            try store.save(report)
        }

        let records = try CourtStore(url: databaseURL).loadRecords()
        #expect(records == [OrderRecord(order: order, delegations: [delegation], activity: [activity], report: report)])
    }

    @Test func aTimeReadBackEqualsTheTimeWritten() throws {
        // A real clock reading, with all its fractional bits.
        let now = Date()
        let store = try CourtStore(url: databaseURL)
        try store.save(Order(id: "o1", text: "Go", workspacePath: "/work", status: .reported, createdAt: now, endedAt: now))
        try store.save(Activity(id: "a1", orderID: "o1", persona: .mantri, kind: .said, text: "x", at: now))
        let record = try #require(try store.loadRecords().first)
        #expect(record.order.createdAt == now)
        #expect(record.order.endedAt == now)
        #expect(record.activity.first?.at == now)
    }

    @Test func savingAgainUpdatesStatusInPlace() throws {
        let store = try CourtStore(url: databaseURL)
        var order = Order(id: "o1", text: "Go", workspacePath: "/work", status: .running, createdAt: date(1))
        try store.save(order)
        order.status = .failed
        order.failure = "It broke"
        order.endedAt = date(5)
        try store.save(order)

        let records = try store.loadRecords()
        #expect(records.map(\.order) == [order])
    }

    @Test func ordersComeBackOldestFirst() throws {
        let store = try CourtStore(url: databaseURL)
        for (id, at) in [("late", 30.0), ("early", 10.0), ("middle", 20.0)] {
            try store.save(Order(id: id, text: id, workspacePath: "/work", status: .reported, createdAt: date(at)))
        }
        #expect(try store.loadRecords().map(\.id) == ["early", "middle", "late"])
    }

    @Test func ordersLeftRunningAreClosedAsStopped() throws {
        let store = try CourtStore(url: databaseURL)
        try store.save(Order(id: "done", text: "a", workspacePath: "/work", status: .reported, createdAt: date(1)))
        try store.save(Order(id: "cut", text: "b", workspacePath: "/work", status: .running, createdAt: date(2)))
        try store.save(
            Delegation(
                id: "d", orderID: "cut", persona: .senapati, summary: "s", brief: "b", status: .running,
                startedAt: date(3)))

        #expect(try store.closeInterruptedOrders(at: date(9), reason: "The app closed.") == 1)
        #expect(try store.closeInterruptedOrders(at: date(9), reason: "The app closed.") == 0)

        let records = try store.loadRecords()
        #expect(records[0].order.status == .reported)
        #expect(records[1].order.status == .stopped)
        #expect(records[1].order.failure == "The app closed.")
        #expect(records[1].order.endedAt == date(9))
        #expect(records[1].delegations.first?.status == .stopped)
    }

    @Test func eachWorkingFolderKeepsItsOwnConversation() throws {
        let store = try CourtStore(url: databaseURL)
        #expect(try store.sessionID(forWorkspace: "/a") == nil)
        try store.saveSessionID("one", forWorkspace: "/a", at: date(1))
        try store.saveSessionID("two", forWorkspace: "/b", at: date(1))
        try store.saveSessionID("three", forWorkspace: "/a", at: date(2))
        #expect(try store.sessionID(forWorkspace: "/a") == "three")
        #expect(try store.sessionID(forWorkspace: "/b") == "two")
        try store.forgetSession(forWorkspace: "/a")
        #expect(try store.sessionID(forWorkspace: "/a") == nil)
    }

    @Test func theWorkingFolderIsRemembered() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            #expect(try store.workspacePath == nil)
            try store.setWorkspacePath("/first")
            try store.setWorkspacePath("/second")
        }
        #expect(try CourtStore(url: databaseURL).workspacePath == "/second")
    }

    @Test func recordsFromANewerAppAreNotOpened() throws {
        do {
            let database = try SQLiteDatabase(url: databaseURL)
            try database.execute("PRAGMA user_version = 99")
        }
        #expect(throws: SQLiteError.self) { try CourtStore(url: databaseURL) }
    }
}

@Suite struct SupervisorTests {
    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    /// `#expect` cannot call a mutating method, so each step is taken first and checked after.
    private func check(_ supervisor: inout Supervisor, at seconds: TimeInterval) -> StallFlag? {
        supervisor.check(at: date(seconds))
    }

    private func noteEvent(_ supervisor: inout Supervisor, at seconds: TimeInterval) -> Bool {
        supervisor.noteEvent(at: date(seconds))
    }

    @Test func aQuietTaskIsFlaggedOnceAfterTheLimit() {
        var supervisor = Supervisor(stallAfter: 60)
        supervisor.begin(orderID: "o1", at: date(0))
        let early = check(&supervisor, at: 59)
        #expect(early == nil)

        let flag = check(&supervisor, at: 61)
        #expect(flag == StallFlag(orderID: "o1", quietSeconds: 61, flaggedAt: date(61)))
        #expect(supervisor.running?.flag == flag)
        let again = check(&supervisor, at: 120)
        #expect(again == nil)
    }

    @Test func aSignOfLifeResetsTheClockAndClearsTheFlag() {
        var supervisor = Supervisor(stallAfter: 60)
        supervisor.begin(orderID: "o1", at: date(0))
        let clearedNothing = noteEvent(&supervisor, at: 50)
        #expect(!clearedNothing)
        let notYet = check(&supervisor, at: 100)
        #expect(notYet == nil)

        let flagged = check(&supervisor, at: 111)
        #expect(flagged != nil)
        let cleared = noteEvent(&supervisor, at: 112)
        #expect(cleared)
        #expect(supervisor.running?.flag == nil)
        let quietAgainTooSoon = check(&supervisor, at: 113)
        #expect(quietAgainTooSoon == nil)
        let flaggedAgain = check(&supervisor, at: 172)
        #expect(flaggedAgain != nil)
    }

    @Test func nothingIsFlaggedWhenNothingRuns() {
        var supervisor = Supervisor(stallAfter: 1)
        let idle = check(&supervisor, at: 100)
        #expect(idle == nil)
        let cleared = noteEvent(&supervisor, at: 100)
        #expect(!cleared)
        supervisor.begin(orderID: "o1", at: date(0))
        supervisor.end()
        let afterEnd = check(&supervisor, at: 100)
        #expect(afterEnd == nil)
    }
}

@Suite struct WorkspaceTests {
    @Test func aRealFolderIsAcceptedAndResolved() throws {
        let folder = try TestSupport.temporaryFolder()
        let link = folder.deletingLastPathComponent().appendingPathComponent("mantri-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(try Workspace.validated(path: link.path).path == folder.path)
    }

    @Test func aMissingFolderAndAFileAreRefused() throws {
        let folder = try TestSupport.temporaryFolder()
        let missing = folder.appendingPathComponent("nope").path
        #expect(throws: Workspace.Problem.missing(missing)) { try Workspace.validated(path: missing) }

        let file = folder.appendingPathComponent("file.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: Workspace.Problem.notAFolder(file.path)) { try Workspace.validated(path: file.path) }
    }
}

@Suite struct DispatchTests {
    @Test func theNotificationBodyIsOnePlainShortParagraph() {
        #expect(Dispatch.body(for: "My King,\n\n**Done.** See `todo.py`.") == "My King, Done. See todo.py.")
        let long = Dispatch.body(for: String(repeating: "word ", count: 100))
        #expect(long.count == Dispatch.bodyLimit)
        #expect(long.hasSuffix("…"))
    }
}

@Suite struct ContractTests {
    @Test func commandsAndEventsSurviveBeingSentAsJSON() throws {
        let commands: [CourtCommand] = [
            .refresh, .checkClaude, .chooseWorkspace(path: "/work"), .issueOrder(text: "Go"), .stopOrder(orderID: "o1"),
        ]
        let decodedCommands = try JSONDecoder().decode([CourtCommand].self, from: JSONEncoder().encode(commands))
        #expect(decodedCommands == commands)

        let at = Date(timeIntervalSince1970: 1000)
        let events: [CourtEvent] = [
            .claudeChanged(.ready(version: "1", path: "/c")),
            .claudeChanged(.notSignedIn(version: "1", path: "/c")),
            .workspaceChanged(path: nil),
            .personaChanged(PersonaState(persona: .sarathi, status: .flagged, detail: "Quiet", since: at)),
            .orderChanged(Order(id: "o", text: "t", workspacePath: "/w", status: .running, createdAt: at)),
            .activity(Activity(id: "a", orderID: "o", persona: .acharya, kind: .said, text: "x", at: at)),
            .reportArrived(Report(id: "r", orderID: "o", text: "My King", createdAt: at)),
            .stallChanged(StallFlag(orderID: "o", quietSeconds: 120, flaggedAt: at)),
            .stallChanged(nil),
            .notice("n"),
        ]
        let decodedEvents = try JSONDecoder().decode([CourtEvent].self, from: JSONEncoder().encode(events))
        #expect(decodedEvents == events)
    }
}

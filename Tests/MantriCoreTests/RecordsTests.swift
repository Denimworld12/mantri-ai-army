import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What the court keeps and for how long: ended orders removed at launch
/// once older than the King keeps them, every order deleted at once, the
/// court reset, and the account MANTRI and the members go to first.
@Suite(.removesItsFolders) struct RecordsTests {
    private let fixture: CourtFixture
    private var records: URL { fixture.records }
    private let day: TimeInterval = 24 * 3600

    init() throws {
        fixture = try CourtFixture()
    }

    private var store: CourtStore {
        get throws { try CourtStore(url: records.appendingPathComponent("court.sqlite")) }
    }

    private func ended(_ id: String, daysAgo: Double, status: OrderStatus = .reported) -> Order {
        let at = Date().addingTimeInterval(-daysAgo * day)
        return Order(
            id: id, text: id, workspacePath: fixture.workspace.path, status: status, createdAt: at.addingTimeInterval(-60),
            endedAt: status == .running || status == .setAside ? nil : at)
    }

    /// Files kept with an order, as the court keeps them.
    private func keepFile(for orderID: String) throws -> URL {
        let files = AttachmentStore(folder: records.appendingPathComponent("attachments", isDirectory: true))
        try files.keep([OrderAttachment(name: "notes.txt", kind: .file, mimeType: "text/plain", data: Data("hi".utf8))], for: orderID)
        return files.folder(of: orderID)
    }

    // MARK: - Keeping ended orders

    @Test func endedOrdersOlderThanTheKingKeepsThemAreRemovedAtLaunchWithTheirFiles() async throws {
        let kept = records.appendingPathComponent("worktrees/t-kept")
        do {
            let store = try store
            try store.save(ended("old", daysAgo: 40))
            try store.save(ended("old-failed", daysAgo: 31, status: .failed))
            try store.save(ended("recent", daysAgo: 5))
            try store.save(ended("old-running", daysAgo: 40, status: .running))
            try store.save(ended("old-aside", daysAgo: 40, status: .setAside))
            // An old order whose task's folder is still kept aside: its work was never brought in.
            try store.save(ended("old-with-folder", daysAgo: 40))
            try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
            try store.save(
                Delegation(
                    id: "t-kept", orderID: "old-with-folder", persona: .senapati, summary: "s", brief: "b", status: .stopped,
                    folder: kept.path, branch: "mantri/task-t-kept", startedAt: Date().addingTimeInterval(-41 * day)),
                worktreeRoot: kept.path)
            try store.setSetting(CourtCore.keepForKey, "30")
        }
        let files = try keepFile(for: "old")
        let recentFiles = try keepFile(for: "recent")

        let (core, log) = try await fixture.core()
        let left = try await log.snapshot(from: core).orders.map(\.id)
        #expect(Set(left) == ["recent", "old-running", "old-aside", "old-with-folder"])
        #expect(!FileManager.default.fileExists(atPath: files.path))
        #expect(FileManager.default.fileExists(atPath: recentFiles.path))
        #expect(try await log.snapshot(from: core).keepForDays == 30)
        #expect(await core.shutdown())
    }

    @Test func withNoSpanChosenEveryEndedOrderIsKept() async throws {
        try store.save(ended("ancient", daysAgo: 4000))
        let (core, log) = try await fixture.core()
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.map(\.id) == ["ancient"])
        #expect(snapshot.keepForDays == nil)
        #expect(await core.shutdown())
    }

    @Test func theSpanIsKeptAndTakesEffectAtTheNextLaunch() async throws {
        try store.save(ended("old", daysAgo: 100))
        do {
            let (core, log) = try await fixture.core()
            await core.send(.setKeepFor(days: 0))
            try await TestSupport.eventually { await log.settingRefusals.contains { $0.contains("1 to 3650 days") } }
            await core.send(.setKeepFor(days: 90))
            _ = try await log.first { event -> Bool? in
                if case .keepForChanged(let days) = event, days == 90 { return true }
                return nil
            }
            // Not before the next launch.
            #expect(try await log.snapshot(from: core).orders.map(\.id) == ["old"])
            #expect(await core.shutdown())
        }
        do {
            let (core, log) = try await fixture.core()
            #expect(try await log.snapshot(from: core).orders.isEmpty)
            await core.send(.setKeepFor(days: nil))
            _ = try await log.first { event -> Bool? in
                if case .keepForChanged(nil) = event { return true }
                return nil
            }
            #expect(try await log.snapshot(from: core).keepForDays == nil)
            #expect(await core.shutdown())
        }
    }

    // MARK: - Deleting every order

    @Test func deletingEveryOrderRemovesTheRecordsFilesAndTheToolsConversationsButNotTheirSignIns() async throws {
        let (core, log) = try await fixture.readyCore()
        fixture.backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Say hello"))
        let orderID = try await log.order(.reported).id
        let files = try keepFile(for: orderID)
        let codexHome = records.appendingPathComponent("codex-homes/codex_ordinary")
        let conversation = codexHome.appendingPathComponent("sessions/2026/12/19/rollout-1.jsonl")
        try FileManager.default.createDirectory(at: conversation.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: conversation)
        try Data("{}".utf8).write(to: codexHome.appendingPathComponent("history.jsonl"))
        try Data("{}".utf8).write(to: codexHome.appendingPathComponent("auth.json"))
        let copilotState = records.appendingPathComponent("copilot-homes/copilot_ordinary/session-state/s-1")
        try FileManager.default.createDirectory(at: copilotState, withIntermediateDirectories: true)
        await core.send(.addDirection(text: "Use pnpm"))
        #expect(try store.sessionID(forWorkspace: fixture.workspace.path) != nil)
        try store.addNews(
            CourtStore.FolderNews(
                id: "news-1", workspacePath: fixture.workspace.path, text: "Work from a removed order was merged.",
                createdAt: Date()))

        await core.send(.deleteAllContent)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.isEmpty)
        #expect(try store.endedOrders().isEmpty)
        // MANTRI's conversation held the deleted orders' words: its next order starts a new one.
        #expect(try store.sessionID(forWorkspace: fixture.workspace.path) == nil)
        #expect(try store.waitingNews(inWorkspace: fixture.workspace.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: files.path))
        #expect(!FileManager.default.fileExists(atPath: conversation.path))
        #expect(!FileManager.default.fileExists(atPath: codexHome.appendingPathComponent("history.jsonl").path))
        #expect(!FileManager.default.fileExists(atPath: copilotState.path))
        // The tool's link to the King's sign-in stays, so a sign-in it refreshed is never lost.
        #expect(FileManager.default.fileExists(atPath: codexHome.appendingPathComponent("auth.json").path))
        // Settings and directions stay.
        #expect(snapshot.workspacePath == fixture.workspace.path)
        #expect(snapshot.standing?.directions.map(\.text) == ["Use pnpm"])
        try await TestSupport.eventually { await log.notices.contains("1 order deleted, with everything kept for it.") }
        #expect(await core.shutdown())
    }

    @Test func nothingIsDeletedWhileAnOrderIsRunningOrSetAside() async throws {
        try store.save(ended("done", daysAgo: 1))
        try store.save(ended("aside", daysAgo: 1, status: .setAside))
        do {
            let (core, log) = try await fixture.readyCore()
            await core.send(.deleteAllContent)
            await core.send(.resetEverything)
            try await TestSupport.eventually { await log.notices.filter { $0.contains("set aside") }.count == 2 }
            #expect(Set(try await log.snapshot(from: core).orders.map(\.id)) == ["done", "aside"])
            #expect(await core.shutdown())
        }
        try store.deleteOrder(id: "aside")

        let (core, log) = try await fixture.readyCore()
        // MANTRI's turn is left open, so the order keeps running.
        fixture.backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Keep at it"))
        _ = try await log.first { event -> Bool? in
            if case .orderChanged(let order) = event, order.status == .running { return true }
            return nil
        }
        await core.send(.deleteAllContent)
        try await TestSupport.eventually { await log.notices.contains { $0.contains("an order is running") } }
        #expect(try await log.snapshot(from: core).orders.count == 2)
        #expect(await core.shutdown())
    }

    @Test func nothingIsDeletedWhileWorkWaitsForTheSeal() async throws {
        let folder = records.appendingPathComponent("worktrees/t-held")
        do {
            let store = try store
            try store.save(ended("held", daysAgo: 1))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try store.save(
                Delegation(
                    id: "t-held", orderID: "held", persona: .senapati, summary: "s", brief: "b", status: .completed,
                    folder: folder.path, branch: "mantri/task-t-held", startedAt: Date().addingTimeInterval(-day)),
                worktreeRoot: folder.path)
            try store.saveWaitingMerge(
                delegationID: "t-held", orderID: "held", commit: "c", files: [], checked: [], notChecked: [], at: Date())
        }
        let (core, log) = try await fixture.readyCore()
        await core.send(.deleteAllContent)
        await core.send(.resetEverything)
        try await TestSupport.eventually { await log.notices.filter { $0.contains("waiting for your seal") }.count == 2 }
        #expect(try await log.snapshot(from: core).orders.map(\.id) == ["held"])
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(await core.shutdown())
    }

    @Test func anOrderThatCannotBeDeletedKeepsWhatItSharesWithTheOthers() async throws {
        let (core, log) = try await fixture.readyCore()
        fixture.backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Say hello"))
        let orderID = try await log.order(.reported).id
        let files = try keepFile(for: orderID)
        let history = records.appendingPathComponent("codex-homes/codex_ordinary/history.jsonl")
        try FileManager.default.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: history)
        // The records refuse to let this order go.
        try store.database.execute(
            "CREATE TRIGGER keep_it BEFORE DELETE ON orders WHEN OLD.id = '\(orderID)' BEGIN SELECT RAISE(ABORT, 'kept'); END")

        await core.send(.deleteAllContent)
        try await TestSupport.eventually { await log.notices.contains { $0.contains("kept") } }
        #expect(try await log.snapshot(from: core).orders.map(\.id) == [orderID])
        #expect(FileManager.default.fileExists(atPath: files.path))
        #expect(FileManager.default.fileExists(atPath: history.path))
        #expect(try store.sessionID(forWorkspace: fixture.workspace.path) != nil)
        #expect(await !log.notices.contains { $0.contains("deleted, with everything") })
        #expect(await core.shutdown())
    }

    // MARK: - What goes out from this Mac

    /// The README's table, as the Records page shows it too (a window test holds the two together).
    private func goesOut() throws -> [[String]] {
        let readme = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        let section = try #require(text.components(separatedBy: "#### What goes out from this Mac").dropFirst().first)
        return section.components(separatedBy: "\n").drop { !$0.hasPrefix("| What") }.dropFirst(2).prefix { $0.hasPrefix("|") }.map { row in
            row.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    @Test func everyMemberThatMayReadTheWebIsNamedInWhatGoesOut() throws {
        let court = try CourtDefinition.load(from: CourtDefinition.bundledDirectory())
        let readers = court.personas.filter { $0.abilities.contains(.web) }.map(\.info.name)
        #expect(!readers.isEmpty)
        let web = try #require(try goesOut().first { $0[0].contains("Web searches") })
        for name in readers { #expect(web[2].contains(name), "\(name) may read the web") }
    }

    @Test func theAccountsAreSaidToBeCheckedEachTimeTheCourtChecksThem() throws {
        // As the court opens, when an account is added, after a sign-in, and when the King asks.
        let checks = try #require(try goesOut().first { $0[0].hasPrefix("Checks of each account") })
        for moment in ["As MANTRI opens", "add an account", "signing in", "Check again"] {
            #expect(checks[2].contains(moment), "\(moment)")
        }
    }

    // MARK: - Resetting the court

    @Test func resetPutsTheCourtBackAsItWasFirstOpened() async throws {
        let (core, log) = try await fixture.readyCore()
        fixture.backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Say hello"))
        _ = try await log.order(.reported)
        await core.send(.addAccount(backend: .claude, label: "Work", configPath: records.appendingPathComponent("work").path))
        await core.send(.addDirection(text: "Use pnpm"))
        await core.send(.saveTemplate(name: "Hello", text: "Say hello"))
        await core.send(.setKeepFor(days: 30))
        await core.send(.allowToolSwitching(allowed: false))
        #expect(try store.addedAccounts().count == 1)

        await core.send(.resetEverything)
        _ = try await log.first { event -> Bool? in
            if case .courtReset = event { return true }
            return nil
        }
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.isEmpty)
        #expect(snapshot.workspacePath == nil)
        #expect(snapshot.keepForDays == nil)
        #expect(snapshot.backendChoice == BackendChoice())
        #expect(snapshot.backends.flatMap(\.accounts).map(\.id) == ["claude:ordinary"])
        #expect(snapshot.standing?.directions.isEmpty != false)
        #expect(snapshot.standing?.templates.isEmpty != false)
        let store = try store
        #expect(try store.addedAccounts().isEmpty)
        #expect(try store.setting(CourtCore.keepForKey) == nil)
        #expect(try store.workspacePath == nil)
        // The account's own folder, where its sign-in would be, is the King's and stays.
        #expect(FileManager.default.fileExists(atPath: records.appendingPathComponent("work").path))
        #expect(await core.shutdown())
    }

    // MARK: - The account MANTRI, and the members, go to first

    @Test func theChosenAccountsTakeMantrisSessionsAndTheMembersWorkWhileTheyCanBeUsed() async throws {
        let backend = fixture.backend
        let (core, log) = try await fixture.readyCore()
        for label in ["A", "B"] {
            await core.send(.addAccount(backend: .claude, label: label, configPath: records.appendingPathComponent(label).path))
        }
        let ids = Dictionary(uniqueKeysWithValues: try store.addedAccounts().map { ($0.label, $0.id) })
        let (a, b) = (try #require(ids["A"]), try #require(ids["B"]))
        // A has the most room, so with no choice everything would go there.
        backend.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: a)
        backend.setRoom(AccountRoom(remaining: 0.3, resetsAt: nil, limitReached: false), of: b)
        backend.setRoom(AccountRoom(remaining: 0.2, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        await core.send(.chooseAccount(backend: .claude, use: .mantri, accountID: b))
        await core.send(.chooseAccount(backend: .claude, use: .members, accountID: "claude:ordinary"))
        await core.send(.chooseAccount(backend: .claude, use: .members, accountID: "claude:nobody"))
        try await TestSupport.eventually { await log.settingRefusals.contains { $0.contains("has no account claude:nobody") } }
        let status = try #require(try await log.snapshot(from: core).backends.first { $0.id == .claude })
        #expect(status.accountForMantri == b)
        #expect(status.accountForMembers == "claude:ordinary")

        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "Asking."))
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "Planned."))
        backend.script(.mantri, fixture.turn(saying: "My King, planned."))
        await core.send(.issueOrder(text: "Plan it"))
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .mantri).first?.request.account.id == b)
        #expect(backend.sessions(of: .acharya).first?.request.account.id == "claude:ordinary")

        // A chosen account at its limit is passed over for the one with most room.
        backend.setRoom(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3600), limitReached: true), of: b)
        await core.send(.checkBackends)
        backend.script(.mantri, fixture.turn(saying: "My King, again."))
        await core.send(.issueOrder(text: "Again"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 3 }
        #expect(backend.sessions(of: .mantri).last?.request.account.id == a)
        _ = try await log.order(.reported)

        // Removing the account takes the choice back.
        await core.send(.removeAccount(accountID: b))
        let after = try #require(try await log.snapshot(from: core).backends.first { $0.id == .claude })
        #expect(after.accountForMantri == nil)
        #expect(try store.setting(CourtCore.accountChoiceKey(.mantri, .claude)) == nil)
        #expect(await core.shutdown())
    }
}

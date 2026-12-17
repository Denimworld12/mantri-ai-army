import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A folder that asks before merging: SENAPATI's finished work is committed
/// on its branch and held there, as a Merge card, until the King merges it
/// or discards it.
@Suite(.removesItsFolders) struct MergeCardTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }
    private let git = Git()

    init() throws {
        fixture = try CourtFixture()
    }

    private static let report = """
        Added the greeting.

        Checked: ran the tests; read the diff
        Not checked:
        - how it looks on a phone
        """

    /// An order whose SENAPATI tasks each write one file and hand back, and
    /// which MANTRI then reports on. Returns the tasks, in the order given out.
    @discardableResult
    private func order(
        _ core: CourtCore, _ log: EventLog, text: String = "Greet", files: [(name: String, text: String)] = [("hello.txt", "hello\n")],
        report: String = MergeCardTests.report
    ) async throws -> [Delegation] {
        let delegations = files.indices.flatMap { fixture.delegates("c\($0)", to: "senapati", "Write \(files[$0].name)") }
        backend.script(.mantri, fixture.turn(delegations, saying: "My King, SENAPATI is at work."))
        for index in files.indices { backend.script(.senapati, [fixture.starts(.senapati, session: "s-\(text)-\(index)")]) }
        let seen = await log.events.count
        let sessionsBefore = backend.sessions(of: .senapati).count
        let turnsBefore = backend.sessions(of: .mantri).count
        await core.send(.issueOrder(text: text))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == sessionsBefore + files.count }
        _ = try await log.settled(core)
        let tasks = await Array(log.tasksGivenOut.filter { $0.persona == .senapati }.suffix(files.count))
        #expect(tasks.count == files.count)
        for (task, file) in zip(tasks, files) {
            try fixture.write(file.text, to: file.name, in: URL(fileURLWithPath: try #require(task.folder)))
        }
        for (index, session) in backend.sessions(of: .senapati).suffix(files.count).enumerated() {
            // MANTRI hears each hand-back in a turn of its own.
            try await TestSupport.eventually {
                backend.sessions(of: .mantri).count == turnsBefore + 1 + index && backend.sessions(of: .mantri).last?.hasEnded == true
            }
            backend.script(.mantri, fixture.turn(saying: index == files.count - 1 ? "My King, it is done." : "My King, one is done."))
            session.push(fixture.reports(report))
            _ = try await log.delegation(.completed, persona: .senapati, after: seen)
            try await TestSupport.eventually { await waitingCount(log) >= index + 1 || folderHas(file: files[index].name) }
        }
        _ = try await log.first(after: seen) { event -> Bool? in
            if case .orderChanged(let order) = event, order.text == text, order.status == .reported { return true }
            return nil
        }
        return tasks
    }

    /// Sends a command and waits until all it made the court say has come.
    private func send(_ command: CourtCommand, to core: CourtCore, _ log: EventLog) async throws {
        await core.send(command)
        _ = try await log.settled(core)
    }

    /// How much work the latest list said was waiting.
    private func waitingCount(_ log: EventLog) async -> Int {
        await latestWaiting(log).count
    }

    private func latestWaiting(_ log: EventLog) async -> [WaitingMerge] {
        for event in await log.events.reversed() {
            if case .waitingMergesChanged(let merges) = event { return merges }
        }
        return []
    }

    private func folderHas(file name: String) -> Bool {
        FileManager.default.fileExists(atPath: workspace.appendingPathComponent(name).path)
    }

    private func branchExists(_ branch: String) -> Bool {
        git.succeeds(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: workspace)
    }

    /// Commits whatever is in the King's folder, as the King would.
    private func kingCommits(_ message: String) throws {
        try git.run(["add", "-A"], in: workspace)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", message], in: workspace)
    }

    // MARK: - Holding

    @Test func aNewFolderAsksAndFinishedWorkWaitsOnItsBranchUntilTheKingMergesIt() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        #expect(try await log.snapshot(from: core).asksBeforeMerging)
        #expect(await log.events.contains(.askBeforeMergingChanged(asks: true)))

        let task = try #require(try await order(core, log).first)

        // SENAPATI was told its work waits for the King, and to say what it checked.
        let opening = try #require(backend.sessions(of: .senapati).first).request.message
        #expect(opening.contains("the King reviews them before they are merged"))
        #expect(opening.contains("\"Checked:\""))

        let snapshot = try await log.snapshot(from: core)
        let merge = try #require(snapshot.waitingMerges.first)
        #expect(snapshot.waitingMerges.count == 1)
        #expect(merge.delegationID == task.id)
        #expect(merge.orderText == "Greet")
        #expect(merge.why == Self.report)
        #expect(merge.files == [ChangedFile(path: "hello.txt", added: 1, removed: 0)])
        #expect(merge.checked == ["ran the tests", "read the diff"])
        #expect(merge.notChecked == ["how it looks on a phone"])
        #expect(merge.problem == nil)
        #expect(merge.branch == "mantri/task-\(task.id)")
        // Committed on its branch, and the King's folder is not touched.
        #expect(!folderHas(file: "hello.txt"))
        #expect(branchExists(merge.branch))
        #expect(try git.run(["rev-parse", "--short", merge.branch], in: workspace) == merge.commit)
        // It is on its Merge card, not among the kept folders.
        #expect(snapshot.keptWorktrees.isEmpty)
        let ended = try #require(snapshot.orders.first?.delegations.first)
        #expect(ended.status == .completed)
        #expect(ended.outcome?.contains("the folder asks before merging") == true)
        // MANTRI hears that it was not merged.
        let told = backend.sessions(of: .mantri)[1].request.message
        #expect(told.contains("has not been merged into the King's working folder"))
        // DOOT says outside the window what its card asks, and for which folder.
        let ready = FakeNotifier.Posted(
            title: "Ready to merge · \(workspace.lastPathComponent)",
            body: "SENAPATI's work on “Write hello.txt” changes 1 file. Merge or discard it on its card.")
        try await TestSupport.eventually { fixture.notifier.posted.contains(ready) }
        #expect(fixture.notifier.orderIDs[try #require(fixture.notifier.posted.firstIndex(of: ready))] == task.orderID)

        let seen = await log.events.count
        try await send(.mergeWork(delegationID: task.id), to: core, log)
        #expect(await latestWaiting(log).isEmpty)
        #expect(fixture.read("hello.txt", in: workspace) == "hello\n")
        #expect(!branchExists(merge.branch))
        #expect(!FileManager.default.fileExists(atPath: try #require(task.folder)))
        let after = await Array(log.events.dropFirst(seen))
        #expect(after.contains { if case .keptWorktreesChanged([]) = $0 { true } else { false } })
        let changed = after.compactMap { event -> Delegation? in
            if case .delegationChanged(let delegation) = event { return delegation }
            return nil
        }
        #expect(changed.last?.outcome?.contains("is now in the King's working folder") == true)
        #expect(await log.activity.contains { $0.delegationID == task.id && $0.text.hasPrefix("The King merged the work.") })
    }

    @Test func twoTasksWaitAtOnceAndEachMergesAfterTheFolderMovedOn() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let tasks = try await order(core, log, text: "Two files", files: [("one.txt", "one\n"), ("two.txt", "two\n")])

        let waiting = await latestWaiting(log)
        #expect(Set(waiting.map(\.delegationID)) == Set(tasks.map(\.id)))
        #expect(!folderHas(file: "one.txt") && !folderHas(file: "two.txt"))

        // The King goes on working in the folder meanwhile.
        try fixture.write("the King's own\n", to: "king.txt", in: workspace)
        try kingCommits("The King's own work")

        try await send(.mergeWork(delegationID: tasks[1].id), to: core, log)
        #expect(await latestWaiting(log).map(\.delegationID) == [tasks[0].id])
        #expect(fixture.read("two.txt", in: workspace) == "two\n")
        #expect(!folderHas(file: "one.txt"))

        // The folder has moved on twice since the first task began; its work merges all the same.
        try await send(.mergeWork(delegationID: tasks[0].id), to: core, log)
        #expect(await latestWaiting(log).isEmpty)
        #expect(fixture.read("one.txt", in: workspace) == "one\n")
        #expect(fixture.read("two.txt", in: workspace) == "two\n")
        #expect(fixture.read("king.txt", in: workspace) == "the King's own\n")
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
        #expect(try await log.snapshot(from: core).keptWorktrees.isEmpty)
    }

    @Test func discardedWorkIsKeptUnderKeptFoldersAndNotMerged() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try #require(try await order(core, log).first)
        let before = try git.run(["rev-parse", "HEAD"], in: workspace)

        try await send(.discardWork(delegationID: task.id), to: core, log)

        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.waitingMerges.isEmpty)
        #expect(snapshot.keptWorktrees.map(\.delegationID) == [task.id])
        #expect(try git.run(["rev-parse", "HEAD"], in: workspace) == before)
        #expect(!folderHas(file: "hello.txt"))
        #expect(branchExists("mantri/task-\(task.id)"))
        #expect(snapshot.orders.first?.delegations.first?.outcome?.hasPrefix("The King chose not to merge this work.") == true)
        // Nothing is left to merge.
        try await send(.mergeWork(delegationID: task.id), to: core, log)
        #expect(!folderHas(file: "hello.txt"))
    }

    @Test func workThatCannotMergeStaysWaitingAndSaysWhy() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        try fixture.write("original\n", to: "a.txt", in: workspace)
        let task = try #require(try await order(core, log, files: [("a.txt", "the task's version\n")]).first)
        try fixture.write("the King's version\n", to: "a.txt", in: workspace)
        try kingCommits("The King edits a.txt")

        try await send(.mergeWork(delegationID: task.id), to: core, log)

        let merge = try #require(try await log.snapshot(from: core).waitingMerges.first)
        #expect(merge.delegationID == task.id)
        #expect(merge.problem?.hasPrefix("CONFLICT") == true)
        #expect(fixture.read("a.txt", in: workspace) == "the King's version\n")
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
        #expect(await log.activity.contains { $0.text.hasPrefix("The work could not be merged, and is still waiting: CONFLICT") })
    }

    @Test func anOrderWhoseWorkIsWaitingCannotBeDeleted() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try #require(try await order(core, log).first)

        try await send(.deleteOrder(orderID: task.orderID), to: core, log)
        #expect(await log.notices.contains("This order's work is waiting to be merged. Merge it or discard it first."))
        #expect(try await log.snapshot(from: core).orders.map(\.id) == [task.orderID])
        #expect(branchExists("mantri/task-\(task.id)"))

        try await send(.discardWork(delegationID: task.id), to: core, log)
        try await send(.deleteOrder(orderID: task.orderID), to: core, log)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.isEmpty)
        #expect(snapshot.keptWorktrees.isEmpty)
        #expect(!branchExists("mantri/task-\(task.id)"))
    }

    // MARK: - Across a relaunch

    @Test func waitingWorkIsThereAfterARelaunchAndCanBeMergedThen() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try #require(try await order(core, log).first)
        let held = try #require(await latestWaiting(log).first)
        #expect(await core.shutdown())

        let (reopened, again) = try await fixture.core(newFoldersAskBeforeMerging: true)
        let snapshot = try await again.snapshot(from: reopened)
        #expect(snapshot.waitingMerges == [held])
        #expect(snapshot.asksBeforeMerging)
        #expect(snapshot.keptWorktrees.isEmpty)

        try await send(.mergeWork(delegationID: task.id), to: reopened, again)
        #expect(await latestWaiting(again).isEmpty)
        #expect(fixture.read("hello.txt", in: workspace) == "hello\n")
    }

    @Test func workHandedBackJustBeforeTheAppClosedIsHeldWhenItReopens() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Write it"), saying: "My King, at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Write it"))
        let task = try await log.delegation(.running, persona: .senapati)
        _ = try await log.settled(core)
        try fixture.write("hello\n", to: "hello.txt", in: URL(fileURLWithPath: try #require(task.folder)))
        // What it handed back is on record, and the app closes before its work is brought in.
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        try store.saveHandedBack(Self.report, forDelegation: task.id)
        #expect(await core.shutdown())

        let (reopened, again) = try await fixture.core(newFoldersAskBeforeMerging: true)
        backend.script(.mantri, fixture.turn(saying: "My King, it is written."))
        await reopened.send(.checkBackends)
        let merges = try await again.first { event -> [WaitingMerge]? in
            if case .waitingMergesChanged(let merges) = event, !merges.isEmpty { return merges }
            return nil
        }
        #expect(merges.map(\.delegationID) == [task.id])
        #expect(merges.first?.checked == ["ran the tests", "read the diff"])
        #expect(!folderHas(file: "hello.txt"))
    }

    // MARK: - The setting

    @Test func aFolderAlreadyInUseGoesOnMergingByItself() async throws {
        let path = try Workspace.validated(path: workspace.path).path
        do {
            let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
            try store.save(Order(id: "o1", text: "Earlier", workspacePath: path, status: .reported, createdAt: Date()))
            try store.setWorkspacePath(path)
        }
        let (core, log) = try await fixture.core(newFoldersAskBeforeMerging: true)
        await core.send(.checkBackends)
        #expect(try await !log.snapshot(from: core).asksBeforeMerging)

        try await order(core, log)
        #expect(fixture.read("hello.txt", in: workspace) == "hello\n")
        #expect(try await log.snapshot(from: core).waitingMerges.isEmpty)
        // SENAPATI was told nothing of a review.
        #expect(try #require(backend.sessions(of: .senapati).first).request.message.contains("moves your changes into the King's folder"))

        // Another folder, new to the court, asks.
        let other = try TestSupport.temporaryFolder()
        await core.send(.chooseWorkspace(path: other.path))
        _ = try await log.first { event -> Bool? in
            if case .askBeforeMergingChanged(true) = event { return true }
            return nil
        }
    }

    @Test func theKingCanChangeTheSettingAndEachFolderKeepsItsOwn() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try #require(try await order(core, log).first)

        try await send(.setAskBeforeMerging(asks: false), to: core, log)
        #expect(await log.events.contains(.askBeforeMergingChanged(asks: false)))
        // What was already waiting stays waiting.
        #expect(try await log.snapshot(from: core).waitingMerges.map(\.delegationID) == [task.id])

        // The next work merges by itself, and the folder stays as the King set it after its orders.
        try await order(core, log, text: "Again", files: [("again.txt", "again\n")])
        #expect(fixture.read("again.txt", in: workspace) == "again\n")
        #expect(await core.shutdown())
        let (reopened, again) = try await fixture.core(newFoldersAskBeforeMerging: true)
        #expect(try await !again.snapshot(from: reopened).asksBeforeMerging)
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        #expect(try store.asksBeforeMerging(in: try Workspace.validated(path: workspace.path).path) == false)
    }

    @Test func aCourtThatOnlyLooksChangesNothing() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try #require(try await order(core, log).first)
        #expect(await core.shutdown())

        let looking = try TestSupport.core(
            in: fixture.records, backend: backend, takesUpWork: false, newFoldersAskBeforeMerging: true)
        let seen = await EventLog(looking)
        await looking.send(.mergeWork(delegationID: task.id))
        await looking.send(.discardWork(delegationID: task.id))
        await looking.send(.setAskBeforeMerging(asks: false))
        #expect(try await seen.snapshot(from: looking).waitingMerges.map(\.delegationID) == [task.id])
        #expect(!folderHas(file: "hello.txt"))
        #expect(await seen.notices.count == 3)
    }
}

/// What a member says it checked, read from what it handed back.
@Suite struct MergeNotesTests {
    @Test func linesSplitBySemicolonsAndListsAreRead() {
        let notes = MergeNotes(
            reading: """
                Done. The checker was fixed.

                **Checked:** swift test; swift build
                - **Not checked**: the Windows build
                Not checked:
                - a slow network
                1. an old macOS

                Afterwards, nothing more.
                - not a check
                """)
        #expect(notes.checked == ["swift test", "swift build"])
        #expect(notes.notChecked == ["the Windows build", "a slow network", "an old macOS"])
    }

    @Test func wordsThatOnlyStartLikeALabelAreNotOne() {
        let notes = MergeNotes(reading: "Checked out the branch and ran it.\nChecks: none")
        #expect(notes == MergeNotes())
    }

    @Test func aListAfterABlankLineStillBelongsToItsLabel() {
        let notes = MergeNotes(reading: "Checked:\n\n- the tests\n- the build")
        #expect(notes.checked == ["the tests", "the build"])
        #expect(notes.notChecked.isEmpty)
    }
}

/// Holding a task's work on its branch, as git sees it.
@Suite(.serialized, .removesItsFolders) struct HoldTests {
    private let folder: URL
    private let worktrees: URL
    private let workspace: Workspace
    private let git = Git()

    init() throws {
        folder = try TestSupport.temporaryFolder()
        worktrees = try TestSupport.temporaryFolder()
        workspace = try Workspace.validated(path: folder.path)
    }

    private func write(_ text: String, to name: String, in folder: URL) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    @Test func heldWorkIsCommittedOnItsBranchAndTheKingsFolderIsUntouched() throws {
        try write("one\ntwo\nthree\n", to: "a.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let before = try git.run(["rev-parse", "HEAD"], in: folder)
        try write("one\n2\nthree\nfour\n", to: "a.txt", in: worktree.url)
        try Data([0, 1, 2, 255]).write(to: worktree.url.appendingPathComponent("logo.png"))

        let landing = try workspace.hold(worktree, message: "Edit a.txt", git: git)

        guard case .held(let commit) = landing else {
            Issue.record("expected the work to be held, got \(landing)")
            return
        }
        #expect(try git.run(["rev-parse", "--short", worktree.branch], in: folder) == commit)
        #expect(try git.run(["rev-parse", "HEAD"], in: folder) == before)
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "one\ntwo\nthree\n")
        #expect(FileManager.default.fileExists(atPath: worktree.root.path))
        #expect(try workspace.changes(of: worktree, git: git) == [
            ChangedFile(path: "a.txt", added: 2, removed: 1), ChangedFile(path: "logo.png", added: nil, removed: nil),
        ])
        // Holding it again changes nothing, and it lands as any work does.
        #expect(try workspace.hold(worktree, message: "Edit a.txt", git: git, again: true) == .held(commit: commit))
        guard case .landed = try workspace.landAgain(worktree, message: "Edit a.txt", git: git) else {
            Issue.record("expected the held work to land")
            return
        }
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n2\nthree\nfour\n")
        // Once in, holding it again tells it as brought in.
        guard case .landed = try workspace.hold(worktree, message: "Edit a.txt", git: git, again: true) else {
            Issue.record("expected work already in to be told as brought in")
            return
        }
    }

    @Test func aTaskThatChangedNothingHasNothingToHold() throws {
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        #expect(try workspace.hold(worktree, message: "Nothing", git: git) == .unchanged)
    }
}

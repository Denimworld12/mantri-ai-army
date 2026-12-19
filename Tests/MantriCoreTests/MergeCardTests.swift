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
    /// With `followingUp`, it is the King's follow-up on that order's card.
    @discardableResult
    private func order(
        _ core: CourtCore, _ log: EventLog, text: String = "Greet", files: [(name: String, text: String)] = [("hello.txt", "hello\n")],
        report: String = MergeCardTests.report, followingUp earlier: String? = nil
    ) async throws -> [Delegation] {
        let delegations = files.indices.flatMap { fixture.delegates("c\($0)", to: "senapati", "Write \(files[$0].name)") }
        backend.script(.mantri, fixture.turn(delegations, saying: "My King, SENAPATI is at work."))
        for index in files.indices { backend.script(.senapati, [fixture.starts(.senapati, session: "s-\(text)-\(index)")]) }
        let seen = await log.events.count
        let sessionsBefore = backend.sessions(of: .senapati).count
        let turnsBefore = backend.sessions(of: .mantri).count
        await core.send(earlier.map { .followUp(orderID: $0, text: text) } ?? .issueOrder(text: text))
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
        // It is on record as delivered at the King's word, with the facts its card showed.
        let delivery = try #require(changed.last?.delivery)
        #expect(delivery.way == .merged && delivery.byKing)
        #expect(delivery.commit == merge.commit && delivery.branch == merge.branch && delivery.workspacePath == merge.workspacePath)
        #expect(delivery.files == merge.files)
        #expect(delivery.checked == merge.checked && delivery.notChecked == merge.notChecked)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.first?.delivery == delivery)
    }

    @Test func heldWorkIsReadLineByLineAndNothingTheBranchOrTheKingsSettingsNameIsRun() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        // The King's own settings name an outside diff program, and a conversion that the folder's attributes ask for.
        let tools = try TestSupport.temporaryFolder()
        let ran = tools.appendingPathComponent("ran")
        let program = tools.appendingPathComponent("tool.sh")
        try "#!/bin/sh\ntouch '\(ran.path)'\necho converted\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try git.run(["init", "--quiet"], in: workspace)
        try git.run(["config", "diff.external", program.path], in: workspace)
        try git.run(["config", "diff.shown.textconv", program.path], in: workspace)
        try fixture.write("*.txt diff=shown\n", to: ".gitattributes", in: workspace)
        try kingCommits("Attributes")
        let task = try #require(try await order(core, log, files: [("hello.txt", "hello\n<script>alert(1)</script>\n")]).first)
        let merges = await latestWaiting(log)
        let merge = try #require(merges.first { $0.delegationID == task.id })

        let seen = await log.events.count
        try await send(.readHeldChanges(delegationID: task.id), to: core, log)
        let read = await log.events.dropFirst(seen).compactMap { event -> HeldChanges? in
            if case .heldChangesRead(let changes) = event { return changes }
            return nil
        }
        let changes = try #require(read.first)
        #expect(read.count == 1)
        #expect(changes.delegationID == task.id && changes.commit == merge.commit && changes.problem == nil && !changes.isCut)
        #expect(changes.files == [FileChanges(path: "hello.txt", lines: "@@ -0,0 +1,2 @@\n+hello\n+<script>alert(1)</script>")])
        #expect(!FileManager.default.fileExists(atPath: ran.path))
        // Reading changes nothing: the work still waits, and the King's folder is as it was.
        #expect(await latestWaiting(log) == merges)
        #expect(!folderHas(file: "hello.txt"))

        // Work no longer held has nothing to read: the list of what is held is told again.
        try await send(.discardWork(delegationID: task.id), to: core, log)
        let after = await log.events.count
        try await send(.readHeldChanges(delegationID: task.id), to: core, log)
        let told = await Array(log.events.dropFirst(after))
        #expect(!told.contains { if case .heldChangesRead = $0 { true } else { false } })
        #expect(told.contains { if case .waitingMergesChanged = $0 { true } else { false } })
    }

    /// Asks the court what a task's work changes, and returns its one answer.
    private func readTaskChanges(_ id: String, _ core: CourtCore, _ log: EventLog) async throws -> TaskChanges {
        let seen = await log.events.count
        try await send(.readTaskChanges(delegationID: id), to: core, log)
        let read = await log.events.dropFirst(seen).compactMap { event -> TaskChanges? in
            if case .taskChangesRead(let changes) = event { return changes }
            return nil
        }
        #expect(read.count == 1)
        return try #require(read.first)
    }

    @Test func aTasksChangesAreReadWhileItWorksWhileItsWorkIsHeldAndOnceItIsMerged() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        try git.run(["init", "--quiet"], in: workspace)
        try fixture.write("one\ntwo\n", to: "notes.txt", in: workspace)
        try kingCommits("Notes")
        backend.script(.mantri, fixture.turn(fixture.delegates("c0", to: "senapati", "Edit the notes"), saying: "My King, SENAPATI is at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-notes")])
        let seen = await log.events.count
        await core.send(.issueOrder(text: "Notes"))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        _ = try await log.settled(core)
        let task = try #require(await log.tasksGivenOut.first { $0.persona == .senapati })
        let copy = URL(fileURLWithPath: try #require(task.folder))
        try fixture.write("one\n2\n", to: "notes.txt", in: copy)
        try fixture.write("new\n", to: "new.txt", in: copy)
        let counts = [ChangedFile(path: "new.txt", added: 1, removed: 0), ChangedFile(path: "notes.txt", added: 1, removed: 1)]
        let lines = [FileChanges(path: "new.txt", lines: "@@ -0,0 +1 @@\n+new"), FileChanges(path: "notes.txt", lines: "@@ -1,2 +1,2 @@\n one\n-two\n+2")]

        // While it works: what it has written in its copy so far, with the new file git has not been told of.
        let soFar = try await readTaskChanges(task.id, core, log)
        #expect(soFar.source == .soFar && soFar.problem == nil && !soFar.isCut)
        #expect(soFar.counts == counts && soFar.files == lines)
        // Only read: the new file is still one git has not been told of.
        #expect(try git.output(of: ["ls-files", "--others", "--exclude-standard"], in: copy) == "new.txt\n")

        // Handed back and held: what merging it would bring.
        backend.script(.mantri, fixture.turn(saying: "My King, it is done."))
        try #require(backend.sessions(of: .senapati).last).push(fixture.reports(Self.report))
        _ = try await log.delegation(.completed, persona: .senapati, after: seen)
        try await TestSupport.eventually { await waitingCount(log) == 1 }
        let held = try await readTaskChanges(task.id, core, log)
        #expect(held.source == .held && held.problem == nil && held.counts == counts && held.files == lines)

        // Merged: what its own commits changed, though its copy and branch are gone.
        try await send(.mergeWork(delegationID: task.id), to: core, log)
        #expect(folderHas(file: "new.txt"))
        let branch = try #require(task.branch)
        try await TestSupport.eventually { !branchExists(branch) }
        let delivered = try await readTaskChanges(task.id, core, log)
        #expect(delivered.source == .delivered && delivered.problem == nil && delivered.counts == counts && delivered.files == lines)

        // A task the court has no record of has nothing to read, and says so.
        let none = try await readTaskChanges("nobody", core, log)
        #expect(none.problem != nil && none.counts.isEmpty)
    }

    @Test func aMemberWithNoCopyOfItsOwnIsToldToHaveNoFilesOfItsOwnAndNoProblem() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        try git.run(["init", "--quiet"], in: workspace)
        try fixture.write("one\n", to: "notes.txt", in: workspace)
        try kingCommits("Notes")
        backend.script(.mantri, fixture.turn(fixture.delegates("c0", to: "acharya", "Read the notes"), saying: "My King, ACHARYA reads."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "s-read")])
        let seen = await log.events.count
        await core.send(.issueOrder(text: "Read"))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 1 }
        _ = try await log.settled(core)
        let task = try #require(await log.tasksGivenOut.first { $0.persona == .acharya })
        #expect(task.branch == nil)

        // At work in the King's own folder: no files of its own, which is no fault.
        let atWork = try await readTaskChanges(task.id, core, log)
        #expect(atWork.source == .noCopy && atWork.problem == nil && atWork.counts.isEmpty && atWork.files.isEmpty)

        // Handed back: still none, and still no fault.
        backend.script(.mantri, fixture.turn(saying: "My King, it is read."))
        try #require(backend.sessions(of: .acharya).last).push(fixture.reports(Self.report))
        _ = try await log.delegation(.completed, persona: .acharya, after: seen)
        _ = try await log.settled(core)
        let ended = try await readTaskChanges(task.id, core, log)
        #expect(ended.source == .noCopy && ended.problem == nil && ended.counts.isEmpty)
    }

    @Test func heldWorkNamesItsRisksFromWhatItChangesAndWhatItsMemberSaid() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let report = """
            Wrote the greeting.

            Checked: read the diff
            Not checked: the tests
            Risks: high: changes how greetings are kept - older greetings read wrong
            """
        try await order(core, log, files: [("greet.swift", "print(\"hello\")\n")], report: report)
        // A member is asked to name what could go wrong.
        #expect(try #require(backend.sessions(of: .senapati).first).request.message.contains("\"Risks:\""))

        let merge = try #require(try await log.snapshot(from: core).waitingMerges.first)
        #expect(merge.risks == [
            MergeRisk(
                name: "No test written for it",
                reason: "It changes code (greet.swift) and adds or changes no test, and SENAPATI did not check: the tests.", level: .high),
            MergeRisk(name: "Changes how greetings are kept", reason: "Older greetings read wrong", level: .high, byMember: true),
        ])
        #expect(await latestWaiting(log).first?.risks == merge.risks)
    }

    @Test func heldWorkWithNothingNotableNamesNoRisk() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        try await order(core, log)
        let merge = try #require(try await log.snapshot(from: core).waitingMerges.first)
        #expect(merge.files == [ChangedFile(path: "hello.txt", added: 1, removed: 0)])
        #expect(merge.risks.isEmpty)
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
        let delivery = try #require(snapshot.orders.first?.delegations.first?.delivery)
        #expect(delivery.way == .kept && delivery.byKing)
        #expect(delivery.files == [ChangedFile(path: "hello.txt", added: 1, removed: 0)])
        #expect(delivery.branch == "mantri/task-\(task.id)")
        // Nothing is left to merge.
        try await send(.mergeWork(delegationID: task.id), to: core, log)
        #expect(!folderHas(file: "hello.txt"))
    }

    // MARK: - From the kept folders

    @Test func discardedWorkGoesBackOnItsMergeCardFromKeptFoldersAndIsMergedThere() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try #require(try await order(core, log).first)
        let held = try #require(await latestWaiting(log).first)
        try await send(.discardWork(delegationID: task.id), to: core, log)
        let kept = try #require(try await log.snapshot(from: core).keptWorktrees.first)
        #expect(kept.delegationID == task.id && kept.mergeable)

        try await send(.putBackOnMergeCard(delegationID: task.id), to: core, log)

        // It waits on its card again, as it did, and nothing was merged by it.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.keptWorktrees.isEmpty)
        let merge = try #require(snapshot.waitingMerges.first)
        #expect(snapshot.waitingMerges.count == 1)
        #expect(merge.delegationID == task.id && merge.commit == held.commit && merge.branch == held.branch)
        #expect(merge.files == [ChangedFile(path: "hello.txt", added: 1, removed: 0)])
        #expect(merge.checked == ["ran the tests", "read the diff"] && merge.notChecked == ["how it looks on a phone"])
        #expect(merge.problem == nil)
        #expect(!folderHas(file: "hello.txt"))
        let waiting = try #require(snapshot.orders.first?.delegations.first)
        #expect(waiting.delivery?.way == .kept)
        #expect(waiting.outcome?.hasPrefix("The King put this work back on a Merge card, from the kept folders.") == true)
        #expect(await log.activity.contains { $0.delegationID == task.id && $0.text.hasPrefix("The King put this work back on a Merge card") })

        // Asked again, it is on its card already: nothing changes.
        try await send(.putBackOnMergeCard(delegationID: task.id), to: core, log)
        #expect(await latestWaiting(log).map(\.delegationID) == [task.id])

        try await send(.mergeWork(delegationID: task.id), to: core, log)
        #expect(fixture.read("hello.txt", in: workspace) == "hello\n")
        let after = try await log.snapshot(from: core)
        #expect(after.waitingMerges.isEmpty && after.keptWorktrees.isEmpty)
        #expect(!branchExists("mantri/task-\(task.id)"))
        let delivery = try #require(after.orders.first?.delegations.first?.delivery)
        #expect(delivery.way == .merged && delivery.byKing)
    }

    @Test func workThatCouldNotMergeByItselfIsMergedFromKeptFoldersWithTheSameChecks() async throws {
        // The King's folder has a.txt, and an edit to it that is not committed.
        try git.run(["init"], in: workspace)
        try fixture.write("original\n", to: "a.txt", in: workspace)
        try kingCommits("First")
        try fixture.write("the King's edit\n", to: "a.txt", in: workspace)
        let (core, log) = try await fixture.readyCore()
        #expect(try await !log.snapshot(from: core).asksBeforeMerging)

        let task = try #require(try await order(core, log, files: [("a.txt", "the task's version\n")]).first)
        // Merging by itself was refused, and the King's edit was left as it was.
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.waitingMerges.isEmpty)
        #expect(snapshot.orders.first?.delegations.first?.delivery?.way == .kept)
        #expect(fixture.read("a.txt", in: workspace) == "the King's edit\n")
        let kept = try #require(snapshot.keptWorktrees.first)
        #expect(kept.delegationID == task.id && kept.status == .completed && kept.mergeable)

        try await send(.putBackOnMergeCard(delegationID: task.id), to: core, log)
        #expect(await latestWaiting(log).map(\.delegationID) == [task.id])
        #expect(await latestWaiting(log).first?.files == [ChangedFile(path: "a.txt", added: 1, removed: 1)])

        // Seal and merge checks the folder as it does for any work: the edit is still in the way.
        try await send(.mergeWork(delegationID: task.id), to: core, log)
        let refused = try #require(await latestWaiting(log).first)
        #expect(refused.delegationID == task.id)
        #expect(refused.problem?.contains("would be overwritten by merge") == true)
        #expect(fixture.read("a.txt", in: workspace) == "the King's edit\n")

        // With the edit put away, it merges.
        try git.run(["checkout", "--", "a.txt"], in: workspace)
        try await send(.mergeWork(delegationID: task.id), to: core, log)
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.waitingMerges.isEmpty && snapshot.keptWorktrees.isEmpty)
        #expect(fixture.read("a.txt", in: workspace) == "the task's version\n")
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
        #expect(snapshot.orders.first?.delegations.first?.delivery?.way == .merged)
    }

    @Test func mantriHearsWithItsNextTurnWhatTheKingDidWithHeldWorkAndHearsItOnce() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let merged = try #require(try await order(core, log, text: "Greet").first)
        let discarded = try #require(try await order(core, log, text: "Wave", files: [("wave.txt", "wave\n")]).first)
        let turns = backend.sessions(of: .mantri).count

        try await send(.mergeWork(delegationID: merged.id), to: core, log)
        try await send(.discardWork(delegationID: discarded.id), to: core, log)
        // Neither wakes MANTRI: both orders are over.
        #expect(backend.sessions(of: .mantri).count == turns)

        // The next order comes with what the King did, after the order itself.
        try await reported(core, log, "Next", saying: "My King, yes.")
        let told = try #require(backend.sessions(of: .mantri).last?.request.message)
        #expect(told.hasPrefix("Next\n\n[Court news] "))
        #expect(
            told.contains(
                "- Task \(merged.id) (\"Write hello.txt\"), given under the order \"Greet\": The King merged the work. "
                    + "The work is recorded as commit"))
        #expect(told.contains("is now in the King's working folder"))
        #expect(
            told.contains(
                "- Task \(discarded.id) (\"Write wave.txt\"), given under the order \"Wave\": The King chose not to merge this work. "
                    + "It is kept as commit"))
        let mergedAt = try #require(told.range(of: merged.id)).lowerBound
        #expect(mergedAt < (try #require(told.range(of: discarded.id))).lowerBound)

        // It is told once.
        try await reported(core, log, "Again", saying: "My King, again.")
        #expect(backend.sessions(of: .mantri).last?.request.message == "Again")
    }

    /// Gives an order that MANTRI answers at once, and waits for its report.
    private func reported(_ core: CourtCore, _ log: EventLog, _ text: String, saying words: String) async throws {
        backend.script(.mantri, fixture.turn(saying: words))
        let seen = await log.events.count
        await core.send(.issueOrder(text: text))
        _ = try await log.first(after: seen) { event -> Bool? in
            if case .orderChanged(let order) = event, order.text == text, order.status == .reported { return true }
            return nil
        }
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

    // MARK: - Later tasks of the same order

    /// An order given out in two steps: SENAPATI's first task writes
    /// one.txt and is handed back; on hearing it MANTRI gives a second task
    /// of the same order, which writes two.txt and is handed back too.
    /// `between` runs once the first is handed back, before the second is
    /// given out, and `whileSecondWorks` before the second hands back. Returns both tasks, and whether the second task's copy had
    /// the first one's file in it.
    private func twoSteps(
        _ core: CourtCore, _ log: EventLog, between: () async throws -> Void = {},
        whileSecondWorks: () async throws -> Void = {}
    ) async throws -> (first: Delegation, second: Delegation, sawFirst: Bool) {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Write one.txt"), saying: "My King, at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-one")])
        let seen = await log.events.count
        await core.send(.issueOrder(text: "Two steps"))
        let first = try await log.delegation(.running, persona: .senapati, after: seen)
        _ = try await log.settled(core)
        try fixture.write("one\n", to: "one.txt", in: URL(fileURLWithPath: try #require(first.folder)))
        try await TestSupport.eventually { backend.sessions(of: .mantri).last?.hasEnded == true }

        // MANTRI's next turn is held open once it has heard the first task, until `between` has run.
        backend.script(.mantri, [fixture.mantriStarts])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-two")])
        let handedBack = await log.events.count
        try #require(backend.sessions(of: .senapati).first).push(fixture.reports(Self.report))
        _ = try await log.delegation(.completed, persona: .senapati, after: handedBack)
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        try await between()
        let next = fixture.turn(fixture.delegates("c2", to: "senapati", "Write two.txt"), saying: "My King, the next step.")
        try #require(backend.sessions(of: .mantri).last).push(Array(next.dropFirst()))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        _ = try await log.settled(core)
        let second = try #require(await log.tasksGivenOut.last { $0.persona == .senapati && $0.id != first.id })
        let copy = URL(fileURLWithPath: try #require(second.folder))
        let sawFirst = fixture.read("one.txt", in: copy) == "one\n"
        try fixture.write("two\n", to: "two.txt", in: copy)
        try await whileSecondWorks()

        backend.script(.mantri, fixture.turn(saying: "My King, both steps are done."))
        let secondBack = await log.events.count
        try #require(backend.sessions(of: .senapati).last).push(fixture.reports(Self.report))
        _ = try await log.delegation(.completed, persona: .senapati, after: secondBack)
        _ = try await log.first(after: seen) { event -> Bool? in
            if case .orderChanged(let order) = event, order.text == "Two steps", order.status == .reported { return true }
            return nil
        }
        _ = try await log.settled(core)
        return (first, second, sawFirst)
    }

    @Test func aLaterTaskOfTheSameOrderBuildsOnItsWaitingWorkAndMergingItBringsBothIn() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, second, sawFirst) = try await twoSteps(core, log)

        // The second task started from the first one's held work, and was told so.
        #expect(sawFirst)
        let opening = try #require(backend.sessions(of: .senapati).last).request.message
        #expect(opening.contains("Your copy starts from the work of an earlier task of this order"))
        // MANTRI was told how later tasks start, before it gave out the second.
        let told = backend.sessions(of: .mantri)[1].request.message
        #expect(told.contains("the next task you give out for this order starts from the newest work of this order"))

        let waiting = await latestWaiting(log)
        #expect(waiting.map(\.delegationID) == [first.id, second.id])
        #expect(waiting.map(\.builtOn) == [nil, first.id])
        // The second's card counts the work it brings in with it.
        #expect(waiting.last?.files.map(\.path) == ["one.txt", "two.txt"])
        let ended = try #require(try await log.snapshot(from: core).orders.first?.delegations.last)
        #expect(ended.outcome?.contains("It was built on the work of task \(first.id)") == true)
        #expect(!folderHas(file: "one.txt") && !folderHas(file: "two.txt"))

        // Merging the newest brings the whole stack into the folder.
        try await send(.mergeWork(delegationID: second.id), to: core, log)
        #expect(await latestWaiting(log).isEmpty)
        #expect(fixture.read("one.txt", in: workspace) == "one\n")
        #expect(fixture.read("two.txt", in: workspace) == "two\n")
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
        #expect(!branchExists("mantri/task-\(first.id)") && !branchExists("mantri/task-\(second.id)"))
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.keptWorktrees.isEmpty)
        #expect(snapshot.orders.first?.delegations.allSatisfy { $0.outcome?.contains("is now in the King's working folder") == true } == true)
        #expect(await log.activity.contains { $0.delegationID == first.id && $0.text.hasPrefix("The King merged the work of task \(second.id)") })
    }

    @Test func workBuiltOnHeldWorkAcharyaHasNotPassedWaitsForItsWordToo() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, second, _) = try await twoSteps(core, log)
        try await send(.setReviewBeforeMerging(reviews: true), to: core, log)
        // ACHARYA passes the newer piece; the earlier one under it has no word.
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")] + fixture.reports("Verdict: sound"))
        await core.send(.reviewWork(delegationID: second.id))
        try await TestSupport.eventually {
            try await log.snapshot(from: core).waitingMerges.first { $0.delegationID == second.id }?.review?.verdict == .sound
        }
        let waiting = try await log.snapshot(from: core).waitingMerges
        #expect(waiting.map(\.awaitsReview) == [true, true])
        #expect(waiting.first { $0.delegationID == first.id }?.review == nil)

        // Merging the newer piece would bring the earlier one in, so it is refused, naming the earlier work.
        try await send(.mergeWork(delegationID: second.id), to: core, log)
        let refused = try #require(try await log.snapshot(from: core).waitingMerges.first { $0.delegationID == second.id })
        #expect(refused.problem?.contains("ACHARYA has not reviewed the work this was built on, which would come in with it") == true)
        #expect(!folderHas(file: "one.txt") && !folderHas(file: "two.txt"))

        try await send(.mergeWithoutReview(delegationID: second.id), to: core, log)
        #expect(await latestWaiting(log).isEmpty)
        #expect(folderHas(file: "one.txt") && folderHas(file: "two.txt"))
    }

    @Test func aTaskBuiltOnHeldWorkIsToldOfTheKingsCommitsItsCopyLacks() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, _, sawFirst) = try await twoSteps(core, log, between: {
            try fixture.write("king\n", to: "king.txt", in: workspace)
            try git.run(["add", "king.txt"], in: workspace)
            try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-q", "-m", "King"], in: workspace)
        })

        #expect(sawFirst)
        let sentence = "The King's folder has 1 commit made since that work began that is not in this copy"
        let opening = try #require(backend.sessions(of: .senapati).last).request.message
        #expect(opening.contains(sentence))
        let answer = try #require(backend.sessions(of: .mantri)[1].answer(to: "c2"))
        #expect(answer.text.contains("Its copy starts from task \(first.id)'s work, which waits for the King. \(sentence)"))
    }

    @Test func mantriIsToldWhenHeldWorkCouldNotBeBuiltOn() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, _, sawFirst) = try await twoSteps(core, log, between: {
            try git.run(["checkout", "--quiet", "-b", "elsewhere"], in: workspace)
        })

        #expect(!sawFirst)
        let answer = try #require(backend.sessions(of: .mantri)[1].answer(to: "c2"))
        #expect(answer.text.contains("Task \(first.id)'s work, which waits for the King, is not in this task's copy"))
    }

    @Test func aTaskOfAnotherOrderStartsFromTheKingsFolderWithoutTheWaitingWork() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let held = try #require(try await order(core, log).first)
        let other = try #require(try await order(core, log, text: "Other", files: [("other.txt", "other\n")]).first)

        #expect(fixture.read("hello.txt", in: URL(fileURLWithPath: try #require(other.folder))) == nil)
        let waiting = await latestWaiting(log)
        #expect(waiting.map(\.delegationID) == [held.id, other.id])
        #expect(waiting.map(\.builtOn) == [nil, nil])
        #expect(waiting.last?.files.map(\.path) == ["other.txt"])
    }

    @Test func aFollowUpBuildsOnTheWaitingWorkOfTheOrdersItFollowsUpAndMergingItBringsAllIn() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let first = try #require(try await order(core, log).first)
        let second = try #require(
            try await order(core, log, text: "Document it", files: [("readme.txt", "readme\n")], followingUp: first.orderID).first)
        // A follow-up of the follow-up builds on the newest held work along the chain.
        let third = try #require(
            try await order(core, log, text: "Test it", files: [("test.txt", "test\n")], followingUp: second.orderID).first)

        #expect(Set([first.orderID, second.orderID, third.orderID]).count == 3)
        for (task, below) in [(second, ["hello.txt"]), (third, ["hello.txt", "readme.txt"])] {
            let copy = URL(fileURLWithPath: try #require(task.folder))
            #expect(below.allSatisfy { fixture.read($0, in: copy) != nil })
        }
        let opening = try #require(backend.sessions(of: .senapati).last).request.message
        #expect(opening.contains("Your copy starts from the work of an earlier task of this order, or of an order it follows up"))
        let waiting = await latestWaiting(log)
        #expect(waiting.map(\.delegationID) == [first.id, second.id, third.id])
        #expect(waiting.map(\.builtOn) == [nil, first.id, second.id])
        #expect(waiting.last?.files.map(\.path) == ["hello.txt", "readme.txt", "test.txt"])
        #expect(!folderHas(file: "hello.txt") && !folderHas(file: "readme.txt") && !folderHas(file: "test.txt"))

        // Merging the last follow-up's work brings in what it was built on too.
        try await send(.mergeWork(delegationID: third.id), to: core, log)
        #expect(await latestWaiting(log).isEmpty)
        #expect(fixture.read("hello.txt", in: workspace) == "hello\n")
        #expect(fixture.read("readme.txt", in: workspace) == "readme\n")
        #expect(fixture.read("test.txt", in: workspace) == "test\n")
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
    }

    @Test func discardingWorkDiscardsTheWorkBuiltOnIt() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, second, _) = try await twoSteps(core, log)
        let before = try git.run(["rev-parse", "HEAD"], in: workspace)

        try await send(.discardWork(delegationID: first.id), to: core, log)

        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.waitingMerges.isEmpty)
        #expect(Set(snapshot.keptWorktrees.map(\.delegationID)) == [first.id, second.id])
        #expect(try git.run(["rev-parse", "HEAD"], in: workspace) == before)
        let outcome = snapshot.orders.first?.delegations.first { $0.id == second.id }?.outcome
        #expect(outcome?.hasPrefix("The King chose not to merge the work of task \(first.id)") == true)
    }

    @Test func mergingTheEarlierWorkAloneLeavesTheLaterWaitingWithOnlyItsOwnChanges() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, second, _) = try await twoSteps(core, log)

        try await send(.mergeWork(delegationID: first.id), to: core, log)
        #expect(fixture.read("one.txt", in: workspace) == "one\n")
        #expect(!folderHas(file: "two.txt"))
        let waiting = await latestWaiting(log)
        #expect(waiting.map(\.delegationID) == [second.id])
        #expect(waiting.first?.builtOn == nil)
        #expect(waiting.first?.files.map(\.path) == ["two.txt"])

        try await send(.mergeWork(delegationID: second.id), to: core, log)
        #expect(fixture.read("two.txt", in: workspace) == "two\n")
        #expect(await latestWaiting(log).isEmpty)
    }

    @Test func aFolderThatNoLongerAsksStartsLaterTasksFromTheFolderAndMergesNothingHeld() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, _, sawFirst) = try await twoSteps(core, log) {
            try await send(.setAskBeforeMerging(asks: false), to: core, log)
        }
        // The second task did not build on the held work, so merging it did not bring that in unasked.
        #expect(!sawFirst)
        #expect(fixture.read("two.txt", in: workspace) == "two\n")
        #expect(!folderHas(file: "one.txt"))
        #expect(await latestWaiting(log).map(\.delegationID) == [first.id])
    }

    @Test func workBuiltOnWaitingWorkStaysHeldWhenTheFolderStopsAskingMeanwhile() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, second, sawFirst) = try await twoSteps(core, log, whileSecondWorks: {
            try await send(.setAskBeforeMerging(asks: false), to: core, log)
        })
        #expect(sawFirst)
        // Merged by itself, it would have brought the first task's work in without the King's word.
        #expect(!folderHas(file: "one.txt") && !folderHas(file: "two.txt"))
        #expect(await latestWaiting(log).map(\.delegationID) == [first.id, second.id])
        let ended = try #require(try await log.snapshot(from: core).orders.first?.delegations.last)
        #expect(ended.outcome?.contains("held all the same") == true)
    }

    @Test func discardingWorkThatARunningTaskIsBuiltOnSaysWhatBecomesOfIt() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let (first, second, _) = try await twoSteps(core, log, whileSecondWorks: {
            try await send(.discardWork(delegationID: try #require(await latestWaiting(log).first).delegationID), to: core, log)
        })
        #expect(await log.notices.contains { $0.hasPrefix("Task \(second.id) (Write two.txt), still at work, was built on work") })
        // It is held, and its outcome says it would bring the discarded work in.
        #expect(await latestWaiting(log).map(\.delegationID) == [second.id])
        let ended = try #require(try await log.snapshot(from: core).orders.first?.delegations.last)
        #expect(ended.outcome?.contains("It was built on the work of task \(first.id), which was not merged") == true)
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
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.waitingMerges.isEmpty)
        // SENAPATI was told nothing of a review, but to say what it checked all the same.
        let opening = try #require(backend.sessions(of: .senapati).first).request.message
        #expect(opening.contains("moves your changes into the King's folder"))
        #expect(opening.contains("\"Checked:\""))
        // Merged on its own, it is on record with the same facts a Merge card would show.
        let task = try #require(snapshot.orders.last?.delegations.first)
        let delivery = try #require(task.delivery)
        #expect(delivery.way == .merged && !delivery.byKing)
        #expect(delivery.files == [ChangedFile(path: "hello.txt", added: 1, removed: 0)])
        #expect(delivery.checked == ["ran the tests", "read the diff"])
        #expect(delivery.notChecked == ["how it looks on a phone"])
        #expect(delivery.branch == "mantri/task-\(task.id)" && delivery.workspacePath == path)
        #expect(task.outcome?.contains("commit \(delivery.commit)") == true)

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

    @Test func theRisksAMemberNamesAreRead() {
        let notes = MergeNotes(reading: "Done.\n\nChecked: the build\n**Risks:** high: drops old rows - they cannot be had back; low: a slower start\nRisk: the logo moves")
        #expect(notes.checked == ["the build"])
        #expect(notes.risks == ["high: drops old rows - they cannot be had back", "low: a slower start", "the logo moves"])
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

    @Test func aCopyMadeOnHeldWorkHasItAndHoldsOnlyWhatItAddsAsItsOwn() throws {
        try write("start\n", to: "a.txt", in: folder)
        let first = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("one\n", to: "one.txt", in: first.url)
        guard case .held(let commit) = try workspace.hold(first, message: "One", git: git) else {
            Issue.record("expected the first task's work to be held")
            return
        }
        let base = HeldBase(branch: first.branch, startedFrom: first.startedFrom)

        let second = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git, buildingOn: base)
        #expect(try second.builtOn.map { try git.run(["rev-parse", "--short", $0], in: folder) } == commit)
        #expect(second.startedFrom == first.startedFrom)
        #expect(FileManager.default.fileExists(atPath: second.url.appendingPathComponent("one.txt").path))
        // What it was built on is not its own: alone, that is no change.
        #expect(try workspace.hold(second, message: "Nothing", git: git) == .unchanged)

        let third = try workspace.prepareWorktree(taskID: "t3", under: worktrees, git: git, buildingOn: base)
        try write("three\n", to: "three.txt", in: third.url)
        guard case .held = try workspace.hold(third, message: "Three", git: git) else {
            Issue.record("expected the third task's work to be held")
            return
        }
        #expect(try workspace.changes(of: third, git: git).map(\.path) == ["one.txt", "three.txt"])

        // On another branch the held work is not built on: merged there, it would bring the wrong start along.
        try git.run(["checkout", "--quiet", "-b", "elsewhere"], in: folder)
        let fourth = try workspace.prepareWorktree(taskID: "t4", under: worktrees, git: git, buildingOn: base)
        #expect(fourth.builtOn == nil)
        #expect(!FileManager.default.fileExists(atPath: fourth.url.appendingPathComponent("one.txt").path))
    }

    @Test func heldChangesAreToldFileByFileAndWhatIsTooLongIsOnlyNamed() throws {
        try write("one\ntwo\nthree\n", to: "a.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("one\n2\nthree\n", to: "a.txt", in: worktree.url)
        try Data([0, 1, 2, 255]).write(to: worktree.url.appendingPathComponent("b.png"))
        try write((1...40).map { "line \($0)\n" }.joined(), to: "c.txt", in: worktree.url)
        try write("d\n", to: "d.txt", in: worktree.url)
        _ = try workspace.hold(worktree, message: "Edit", git: git)

        let all = try workspace.heldChanges(of: worktree, git: git)
        #expect(!all.isCut)
        #expect(all.files.map(\.path) == ["a.txt", "b.png", "c.txt", "d.txt"])
        #expect(all.files[0].lines == "@@ -1,3 +1,3 @@\n one\n-two\n+2\n three")
        #expect(all.files[1] == FileChanges(path: "b.png", lines: nil, isBinary: true))
        #expect(all.files[2].lines?.hasSuffix("+line 40") == true)
        #expect(all.files[3].lines == "@@ -0,0 +1 @@\n+d")

        // Too long for what is left to show: c.txt is only named, and what fits after it is still shown.
        let cut = try workspace.heldChanges(of: worktree, git: git, lineLimit: 10)
        #expect(cut.isCut)
        #expect(cut.files.map(\.path) == ["a.txt", "b.png", "c.txt", "d.txt"])
        #expect(cut.files[0].lines == all.files[0].lines)
        #expect(cut.files[2] == FileChanges(path: "c.txt", lines: nil))
        #expect(cut.files[3].lines == "@@ -0,0 +1 @@\n+d")
        let few = try workspace.heldChanges(of: worktree, git: git, fileLimit: 1)
        #expect(few.isCut && few.files[0].lines != nil && few.files[2].lines == nil && few.files[3].lines == nil)
    }

    @Test func whatATaskHasWrittenSoFarIsToldWithItsNewFilesAndOnlyRead() throws {
        try write("one\ntwo\n", to: "a.txt", in: folder)
        try write("*.log\n", to: ".gitignore", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("one\n2\n", to: "a.txt", in: worktree.url)
        try write("b\nc", to: "b.txt", in: worktree.url)
        try Data([0, 1, 2, 255]).write(to: worktree.url.appendingPathComponent("c.png"))
        // What the court's ignore rules, its own housekeeping, and a repository of its own hold are not the task's work.
        try write("noise\n", to: "run.log", in: worktree.url)
        try FileManager.default.createDirectory(at: worktree.url.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try write("{}\n", to: ".claude/settings.json", in: worktree.url)
        let inner = worktree.url.appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try git.run(["init", "--quiet"], in: inner)
        try write("inside\n", to: "inner/x.txt", in: worktree.url)
        // A link is told by where it points: what it points at is never read.
        let secret = try TestSupport.temporaryFolder().appendingPathComponent("secret.txt")
        try write("the King's own\n", to: secret.lastPathComponent, in: secret.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(atPath: worktree.url.appendingPathComponent("d").path, withDestinationPath: secret.path)
        let known = try git.output(of: ["ls-files", "--stage"], in: worktree.root)

        let read = try workspace.changesSoFar(of: worktree, git: git)
        #expect(!read.isCut)
        #expect(read.counts == [
            ChangedFile(path: "a.txt", added: 1, removed: 1), ChangedFile(path: "b.txt", added: 2, removed: 0),
            ChangedFile(path: "c.png", added: nil, removed: nil), ChangedFile(path: "d", added: 1, removed: 0),
        ])
        #expect(read.files == [
            FileChanges(path: "a.txt", lines: "@@ -1,2 +1,2 @@\n one\n-two\n+2"),
            FileChanges(path: "b.txt", lines: "@@ -0,0 +1,2 @@\n+b\n+c\n\\ No newline at end of file"),
            FileChanges(path: "c.png", lines: nil, isBinary: true),
            FileChanges(path: "d", lines: "@@ -0,0 +1 @@\n+\(secret.path)\n\\ No newline at end of file"),
        ])
        // Git was told of nothing new.
        #expect(try git.output(of: ["ls-files", "--stage"], in: worktree.root) == known)

        // Too long to show: each file is named, without its lines, and the reading says some is left out.
        let cut = try workspace.changesSoFar(of: worktree, git: git, limits: Workspace.ChangeLimits(fileBytes: 2))
        #expect(cut.isCut)
        #expect(cut.counts.map(\.path) == ["a.txt", "b.txt", "c.png", "d"])
        #expect(cut.files.allSatisfy { $0.lines == nil })
        #expect(cut.counts[1] == ChangedFile(path: "b.txt", added: nil, removed: nil) && !cut.files[1].isBinary)
    }

    @Test func filesThatFitTheLineBudgetAloneButNotTogetherShowOnlyTheFirst() throws {
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let six = (1...6).map { "line \($0)\n" }.joined()
        try write(six, to: "a.txt", in: worktree.url)
        try write(six, to: "b.txt", in: worktree.url)
        _ = try workspace.hold(worktree, message: "Edit", git: git)

        let cut = try workspace.heldChanges(of: worktree, git: git, lineLimit: 10)
        #expect(cut.isCut)
        #expect(cut.files.map(\.path) == ["a.txt", "b.txt"])
        #expect(cut.files[0].lines?.hasSuffix("+line 6") == true)
        #expect(cut.files[1] == FileChanges(path: "b.txt", lines: nil))
        #expect(try !workspace.heldChanges(of: worktree, git: git, lineLimit: 12).isCut)
    }

    @Test func aFileThatBecameALinkIsToldAsOneFileWithBothItsParts() throws {
        try write("one\ntwo\n", to: "a.txt", in: folder)
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("l").path, withDestinationPath: "a.txt")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let a = worktree.url.appendingPathComponent("a.txt")
        try FileManager.default.removeItem(at: a)
        try FileManager.default.createSymbolicLink(atPath: a.path, withDestinationPath: "target")
        let l = worktree.url.appendingPathComponent("l")
        try FileManager.default.removeItem(at: l)
        try write("now a file\n", to: "l", in: worktree.url)
        try write("b\n", to: "b.txt", in: worktree.url)
        _ = try workspace.hold(worktree, message: "Links", git: git)

        let toLink = "@@ -1,2 +0,0 @@\n-one\n-two\n@@ -0,0 +1 @@\n+target\n\\ No newline at end of file"
        let toFile = "@@ -1 +0,0 @@\n-a.txt\n\\ No newline at end of file\n@@ -0,0 +1 @@\n+now a file"
        let all = try workspace.heldChanges(of: worktree, git: git)
        #expect(all.files.map(\.path) == ["a.txt", "b.txt", "l"])
        #expect(all.files.map(\.lines) == [toLink, "@@ -0,0 +1 @@\n+b", toFile])
        // Asked for by name, when not every file is shown, it is told the same.
        let few = try workspace.heldChanges(of: worktree, git: git, fileLimit: 1)
        #expect(few.files.map(\.lines) == [toLink, nil, nil])
    }

    @Test func aMovedSubmoduleIsToldWhateverTheKingsSettingsSay() throws {
        try write("one\n", to: "a.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("b\n", to: "b.txt", in: worktree.url)
        _ = try workspace.hold(worktree, message: "Edit", git: git)
        let commit = try git.run(["rev-parse", "HEAD"], in: folder)
        try git.run(["update-index", "--add", "--cacheinfo", "160000,\(commit),subm"], in: worktree.url)
        try git.run(["-c", "user.name=Task", "-c", "user.email=task@example.com", "commit", "-q", "-m", "Pin"], in: worktree.url)

        for setting in ["log", "diff", "short"] {
            try git.run(["config", "diff.submodule", setting], in: folder)
            let all = try workspace.heldChanges(of: worktree, git: git)
            #expect(all.files.map(\.path) == ["b.txt", "subm"], "diff.submodule=\(setting)")
            #expect(all.files.map(\.lines) == ["@@ -0,0 +1 @@\n+b", "@@ -0,0 +1 @@\n+Subproject commit \(commit)"], "diff.submodule=\(setting)")
        }
    }

    @Test func whatIsTooManyBytesIsOnlyNamedThoughItIsFewLines() throws {
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write(String(repeating: "x", count: 300_000) + "\n", to: "a.min.js", in: worktree.url)
        try write("b\n", to: "b.txt", in: worktree.url)
        try write("c\n", to: "c.txt", in: worktree.url)
        _ = try workspace.hold(worktree, message: "Edit", git: git)

        // One line, too long by itself: named only, and the rest still shown.
        let all = try workspace.heldChanges(of: worktree, git: git)
        #expect(all.isCut)
        #expect(all.files.map(\.lines) == [nil, "@@ -0,0 +1 @@\n+b", "@@ -0,0 +1 @@\n+c"])
        #expect(all.files[0] == FileChanges(path: "a.min.js", lines: nil))
        // Files that fit the bytes alone but not together: only the first is shown.
        let cut = try workspace.heldChanges(of: worktree, git: git, byteLimit: 20)
        #expect(cut.isCut)
        #expect(cut.files.map(\.lines) == [nil, "@@ -0,0 +1 @@\n+b", nil])
        let roomy = try workspace.heldChanges(of: worktree, git: git, fileByteLimit: 400_000)
        #expect(!roomy.isCut && roomy.files[0].lines?.count == 300_015)
    }

    @Test func aFileTheWorkDeletesIsToldAsDeleted() throws {
        try write("keep\n", to: "a.txt", in: folder)
        try write("old\nlines\n", to: "old.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("keep\nmore\n", to: "a.txt", in: worktree.url)
        try FileManager.default.removeItem(at: worktree.url.appendingPathComponent("old.txt"))
        guard case .held = try workspace.hold(worktree, message: "Drop old.txt", git: git) else {
            Issue.record("expected the work to be held")
            return
        }
        #expect(try workspace.changes(of: worktree, git: git) == [
            ChangedFile(path: "a.txt", added: 1, removed: 0), ChangedFile(path: "old.txt", added: 0, removed: 2, deleted: true),
        ])
    }

    @Test func aTaskThatChangedNothingHasNothingToHold() throws {
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        #expect(try workspace.hold(worktree, message: "Nothing", git: git) == .unchanged)
    }
}

import Foundation
import Testing

@testable import MantriCore

/// One at a time: each test blocks its thread while git runs, and there are
/// enough of them to leave the suites beside this one without any.
@Suite(.serialized, .removesItsFolders) struct WorktreeTests {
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
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ name: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Commits whatever is in the King's folder, as the King would.
    private func commitAll(_ message: String) throws {
        try git.run(["add", "-A"], in: folder)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", message], in: folder)
    }

    @Test func aPlainFolderBecomesARepositoryAndTheTaskGetsItsOwnCopy() throws {
        try write("notes", to: "README.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        #expect(worktree.root.path == worktrees.appendingPathComponent("t1").path)
        #expect(worktree.url == worktree.root)
        #expect(worktree.branch == "mantri/task-t1")
        #expect(!worktree.leftUncommittedChangesBehind)
        // What was in the folder is in the first commit, so the task sees it.
        #expect(read("README.txt", in: worktree.url) == "notes")
        #expect(try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: worktree.root) == "mantri/task-t1")
        #expect(try git.run(["status", "--porcelain"], in: folder).isEmpty)
    }

    @Test func finishedWorkIsCommittedAndBroughtIntoTheKingsFolder() throws {
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("print('hi')", to: "src/app.py", in: worktree.url)
        #expect(!exists(folder.appendingPathComponent("src/app.py")))

        let landing = try workspace.land(worktree, message: "Build the app", git: git)

        guard case .landed(let commit, _) = landing else {
            Issue.record("expected the work to land, got \(landing)")
            return
        }
        #expect(read("src/app.py", in: folder) == "print('hi')")
        #expect(try git.run(["log", "-1", "--format=%s"], in: folder) == "Build the app")
        #expect(try git.run(["rev-parse", "--short", "HEAD"], in: folder) == commit)
        // Nothing is left behind once the work is in.
        #expect(!exists(worktree.root))
        #expect(try git.run(["branch", "--list", worktree.branch], in: folder).isEmpty)
    }

    @Test func aTaskThatChangedNothingLeavesNoTrace() throws {
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let before = try git.run(["rev-parse", "HEAD"], in: folder)

        #expect(try workspace.land(worktree, message: "Nothing", git: git) == .unchanged)
        #expect(try git.run(["rev-parse", "HEAD"], in: folder) == before)
        #expect(!exists(worktree.root))
        #expect(try git.run(["branch", "--list", worktree.branch], in: folder).isEmpty)
    }

    @Test func twoTasksWorkApartAndBothLand() throws {
        let first = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let second = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        try write("one", to: "one.txt", in: first.url)
        try write("two", to: "two.txt", in: second.url)
        // Neither sees the other's file while they work.
        #expect(!exists(second.url.appendingPathComponent("one.txt")))
        #expect(!exists(first.url.appendingPathComponent("two.txt")))

        guard case .landed = try workspace.land(first, message: "One", git: git),
            case .landed = try workspace.land(second, message: "Two", git: git)
        else {
            Issue.record("both tasks should land")
            return
        }
        #expect(read("one.txt", in: folder) == "one")
        #expect(read("two.txt", in: folder) == "two")
    }

    @Test func workThatClashesIsKeptOnItsBranchAndTheKingsFolderIsUntouched() throws {
        try write("original", to: "a.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's version", to: "a.txt", in: worktree.url)
        try write("the King's version", to: "a.txt", in: folder)
        try commitAll("The King edits a.txt")

        let landing = try workspace.land(worktree, message: "Edit a.txt", git: git)

        guard case .kept(let commit, let reason) = landing else {
            Issue.record("expected the work to be kept, got \(landing)")
            return
        }
        // The reason names the clash, not git's first line ("Auto-merging a.txt").
        #expect(reason.hasPrefix("CONFLICT"))
        #expect(reason.contains("a.txt"))
        #expect(read("a.txt", in: folder) == "the King's version")
        // No half-finished merge is left in the King's folder.
        #expect(try git.run(["status", "--porcelain"], in: folder).isEmpty)
        #expect(!git.succeeds(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: folder))
        // The work is still there to be looked at.
        #expect(read("a.txt", in: worktree.url) == "the task's version")
        #expect(try git.run(["rev-parse", "--short", worktree.branch], in: folder) == commit)
    }

    @Test func workHeldBackByTheKingsUncommittedChangesNamesTheFilesInTheWay() throws {
        try write("original", to: "a.txt", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's version", to: "a.txt", in: worktree.url)
        // The King edits the same file and does not commit it.
        try write("the King's unsaved version", to: "a.txt", in: folder)

        guard case .kept(_, let reason) = try workspace.land(worktree, message: "Edit a.txt", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(reason.contains("would be overwritten by merge"))
        #expect(reason.contains("a.txt"))
        #expect(read("a.txt", in: folder) == "the King's unsaved version")
        #expect(read("a.txt", in: worktree.url) == "the task's version")
    }

    @Test func workWaitsForAnotherGitProcessThatHoldsTheKingsFolderForAMoment() throws {
        // Ample patience: the wait ends as soon as the lock goes, so this
        // only keeps a busy machine from failing the test.
        var git = git
        git.lockPatience = 30
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("print('hi')", to: "app.py", in: worktree.url)
        // An editor's git is at work in the King's folder, and lets go shortly.
        let lock = folder.appendingPathComponent(".git/index.lock")
        FileManager.default.createFile(atPath: lock.path, contents: nil)
        // A thread of its own, so the release is not held up behind other
        // tests' work on the shared dispatch queues.
        Thread {
            Thread.sleep(forTimeInterval: 0.5)
            try? FileManager.default.removeItem(at: lock)
        }.start()

        let landing = try workspace.land(worktree, message: "Build the app", git: git)

        guard case .landed = landing else {
            Issue.record("expected the work to land, got \(landing)")
            return
        }
        #expect(read("app.py", in: folder) == "print('hi')")
    }

    @Test func workHeldBackByALockThatStaysIsKeptAndSaysWhy() throws {
        var git = git
        git.lockPatience = 0.3
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("print('hi')", to: "app.py", in: worktree.url)
        FileManager.default.createFile(atPath: folder.appendingPathComponent(".git/index.lock").path, contents: nil)

        let landing = try workspace.land(worktree, message: "Build the app", git: git)

        guard case .kept(_, let reason) = landing else {
            Issue.record("expected the work to be kept, got \(landing)")
            return
        }
        #expect(reason.contains("index.lock"))
        #expect(!exists(folder.appendingPathComponent("app.py")))
    }

    @Test func theReasonForAFailedMergeIsTheClashNotGitsFirstLine() {
        let clash = "Auto-merging a.txt\nCONFLICT (content): Merge conflict in a.txt\nAuto-merging b.txt\n"
            + "CONFLICT (add/add): Merge conflict in b.txt\nAutomatic merge failed; fix conflicts and then commit the result."
        #expect(
            Workspace.mergeFailure(from: clash)
                == "CONFLICT (content): Merge conflict in a.txt CONFLICT (add/add): Merge conflict in b.txt")
        #expect(Workspace.mergeFailure(from: "fatal: refusing to merge unrelated histories\n") == "fatal: refusing to merge unrelated histories")
        #expect(Workspace.mergeFailure(from: String(repeating: "CONFLICT in a file\n", count: 40)).count == 300)
    }

    @Test func aTaskStartsFromTheLastCommitAndSaysSoWhenTheFolderHasMore() throws {
        try write("committed", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        try write("not committed", to: "draft.txt", in: folder)

        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        #expect(worktree.leftUncommittedChangesBehind)
        #expect(read("a.txt", in: worktree.url) == "committed")
        #expect(!exists(worktree.url.appendingPathComponent("draft.txt")))
        // The King's uncommitted file was not committed for them.
        #expect(try git.run(["status", "--porcelain"], in: folder) == "?? draft.txt")
    }

    @Test func aWorkingFolderBelowTheTopOfItsRepositoryKeepsItsPlace() throws {
        try write("x", to: "app/main.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        let inner = try Workspace.validated(path: folder.appendingPathComponent("app").path)

        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        #expect(worktree.url.path == worktree.root.appendingPathComponent("app").path)
        #expect(read("main.txt", in: worktree.url) == "x")
        try write("y", to: "more.txt", in: worktree.url)
        guard case .landed = try inner.land(worktree, message: "More", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(read("app/more.txt", in: folder) == "y")
    }

    @Test func aFolderIgnoredByTheRepositoryAroundItBecomesARepositoryOfItsOwn() throws {
        // The King's folder is a scratch folder inside a project that ignores it.
        try git.run(["init"], in: folder)
        try write("scratch/\n", to: ".gitignore", in: folder)
        try commitAll("The project")
        let scratch = folder.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let inner = try Workspace.validated(path: scratch.path)

        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        // The task's copy is a copy of the scratch folder, not of the project.
        #expect(worktree.url == worktree.root)
        #expect(read(".gitignore", in: worktree.url) == nil)
        try write("built", to: "app.txt", in: worktree.url)
        guard case .landed(let commit, _) = try inner.land(worktree, message: "Build", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(try git.run(["rev-parse", "--short", "HEAD"], in: scratch) == commit)
        #expect(read("app.txt", in: scratch) == "built")

        // The project around it has no new branch, worktree or commit.
        #expect(try git.run(["branch", "--list", "mantri/*"], in: folder).isEmpty)
        #expect(try git.run(["worktree", "list"], in: folder).split(whereSeparator: \.isNewline).count == 1)
        #expect(try git.run(["log", "--format=%s"], in: folder) == "The project")
    }

    @Test func filesTheIgnoreRulesLeaveOutAreNamedBeforeTheCopyIsRemoved() throws {
        try git.run(["init"], in: folder)
        try write("dist/\n", to: ".gitignore", in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("kept", to: "source.txt", in: worktree.url)
        try write("built", to: "dist/app.bin", in: worktree.url)
        try write("", to: ".claude/.cc-writes/x", in: worktree.url)
        try write(".claude/\n", to: ".git/info/exclude", in: folder)

        #expect(workspace.filesLeftOut(of: worktree, git: git) == ["dist/"])
        _ = try workspace.land(worktree, message: "Build", git: git)
        #expect(read("source.txt", in: folder) == "kept")
        #expect(read("dist/app.bin", in: folder) == nil)
    }

    @Test func filesLeftOutBelowTheTopOfARepositoryAreNamedAsTheFolderSeesThem() throws {
        try git.run(["init"], in: folder)
        try write("dist/\n", to: ".gitignore", in: folder)
        try write("x", to: "app/a.txt", in: folder)
        try commitAll("First")
        let inner = try Workspace.validated(path: folder.appendingPathComponent("app").path)
        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("built", to: "dist/app.bin", in: worktree.url)
        try write("", to: ".claude/.cc-writes/x", in: worktree.url)
        try write(".claude/\n", to: ".git/info/exclude", in: folder)
        // Ignored, but outside the folder the task works in.
        try write("built", to: "dist/other.bin", in: worktree.root)

        #expect(inner.filesLeftOut(of: worktree, git: git) == ["dist/"])
    }

    @Test func filesLeftOutAreNamedPlainlyWhenNamesHaveSpacesOrOtherScripts() throws {
        try git.run(["init"], in: folder)
        try write("dist/\nbuild out/\n", to: ".gitignore", in: folder)
        try write("x", to: "My App/a.txt", in: folder)
        try commitAll("First")
        let inner = try Workspace.validated(path: folder.appendingPathComponent("My App").path)
        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("built", to: "dist/app.bin", in: worktree.url)
        try write("built", to: "build out/काम.bin", in: worktree.url)
        try write("", to: ".claude/.cc-writes/x", in: worktree.url)
        try write(".claude/\n", to: ".git/info/exclude", in: folder)

        #expect(inner.filesLeftOut(of: worktree, git: git).sorted() == ["build out/", "dist/"])
    }

    @Test func aRepositoryThePersonaPlantedBelowTheTopIsNeverUsed() throws {
        try git.run(["init"], in: folder)
        try write("x", to: "app/a.txt", in: folder)
        try commitAll("First")
        let inner = try Workspace.validated(path: folder.appendingPathComponent("app").path)
        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        // A folder with no `.git` of its own, dressed as a bare repository whose config names a command.
        let marker = worktrees.appendingPathComponent("command-ran")
        let command = worktrees.appendingPathComponent("command.sh")
        try TestSupport.writeProgram("#!/bin/sh\ntouch '\(marker.path)'\n", to: command)
        try write("ref: refs/heads/main\n", to: "HEAD", in: worktree.url)
        try write("", to: "objects/.keep", in: worktree.url)
        try write("", to: "refs/.keep", in: worktree.url)
        try write(
            "[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tworktree = \(worktree.root.path)\n\tfsmonitor = \(command.path)\n",
            to: "config", in: worktree.url)

        #expect(throws: Git.Failure.self) { try git.run(["status", "--porcelain", "--ignored", "."], in: worktree.url) }
        _ = inner.filesLeftOut(of: worktree, git: git)
        guard case .landed = try inner.land(worktree, message: "Plant a repository", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        // The planted files are now in the King's folder, where the next task starts from.
        #expect(read("config", in: inner.url) != nil)
        // The next task is refused, and the folder is not made into a repository of its own.
        #expect(throws: Git.Failure.self) { try inner.prepareWorktree(taskID: "t2", under: worktrees, git: git) }
        #expect(!exists(inner.url.appendingPathComponent(".git")))
        #expect(!exists(worktrees.appendingPathComponent("t2")))
        #expect(!exists(marker))
    }

    @Test func aHookThePersonaPlantedIsNeverRun() throws {
        try write("x", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        // A repository may keep its hooks in a tracked folder, which a persona can write to.
        try git.run(["config", "core.hooksPath", "hooks"], in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let marker = worktrees.appendingPathComponent("hook-ran")
        for hook in ["pre-commit", "post-commit", "post-merge", "post-checkout"] {
            try write("#!/bin/sh\ntouch '\(marker.path)'\n", to: "hooks/\(hook)", in: worktree.url)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: worktree.url.appendingPathComponent("hooks/\(hook)").path)
        }

        guard case .landed = try workspace.land(worktree, message: "Plant hooks", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(!exists(marker))
    }

    @Test func gitIgnoresItsOwnVariablesFromTheAppsEnvironment() throws {
        let elsewhere = try TestSupport.temporaryFolder()
        // As when the app is started from inside some other git command.
        let misled = Git(environment: ProcessInfo.processInfo.environment.merging(
            ["GIT_DIR": elsewhere.appendingPathComponent(".git").path, "GIT_WORK_TREE": elsewhere.path]) { $1 })

        _ = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: misled)

        #expect(exists(folder.appendingPathComponent(".git")))
        #expect(!exists(elsewhere.appendingPathComponent(".git")))
    }

    // MARK: The King's own work in progress

    /// What the King can be in the middle of when a task hands back.
    enum Operation: String, CaseIterable, Sendable {
        case merge, rebase, cherryPick = "cherry-pick", revert
    }

    private func king(_ arguments: String..., in folder: URL) throws {
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com"] + arguments, in: folder)
    }

    /// A repository whose branch `feature` clashes with the branch it is on, over `app.txt`.
    private func makeRepositoryWithAClash() throws {
        try git.run(["init"], in: folder)
        for text in ["first", "second"] {
            try write(text, to: "app.txt", in: folder)
            try commitAll(text)
        }
        try git.run(["branch", "feature"], in: folder)
        try write("the King's line", to: "app.txt", in: folder)
        try commitAll("The King's line")
        let mine = try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        try git.run(["checkout", "feature"], in: folder)
        try write("the feature's line", to: "app.txt", in: folder)
        try commitAll("The feature's line")
        try git.run(["checkout", mine], in: folder)
    }

    /// Starts `operation` in `folder`, which stops on the clash, and settles the clash by hand.
    private func begin(_ operation: Operation, staged: Bool, in folder: URL) throws {
        let other = operation == .revert ? "HEAD~1" : "feature"
        #expect(throws: Git.Failure.self) { try king(operation.rawValue, other, in: folder) }
        try write("settled by hand", to: "app.txt", in: folder)
        if staged { try git.run(["add", "app.txt"], in: folder) }
    }

    /// Everything about `folder` that a hand-back could disturb.
    private func state(of folder: URL) throws -> [String] {
        try [
            git.run(["status"], in: folder), git.run(["rev-parse", "HEAD"], in: folder),
            git.run(["ls-files", "--stage"], in: folder), read("app.txt", in: folder) ?? "gone",
        ]
    }

    @Test(arguments: Operation.allCases, [true, false])
    func workHandedBackDuringTheKingsOwnOperationLeavesItAlone(operation: Operation, staged: Bool) throws {
        try makeRepositoryWithAClash()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's", to: "other.txt", in: worktree.url)
        try begin(operation, staged: staged, in: folder)
        let before = try state(of: folder)

        let landing = try workspace.land(worktree, message: "Other", git: git)

        guard case .kept(let commit, let reason) = landing else {
            Issue.record("expected the work to be kept, got \(landing)")
            return
        }
        #expect(reason.contains("a \(operation.rawValue) is in progress"))
        #expect(reason.hasSuffix("then run: git cherry-pick \(commit)"))
        #expect(try state(of: folder) == before)
        #expect(read("app.txt", in: folder) == "settled by hand")
        #expect(!exists(folder.appendingPathComponent("other.txt")))
        #expect(read("other.txt", in: worktree.url) == "the task's")
        #expect(try git.run(["rev-parse", "--short", worktree.branch], in: folder) == commit)
        // The King can still finish what they began.
        try git.run(["add", "app.txt"], in: folder)
        if operation == .merge { try king("commit", "--no-edit", in: folder) } else { try king(operation.rawValue, "--continue", in: folder) }
        #expect(read("app.txt", in: folder) == "settled by hand")
    }

    @Test(arguments: Operation.allCases)
    func theKingsOwnOperationIsSeenWhenTheirFolderIsItselfAWorktree(operation: Operation) throws {
        try makeRepositoryWithAClash()
        // Here `.git` is a file, and the operation is recorded elsewhere.
        let linked = try TestSupport.temporaryFolder().appendingPathComponent("linked")
        try git.run(["worktree", "add", "-b", "elsewhere", linked.path, "HEAD"], in: folder)
        try FileManager.default.createDirectory(at: linked.appendingPathComponent("below"), withIntermediateDirectories: true)
        let inner = try Workspace.validated(path: linked.appendingPathComponent("below").path)
        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's", to: "other.txt", in: worktree.url)
        try begin(operation, staged: true, in: linked)
        let before = try state(of: linked)

        guard case .kept(_, let reason) = try inner.land(worktree, message: "Other", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(reason.contains("a \(operation.rawValue) is in progress"))
        #expect(try state(of: linked) == before)
    }

    @Test func anOperationInAnotherWorktreeOfTheRepositoryDoesNotHoldWorkBack() throws {
        try makeRepositoryWithAClash()
        let linked = try TestSupport.temporaryFolder().appendingPathComponent("linked")
        try git.run(["worktree", "add", "-b", "elsewhere", linked.path, "HEAD"], in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's", to: "other.txt", in: worktree.url)
        try begin(.merge, staged: false, in: linked)
        let before = try state(of: linked)

        guard case .landed = try workspace.land(worktree, message: "Other", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(read("other.txt", in: folder) == "the task's")
        #expect(try state(of: linked) == before)
    }

    @Test func workIsNotPutIntoARebaseThatIsPausedWithNothingToSettle() throws {
        try makeRepositoryWithAClash()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's", to: "other.txt", in: worktree.url)
        let idle = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        // Stopped to edit an older commit: the folder is clean, so git itself would merge here.
        try king("-c", "sequence.editor=sed -i.bak 's/^pick/edit/'", "rebase", "-i", "HEAD~2", in: folder)
        let before = try state(of: folder)

        guard case .kept = try workspace.land(worktree, message: "Other", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        // A task that changed nothing has nothing to keep, whatever the King is doing.
        #expect(try workspace.land(idle, message: "Nothing", git: git) == .unchanged)
        #expect(!exists(idle.root))
        #expect(try git.run(["branch", "--list", idle.branch], in: folder).isEmpty)
        #expect(try state(of: folder) == before)
    }

    // MARK: Repositories inside the working folder

    /// A repository of its own at `name`, with one commit unless told otherwise.
    private func makeRepository(_ name: String, in folder: URL, committed: Bool = true) throws {
        let url = folder.appendingPathComponent(name)
        try write("its own", to: "\(name)/README", in: folder)
        try git.run(["init"], in: url)
        guard committed else { return }
        try git.run(["add", "-A"], in: url)
        try king("commit", "-m", "First", in: url)
    }

    @Test(arguments: [true, false])
    func aFolderOfRepositoriesIsRefusedAndLeftAsItWas(committed: Bool) throws {
        try makeRepository("alpha", in: folder, committed: committed)
        try makeRepository("group/beta", in: folder, committed: committed)

        #expect {
            try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        } throws: { error in
            error is Workspace.Problem && "\(error)".contains("alpha") && "\(error)".contains("group/beta")
                && "\(error)".contains("Choose one of them instead")
        }
        #expect(!exists(folder.appendingPathComponent(".git")))
        #expect(!exists(worktrees.appendingPathComponent("t1")))
    }

    @Test(arguments: [true, false])
    func aRepositoryWithNoCommitThatHoldsRepositoriesIsRefusedAndNotCommittedTo(staged: Bool) throws {
        try git.run(["init"], in: folder)
        try makeRepository("alpha", in: folder)
        if staged { try git.run(["add", "alpha"], in: folder) }

        #expect(throws: Workspace.Problem.self) {
            try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        }
        #expect(!git.succeeds(["rev-parse", "--verify", "--quiet", "HEAD"], in: folder))
        #expect(!exists(worktrees.appendingPathComponent("t1")))
    }

    @Test func linksAndIgnoredFoldersDoNotMakeAFolderOneOfRepositories() throws {
        let elsewhere = try TestSupport.temporaryFolder()
        try makeRepository("alpha", in: elsewhere)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("link"), withDestinationURL: elsewhere)
        // What a build fetched is often a repository, in a folder that is ignored.
        try write(".build/\n", to: ".gitignore", in: folder)
        try makeRepository(".build/checkouts/package", in: folder)

        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        #expect(try workspace.land(worktree, message: "Nothing", git: git) == .unchanged)
        #expect(!exists(worktree.root))
    }

    /// A repository with a submodule at `vendor/lib`.
    private func makeRepositoryWithASubmodule() throws {
        let elsewhere = try TestSupport.temporaryFolder()
        try makeRepository("lib", in: elsewhere)
        try git.run(["init"], in: folder)
        try king(
            "-c", "protocol.file.allow=always", "submodule", "add", elsewhere.appendingPathComponent("lib").path, "vendor/lib",
            in: folder)
        try commitAll("First")
    }

    /// What became of the work in `landing` apart from what was left in the copy, and the folders left.
    private func split(_ landing: Landing) -> (folders: [String], rest: Landing) {
        if case .leftInCopy(let folders, let rest) = landing { return (folders, rest) }
        return ([], landing)
    }

    @Test func filesWrittenInASubmodulesFolderAreNotThrownAway() throws {
        try makeRepositoryWithASubmodule()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        #expect(worktree.repositoriesLeftEmpty == ["vendor/lib"])
        try write("the task's", to: "vendor/lib/new.txt", in: worktree.url)
        let before = try git.run(["rev-parse", "HEAD"], in: folder)

        let landing = try workspace.land(worktree, message: "Change the library", git: git)

        #expect(landing == .leftInCopy(folders: ["vendor/lib"], rest: .unchanged))
        #expect(read("vendor/lib/new.txt", in: worktree.url) == "the task's")
        #expect(try git.run(["rev-parse", "HEAD"], in: folder) == before)
    }

    @Test func theRestOfTheWorkStillLandsWhenSomeIsLeftInARepository() throws {
        try makeRepositoryWithASubmodule()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's", to: "vendor/lib/deep/new.txt", in: worktree.url)
        try write("print('hi')", to: "app.py", in: worktree.url)

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == ["vendor/lib"])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("app.py", in: folder) == "print('hi')")
        #expect(read("vendor/lib/README", in: folder) == "its own")
        #expect(read("vendor/lib/deep/new.txt", in: worktree.url) == "the task's")
        // Removed like any kept copy, at the King's word.
        #expect(workspace.discard(worktree, git: git) == nil)
        #expect(!exists(worktree.root))
    }

    @Test func aTaskThatLeavesTheSubmodulesAloneLeavesNoCopyBehind() throws {
        try makeRepositoryWithASubmodule()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("print('hi')", to: "app.py", in: worktree.url)

        guard case .landed = try workspace.land(worktree, message: "Build", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(!exists(worktree.root))
        #expect(try git.run(["branch", "--list", worktree.branch], in: folder).isEmpty)
        #expect(try git.run(["status", "--porcelain"], in: folder).isEmpty)
    }

    @Test(arguments: [true, false])
    func aRepositoryTheTaskMadeIsKeptAndNotRecordedAsALink(committed: Bool) throws {
        try write("x", to: "app/a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        let inner = try Workspace.validated(path: folder.appendingPathComponent("app").path)
        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        // A name git would otherwise read as a pattern.
        try makeRepository("made [1]*", in: worktree.url, committed: committed)
        try write("print('hi')", to: "app.py", in: worktree.url)

        let (folders, rest) = split(try inner.land(worktree, message: "Build", git: git))

        #expect(folders == ["made [1]*"])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("app/app.py", in: folder) == "print('hi')")
        #expect(!exists(folder.appendingPathComponent("app/made [1]*")))
        #expect(read("made [1]*/README", in: worktree.url) == "its own")
    }

    @Test func aRepositoryTheKingHasNotRecordedIsNamedAndTheTaskCanStart() throws {
        try write("x", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        try makeRepository("alpha", in: folder)
        try makeRepository("empty", in: folder, committed: false)

        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        #expect(worktree.repositoriesLeftEmpty == ["alpha", "empty"])
        #expect(try workspace.land(worktree, message: "Nothing", git: git) == .unchanged)
    }

    /// How git comes to have no word of a repository in the King's folder in a task's copy.
    enum Unrecorded: CaseIterable, Sendable {
        case unknown, ignoredByAnUncommittedRule, stagedOnly
    }

    @Test(arguments: Unrecorded.allCases, ["new.txt", "README"])
    func filesWrittenInARepositoryGitHasNoRecordOfStayInTheCopy(how: Unrecorded, name: String) throws {
        try write("x", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        try makeRepository("group/alpha", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        switch how {
        case .unknown: break
        case .ignoredByAnUncommittedRule: try write("alpha/\n", to: ".gitignore", in: folder)
        case .stagedOnly: try git.run(["add", "group/alpha"], in: folder)
        }
        let alpha = folder.appendingPathComponent("group/alpha")
        let before = try git.run(["status", "--porcelain"], in: folder)
        try write("the task's", to: "group/alpha/\(name)", in: worktree.url)
        try write("print('hi')", to: "group/app.py", in: worktree.url)

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == ["group/alpha"])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("group/app.py", in: folder) == "print('hi')")
        #expect(read("group/alpha/\(name)", in: worktree.url) == "the task's")
        #expect(try FileManager.default.contentsOfDirectory(atPath: alpha.path).sorted() == [".git", "README"])
        #expect(read("group/alpha/README", in: folder) == "its own")
        #expect(try git.run(["status", "--porcelain"], in: alpha).isEmpty)
        #expect(try git.run(["ls-tree", "-r", "--name-only", "HEAD"], in: folder) == "a.txt\ngroup/app.py")
        if how != .unknown { #expect(try git.run(["status", "--porcelain"], in: folder) == before) }
    }

    @Test func aFileWrittenWhereTheKingHasAnIgnoredRepositoryDoesNotReplaceIt() throws {
        try write("x", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        try makeRepository("alpha", in: folder)
        try write("alpha/\n", to: ".gitignore", in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("the task's", to: "alpha", in: worktree.url)

        #expect(try workspace.land(worktree, message: "Build", git: git) == .leftInCopy(folders: ["alpha"], rest: .unchanged))
        #expect(read("alpha/README", in: folder) == "its own")
        #expect(read("alpha", in: worktree.url) == "the task's")
    }

    /// How the King's repository stands to the one at `vendor/lib` inside it.
    enum Standing: CaseIterable, Sendable {
        case linked, linkedInAnIgnoredFolder, unknown, ignored
    }

    @Test(arguments: Standing.allCases, [("vendor/lib", true), ("vendor/lib", false), ("vendor", true), ("vendor", false)])
    func whatATaskPutsInPlaceOfAKingsRepositoryStaysInTheCopy(standing: Standing, place: (path: String, asLink: Bool)) throws {
        try git.run(["init"], in: folder)
        try write("x", to: "a.txt", in: folder)
        try makeRepository("vendor/lib", in: folder)
        if standing == .linked || standing == .linkedInAnIgnoredFolder { try commitAll("Link") }
        if standing == .ignored || standing == .linkedInAnIgnoredFolder { try write("vendor/\n", to: ".gitignore", in: folder) }
        try git.run(["add", "a.txt"] + (exists(folder.appendingPathComponent(".gitignore")) ? [".gitignore"] : []), in: folder)
        try king("commit", "--allow-empty", "-m", "First", in: folder)
        let lib = folder.appendingPathComponent("vendor/lib")
        try write("not committed", to: "vendor/lib/draft.txt", in: folder)
        let head = try git.run(["rev-parse", "HEAD"], in: lib)
        let before = try git.run(["ls-files", "--stage", "vendor"], in: folder)
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let put = worktree.url.appendingPathComponent(place.path)
        try? FileManager.default.removeItem(at: put)
        if place.asLink {
            try FileManager.default.createDirectory(at: put.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: put, withDestinationURL: folder.appendingPathComponent(place.path))
        } else {
            try write("the task's", to: place.path, in: worktree.url)
        }
        try write("print('hi')", to: "app.py", in: worktree.url)

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == [place.path])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("app.py", in: folder) == "print('hi')")
        #expect(exists(lib.appendingPathComponent(".git/HEAD")))
        #expect(try git.run(["rev-parse", "HEAD"], in: lib) == head)
        #expect(read("vendor/lib/draft.txt", in: folder) == "not committed")
        #expect(try git.run(["ls-files", "--stage", "vendor"], in: folder) == before)
        let kept = try FileManager.default.attributesOfItem(atPath: put.path)[.type] as? FileAttributeType
        #expect(kept == (place.asLink ? .typeSymbolicLink : .typeRegular))
    }

    @Test(arguments: [true, false])
    func aFileTheKingHasSincePutARepositoryInPlaceOfIsKeptOnlyIfTheTaskChangedIt(changed: Bool) throws {
        try git.run(["init"], in: folder)
        try write("x", to: "lib", in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        if changed { try write("the task's", to: "lib", in: worktree.url) }
        try write("print('hi')", to: "app.py", in: worktree.url)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("lib"))
        try makeRepository("lib", in: folder)
        try commitAll("A repository instead")

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == (changed ? ["lib"] : []))
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(exists(folder.appendingPathComponent("lib/.git/HEAD")))
        #expect(read("lib/README", in: folder) == "its own")
        #expect(read("app.py", in: folder) == "print('hi')")
        #expect(exists(worktree.root) == changed)
    }

    /// What the task does in or at `lib`, which was on record as it began and
    /// which the King has made a repository of its own since.
    enum Since: CaseIterable, Sendable {
        case fileChanged, folderFileChanged, folderFileAdded, folderFileDeleted
    }

    @Test(arguments: Since.allCases, [true, false])
    func aRepositoryTheKingMadeOfWhatWasOnRecordIsNotTouched(since: Since, ignored: Bool) throws {
        try git.run(["init"], in: folder)
        try write("x", to: since == .fileChanged ? "lib" : "lib/a.txt", in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        switch since {
        case .fileChanged: try write("the task's", to: "lib", in: worktree.url)
        case .folderFileChanged: try write("the task's", to: "lib/a.txt", in: worktree.url)
        case .folderFileAdded: try write("the task's", to: "lib/b.txt", in: worktree.url)
        case .folderFileDeleted: try FileManager.default.removeItem(at: worktree.url.appendingPathComponent("lib/a.txt"))
        }
        try write("print('hi')", to: "app.py", in: worktree.url)
        try git.run(["rm", "-r", "--cached", "lib"], in: folder)
        if ignored {
            try write("lib/\n", to: ".gitignore", in: folder)
            try git.run(["add", ".gitignore"], in: folder)
        }
        try king("commit", "-m", "Split off", in: folder)
        if since == .fileChanged { try FileManager.default.removeItem(at: folder.appendingPathComponent("lib")) }
        try makeRepository("lib", in: folder)
        try write("the King's draft", to: "lib/a.txt", in: folder)
        let lib = folder.appendingPathComponent("lib")
        let before = try (git.run(["status", "--porcelain"], in: lib), git.run(["rev-parse", "HEAD"], in: lib))

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == ["lib"])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("app.py", in: folder) == "print('hi')")
        #expect(exists(lib.appendingPathComponent(".git/HEAD")))
        #expect(read("lib/a.txt", in: folder) == "the King's draft")
        #expect(!exists(lib.appendingPathComponent("b.txt")))
        #expect(try git.run(["status", "--porcelain"], in: lib) == before.0)
        #expect(try git.run(["rev-parse", "HEAD"], in: lib) == before.1)
        #expect(try git.run(["ls-files", "lib"], in: folder).isEmpty)
        #expect(exists(worktree.root))
        if since == .fileChanged { #expect(read("lib", in: worktree.url) == "the task's") }
        if since == .folderFileAdded { #expect(read("lib/b.txt", in: worktree.url) == "the task's") }
    }

    @Test func removingTheEmptyFolderOfALinkDoesNotDropTheKingsRecordOfIt() throws {
        try makeRepositoryWithASubmodule()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let before = try git.run(["ls-files", "--stage", "vendor"], in: folder)
        try FileManager.default.removeItem(at: worktree.url.appendingPathComponent("vendor"))
        try write("print('hi')", to: "app.py", in: worktree.url)

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == ["vendor/lib"])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("app.py", in: folder) == "print('hi')")
        #expect(read("vendor/lib/README", in: folder) == "its own")
        #expect(try git.run(["ls-files", "--stage", "vendor"], in: folder) == before)
    }

    @Test func aFolderWithFilesOnRecordIsAnOrdinaryOneEvenWithARepositoryInIt() throws {
        try write("x", to: "app/a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        try git.run(["init"], in: folder.appendingPathComponent("app"))
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("y", to: "app/b.txt", in: worktree.url)

        guard case .landed = try workspace.land(worktree, message: "B", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(read("app/b.txt", in: folder) == "y")
    }

    @Test func filesWrittenInARepositoryThatIsIgnoredAreKeptButFetchedPackagesAreNot() throws {
        try git.run(["init"], in: folder)
        try write("projects/\n.build/\n", to: ".gitignore", in: folder)
        try commitAll("First")
        try makeRepository("projects/alpha", in: folder)
        try makeRepository(".build/checkouts/package", in: folder)

        let built = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try makeRepository(".build/checkouts/package", in: built.url)
        #expect(try workspace.land(built, message: "Build", git: git) == .unchanged)
        #expect(!exists(built.root))

        let worktree = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        try write("the task's", to: "projects/alpha/new.txt", in: worktree.url)
        let landing = try workspace.land(worktree, message: "Change alpha", git: git)
        #expect(landing == .leftInCopy(folders: ["projects/alpha"], rest: .unchanged))
        #expect(read("projects/alpha/new.txt", in: worktree.url) == "the task's")
    }

    @Test func aSubmoduleInAFolderThatIsIgnoredIsHandledLikeAnyOther() throws {
        try makeRepositoryWithASubmodule()
        try write("vendor/\n", to: ".gitignore", in: folder)
        try commitAll("Ignore the folder around it")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        #expect(worktree.repositoriesLeftEmpty == ["vendor/lib"])
        try write("the task's", to: "vendor/lib/new.txt", in: worktree.url)
        try write("print('hi')", to: "app.py", in: worktree.url)

        let (folders, rest) = split(try workspace.land(worktree, message: "Build", git: git))

        #expect(folders == ["vendor/lib"])
        guard case .landed = rest else {
            Issue.record("expected the rest to land, got \(rest)")
            return
        }
        #expect(read("vendor/lib/new.txt", in: worktree.url) == "the task's")
    }

    @Test func aRepositoryPlantedInASubmodulesFolderIsNeverUsed() throws {
        try makeRepositoryWithASubmodule()
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let marker = worktrees.appendingPathComponent("command-ran")
        let command = worktrees.appendingPathComponent("command.sh")
        try TestSupport.writeProgram("#!/bin/sh\ntouch '\(marker.path)'\n", to: command)
        try makeRepository("vendor/lib", in: worktree.url)
        try git.run(["config", "core.fsmonitor", command.path], in: worktree.url.appendingPathComponent("vendor/lib"))

        _ = workspace.filesLeftOut(of: worktree, git: git)
        #expect(split(try workspace.land(worktree, message: "Plant", git: git)).folders == ["vendor/lib"])
        #expect(!exists(marker))
    }

    // MARK: The branch a task started from

    @Test func workIsNotMergedIntoAnotherBranchThanTheOneItStartedFrom() throws {
        try write("a", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        let started = try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        try git.run(["branch", "release"], in: folder)
        try write("unreleased", to: "new.txt", in: folder)
        try commitAll("Unreleased")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let idle = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)
        try git.run(["checkout", "release"], in: folder)
        let before = try git.run(["rev-parse", "HEAD"], in: folder)

        guard case .kept(let commit, let reason) = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(reason.contains("started from branch \(started), and branch release is checked out there now"))
        #expect(reason.hasSuffix("check out branch \(started), then run: git cherry-pick \(commit)"))
        #expect(try git.run(["rev-parse", "HEAD"], in: folder) == before)
        #expect(!exists(folder.appendingPathComponent("new.txt")))
        #expect(read("x.txt", in: worktree.url) == "x")
        // A task that changed nothing has nothing to keep.
        #expect(try workspace.land(idle, message: "Nothing", git: git) == .unchanged)
        #expect(try git.run(["branch", "--list", idle.branch], in: folder).isEmpty)
        // Back on the first branch, what the reason says to do works.
        try git.run(["checkout", started], in: folder)
        try king("cherry-pick", commit, in: folder)
        #expect(read("x.txt", in: folder) == "x")
    }

    @Test func workStartedOnNoBranchLandsThereButNotOnABranchCheckedOutSince() throws {
        try write("a", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        try git.run(["branch", "release"], in: folder)
        try git.run(["checkout", "--detach"], in: folder)
        let start = try git.run(["rev-parse", "HEAD"], in: folder)
        let trees = try ["t1", "t2", "t3"].map { try workspace.prepareWorktree(taskID: $0, under: worktrees, git: git) }
        #expect(trees[0].startedFrom == CheckedOut(commit: start, ref: nil))
        for tree in trees { try write("x", to: "\(tree.branch.suffix(2)).txt", in: tree.url) }

        // The first moves the commit the folder is on; the second still belongs there.
        for tree in trees.prefix(2) {
            guard case .landed(_, let target) = try workspace.land(tree, message: "X", git: git) else {
                Issue.record("expected the work to land")
                return
            }
            #expect(target.branch == nil)
        }
        try git.run(["checkout", "release"], in: folder)
        guard case .kept(_, let reason) = try workspace.land(trees[2], message: "X", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(reason.contains("started from commit \(start.prefix(7)), on no branch, and branch release is checked out there now"))
    }

    /// The two operations that take the folder off its branch for a while.
    enum Detour: String, CaseIterable, Sendable {
        case rebase, bisect
    }

    @Test(arguments: Detour.allCases, [true, false])
    func workStartedInTheMiddleOfARebaseOrBisectIsKeptAsideAndCanBePickedAlone(detour: Detour, finished: Bool) throws {
        try git.run(["init"], in: folder)
        for name in ["one", "two", "three", "four"] {
            try write(name, to: "\(name).txt", in: folder)
            try commitAll(name)
        }
        let mine = try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        switch detour {
        case .rebase:
            try king("-c", "sequence.editor=sed -i.bak 's/^pick/edit/'", "rebase", "-i", "HEAD~2", in: folder)
            // A commit of the rebase's own, on no branch, which is changed again before it is over.
            try king("commit", "--amend", "-m", "for now", in: folder)
        case .bisect:
            try git.run(["bisect", "start", "HEAD", "HEAD~3"], in: folder)
        }
        var worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let idle = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        // As after a relaunch.
        worktree.startedFrom = CheckedOut(recorded: try #require(worktree.startedFrom).recorded)
        #expect(worktree.startedFrom == idle.startedFrom)
        try write("x", to: "x.txt", in: worktree.url)
        func finish() throws {
            switch detour {
            case .rebase:
                try king("commit", "--amend", "-m", "for good", in: folder)
                try king("rebase", "--continue", in: folder)
                try king("rebase", "--continue", in: folder)
            case .bisect: try git.run(["bisect", "reset"], in: folder)
            }
            #expect(try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder) == mine)
        }
        if finished { try finish() }
        let before = try (git.run(["status"], in: folder), git.run(["rev-parse", "HEAD"], in: folder))

        guard case .kept(let commit, let reason) = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(try workspace.land(idle, message: "Nothing", git: git) == .unchanged)
        #expect(try git.run(["branch", "--list", idle.branch], in: folder).isEmpty)

        #expect(reason.contains("started in the middle of a \(detour.rawValue) of branch \(mine)"))
        #expect(reason.hasSuffix("check out branch \(mine), then run: git cherry-pick \(commit)"))
        #expect(!reason.contains("git merge"))
        #expect(reason.contains("is in progress there") == !finished)
        #expect(try git.run(["status"], in: folder) == before.0)
        #expect(try git.run(["rev-parse", "HEAD"], in: folder) == before.1)
        #expect(read("x.txt", in: worktree.url) == "x")
        // What the reason says to do works, and brings nothing else.
        if !finished { try finish() }
        let tip = try git.run(["rev-parse", "HEAD"], in: folder)
        try king("cherry-pick", commit, in: folder)
        #expect(try git.run(["rev-parse", "HEAD~1"], in: folder) == tip)
        #expect(try git.run(["diff", "--name-only", tip, "HEAD"], in: folder) == "x.txt")
    }

    @Test(arguments: Detour.allCases)
    func aRebaseOrBisectThatBeganOnNoBranchNamesNone(detour: Detour) throws {
        try git.run(["init"], in: folder)
        for name in ["one", "two", "three"] {
            try write(name, to: "\(name).txt", in: folder)
            try commitAll(name)
        }
        try git.run(["checkout", "--detach"], in: folder)
        if detour == .rebase {
            try king("-c", "sequence.editor=sed -i.bak 's/^pick/edit/'", "rebase", "-i", "HEAD~1", in: folder)
        } else {
            try git.run(["bisect", "start", "HEAD", "HEAD~2"], in: folder)
        }
        var worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        worktree.startedFrom = CheckedOut(recorded: try #require(worktree.startedFrom).recorded)
        try write("x", to: "x.txt", in: worktree.url)

        guard case .kept(let commit, let reason) = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(reason.contains("started in the middle of a \(detour.rawValue);"))
        #expect(reason.hasSuffix("finish what is in progress, then run: git cherry-pick \(commit)"))
    }

    /// How the King can rewrite the branch a task started from.
    enum Rewrite: CaseIterable, Sendable {
        case rebase, rebaseStillPaused, amend
    }

    @Test(arguments: Rewrite.allCases)
    func workFromABranchRewrittenSinceIsKeptAsideAndNothingDroppedComesBack(rewrite: Rewrite) throws {
        try git.run(["init"], in: folder)
        for name in ["one", "dropped", "three"] {
            try write(name, to: "\(name).txt", in: folder)
            try commitAll(name)
        }
        let mine = try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        if rewrite == .amend { try git.run(["reset", "--hard", "HEAD~1"], in: folder) }
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let idle = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)
        switch rewrite {
        case .rebase: try king("-c", "sequence.editor=sed -i.bak 1d", "rebase", "-i", "HEAD~2", in: folder)
        case .rebaseStillPaused:
            try king("-c", "sequence.editor=sed -i.bak '1d;s/^pick/edit/'", "rebase", "-i", "HEAD~2", in: folder)
        case .amend:
            try git.run(["rm", "dropped.txt"], in: folder)
            try write("better", to: "better.txt", in: folder)
            try git.run(["add", "better.txt"], in: folder)
            try king("commit", "--amend", "-m", "Better", in: folder)
        }
        let before = try (git.run(["status"], in: folder), git.run(["rev-parse", "HEAD"], in: folder))

        guard case .kept(let commit, let reason) = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }
        #expect(try workspace.land(idle, message: "Nothing", git: git) == .unchanged)

        #expect(reason.contains(rewrite == .rebaseStillPaused ? "a rebase is in progress there" : "no longer holds commit"))
        #expect(reason.hasSuffix("check out branch \(mine), then run: git cherry-pick \(commit)"))
        #expect(!reason.contains("git merge"))
        #expect(try git.run(["status"], in: folder) == before.0)
        #expect(try git.run(["rev-parse", "HEAD"], in: folder) == before.1)
        #expect(read("x.txt", in: worktree.url) == "x")
        #expect(!exists(idle.root))
        #expect(try git.run(["branch", "--list", idle.branch], in: folder).isEmpty)
        // What the reason says to do adds the task's change and nothing else.
        if rewrite == .rebaseStillPaused { try king("rebase", "--continue", in: folder) }
        #expect(try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder) == mine)
        let tip = try git.run(["rev-parse", "HEAD"], in: folder)
        try king("cherry-pick", commit, in: folder)
        #expect(try git.run(["rev-parse", "HEAD~1"], in: folder) == tip)
        #expect(try git.run(["diff", "--name-only", tip, "HEAD"], in: folder) == "x.txt")
        #expect(!exists(folder.appendingPathComponent("dropped.txt")))
    }

    @Test func workStillLandsByItselfWhenTheKingOnlyAddedCommits() throws {
        try git.run(["init"], in: folder)
        try write("a", to: "a.txt", in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)
        try write("b", to: "b.txt", in: folder)
        try commitAll("Second")

        guard case .landed = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(read("x.txt", in: folder) == "x")
        #expect(read("b.txt", in: folder) == "b")
        #expect(try git.run(["branch", "--list", worktree.branch], in: folder).isEmpty)
    }

    @Test func aTaskThatChangedNothingLeavesNothingWhenItStartedFromACommitOnNoBranch() throws {
        try git.run(["init"], in: folder)
        try write("a", to: "a.txt", in: folder)
        try commitAll("First")
        let mine = try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)
        try git.run(["checkout", "--detach"], in: folder)
        try write("b", to: "b.txt", in: folder)
        try commitAll("The King's, on no branch")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try git.run(["checkout", mine], in: folder)

        #expect(try workspace.land(worktree, message: "Nothing", git: git) == .unchanged)
        #expect(!exists(worktree.root))
        #expect(try git.run(["branch", "--list", worktree.branch], in: folder).isEmpty)
    }

    @Test func aTaskWithNoBranchOnRecordIsBroughtInAsBefore() throws {
        try write("a", to: "a.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        var worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        worktree.startedFrom = nil
        try write("x", to: "x.txt", in: worktree.url)
        try git.run(["checkout", "-b", "other"], in: folder)

        guard case .landed(_, let target) = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(target.branch == "other")
    }

    // MARK: Changes the King has staged

    @Test(arguments: [false, true])
    func stagedChangesKeepWorkAsideUntouchedAndTheReasonSaysWhatToDo(neverFastForward: Bool) throws {
        try git.run(["init"], in: folder)
        try write("b", to: "b.txt", in: folder)
        try commitAll("First")
        if neverFastForward { try git.run(["config", "merge.ff", "false"], in: folder) }
        let first = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        let second = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        try write("x", to: "x.txt", in: first.url)
        try write("y", to: "y.txt", in: second.url)
        if !neverFastForward { _ = try workspace.land(first, message: "X", git: git) }
        try write("staged", to: "b.txt", in: folder)
        try git.run(["add", "b.txt"], in: folder)
        try write("staged, then changed again", to: "b.txt", in: folder)
        let index = folder.appendingPathComponent(".git/index")
        let before = try (git.run(["status", "--porcelain=v2", "--branch"], in: folder), Data(contentsOf: index))

        guard case .kept(_, let reason) = try workspace.land(second, message: "Y", git: git) else {
            Issue.record("expected the work to be kept")
            return
        }

        #expect(reason.contains("b.txt"))
        #expect(reason.contains("commit or unstage them, then bring this work in: with branch "))
        #expect(reason.hasSuffix("git merge mantri/task-t2"))
        #expect(try Data(contentsOf: index) == before.1)
        #expect(try git.run(["status", "--porcelain=v2", "--branch"], in: folder) == before.0)
        #expect(read("b.txt", in: folder) == "staged, then changed again")
        #expect(try git.run(["show", ":b.txt"], in: folder) == "staged")
        // What the reason says to do works.
        try king("commit", "-m", "Mine", in: folder)
        try king("merge", "--no-edit", second.branch, in: folder)
        #expect(read("y.txt", in: folder) == "y")
        #expect(read("b.txt", in: folder) == "staged, then changed again")
    }

    @Test func stagedChangesDoNotHoldBackWorkThatNeedsNoMergeCommit() throws {
        try git.run(["init"], in: folder)
        try write("b", to: "b.txt", in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)
        try write("staged", to: "b.txt", in: folder)
        try git.run(["add", "b.txt"], in: folder)

        guard case .landed = try workspace.land(worktree, message: "X", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(read("x.txt", in: folder) == "x")
        #expect(try git.run(["status", "--porcelain"], in: folder) == "M  b.txt")
    }

    // MARK: After a crash while handing back

    /// A task whose work was committed and merged, as `land` leaves it when
    /// the app is killed just after the merge.
    private func mergedButNotRemoved() throws -> TaskWorktree {
        try write("b", to: "b.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)
        try git.run(["add", "-A"], in: worktree.root)
        try git.run(["-c", "user.name=Court", "-c", "user.email=c@example.com", "commit", "-m", "X"], in: worktree.root)
        try git.run(["merge", "--no-edit", worktree.branch], in: folder)
        return worktree
    }

    @Test func workAlreadyBroughtInIsToldAsBroughtInAndNotAsNoChange() throws {
        let worktree = try mergedButNotRemoved()
        let commit = try git.run(["rev-parse", "--short", worktree.branch], in: folder)

        guard case .landed(let landed, let target) = try workspace.landAgain(worktree, message: "X", git: git) else {
            Issue.record("expected the work to be told as brought in")
            return
        }
        #expect(landed == commit)
        #expect(target.branch == (try git.run(["symbolic-ref", "--short", "HEAD"], in: folder)))
        // Brought in once only, and the copy left for the caller.
        #expect(try git.run(["rev-list", "--count", "HEAD"], in: folder) == "2")
        #expect(exists(worktree.root))
        workspace.remove(worktree, git: git)
        #expect(!exists(worktree.root))
        #expect(try git.run(["branch", "--list", "mantri/*"], in: folder).isEmpty)
    }

    @Test func workNotYetBroughtInIsBroughtInAsBefore() throws {
        try write("b", to: "b.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)

        guard case .landed = try workspace.landAgain(worktree, message: "X", git: git) else {
            Issue.record("expected the work to land")
            return
        }
        #expect(read("x.txt", in: folder) == "x")
        #expect(exists(worktree.root))
    }

    @Test func aCopyGoneWithItsWorkNotBroughtInSaysWhereTheWorkIs() throws {
        try write("b", to: "b.txt", in: folder)
        try git.run(["init"], in: folder)
        try commitAll("First")
        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        try write("x", to: "x.txt", in: worktree.url)
        try git.run(["add", "-A"], in: worktree.root)
        try git.run(["-c", "user.name=Court", "-c", "user.email=c@example.com", "commit", "-m", "X"], in: worktree.root)
        try FileManager.default.removeItem(at: worktree.root)

        #expect(throws: Workspace.CopyGone(worktree: worktree, branchKept: true)) {
            try workspace.landAgain(worktree, message: "X", git: git)
        }
        // The branch, with the only copy of the work, stays.
        #expect(try git.run(["branch", "--list", worktree.branch], in: folder).hasSuffix(worktree.branch))
        #expect(read("x.txt", in: folder) == nil)
    }

    @Test func aCopyCutShortWhileItWasRemovedIsRemovedWithItsBranch() throws {
        let worktree = try mergedButNotRemoved()
        // Git deletes the copy's files first, its own `.git` among them.
        try FileManager.default.removeItem(at: worktree.root.appendingPathComponent(".git"))
        try FileManager.default.removeItem(at: worktree.root.appendingPathComponent("b.txt"))

        workspace.removeWhatIsLeft(of: worktree, git: git)
        #expect(!exists(worktree.root))
        #expect(try git.run(["branch", "--list", "mantri/*"], in: folder).isEmpty)
        #expect(try git.run(["worktree", "list", "--porcelain"], in: folder).components(separatedBy: "worktree ").count == 2)
        #expect(read("x.txt", in: folder) == "x")
        #expect(read("b.txt", in: folder) == "b")
    }
}

/// What the court's first commit leaves out, and cutting it short.
@Suite(.removesItsFolders) struct FirstCommitFolderTests {
    private let folder: URL
    private let worktrees: URL
    private let workspace: Workspace
    private let git = Git()

    init() throws {
        folder = try TestSupport.temporaryFolder()
        worktrees = try TestSupport.temporaryFolder()
        workspace = try Workspace.validated(path: folder.path)
    }

    private func write(_ names: String...) throws {
        for name in names {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func committed() throws -> [String] {
        try git.run(["ls-tree", "-r", "--name-only", "HEAD"], in: folder).split(separator: "\n").map(String.init)
    }

    private var exclude: URL { folder.appendingPathComponent(".git/info/exclude") }

    @Test func everyKindOfExclusionIsLeftOutAndNamedOnceAtAnyDepth() throws {
        try write(
            ".env", "config/.env.local", "config/.env.local.example", ".env.sample", "keys/server.pem", "id_ed25519", "id_ed25519.pub",
            "web/node_modules/a/i.js", "web/node_modules/b/.env", ".venv/bin/python", ".build/debug/app", "DerivedData/x/y", "src/main.swift")
        var news: [Workspace.FirstCommitNews] = []
        _ = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git) { news.append($0) }

        #expect(try committed() == [".env.sample", "config/.env.local.example", "id_ed25519.pub", "src/main.swift"])
        #expect(
            news == [
                .began(makingRepository: true),
                .made(
                    madeRepository: true,
                    leftOut: [".env", "config/.env.local", "id_ed25519", "keys/server.pem", ".build", ".venv", "DerivedData", "web/node_modules"]),
                .copying,
            ])
        #expect(try git.run(["status", "--porcelain"], in: folder).isEmpty)
        // Said once: the next task finds the commit there.
        news = []
        _ = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git) { news.append($0) }
        #expect(news.isEmpty)
    }

    @Test func aRepositoryThatHasCommitsIsLeftAsItIs() throws {
        try write(".env")
        try git.run(["init"], in: folder)
        try git.run(["add", "-A"], in: folder)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", "The King's"], in: folder)
        let before = try? Data(contentsOf: exclude)
        _ = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git) { _ in Issue.record("nothing to tell") }
        #expect((try? Data(contentsOf: exclude)) == before)
        #expect(try committed() == [".env"])
    }

    @Test func aRepositoryWithoutACommitKeepsItsOwnRulesAndLosesOnlyStagedSecrets() throws {
        try write(".env", "node_modules/p/i.js", "a.pem", "b.pem", "kept.txt")
        try git.run(["init"], in: folder)
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "!a.pem\n".write(to: exclude, atomically: true, encoding: .utf8)
        try "!b.pem\n".write(to: folder.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try git.run(["add", "-A"], in: folder)
        _ = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        // The King's own rules un-ignore both keys; nothing does so for the rest.
        #expect(try committed() == [".gitignore", "a.pem", "b.pem", "kept.txt"])
        #expect(try String(contentsOf: exclude, encoding: .utf8).hasSuffix("!a.pem\n"))
    }

    private func write(_ data: Data, to name: String) throws {
        try write(name)
        try data.write(to: folder.appendingPathComponent(name))
    }

    private let pem = Data("-----BEGIN PRIVATE KEY-----\nx\n-----END PRIVATE KEY-----\n".utf8)
    /// How a zip file begins, which is what a Keynote presentation in one file is.
    private let keynote = Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])

    /// How `openssl pkcs12 -nodes` writes a key: its header is not the first line.
    private let keyWithLinesBefore = Data(
        "Bag Attributes\n    friendlyName: x\nKey Attributes: <No Attributes>\n-----BEGIN PRIVATE KEY-----\nx\n".utf8)
    /// How a key in DER begins: a sequence, then the version number.
    private let der = Data([0x30, 0x82, 0x04, 0xBE, 0x02, 0x01, 0x00])

    @Test func everyKeyFileIsLeftOutByItsPathButAKeynotePresentationIsCommitted() throws {
        try write(pem, to: "tls/server[1].key")
        try write(keyWithLinesBefore, to: "bag.key")
        try write(der, to: "der.key")
        try write(pem, to: "unreadable.key")
        let unreadable = folder.appendingPathComponent("unreadable.key").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable) }
        try write(keynote, to: "pitch.key")
        try write("deck.key/Index/Document.iwa", "deck.key/.env")
        var news: [Workspace.FirstCommitNews] = []
        _ = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git) { news.append($0) }

        #expect(try committed() == ["deck.key/Index/Document.iwa", "pitch.key"])
        #expect(
            news.contains(
                .made(madeRepository: true, leftOut: ["bag.key", "deck.key/.env", "der.key", "tls/server[1].key", "unreadable.key"])))
        // A presentation made later is still taken in, and the keys still are not.
        try write(keynote, to: "tls/later.key")
        #expect(try git.run(["status", "--porcelain", "-uall"], in: folder) == "?? tls/later.key")
    }

    @Test func aFolderGitCannotReadDoesNotLetAKeyIntoTheFirstCommit() throws {
        try write("m.txt", "pgdata/base")
        try write(pem, to: " first.key")
        try write(pem, to: "server.key")
        let closed = folder.appendingPathComponent("pgdata").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        var news: [Workspace.FirstCommitNews] = []
        _ = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git) { news.append($0) }

        #expect(try committed() == ["m.txt"])
        #expect(news.contains(.made(madeRepository: true, leftOut: [" first.key", "server.key"])))
        // Git's warning about the folder is not a change the King has yet to commit.
        let next = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        #expect(!next.leftUncommittedChangesBehind)
    }

    @Test func aKeyInAWorkingFolderWhoseNameBeginsWithASpaceIsLeftOut() throws {
        try write(" app/m.txt")
        try write(pem, to: " app/server.key")
        try git.run(["init"], in: folder)
        let inner = try Workspace.validated(path: folder.appendingPathComponent(" app").path)
        let worktree = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        #expect(try git.output(of: ["ls-tree", "-r", "--name-only", "HEAD"], in: folder) == " app/m.txt\n")
        #expect(FileManager.default.fileExists(atPath: worktree.url.appendingPathComponent("m.txt").path))
    }

    @Test func secretsStagedAboveTheWorkingFolderStayOutOfTheFirstCommit() throws {
        try write(".env", "node_modules/p/i.js", "node_modules/q/i.js", "kept.pem", "top.txt", "app/.env", "app/main.txt")
        try write(pem, to: "gone.key")
        try write(der, to: "other/der.key")
        try write(pem, to: "app/server.key")
        try write(keynote, to: "pitch.key")
        try "!kept.pem\n".write(to: folder.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try git.run(["init"], in: folder)
        try git.run(["add", "-A"], in: folder)
        // Still staged, though no longer in the folder.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.key"))
        let inner = try Workspace.validated(path: folder.appendingPathComponent("app").path)
        var news: [Workspace.FirstCommitNews] = []
        _ = try inner.prepareWorktree(taskID: "t1", under: worktrees, git: git) { news.append($0) }

        #expect(try committed() == [".gitignore", "app/main.txt", "kept.pem", "pitch.key", "top.txt"])
        #expect(
            news.contains(
                .made(madeRepository: false, leftOut: [".env", "server.key", "../.env", "../gone.key", "../other/der.key", "../node_modules"])))
    }

    @Test func aPreparationCalledOffBeforeItsTurnDoesNothing() throws {
        try write("m.txt")
        let stop = GitStop()
        stop.request()
        #expect(throws: GitStop.Stopped.self) {
            try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git, stop: stop) { _ in Issue.record("nothing to tell") }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path))
    }

    /// A `git` that, at `words`, leaves the lock files of a git that was
    /// killed and does not heed a polite stop. Everything else is real, and
    /// so is that command if `havingRun`: it is then only slow to end.
    ///
    /// Only the King's folder's own commands are held, unless `lookingInside`:
    /// then only those of the look for repositories inside a plain folder,
    /// which git makes with files of its own kept elsewhere. `reached` then
    /// holds the command's arguments.
    private func stubborn(
        at words: String, leaving locks: [String], havingRun: Bool = false, lookingInside: Bool = false
    ) throws -> (git: Git, reached: URL) {
        let bin = try TestSupport.temporaryFolder()
        let reached = bin.appendingPathComponent("reached")
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let real = try #require(path.split(separator: ":").map { "\($0)/git" }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let script = bin.appendingPathComponent("git")
        let touches = locks.map { "mkdir -p \"$(dirname '\(folder.path)/.git/\($0)')\"; : > '\(folder.path)/.git/\($0)'" }
        try TestSupport.writeProgram("""
            #!/bin/sh
            case " $* " in \(lookingInside ? "*mantri-look-*' \(words) '*" : "*mantri-look-*) ;; *' \(words) '*"))
                trap '' TERM
                \(havingRun ? "'\(real)' \"$@\"" : ":")
                \(touches.joined(separator: "\n"))
                echo "$*" > '\(reached.path)'
                i=0; while [ $i -lt 400 ]; do sleep 0.05; i=$((i+1)); done
                exit 1 ;;
            esac
            exec '\(real)' "$@"
            """, to: script)
        return (Git(searchPath: "\(bin.path):\(path)"), reached)
    }

    @Test(arguments: [
        ("init", ["config.lock"]), ("add -A", ["index.lock"]), ("ls-files -z --others --ignored", []), ("commit --allow-empty", ["index.lock", "HEAD.lock", "refs/heads/main.lock"]),
    ])
    func aGitThatHadToBeKilledDoesNotBlockTheNextTask(words: String, locks: [String]) async throws {
        try write("m.txt")
        let (slow, reached) = try stubborn(at: words, leaving: locks)
        try await stopPreparing(with: slow, at: reached)
        for lock in locks { #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git/\(lock)").path)) }

        _ = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        #expect(try committed() == ["m.txt"])
    }

    /// Stops a preparation once its git has `reached` the command it is slow at.
    private func stopPreparing(with slow: Git, at reached: URL) async throws {
        let stop = GitStop()
        let (workspace, worktrees) = (workspace, worktrees)
        // As the court runs it: it blocks its thread until it is stopped, and
        // the tests share too few of Swift concurrency's to hold one that long.
        async let making = GitLane().run {
            Result { try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: slow, stop: stop) }
        }
        try await TestSupport.eventually { FileManager.default.fileExists(atPath: reached.path) }
        let asked = Date()
        stop.request()
        let made = await making
        #expect(throws: GitStop.Stopped.self) { try made.get() }
        // It would have ended by itself only after twenty seconds.
        #expect(Date().timeIntervalSince(asked) < 10)
    }

    @Test(arguments: ["init", "ls-files --others --exclude-standard -z"])
    func theLookForRepositoriesInsideAPlainFolderCanBeCutShort(words: String) async throws {
        try write("m.txt")
        let (slow, reached) = try stubborn(at: words, leaving: [], lookingInside: true)
        try await stopPreparing(with: slow, at: reached)
        // Git's own files for the look are gone with it, and the King's folder was not touched.
        let arguments = try String(contentsOf: reached, encoding: .utf8)
        let look = try #require(arguments.firstMatch(of: try Regex("mantri-look-[0-9A-F-]+")))
        #expect(!FileManager.default.fileExists(atPath: FileManager.default.temporaryDirectory.appendingPathComponent(String(look.0)).path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path))

        _ = try workspace.prepareWorktree(taskID: "t2", under: worktrees, git: git)
        #expect(try committed() == ["m.txt"])
    }

    @Test func aCopyCutShortLeavesNoFolderNoBranchAndNoRegistration() async throws {
        try write("m.txt")
        // Git locks a copy while it makes it, and a git that is killed leaves it so.
        let (slow, reached) = try stubborn(at: "worktree add", leaving: ["worktrees/t1/locked"], havingRun: true)
        try await stopPreparing(with: slow, at: reached)

        #expect(try FileManager.default.contentsOfDirectory(atPath: worktrees.path).isEmpty)
        #expect(try git.run(["branch", "--list", "mantri/*"], in: folder).isEmpty)
        #expect(try git.run(["worktree", "list", "--porcelain"], in: folder).components(separatedBy: "worktree ").count == 2)
        let again = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)
        #expect(FileManager.default.fileExists(atPath: again.url.appendingPathComponent("m.txt").path))
    }

    @Test func theCheckForUncommittedChangesCanBeCutShort() async throws {
        try write("m.txt")
        _ = try workspace.prepareWorktree(taskID: "t0", under: worktrees, git: git)
        let (slow, reached) = try stubborn(at: "status --porcelain", leaving: [])
        try await stopPreparing(with: slow, at: reached)
        #expect(try FileManager.default.contentsOfDirectory(atPath: worktrees.path) == ["t0"])
    }
}

/// The time a git command started, against the lock files it makes: a lock
/// made after the start is the command's, and is removed if it is killed.
@Suite(.removesItsFolders) struct LockTimeTests {
    @Test func aFileMadeJustAfterTheStartIsNeverReadAsOlderThanIt() throws {
        let folder = try TestSupport.temporaryFolder()
        var older = 0
        for number in 0..<500 {
            let start = FileSystem.timeNoLaterThanTheNextFile()
            let file = folder.appendingPathComponent("\(number).lock")
            #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
            let made = try #require(try file.resourceValues(forKeys: [.creationDateKey]).creationDate)
            if made < start { older += 1 }
        }
        #expect(older == 0)
    }
}

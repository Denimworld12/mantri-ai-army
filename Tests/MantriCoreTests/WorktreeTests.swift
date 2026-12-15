import Foundation
import Testing

@testable import MantriCore

@Suite struct WorktreeTests {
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

        guard case .landed(let commit) = landing else {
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
        #expect(try inner.land(worktree, message: "Build", git: git) == .landed(commit: try git.run(["rev-parse", "--short", "HEAD"], in: scratch)))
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
        try "#!/bin/sh\ntouch '\(marker.path)'\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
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
}

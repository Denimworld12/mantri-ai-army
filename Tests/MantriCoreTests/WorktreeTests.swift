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

/// What the court's first commit leaves out, and cutting it short.
@Suite struct FirstCommitFolderTests {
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
    private func stubborn(at words: String, leaving locks: [String], havingRun: Bool = false) throws -> (git: Git, reached: URL) {
        let bin = try TestSupport.temporaryFolder()
        let reached = bin.appendingPathComponent("reached")
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let real = try #require(path.split(separator: ":").map { "\($0)/git" }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let script = bin.appendingPathComponent("git")
        let touches = locks.map { "mkdir -p \"$(dirname '\(folder.path)/.git/\($0)')\"; : > '\(folder.path)/.git/\($0)'" }
        try """
            #!/bin/sh
            case " $* " in *' \(words) '*)
                trap '' TERM
                \(havingRun ? "'\(real)' \"$@\"" : ":")
                \(touches.joined(separator: "\n"))
                : > '\(reached.path)'
                i=0; while [ $i -lt 400 ]; do sleep 0.05; i=$((i+1)); done
                exit 1 ;;
            esac
            exec '\(real)' "$@"
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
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

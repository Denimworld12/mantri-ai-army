// Cloning by copy-on-write, which MANTRI does not do on Windows (see FileSystem.clone).
#if !os(Windows)
import Foundation
import Testing

@testable import MantriCore

/// Installed dependencies, which git ignores, in a task's copy of the King's folder.
@Suite(.removesItsFolders) struct DependenciesTests {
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

    /// Runs a command in `folder` and returns how it ended and what it printed.
    static func run(_ command: [String], in folder: URL) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = folder
        let output = Spawning.pipe()
        process.standardOutput = output
        process.standardError = output
        try Spawning.run(process)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static var hasNpm: Bool { (try? run(["npm", "--version"], in: URL(fileURLWithPath: "/")).status) == 0 }

    /// Whether the disk the tests run on can clone a file, sharing its
    /// space. The Mac's can, so there it is taken as given, never asked of
    /// the code under test: a clone that broke would then skip these tests
    /// instead of failing them. Linux's ext4, which WSL2 and CI use, cannot,
    /// and there nothing is copied, by the same rule as on a Mac disk that
    /// cannot: the tests that need a copy then do not run.
    static let diskSharesSpace: Bool = {
        #if os(macOS)
        return true
        #else
        let probe = Scratch.run.appendingPathComponent("clone-probe-\(UUID().uuidString)")
        let copy = probe.path + "-copy"
        FileManager.default.createFile(atPath: probe.path, contents: Data("x".utf8))
        defer {
            unlink(probe.path)
            unlink(copy)
        }
        return FileSystem.clone(probe.path, to: copy) == 0
        #endif
    }()

    /// Issue #51: `npm test` passed in the King's folder and failed in the task's with "Cannot find module".
    @Test(.enabled(if: hasNpm && diskSharesSpace)) func npmTestPassesInATasksCopyAsItDoesInTheKingsFolder() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try write(#"{"name":"app","version":"1.0.0","scripts":{"test":"node test.js"}}"#, to: "package.json", in: folder)
        try write("if (require('adder')(1, 2) !== 3) process.exit(1)\n", to: "test.js", in: folder)
        try write(#"{"name":"adder","version":"1.0.0","main":"index.js"}"#, to: "node_modules/adder/package.json", in: folder)
        try write("module.exports = (a, b) => a + b\n", to: "node_modules/adder/index.js", in: folder)
        let there = try Self.run(["npm", "test"], in: folder)
        #expect(there.status == 0, "\(there.output)")

        let worktree = try workspace.prepareWorktree(taskID: "t1", under: worktrees, git: git)

        let here = try Self.run(["npm", "test"], in: worktree.url)
        #expect(here.status == 0, "\(here.output)")
    }

    private func read(_ name: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    /// Whether there is anything at `name`, be it a link that leads nowhere.
    private func has(_ name: String, in folder: URL) -> Bool {
        var found = stat()
        return lstat(folder.appendingPathComponent(name).path, &found) == 0
    }

    private func prepare(_ workspace: Workspace? = nil) throws -> TaskWorktree {
        try (workspace ?? self.workspace).prepareWorktree(taskID: "t1", under: worktrees, git: git)
    }

    private func commitAll() throws {
        if !git.succeeds(["rev-parse"], in: folder) { try git.run(["init"], in: folder) }
        try git.run(["add", "-A"], in: folder)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", "The King's"], in: folder)
    }

    // MARK: What is copied

    @Test(.enabled(if: diskSharesSpace)) func onlyIgnoredFoldersOfDependenciesAreCopiedAtAnyDepth() throws {
        try write("node_modules\n/vendor/bundle\ndist/\n.env\nnotes/\n*.log\n", to: ".gitignore", in: folder)
        try write("1", to: "packages/a/index.js", in: folder)
        try write("1", to: "py/app.py", in: folder)
        try commitAll()
        let wanted = ["node_modules/x/i.js", "packages/a/node_modules/y/i.js", "vendor/bundle/ruby/g.rb", "py/.venv/lib/m.py"]
        for name in wanted { try write("installed", to: name, in: folder) }
        // As `python3 -m venv` and `uv venv` do, so no rule of the King's names it.
        try write("*\n", to: "py/.venv/.gitignore", in: folder)
        // Secrets, build output, other ignored files, packages inside those, and packages of a folder not committed.
        let others = [
            ".env", "packages/a/.env", "dist/app.js", "notes/plan.txt", "run.log", "vendor/own.log", "dist/node_modules/z/i.js",
            "new/node_modules/z/i.js",
        ]
        for name in others { try write("not for the task", to: name, in: folder) }

        let worktree = try prepare()

        #expect(worktree.dependencies.copied.sorted() == ["node_modules", "packages/a/node_modules", "py/.venv", "vendor/bundle"])
        #expect(worktree.dependencies.secrets.isEmpty)
        #expect(worktree.dependencies.leftOut.isEmpty)
        for name in wanted { #expect(read(name, in: worktree.url) == "installed", "\(name)") }
        for name in others { #expect(!has(name, in: worktree.url), "\(name)") }
    }

    @Test(.disabled(if: diskSharesSpace)) func onADiskThatCannotShareSpaceNothingIsCopiedAndTheTaskIsTold() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try write("1", to: "app.js", in: folder)
        try commitAll()
        try write("installed", to: "node_modules/x/i.js", in: folder)
        try write("installed", to: "node_modules/.bin/x", in: folder)

        let worktree = try prepare()

        #expect(worktree.dependencies.copied.isEmpty)
        #expect(
            worktree.dependencies.leftOut
                == [.init(folder: "node_modules", reason: "it is on a disk it cannot be copied from without taking up its space again")])
        #expect(read("node_modules/x/i.js", in: folder) == "installed")
        // What was begun of the copy is removed in the background.
        let deadline = Date().addingTimeInterval(TestSupport.timeout)
        while has("node_modules", in: worktree.url), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        #expect(!has("node_modules", in: worktree.url))
    }

    @Test func aFolderOfDependenciesThatIsCommittedIsLeftAsGitHasIt() throws {
        try write("1", to: "node_modules/x/i.js", in: folder)
        try commitAll()
        #expect(try prepare().dependencies == CopiedDependencies())
    }

    /// The King has told git to forget the folder, and not committed that yet.
    @Test func workInAFolderOfDependenciesThatIsStillCommittedIsBroughtIn() throws {
        try write("1", to: "node_modules/x/i.js", in: folder)
        try commitAll()
        try write("node_modules\n", to: ".gitignore", in: folder)
        try git.run(["rm", "-r", "--cached", "node_modules"], in: folder)
        let worktree = try prepare()
        #expect(
            worktree.dependencies.leftOut
                == [.init(folder: "node_modules", reason: "it is committed, and the copy has it as it was committed")])

        try write("2", to: "node_modules/x/i.js", in: worktree.url)
        _ = try workspace.land(worktree, message: "Patch x", git: git)
        #expect(try git.run(["show", "mantri/task-t1:node_modules/x/i.js"], in: folder) == "2")
    }

    @Test(.enabled(if: diskSharesSpace)) func aPlainFolderWithNoRulesOfItsOwnGivesATaskItsPackages() throws {
        try write("1", to: "app.js", in: folder)
        try write("installed", to: "node_modules/x/i.js", in: folder)
        try write("SECRET=1", to: ".env", in: folder)
        let worktree = try prepare()
        #expect(read("node_modules/x/i.js", in: worktree.url) == "installed")
        #expect(!has(".env", in: worktree.url))
        #expect(try git.list(["ls-files", "-z"], in: folder) == ["app.js"])
    }

    @Test(.enabled(if: diskSharesSpace)) func packagesAboveTheWorkingFolderAreCopiedAndNamedFromIt() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try write("1", to: "packages/a/index.js", in: folder)
        try commitAll()
        try write("top", to: "node_modules/x/i.js", in: folder)
        try write("own", to: "packages/a/node_modules/y/i.js", in: folder)

        let worktree = try prepare(try Workspace.validated(path: folder.appendingPathComponent("packages/a").path))

        #expect(worktree.dependencies.copied.sorted() == ["../../node_modules", "node_modules"])
        #expect(read("../../node_modules/x/i.js", in: worktree.url) == "top")
        #expect(read("node_modules/y/i.js", in: worktree.url) == "own")
    }

    // MARK: What is not

    @Test(.enabled(if: diskSharesSpace)) func secretsInsideACopiedFolderAreLeftOutAndNamed() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try commitAll()
        let secrets = [
            ".npmrc", ".env", "a/.env.local", "a/deep/er/.netrc", "a/server.KEY", "a/id_rsa", "a/key.pem", "b/.git/config", "b/pip.conf",
            "b/prod.env",
        ]
        for name in secrets { try write("-----BEGIN PRIVATE KEY-----", to: "node_modules/\(name)", in: folder) }
        let code = ["a/index.js", "a/deep/er/index.js", "a/credentials/index.js", "a/.env.example", "b/environment.js", "c/index.js"]
        for name in code { try write("code", to: "node_modules/\(name)", in: folder) }
        // Python's `certifi`, without which `requests` does not load.
        try write("-----BEGIN CERTIFICATE-----", to: "node_modules/a/cacert.pem", in: folder)

        let worktree = try prepare()

        #expect(worktree.dependencies.copied == ["node_modules"])
        #expect(
            worktree.dependencies.secrets.sorted()
                == secrets.map { "node_modules/" + ($0 == "b/.git/config" ? "b/.git" : $0) }.sorted())
        for name in secrets { #expect(!has("node_modules/\(name)", in: worktree.url), "\(name)") }
        for name in code { #expect(read("node_modules/\(name)", in: worktree.url) == "code", "\(name)") }
        #expect(has("node_modules/a/cacert.pem", in: worktree.url))
        // The King's are where they were.
        for name in secrets { #expect(has("node_modules/\(name)", in: folder), "\(name)") }
    }

    @Test(.enabled(if: diskSharesSpace)) func linksStayLinksAndAFolderThatIsALinkIsNotCopied() throws {
        let elsewhere = try TestSupport.temporaryFolder()
        try write("not to be copied", to: "private.txt", in: elsewhere)
        try write("node_modules\n", to: ".gitignore", in: folder)
        try write("1", to: "packages/a/index.js", in: folder)
        try commitAll()
        try write("tool", to: "node_modules/x/cli.js", in: folder)
        let links = [".bin/x": "../x/cli.js", "a": "../packages/a", "outside": elsewhere.path]
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("node_modules/.bin"), withIntermediateDirectories: true)
        for (name, target) in links {
            try FileManager.default.createSymbolicLink(
                atPath: folder.appendingPathComponent("node_modules/\(name)").path, withDestinationPath: target)
        }
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent("packages/a/node_modules").path, withDestinationPath: elsewhere.path)

        let worktree = try prepare()

        for (name, target) in links {
            let path = worktree.url.appendingPathComponent("node_modules/\(name)").path
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == target)
        }
        #expect(read("node_modules/.bin/x", in: worktree.url) == "tool")
        #expect(worktree.dependencies.copied == ["node_modules"])
        #expect(worktree.dependencies.leftOut == [.init(folder: "packages/a/node_modules", reason: "it is a link to another place")])
        #expect(!has("packages/a/node_modules", in: worktree.url))
    }

    /// More files than are cloned in one step, so this one is gone into.
    @Test(.enabled(if: diskSharesSpace)) func aLargeFolderIsCopiedWhole() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try commitAll()
        for package in 0..<3 {
            for file in 0..<900 { try write("\(file)", to: "node_modules/.store/p\(package)/f\(file).js", in: folder) }
        }
        let worktree = try prepare()
        for package in 0..<3 {
            let files = try FileManager.default.contentsOfDirectory(
                atPath: worktree.url.appendingPathComponent("node_modules/.store/p\(package)").path)
            #expect(files.count == 900)
        }
        #expect(read("node_modules/.store/p2/f899.js", in: worktree.url) == "899")
    }

    @Test(.enabled(if: diskSharesSpace)) func whatATaskDoesToItsPackagesDoesNotReachTheKings() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try commitAll()
        try write("the King's", to: "node_modules/x/i.js", in: folder)
        try write("the King's", to: "node_modules/y/i.js", in: folder)
        let worktree = try prepare()

        // Written in place, as a tool that patches a package does.
        let handle = try FileHandle(forWritingTo: worktree.url.appendingPathComponent("node_modules/x/i.js"))
        try handle.write(contentsOf: Data("the task's".utf8))
        try handle.close()
        try FileManager.default.removeItem(at: worktree.url.appendingPathComponent("node_modules/y"))

        #expect(read("node_modules/x/i.js", in: worktree.url) == "the task's")
        #expect(read("node_modules/x/i.js", in: folder) == "the King's")
        #expect(read("node_modules/y/i.js", in: folder) == "the King's")
    }

    @Test func copyingStopsAtTheNextStepWhenItIsCalledOff() throws {
        for package in 0..<5 { try write("1", to: "node_modules/p\(package)/i.js", in: folder) }
        let stop = GitStop()
        stop.request()
        var secrets: [String] = []
        #expect(throws: GitStop.Stopped.self) {
            try Workspace.clone(
                folder.appendingPathComponent("node_modules").path, to: worktrees.appendingPathComponent("copy").path, stop: stop,
                secrets: &secrets)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: worktrees.appendingPathComponent("copy").path).isEmpty)
    }

    // MARK: Handing back

    @Test func copiedFoldersAreNeitherCommittedNorNamedEvenWhenNoLongerIgnored() throws {
        try write("node_modules\n/vendor/bundle\n*.log\n", to: ".gitignore", in: folder)
        try commitAll()
        try write("1", to: "node_modules/x/i.js", in: folder)
        try write("1", to: "vendor/bundle/g.rb", in: folder)
        // As `python3 -m venv` makes it: ignored by its own rules, and by none of the King's.
        try write("*\n", to: ".venv/.gitignore", in: folder)
        try write("1", to: ".venv/lib/m.py", in: folder)
        // A package that is a repository in the King's folder is one no more in the copy.
        try git.run(["init", "node_modules/x"], in: folder)
        let worktree = try prepare()
        try write("1", to: "vendor/own.log", in: worktree.url)
        try write("1", to: "run.log", in: worktree.url)
        #expect(workspace.filesLeftOut(of: worktree, git: git).sorted() == ["run.log", "vendor/own.log"])

        try write("*.log\n", to: ".gitignore", in: worktree.url)
        try write("1", to: "app.js", in: worktree.url)
        guard case .landed = try workspace.land(worktree, message: "Build", git: git) else {
            Issue.record("the work should land")
            return
        }
        #expect(try git.list(["ls-files", "-z"], in: folder).sorted() == [".gitignore", "app.js"])
        #expect(!has("t1", in: worktrees))
        #expect(read("node_modules/x/i.js", in: folder) == "1")
    }

    @Test func anIgnoredFileNamedLikeTheStartOfACopiedFolderIsStillNamed() throws {
        try write("node_modules\nnode\n", to: ".gitignore", in: folder)
        try commitAll()
        try write("1", to: "node_modules/x/i.js", in: folder)
        let worktree = try prepare()
        try write("1", to: "node", in: worktree.url)
        #expect(workspace.filesLeftOut(of: worktree, git: git) == ["node"])
    }

    @Test func aTaskThatOnlyChangedItsPackagesChangedNothing() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try commitAll()
        try write("1", to: "node_modules/x/i.js", in: folder)
        let worktree = try prepare()
        try write("2", to: "node_modules/x/i.js", in: worktree.url)
        #expect(workspace.filesLeftOut(of: worktree, git: git).isEmpty)
        #expect(try workspace.land(worktree, message: "Nothing", git: git) == .unchanged)
        #expect(!has("t1", in: worktrees))
    }

    @Test func removingATasksCopyDoesNotFollowALinkToTheKingsPackages() throws {
        try write("node_modules\n", to: ".gitignore", in: folder)
        try write("1", to: "packages/a/index.js", in: folder)
        try commitAll()
        try write("the King's", to: "packages/a/node_modules/x/i.js", in: folder)
        let worktree = try prepare()
        let place = worktree.url.appendingPathComponent("packages/a")
        try FileManager.default.removeItem(at: place)
        try FileManager.default.createSymbolicLink(at: place, withDestinationURL: folder.appendingPathComponent("packages/a"))

        #expect(workspace.discard(worktree, git: git) == nil)

        #expect(!has("t1", in: worktrees))
        #expect(read("packages/a/node_modules/x/i.js", in: folder) == "the King's")
    }

    // MARK: In the court

    @Test(.enabled(if: diskSharesSpace)) func theKingAndSenapatiAreToldWhichDependenciesAreThere() async throws {
        let fixture = try CourtFixture()
        try write("node_modules\n", to: ".gitignore", in: fixture.workspace)
        try write("1", to: "node_modules/x/i.js", in: fixture.workspace)
        try write("token", to: "node_modules/x/.npmrc", in: fixture.workspace)
        let (core, log) = try await fixture.readyCore()
        fixture.backend.script(
            .mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, it is at work."))
        fixture.backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Build it"))
        try await TestSupport.eventually { fixture.backend.sessions(of: .senapati).count == 1 }

        let words =
            "Installed dependencies made available in the task's copy: node_modules. "
            + "Left out of them, as commonly secret: node_modules/x/.npmrc."
        _ = try await log.first { event -> Bool? in
            if case .activity(let line) = event, line.persona == .senapati, line.text == words { return true }
            return nil
        }
        #expect(fixture.backend.sessions(of: .senapati).first?.request.message.contains(words) == true)
        await core.shutdown()
    }

    @Test func anOrderStoppedWhileDependenciesAreLookedForEndsAtOnceAndLeavesNoFolder() async throws {
        let (fixture, gate) = (try CourtFixture(), try GitGate())
        try write("node_modules\n", to: ".gitignore", in: fixture.workspace)
        try write("1", to: "node_modules/x/i.js", in: fixture.workspace)
        let (core, log) = try await fixture.readyCore(git: gate.git)
        fixture.backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "Build it"))
        gate.shut(on: " --ignored --exclude-standard --directory ")
        await core.send(.issueOrder(text: "Build it"))
        try await gate.holdsACommand()

        await core.send(.stopOrder(orderID: try await log.order(.running).id))
        _ = try await log.order(.stopped)

        // The stop ended the command that was held, which is never let go here.
        #expect(await log.tasksGivenOut.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.worktrees.path).isEmpty)
        await core.shutdown()
    }
}
#endif

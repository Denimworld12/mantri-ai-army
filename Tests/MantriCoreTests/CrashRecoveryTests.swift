import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A `git` that stands in for the app being killed just after one command.
/// The command whose arguments hold `words` runs for real, and then never
/// returns to the court, which is left as a killed app would leave it: it
/// writes nothing more. The tests then open the same records again.
///
/// It is the real git behind a small script found first on the search path.
/// A held command gives up after a minute, long after the test is over.
final class GitCrash: Sendable {
    /// Give this to the core that is to be killed.
    let git: Git
    private let reached: URL

    init(after words: String) throws {
        let folder = try TestSupport.temporaryFolder()
        reached = folder.appendingPathComponent("reached")
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let real = try #require(
            path.split(separator: ":").map { "\($0)/git" }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let script = folder.appendingPathComponent("git")
        try """
            #!/bin/sh
            case " $* " in *' \(words) '*)
                '\(real)' "$@"
                : > '\(reached.path)'
                i=0; while [ $i -lt 1200 ]; do sleep 0.05; i=$((i+1)); done
                exit 1 ;;
            esac
            exec '\(real)' "$@"

            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        git = Git(searchPath: "\(folder.path):\(path)")
    }

    /// Waits until the command has run: from then on the court is as good as killed.
    func happened() async throws {
        let reached = reached
        try await TestSupport.eventually { FileManager.default.fileExists(atPath: reached.path) }
    }
}

/// A crash, a force quit or a power cut while a task's work is brought in,
/// after the member handed it back and before the task was recorded as done.
@Suite(.removesItsFolders) struct CrashRecoveryTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }
    private let git = Git()

    init() throws {
        fixture = try CourtFixture()
    }

    /// The King's folder as a repository with one commit, on branch `main`.
    private func kingsRepository() throws {
        try fixture.write("b", to: "b.txt", in: workspace)
        try git.run(["init", "--quiet", "-b", "main"], in: workspace)
        try git.run(["add", "-A"], in: workspace)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", "First"], in: workspace)
    }

    /// SENAPATI writes x.txt and hands it back, and the app is killed just
    /// after the git command with `words` in it. Returns the task as it
    /// was given out.
    private func handBackAndCrash(after words: String) async throws -> Delegation {
        try kingsRepository()
        let crash = try GitCrash(after: words)
        let (core, log) = try await fixture.readyCore(git: crash.git)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Write x"), saying: "My King, at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Write x"))
        let task = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        try fixture.write("x", to: "x.txt", in: URL(fileURLWithPath: try #require(task.folder)))
        try #require(backend.sessions(of: .senapati).first).push(fixture.reports("Wrote x.txt."))
        try await crash.happened()
        return task
    }

    @Test(arguments: ["status --porcelain -z --ignored", "merge --no-edit", "worktree remove", "branch -D"])
    func aTaskThatHadHandedBackIsFinishedAtTheNextLaunchAndNotRunAgain(after words: String) async throws {
        let task = try await handBackAndCrash(after: words)
        let copy = URL(fileURLWithPath: try #require(task.folder))

        backend.script(.mantri, fixture.turn(saying: "My King, x.txt is written."))
        let (reopened, log) = try await fixture.core()
        await reopened.send(.checkBackends)
        let done = try await log.delegation(.completed)
        _ = try await log.order(.reported)

        #expect(done.id == task.id)
        #expect(done.result == "Wrote x.txt.")
        let commit = try git.run(["rev-parse", "--short", "HEAD"], in: workspace)
        #expect(
            done.outcome == "The work is recorded as commit \(commit) and is now in the King's working folder, on branch main.")
        #expect(fixture.read("x.txt", in: workspace) == "x")
        #expect(try git.run(["log", "--format=%s", "-1"], in: workspace) == "Write x")
        // The copy and its branch are gone, and nothing else of the King's moved.
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try git.run(["branch", "--list", "mantri/*"], in: workspace).isEmpty)
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
        // SENAPATI was not run again, and MANTRI heard what it handed back.
        #expect(backend.sessions(of: .senapati).count == 1)
        let told = try #require(backend.sessions(of: .mantri).last).request.message
        #expect(told.contains("SENAPATI has handed back task \(task.id)"))
        #expect(told.contains("Wrote x.txt."))
        #expect(told.contains("The work is recorded as commit \(commit)"))
        #expect(
            await log.activity.contains {
                $0.delegationID == task.id && $0.text.hasPrefix("The work had been handed back when the app closed")
                    && $0.lane == .merging
            })
    }

    @Test func whatAMemberHandsBackIsInTheRecordsBeforeAnyGitWork() async throws {
        try kingsRepository()
        let gate = try GitGate()
        let (core, log) = try await fixture.readyCore(git: gate.git)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Write x"), saying: "My King, at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Write x"))
        let task = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        gate.shut()
        try #require(backend.sessions(of: .senapati).first).push(fixture.reports("Wrote x.txt."))
        try await gate.holdsACommand()

        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        let record = try #require(try store.tasksOfRunningOrders().first { $0.delegation.id == task.id })
        #expect(record.handedBack == "Wrote x.txt.")
        #expect(record.broughtIn == nil)
        gate.open()
        _ = try await log.delegation(.completed)
    }
}

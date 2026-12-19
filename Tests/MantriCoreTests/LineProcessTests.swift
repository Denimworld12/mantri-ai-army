// The POSIX LineProcess: process groups and signals. Windows' own is checked in WindowsEngineTests.
#if !os(Windows)
import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite(.removesItsFolders) struct LineProcessTests {
    private let shell = URL(fileURLWithPath: "/bin/sh")

    private func collect(_ process: LineProcess) async -> (lines: [String], exit: Int32?, errorOutput: String) {
        var lines: [String] = []
        var exit: Int32?
        var errorOutput = ""
        for await item in process.output {
            switch item {
            case .line(let data): lines.append(String(decoding: data, as: UTF8.self))
            case .exit(let code, let error):
                exit = code
                errorOutput = error
            }
        }
        return (lines, exit, errorOutput)
    }

    @Test func outputArrivesLineByLineAndEndsWithTheExitCode() async throws {
        let process = try LineProcess(
            executable: shell, arguments: ["-c", "printf 'one\\ntwo\\nlast-without-newline'; echo oops >&2; exit 3"],
            environment: [:], workingDirectory: nil, input: nil)
        let result = await collect(process)
        #expect(result.lines == ["one", "two", "last-without-newline"])
        #expect(result.exit == 3)
        #expect(result.errorOutput == "oops")
    }

    /// A program that prints a great deal at once and ends is read to its
    /// last line, and its end is seen at once, not after `drainGrace`.
    @Test func everythingAProgramPrintedBeforeItEndedArrives() async throws {
        let started = Date()
        let process = try LineProcess(
            executable: shell,
            arguments: ["-c", "i=0; while [ $i -lt 600 ]; do echo \"line $i, with words enough to make it long\"; i=$((i+1)); done"],
            environment: [:], workingDirectory: nil, input: nil)
        let result = await collect(process)
        #expect(result.lines.count == 600)
        #expect(result.lines.last == "line 599, with words enough to make it long")
        #expect(result.exit == 0)
        #expect(Date().timeIntervalSince(started) < LineProcess.drainGrace)
    }

    @Test func inputIsWrittenThenClosed() async throws {
        let process = try LineProcess(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:],
            workingDirectory: nil, input: Data("hello\n".utf8))
        let result = await collect(process)
        #expect(result.lines == ["hello"])
        #expect(result.exit == 0)
    }

    @Test func inputKeptOpenTakesMoreUntilItIsClosed() async throws {
        let process = try LineProcess(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:],
            workingDirectory: nil, input: Data("first\n".utf8), keepInputOpen: true)
        var lines: [String] = []
        var exit: Int32?
        for await item in process.output {
            switch item {
            case .line(let data):
                lines.append(String(decoding: data, as: UTF8.self))
                // `cat` is still reading: it answers the second line only because input stayed open.
                if lines.count == 1 {
                    #expect(process.write(Data("second\n".utf8)))
                    process.closeInput()
                    #expect(!process.write(Data("too late\n".utf8)))
                }
            case .exit(let code, _):
                exit = code
            }
        }
        #expect(lines == ["first", "second"])
        #expect(exit == 0)
    }

    @Test func writingToAProgramThatHasGoneDoesNotKillTheCaller() async throws {
        let process = try LineProcess(
            executable: shell, arguments: ["-c", "exit 0"], environment: [:],
            workingDirectory: nil, input: nil, keepInputOpen: true)
        #expect(await collect(process).exit == 0)
        // The pipe has no reader now. Without F_SETNOSIGPIPE this write ends the test run.
        process.write(Data(repeating: 0x41, count: 200_000))
        process.closeInput()
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test func itRunsInTheGivenFolder() async throws {
        let folder = try TestSupport.temporaryFolder()
        let process = try LineProcess(
            executable: shell, arguments: ["-c", "pwd -P"], environment: [:], workingDirectory: folder, input: nil)
        #expect(await collect(process).lines == [folder.path])
    }

    @Test func aRunningProgramCanBeStopped() async throws {
        let process = try LineProcess(
            executable: shell, arguments: ["-c", "echo started; sleep 60"], environment: [:],
            workingDirectory: nil, input: nil)
        var lines: [String] = []
        var exit: Int32?
        let started = Date()
        for await item in process.output {
            switch item {
            case .line(let data):
                lines.append(String(decoding: data, as: UTF8.self))
                process.stop()
            case .exit(let code, _):
                exit = code
            }
        }
        #expect(lines == ["started"])
        #expect(exit != 0)
        // Well before the program's own minute is up, with room for a runner busy with other suites
        // to be slow to hand this test the line and the exit.
        #expect(Date().timeIntervalSince(started) < 45)
    }

    /// Runs `script`, which starts commands and prints their process ids
    /// on its first line, then stops it, and checks that every one of those
    /// commands is gone soon after.
    private func expectStoppingToEndTheCommandsOf(_ script: String) async throws {
        let process = try LineProcess(
            executable: shell, arguments: ["-c", script], environment: [:], workingDirectory: nil, input: nil)
        var commands: [ProcessTree.Entry] = []
        for await item in process.output {
            switch item {
            case .line(let data):
                let ids = String(decoding: data, as: UTF8.self).split(separator: " ").compactMap { pid_t($0) }
                commands = ProcessTree.all().filter { ids.contains($0.pid) }
                #expect(!ids.isEmpty && commands.count == ids.count, "the commands should be running before the stop")
                process.stop()
            case .exit:
                break
            }
        }
        // The program itself is gone; its commands follow within the kill grace. The kill is due
        // `killGrace` after the stop, but on a runner busy with other suites it, and this test's
        // looking, can come late: half a minute more is allowed, still far short of the five
        // minutes the commands sleep for, or the forever of the one that ignores the polite stop.
        let started = commands
        do {
            try await TestSupport.eventually(within: LineProcess.killGrace + 30) {
                !started.contains { ProcessTree.isAlive($0.pid, startedAt: $0.startTime) }
            }
        } catch {
            for command in commands { kill(command.pid, SIGKILL) }
            Issue.record("commands outlived the stop: \(commands.map(\.pid))")
        }
    }

    @Test func stoppingAProgramStopsTheCommandsItStarted() async throws {
        // A build and a server left running in the background, as a session might leave them.
        try await expectStoppingToEndTheCommandsOf("sleep 300 & a=$!; sleep 301 & echo $a $!; wait")
    }

    @Test func stoppingAProgramStopsACommandThatPutItselfInAGroupOfItsOwn() async throws {
        // With job control on, each background job leads a process group of its own.
        try await expectStoppingToEndTheCommandsOf("set -m; sleep 302 & echo $!; wait")
    }

    @Test func stoppingAProgramStopsCommandsThatIgnoreThePoliteStop() async throws {
        try await expectStoppingToEndTheCommandsOf("(trap '' TERM; while :; do sleep 1; done) & echo $!; wait")
    }

    @Test func theProgramLeadsAProcessGroupOfItsOwn() async throws {
        let process = try LineProcess(
            executable: shell, arguments: ["-c", "sleep 60"], environment: [:], workingDirectory: nil, input: nil)
        #expect(getpgid(process.processIdentifier) == process.processIdentifier)
        #expect(getpgid(process.processIdentifier) != getpgrp())
        #expect(ProcessTree.isAlive(process.processIdentifier, startedAt: process.startTime))
        process.stop()
        for await _ in process.output {}
        #expect(!ProcessTree.isAlive(process.processIdentifier, startedAt: process.startTime))
    }

    @Test func aProgramThatCannotStartThrows() {
        #expect(throws: (any Error).self) {
            try LineProcess(
                executable: URL(fileURLWithPath: "/no/such/program"), arguments: [], environment: [:],
                workingDirectory: nil, input: nil)
        }
    }

    @Test func captureGivesUpOnAProgramThatHangs() async {
        let result = await LineProcess.capture(
            executable: shell, arguments: ["-c", "sleep 60"], environment: [:], timeout: 0.3)
        #expect(result == nil)
    }
}

@Suite(.removesItsFolders) struct ClaudeLocatorTests {
    private func makeProgram(named name: String, in folder: URL, script: String = "#!/bin/sh\necho ok\n") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try TestSupport.writeProgram(script, to: url)
        return url
    }

    @Test func itFindsClaudeOnThePath() async throws {
        let folder = try TestSupport.temporaryFolder()
        let program = try makeProgram(named: "claude", in: folder)
        let locator = ClaudeLocator(environment: ["PATH": "/nowhere:\(folder.path)"], homeDirectory: folder)
        #expect(await locator.locate()?.path == program.path)
    }

    @Test func itFindsClaudeInAUsualFolderWhenThePathIsBare() async throws {
        let home = try TestSupport.temporaryFolder()
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let program = try makeProgram(named: "claude", in: bin)
        let locator = ClaudeLocator(environment: ["PATH": "/usr/bin:/bin"], homeDirectory: home)
        #expect(await locator.locate()?.path == program.path)
        #expect(locator.searchPath(for: program).hasPrefix("/usr/bin:/bin:\(bin.path)"))
    }

    @Test func anExplicitPathThatIsNotAProgramFindsNothing() async throws {
        let folder = try TestSupport.temporaryFolder()
        let locator = ClaudeLocator(explicitPath: folder.appendingPathComponent("claude").path)
        #expect(await locator.locate() == nil)
    }

    @Test func readinessFollowsWhatAuthStatusSays() async throws {
        let folder = try TestSupport.temporaryFolder()
        let signedIn = try makeProgram(
            named: "claude-in", in: folder,
            script: "#!/bin/sh\nif [ \"$1\" = --version ]; then echo '9.9.9 (Claude Code)'; else echo '{\"loggedIn\": true}'; fi\n")
        let signedOut = try makeProgram(
            named: "claude-out", in: folder,
            script: "#!/bin/sh\nif [ \"$1\" = --version ]; then echo '9.9.9 (Claude Code)'; else echo '{\"loggedIn\": false}'; exit 1; fi\n")
        let broken = try makeProgram(named: "claude-broken", in: folder, script: "#!/bin/sh\nexit 7\n")

        func readiness(_ program: URL) async -> BackendReadiness {
            await ClaudeCLIBackend(locator: ClaudeLocator(explicitPath: program.path, environment: [:], homeDirectory: folder))
                .checkReadiness()
        }
        #expect(await readiness(signedIn) == .ready(version: "9.9.9 (Claude Code)", path: signedIn.path))
        #expect(await readiness(signedOut) == .notSignedIn(version: "9.9.9 (Claude Code)", path: signedOut.path))
        if case .unusable = await readiness(broken) {} else { Issue.record("a broken program should be unusable") }
    }

    @Test func aSetPathThatIsNotAProgramIsNamedAsTheProblemNotAMissingInstall() async throws {
        let folder = try TestSupport.temporaryFolder()
        let missing = folder.appendingPathComponent("missing").path
        let readiness = await ClaudeCLIBackend(
            locator: ClaudeLocator(explicitPath: missing, environment: [:], homeDirectory: folder)
        ).checkReadiness()
        #expect(readiness == .badProgramSetting(variable: "MANTRI_CLAUDE_PATH", path: missing))
    }
}

@Suite(.removesItsFolders) struct ClaudeLeftoversTests {
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Stands in for what a session does: creates `.claude/.cc-writes`.
    private func leaveLitter(in workspace: URL) throws {
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent(".claude/.cc-writes"), withIntermediateDirectories: true)
    }

    @Test func whatTheSessionAddedIsRemoved() throws {
        let workspace = try TestSupport.temporaryFolder()
        let leftovers = ClaudeLeftovers(before: workspace)
        try leaveLitter(in: workspace)
        leftovers.removeAfterSession()
        #expect(!exists(workspace.appendingPathComponent(".claude")))
    }

    @Test func aSettingsFolderThatWasAlreadyThereIsKept() throws {
        let workspace = try TestSupport.temporaryFolder()
        let settings = workspace.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        let leftovers = ClaudeLeftovers(before: workspace)
        try leaveLitter(in: workspace)
        leftovers.removeAfterSession()
        #expect(exists(settings))
        #expect(!exists(settings.appendingPathComponent(".cc-writes")))
    }

    @Test func aWritesFolderThatWasAlreadyThereIsKept() throws {
        let workspace = try TestSupport.temporaryFolder()
        try leaveLitter(in: workspace)
        let leftovers = ClaudeLeftovers(before: workspace)
        leftovers.removeAfterSession()
        #expect(exists(workspace.appendingPathComponent(".claude/.cc-writes")))
    }

    @Test func nothingWithContentIsEverRemoved() throws {
        let workspace = try TestSupport.temporaryFolder()
        let leftovers = ClaudeLeftovers(before: workspace)
        try leaveLitter(in: workspace)
        // The session, or SENAPATI, put real files in both folders.
        let kept = workspace.appendingPathComponent(".claude/settings.json")
        let alsoKept = workspace.appendingPathComponent(".claude/.cc-writes/entry")
        try "{}".write(to: kept, atomically: true, encoding: .utf8)
        try "x".write(to: alsoKept, atomically: true, encoding: .utf8)
        leftovers.removeAfterSession()
        #expect(exists(kept))
        #expect(exists(alsoKept))
    }

    @Test func sessionsThatOverlapInAFolderAreTidiedWhenTheLastOneEnds() throws {
        let workspace = try TestSupport.temporaryFolder()
        let shared = ClaudeLeftovers.Shared()
        // MANTRI's turn starts, leaves its litter, and ACHARYA starts in the same folder.
        shared.sessionStarts(in: workspace)
        try leaveLitter(in: workspace)
        shared.sessionStarts(in: workspace)
        shared.sessionEnded(in: workspace)
        // One session is still running there, so its housekeeping folder is left alone.
        #expect(exists(workspace.appendingPathComponent(".claude/.cc-writes")))
        shared.sessionEnded(in: workspace)
        #expect(!exists(workspace.appendingPathComponent(".claude")))

        // The next session in that folder starts from a clean count.
        shared.sessionStarts(in: workspace)
        try leaveLitter(in: workspace)
        shared.sessionEnded(in: workspace)
        #expect(!exists(workspace.appendingPathComponent(".claude")))
    }

    @Test func aSettingsFolderOfTheKingsOwnSurvivesOverlappingSessions() throws {
        let workspace = try TestSupport.temporaryFolder()
        let settings = workspace.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        let shared = ClaudeLeftovers.Shared()
        shared.sessionStarts(in: workspace)
        try leaveLitter(in: workspace)
        shared.sessionStarts(in: workspace)
        shared.sessionEnded(in: workspace)
        shared.sessionEnded(in: workspace)
        #expect(exists(settings))
        #expect(!exists(settings.appendingPathComponent(".cc-writes")))
    }

    @Test func aSessionThatLeftNothingIsFine() throws {
        let workspace = try TestSupport.temporaryFolder()
        ClaudeLeftovers(before: workspace).removeAfterSession()
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty)
    }
}
#endif

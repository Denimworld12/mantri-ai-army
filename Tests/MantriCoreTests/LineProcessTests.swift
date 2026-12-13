import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite struct LineProcessTests {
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

    @Test func inputIsWrittenThenClosed() async throws {
        let process = try LineProcess(
            executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:],
            workingDirectory: nil, input: Data("hello\n".utf8))
        let result = await collect(process)
        #expect(result.lines == ["hello"])
        #expect(result.exit == 0)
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
        #expect(Date().timeIntervalSince(started) < 20)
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

@Suite struct ClaudeLocatorTests {
    private func makeProgram(named name: String, in folder: URL, script: String = "#!/bin/sh\necho ok\n") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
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

        func readiness(_ program: URL) async -> ClaudeReadiness {
            await ClaudeCLIBackend(locator: ClaudeLocator(explicitPath: program.path, environment: [:], homeDirectory: folder))
                .checkReadiness()
        }
        #expect(await readiness(signedIn) == .ready(version: "9.9.9 (Claude Code)", path: signedIn.path))
        #expect(await readiness(signedOut) == .notSignedIn(version: "9.9.9 (Claude Code)", path: signedOut.path))
        if case .unusable = await readiness(broken) {} else { Issue.record("a broken program should be unusable") }
        #expect(await readiness(folder.appendingPathComponent("missing")) == .notInstalled)
    }
}

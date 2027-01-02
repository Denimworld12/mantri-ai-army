// Signals and process groups: macOS and Linux only. Windows' console ending is checked in WindowsEngineTests.
#if !os(Windows)
import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// `mantri-court order` as the King uses it from a terminal, against the
/// stand-in `claude`: what happens when the terminal goes, and what it says
/// when Claude Code cannot confine its sessions.
@Suite(.removesItsFolders) struct CourtCommandTests {
    let fixture: CourtFixture
    let claude: FakeClaude
    let output: URL

    init() throws {
        fixture = try CourtFixture()
        claude = try FakeClaude()
        output = claude.folder.appendingPathComponent("output.txt")
    }

    /// Starts `mantri-court order` on `text`, printing to `output`.
    private func startOrder(_ text: String) throws -> Process {
        _ = FileManager.default.createFile(atPath: output.path, contents: nil)
        let process = Process()
        process.executableURL = TestSupport.courtCommand
        process.arguments = ["order", "--workspace", fixture.workspace.path, text]
        process.environment = [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
            "HOME": claude.folder.path,
            "MANTRI_DATA_DIR": fixture.records.path,
            "MANTRI_CLAUDE_PATH": claude.folder.appendingPathComponent("claude").path,
            "MANTRI_CODEX_PATH": claude.folder.appendingPathComponent("no-codex").path,
            "MANTRI_CONTEXT_MODE": "off",
            // The task is SENAPATI's: on a busy machine (a CI runner) it would wait for room before it started.
            "MANTRI_WAIT_FOR_ROOM": "off",
        ]
        process.standardInput = FileHandle.nullDevice
        let printed = try FileHandle(forWritingTo: output)
        process.standardOutput = printed
        process.standardError = printed
        try Spawning.run(process)
        return process
    }

    /// A closed terminal sends SIGHUP, Ctrl-C SIGINT, and `kill` SIGTERM.
    /// None reaches a session, which runs in a process group of its own.
    @Test(arguments: [SIGHUP, SIGINT, SIGTERM])
    func theOrderCommandStopsTheSessionsItStartedWhenItIsEnded(by number: Int32) async throws {
        try claude.plan(.mantri, [["delegate": ["senapati"], "say": "At work."]])
        try claude.plan(.senapati, [["wait": 120]])
        let process = try startOrder("Build")
        defer { if process.isRunning { process.terminate() } }

        let waiting = claude.folder.appendingPathComponent("waiting-senapati")
        // Waits no longer than mantri-court runs, and says what it printed if SENAPATI never started.
        // The file is created before its pid is written, so it is read only once the pid is there.
        @Sendable func waitingPid() -> pid_t? {
            (try? String(contentsOf: waiting, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        try await TestSupport.eventually { waitingPid() != nil || !process.isRunning }
        guard let member = waitingPid() else {
            Issue.record("SENAPATI's session never started. mantri-court printed:\n\((try? String(contentsOf: output, encoding: .utf8)) ?? "")")
            return
        }
        let started = try #require(ProcessTree.startTime(of: member))
        #expect(ProcessTree.isAlive(member, startedAt: started))

        kill(process.processIdentifier, number)
        try await TestSupport.eventually(within: 30) { !process.isRunning }
        let printed = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
        #expect(process.terminationStatus == 128 + number, "\(printed)")
        #expect(!ProcessTree.isAlive(member, startedAt: started))
        if ProcessTree.isAlive(member, startedAt: started) { kill(member, SIGKILL) }
    }

    /// DOOT also notes word it carries mid-order, a member's question here; that must not end the command.
    @Test func theOrderCommandPrintsTheReportAfterADootNoteFromWhileTheOrderWasAtWork() async throws {
        try claude.plan(.mantri, [["delegate": ["acharya"], "say": "At work."], ["wait": 3, "say": "My King, all is done."]])
        try claude.plan(.acharya, [["ask": "Which file?", "report": "Chosen."]])
        let process = try startOrder("Think")
        defer { if process.isRunning { process.terminate() } }
        try await TestSupport.eventually(within: 30) { !process.isRunning }

        let printed = try String(contentsOf: output, encoding: .utf8)
        #expect(process.terminationStatus == 0, "\(printed)")
        #expect(printed.contains("the question is on its card"), "\(printed)")
        #expect(printed.contains("[REPORT] \nMy King, all is done."), "\(printed)")
    }

    @Test func aSessionWithoutItsSandboxIsStoppedAndOnLinuxTheKingIsToldWhatIsMissing() async throws {
        _ = FileManager.default.createFile(atPath: claude.folder.appendingPathComponent("unconfined").path, contents: nil)
        try claude.plan(.mantri, [["say": "My King."]])
        let process = try startOrder("Think")
        defer { if process.isRunning { process.terminate() } }
        try await TestSupport.eventually(within: 30) { !process.isRunning }

        let printed = try String(contentsOf: output, encoding: .utf8)
        #expect(process.terminationStatus == 1)
        #expect(printed.contains("[ORDER] \(SandboxHelp.notConfined)"))
        #if os(Linux)
        let help = try #require(SandboxHelp.afterStop())
        #expect(printed.contains("[HELP] \(help)"))
        #else
        #expect(!printed.contains("[HELP]"))
        #endif
    }
}

@Suite(.removesItsFolders) struct SandboxHelpTests {
    @Test func whatToInstallNamesEachMissingPackage() {
        #expect(SandboxHelp.advice(missing: []) == nil)
        #expect(
            SandboxHelp.advice(missing: ["bubblewrap", "socat"])
                == "Claude Code's sandbox needs bubblewrap and socat, which are not installed. "
                + "Until they are, MANTRI stops every Claude session for safety. "
                + "Install them with: sudo apt-get install bubblewrap socat")
        #expect(
            SandboxHelp.advice(missing: ["socat"])
                == "Claude Code's sandbox needs socat, which is not installed. "
                + "Until it is, MANTRI stops every Claude session for safety. Install it with: sudo apt-get install socat")
    }

    @Test func nothingIsMissingWhereBothProgramsAreFound() throws {
        let folder = try TestSupport.temporaryFolder()
        for program in ["bwrap", "socat"] {
            let url = folder.appendingPathComponent(program)
            try TestSupport.writeProgram("#!/bin/sh\n", to: url)
        }
        #expect(SandboxHelp.missingForClaude(path: folder.path).isEmpty)
        #expect(SandboxHelp.whatToInstall(path: folder.path) == nil)
    }
}

#if os(Linux)
@Suite(.removesItsFolders) struct LinuxProcessTreeTests {
    @Test func aProcessIsReadFromItsStatLineWhateverItsNameHolds() throws {
        let line = "4242 (a) b (c) S 17 4242 4242 0 -1 4194560 1 0 0 0 0 0 0 0 20 0 1 0 3150 1000 100 18446744073709551615"
        let seen = try #require(ProcessTree.parse(stat: line, of: 4242))
        #expect(seen.entry.pid == 4242)
        #expect(seen.entry.parent == 17)
        #expect(seen.entry.group == 4242)
        #expect(!seen.exited)
        let zombie = try #require(ProcessTree.parse(stat: line.replacingOccurrences(of: ") S ", with: ") Z "), of: 4242))
        #expect(zombie.exited)
        #expect(zombie.entry.startTime == seen.entry.startTime)
        #expect(ProcessTree.parse(stat: "4242 (cut", of: 4242) == nil)
    }

    @Test func thisProcessIsFoundWithItsParentAndStartTime() throws {
        let me = getpid()
        let found = try #require(ProcessTree.all().first { $0.pid == me })
        #expect(found.parent == getppid())
        #expect(found.group == getpgrp())
        #expect(ProcessTree.isAlive(me, startedAt: found.startTime))
        #expect(!ProcessTree.isAlive(me, startedAt: found.startTime + 1))
    }

    @Test func aProcessKeepsItsIdentityWhateverTheClockSaysAndNoOtherBootMatches() throws {
        let line = "4242 (a) S 17 4242 4242 0 -1 4194560 1 0 0 0 0 0 0 0 20 0 1 0 3150 1000 100 18446744073709551615"
        let first = try #require(ProcessTree.parse(stat: line, of: 4242, bootID: "boot-one"))
        let again = try #require(ProcessTree.parse(stat: line, of: 4242, bootID: "boot-one"))
        let other = try #require(ProcessTree.parse(stat: line, of: 4242, bootID: "boot-two"))
        #expect(first.entry.startTime == again.entry.startTime)
        #expect(first.entry.startTime != other.entry.startTime)
        let later = try #require(
            ProcessTree.parse(stat: line.replacingOccurrences(of: " 3150 ", with: " 3151 "), of: 4242, bootID: "boot-one"))
        #expect(first.entry.startTime != later.entry.startTime)
    }

    @Test func aRecordInTheOldFormNeverMatchesALiveProcess() throws {
        let me = getpid()
        let now = Date().timeIntervalSince1970
        #expect(!ProcessTree.isAlive(me, startedAt: now))
        #expect(!ProcessTree.isAlive(me, startedAt: now - 3600))
        #expect(!ProcessTree.isAlive(1, startedAt: now - 86400))
        #expect(!ProcessTree.terminate(me, startedAt: now - 60, grace: 0.1))
    }

    @Test func windowsDrivesAreNeitherSearchedNorPassedOn() throws {
        let windows = try TestSupport.temporaryFolder()
        #expect(Host.isWindowsDrive("/mnt/c/Users/king/AppData/Roaming/npm"))
        #expect(Host.isWindowsDrive("/mnt/d"))
        #expect(!Host.isWindowsDrive("/mnt/data/bin"))
        #expect(!Host.isWindowsDrive("/home/king/.local/bin"))
        let locator = ProgramLocator(
            program: "claude", environment: ["PATH": "/usr/bin:/mnt/c/Windows/System32:/mnt/c/Users/king/npm"],
            homeDirectory: windows)
        #expect(!locator.searchPath(for: URL(fileURLWithPath: "/usr/local/bin/claude")).contains("/mnt/c"))
    }
}
#endif
#endif

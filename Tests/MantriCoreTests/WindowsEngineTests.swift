// The engine's own calls into Windows, run on Windows only: starting and
// stopping programs in job objects, the court's lock, long and canonical
// paths, the process list, and git. macOS and Linux check theirs in
// LineProcessTests, CourtLockTests and the rest.
#if os(Windows)
import CourtContract
import Foundation
import Testing
import WinSDK

@testable import MantriCore

@Suite(.serialized, .removesItsFolders) struct WindowsEngineTests {
    private let system: String = {
        let root = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "SYSTEMROOT" }?.value ?? #"C:\Windows"#
        return root + #"\System32"#
    }()
    private var cmd: URL { URL(fileURLWithPath: system + #"\cmd.exe"#) }

    private func collect(_ process: LineProcess) async -> (lines: [String], exit: Int32?, errorOutput: String) {
        var lines: [String] = []
        var exit: Int32?
        var errorOutput = ""
        for await item in process.output {
            switch item {
            case .line(let data): lines.append(String(decoding: data, as: UTF8.self))
            case .exit(let code, let errors):
                exit = code
                errorOutput = errors
            }
        }
        return (lines, exit, errorOutput)
    }

    @Test func aProgramsLinesAndExitCodeComeBack() async throws {
        let process = try LineProcess(
            executable: cmd, arguments: ["/d", "/c", "echo one& echo two& echo oops 1>&2& exit 3"], environment: [:],
            workingDirectory: nil, input: nil)
        let result = await collect(process)
        #expect(result.lines == ["one", "two"])
        #expect(result.exit == 3)
        #expect(result.errorOutput == "oops")
    }

    @Test func whatIsWrittenReachesTheProgram() async throws {
        let process = try LineProcess(
            executable: URL(fileURLWithPath: system + #"\findstr.exe"#), arguments: ["x"], environment: [:],
            workingDirectory: nil, input: Data("x1\r\ny2\r\nx3\r\n".utf8))
        let result = await collect(process)
        #expect(result.lines == ["x1", "x3"])
        #expect(result.exit == 0)
    }

    @Test func theProgramRunsInTheFolderItIsGiven() async throws {
        let folder = try TestSupport.temporaryFolder()
        let process = try LineProcess(
            executable: cmd, arguments: ["/d", "/c", "cd"], environment: [:], workingDirectory: folder, input: nil)
        let result = await collect(process)
        let said = try #require(result.lines.first)
        #expect(FileSystem.canonicalPath(said) == FileSystem.canonicalPath(folder.path))
    }

    @Test func stoppingEndsTheProgramWithEverythingItStarted() async throws {
        let process = try LineProcess(
            executable: cmd, arguments: ["/d", "/c", "echo started& \(system)\\PING.EXE -n 60 127.0.0.1 >NUL"], environment: [:],
            workingDirectory: nil, input: nil, keepInputOpen: true)
        var started: [ProcessTree.Entry] = []
        var lines = process.output.makeAsyncIterator()
        guard case .line? = await lines.next() else {
            Issue.record("The program said nothing")
            return
        }
        let deadline = Date().addingTimeInterval(TestSupport.timeout)
        while started.isEmpty, Date() < deadline {
            started = ProcessTree.descendants(of: process.processIdentifier)
            if started.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(!started.isEmpty, "ping should be running under cmd")
        process.stop()
        while let item = await lines.next() {
            if case .exit = item { break }
        }
        #expect(!ProcessTree.isAlive(process.processIdentifier, startedAt: process.startTime))
        for child in started {
            #expect(!ProcessTree.isAlive(child.pid, startedAt: child.startTime), "pid \(child.pid) outlived the stop")
        }
    }

    @Test func batchFilesAreRefused() throws {
        let folder = try TestSupport.temporaryFolder()
        let script = folder.appendingPathComponent("run.cmd")
        try "@echo hi".write(to: script, atomically: true, encoding: .utf8)
        #expect(throws: LineProcess.LaunchFailure.self) {
            _ = try LineProcess(executable: script, arguments: [], environment: [:], workingDirectory: nil, input: nil)
        }
    }

    @Test func thisProcessIsInTheProcessList() throws {
        let me = ProcessInfo.processInfo.processIdentifier
        let start = try #require(ProcessTree.startTime(of: me))
        #expect(ProcessTree.isAlive(me, startedAt: start))
        #expect(!ProcessTree.isAlive(me, startedAt: start - 10))
        #expect(ProcessTree.all().contains { $0.pid == me })
    }

    @Test func onlyOneCourtTakesUpWorkOnTheSameRecords() throws {
        let folder = try TestSupport.temporaryFolder()
        let records = folder.appendingPathComponent("court.sqlite")
        var first: CourtLock? = try CourtLock(beside: records)
        #expect(throws: CourtLockError.held(records: folder.path)) { _ = try CourtLock(beside: records) }
        #expect(first != nil)
        first = nil
        _ = try CourtLock(beside: records)
    }

    @Test func pathsLongerThanWindowsOldLimitWork() throws {
        var path = try TestSupport.temporaryFolder().path
        while path.count < 400 {
            path += "/" + String(repeating: "deep", count: 10)
            #expect(FileSystem.makeFolder(path, mode: 0o755) == 0)
        }
        #expect(FileSystem.exists(path))
        #expect(FileSystem.kind(at: path) == FileSystem.folder)
        #expect(FileSystem.makeFolder(path + "/inner", mode: 0o755) == 0)
        #expect(FileSystem.entries(of: path).entries.map(\.name) == ["inner"])
        FileSystem.removeEmptyFolder(path + "/inner")
        #expect(!FileSystem.exists(path + "/inner"))
        let canonical = try #require(FileSystem.canonicalPath(path))
        #expect(!canonical.hasPrefix(#"\\?\"#))
        #expect(canonical.hasSuffix(String(repeating: "deep", count: 10)))
    }

    @Test func aPathIsCanonicalWhateverItsCaseOrSlashes() throws {
        let folder = try TestSupport.temporaryFolder()
        let canonical = try #require(FileSystem.canonicalPath(folder.path))
        #expect(!canonical.contains(#"\"#))
        #expect(FileSystem.canonicalPath(folder.path.uppercased()) == canonical)
        #expect(FileSystem.canonicalPath(folder.path.replacingOccurrences(of: "/", with: #"\"#)) == canonical)
        #expect(FileSystem.canonicalPath(folder.path + "/missing") == nil)
    }

    @Test func variablesAreFoundWhateverTheirCase() {
        var environment = ["Path": #"C:\old"#]
        #expect(Host.value(of: "PATH", in: environment) == #"C:\old"#)
        Host.set("PATH", to: #"C:\new"#, in: &environment)
        #expect(environment == ["PATH": #"C:\new"#])
        #expect(Host.isAbsolutePath(#"C:\Users"#))
        #expect(Host.isAbsolutePath(#"\\server\share"#))
        #expect(!Host.isAbsolutePath(#"Users\King"#))
    }

    @Test func windowsHasNoProcessGroupsAndTellsTheTimeAsItStampsAProcess() throws {
        let me = ProcessInfo.processInfo.processIdentifier
        #expect(ProcessTree.group(of: me) == 0)
        let start = try #require(ProcessTree.startTime(of: me))
        #expect(ProcessTree.now() >= start)
    }

    @Test func theRoomOnThisPCIsWeighedByMemoryAlone() throws {
        let room = try #require(MachineRoom.measure())
        #expect(room.freeMemory > 0)
        #expect(room.load == 0)
        #expect(room.processors > 0)
    }

    @Test func copilotIsNotReadyOnWindowsAndSaysWhy() throws {
        let reason = try #require(CourtRelay.missingJoiner())
        #expect(reason.contains("does not have on Windows"))
        #expect(throws: (any Error).self) { _ = try CourtRelay(folder: try TestSupport.temporaryFolder(), offering: [.report]) }
    }

    @Test func gitIsFoundAndRunsWithLongPaths() throws {
        let folder = try TestSupport.temporaryFolder()
        let git = Git()
        try git.run(["init", "-q"], in: folder)
        #expect(try git.run(["rev-parse", "--is-inside-work-tree"], in: folder) == "true")
        #expect(try git.run(["config", "--get", "core.longpaths"], in: folder) == "true")
    }
}
#endif

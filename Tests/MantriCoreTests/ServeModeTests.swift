// POSIX processes, signals and pipes throughout: not built on Windows (see
// WindowsEngineTests for Windows' own).
#if !os(Windows)
import CourtContract
import Foundation
import Testing

#if os(Linux)
import Glibc
#endif

@testable import MantriCore

/// `mantri-court serve --stdio` as a window holds it: the real program over
/// pipes, the stand-in `claude` behind it, records in a folder of the test's own.
@Suite(.removesItsFolders) struct ServeModeTests {
    let fixture: CourtFixture
    let claude: FakeClaude

    init() throws {
        fixture = try CourtFixture()
        claude = try FakeClaude()
    }

    private var hello: CourtGreeting { .hello(contractVersion: CourtContract.version) }

    /// Starts the court and gives it the client's hello.
    private func greeted() async throws -> Served {
        let served = try Served(fixture: fixture, claude: claude)
        #expect(try await served.greeting() == hello)
        try served.say(hello)
        return served
    }

    /// Waits for the order with this text to end, however it does.
    private func ended(_ text: String, _ served: Served) async throws -> Order {
        try await served.first { event in
            if case .orderChanged(let order) = event, order.text == text, order.status != .running { return order }
            return nil
        }
    }

    /// An order whose ACHARYA task is at work and stays so.
    private func orderAtWork(_ served: Served) async throws -> pid_t {
        try claude.plan(.mantri, [["delegate": ["acharya"], "say": "At work."]])
        try claude.plan(.acharya, [["hold": true]])
        try served.say(CourtCommand.checkBackends)
        try served.say(CourtCommand.chooseWorkspace(path: fixture.workspace.path))
        try served.say(CourtCommand.issueOrder(text: "Think long"))
        let folder = claude.folder
        try await TestSupport.eventually { try heldSessions(in: folder).count == 1 }
        return try #require(try heldSessions(in: folder).first)
    }

    /// What the court said while it shut down still reached the client:
    /// among the lines it wrote after `mark`, ACHARYA's session is seen to end.
    private func sawTheSessionEnd(_ served: Served, after mark: Int) async throws {
        let acharyaIdle = try await served.first(from: mark, within: 10) { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .acharya, state.status == .idle { return true }
            return nil
        }
        #expect(acharyaIdle)
    }

    @Test func itGreetsAndThenAnswersCommandsLineByLine() async throws {
        let served = try await greeted()
        defer { served.stop() }
        try served.say(line: "not a command")
        try served.say(line: "")
        try served.say(CourtCommand.refresh)

        let snapshot = try await served.first { event -> CourtSnapshot? in
            if case .snapshot(let snapshot) = event { return snapshot }
            return nil
        }
        #expect(snapshot.contractVersion == CourtContract.version)
        #expect(snapshot.orders.isEmpty)

        served.closeInput()
        try await served.exited(with: 0)
        // The blank line is passed over without a word.
        #expect(try served.errors().components(separatedBy: "was skipped").count == 2)
        #expect(try served.errors().contains("A line is not a court command and was skipped: not a command"))
    }

    @Test func aLineTooLongIsPassedOverAndTheCourtGoesOn() async throws {
        let served = try await greeted()
        defer { served.stop() }
        served.say(bytes: CourtGreeting.longestLine + 1, then: ["", "{" + String(repeating: "x", count: 1000), #"{"refresh":{}}"#])

        _ = try await served.first { event -> CourtSnapshot? in
            if case .snapshot(let snapshot) = event { return snapshot }
            return nil
        }
        served.closeInput()
        try await served.exited(with: 0)
        let errors = try served.errors()
        #expect(errors.contains("A line longer than \(CourtGreeting.longestLine) bytes was skipped unread."))
        // A line it could not read is shown in part: its first 200 characters.
        #expect(errors.contains("was skipped: {" + String(repeating: "x", count: 199) + "…\n"))
        #expect(errors.utf8.count < 2000)
    }

    @Test func aFirstLineTooLongIsRefused() async throws {
        let served = try Served(fixture: fixture, claude: claude)
        defer { served.stop() }
        #expect(try await served.greeting() == hello)
        served.say(bytes: CourtGreeting.longestLine + 1)

        try await served.exited(with: 2)
        #expect(
            try JSONDecoder().decode(CourtGreeting.self, from: Data(served.lines[1].utf8))
                == .refused(reason: "The client's first line was not a hello: a line longer than \(CourtGreeting.longestLine) bytes"))
    }

    /// The bound leaves room for the largest order a window may give, even
    /// from an encoder that escapes every character of its files' base64.
    @Test func theLargestOrderThereMayBeFitsOnOneLine() throws {
        let megabytes = { (count: Int) in Data(repeating: 0xFF, count: count * AttachmentLimits.megabyte) }
        let attachments =
            (1...5).map { OrderAttachment(name: "p\($0).png", kind: .picture, mimeType: "image/png", data: megabytes(5)) }
            + (1...5).map { OrderAttachment(name: "f\($0).pdf", kind: .file, mimeType: "application/pdf", data: megabytes(5)) }
        #expect(AttachmentLimits.refusal(of: attachments) == nil)
        let line = try JSONEncoder().encode(
            CourtCommand.issueOrder(text: String(repeating: "Say what is to be done. ", count: 10_000), attachments: attachments))
        #expect(line.count <= CourtGreeting.longestLine)
    }

    @Test func aWindowsClientMayEndItsLinesInACarriageReturn() async throws {
        let served = try Served(fixture: fixture, claude: claude)
        defer { served.stop() }
        #expect(try await served.greeting() == hello)
        try served.say(line: String(decoding: try JSONEncoder().encode(hello), as: UTF8.self) + "\r")
        try served.say(line: "\r")
        try served.say(line: #"{"refresh":{}}"# + "\r")

        _ = try await served.first { event -> CourtSnapshot? in
            if case .snapshot(let snapshot) = event { return snapshot }
            return nil
        }
        served.closeInput()
        try await served.exited(with: 0)
        #expect(try !served.errors().contains("was skipped"))
    }

    @Test(arguments: [["serve"], ["serve", "--port", "7070"], ["serve", "--stdio", "--stdio"]])
    func itIsServedOverStandardInputAndOutputAlone(arguments: [String]) throws {
        let process = Process()
        process.executableURL = Served.program
        process.arguments = arguments
        process.environment = ["HOME": claude.folder.path, "MANTRI_DATA_DIR": fixture.records.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Spawning.pipe()
        process.standardError = errors
        try Spawning.run(process)
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        #expect(process.terminationStatus == 2)
        #expect(said.contains("mantri-court serve --stdio"))
    }

    /// Anything else in the process that writes to standard output would
    /// break the client's lines, so standard output is standard error's.
    @Test func itsOwnOutputCarriesItsLinesAlone() async throws {
        let served = try await greeted()
        defer { served.stop() }
        #expect(try whereOutputGoes(of: served.process.processIdentifier) == realPath(served.errorsFile))
    }

    @Test func itStopsWhenNobodyReadsItsLines() async throws {
        let served = try await greeted()
        defer { served.stop() }
        served.closeOutput()
        // A child that another test starts at that moment may hold the pipe
        // for a while, and a write then still succeeds; so the court is asked
        // again until it finds nobody there.
        try await TestSupport.eventually(within: 60) {
            if served.process.isRunning { try? served.say(CourtCommand.refresh) }
            return !served.process.isRunning
        }
        try await served.exited(with: 0, within: 5)
    }

    /// A client that reads nothing fills the pipe and holds the court in a
    /// write; told to end, the court gives up on it after a short wait.
    @Test func aClientThatNeverReadsCannotKeepTheCourtOpen() async throws {
        let served = try Served(fixture: fixture, claude: claude, reads: false)
        defer { served.stop() }
        try served.say(hello)
        // Far more than a pipe holds.
        for _ in 0..<1000 { try served.say(CourtCommand.refresh) }
        served.closeInput()
        try await served.exited(with: 0, within: 60)
    }

    @Test(arguments: [
        (#"{"hello":{"contractVersion":5}}"#, "This court speaks contract \(CourtContract.version), and the client speaks 5."),
        (#"{"refresh":{}}"#, #"The client's first line was not a hello: {"refresh":{}}"#),
    ])
    func aClientThatSpeaksAnotherContractIsRefused(first: String, reason: String) async throws {
        let served = try Served(fixture: fixture, claude: claude)
        defer { served.stop() }
        #expect(try await served.greeting() == hello)
        try served.say(line: first)

        try await served.exited(with: 2)
        #expect(served.lines.count == 2)
        #expect(try JSONDecoder().decode(CourtGreeting.self, from: Data(served.lines[1].utf8)) == .refused(reason: reason))
        #expect(try claude.calls().isEmpty)
    }

    @Test func aSecondCourtOnTheSameRecordsIsRefusedInItsGreeting() async throws {
        let first = try await greeted()
        defer { first.stop() }
        let second = try Served(fixture: fixture, claude: claude)
        defer { second.stop() }

        guard case .refused(let reason) = try await second.greeting() else {
            Issue.record("The second court opened.")
            return
        }
        #expect(!reason.isEmpty)
        try await second.exited(with: 2)
    }

    @Test func oneSessionTakesOneOrderAfterAnother() async throws {
        try claude.plan(.mantri, [["say": "The first is done."], ["say": "The second is done."]])
        let served = try await greeted()
        defer { served.stop() }
        try served.say(CourtCommand.checkBackends)
        try served.say(CourtCommand.chooseWorkspace(path: fixture.workspace.path))

        try served.say(CourtCommand.issueOrder(text: "First"))
        #expect(try await ended("First", served).status == .reported)
        try served.say(CourtCommand.issueOrder(text: "Second"))
        #expect(try await ended("Second", served).status == .reported)

        let reports = try served.events().compactMap { event -> String? in
            if case .reportArrived(let report) = event { return report.text }
            return nil
        }
        #expect(reports == ["The first is done.", "The second is done."])
        #expect(try claude.calls(of: .mantri).count == 2)

        served.closeInput()
        try await served.exited(with: 0)
    }

    @Test func closingItsInputMidOrderEndsEverySessionItStarted() async throws {
        let served = try await greeted()
        defer { served.stop() }
        let acharya = try await orderAtWork(served)
        #expect(isAlive(acharya))

        let before = served.lines.count
        served.closeInput()
        try await served.exited(with: 0)
        try await TestSupport.eventually(within: 10) { !isAlive(acharya) }

        try await sawTheSessionEnd(served, after: before)

        // The work is on record, to be taken up at the next start.
        let record = try #require(try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).loadRecords().first)
        #expect(record.order.status == .running)
        #expect(record.delegations.map(\.status) == [.running])
    }

    /// A client that reads slowly is still given everything the court said
    /// as it shut down: what waits behind a full pipe is not dropped.
    @Test func aSlowClientStillHearsTheCourtsLastEvents() async throws {
        let served = try Served(fixture: fixture, claude: claude, reads: false)
        defer { served.stop() }
        try served.say(hello)
        _ = try await orderAtWork(served)
        // Far more than a pipe holds, so the court's last events wait behind them.
        for _ in 0..<300 { try served.say(CourtCommand.refresh) }
        served.closeInput()
        try await Task.sleep(for: .milliseconds(500))
        served.startReading()

        try await served.exited(with: 0, within: 60)
        let events = try served.events()
        let atWork = try #require(
            events.firstIndex { event in
                if case .personaChanged(let state) = event { return state.persona == .acharya && state.status != .idle }
                return false
            })
        #expect(
            events[atWork...].contains { event in
                if case .personaChanged(let state) = event { return state.persona == .acharya && state.status == .idle }
                return false
            })
    }

    @Test(arguments: [SIGTERM, SIGINT, SIGHUP])
    func beingToldToStopEndsEverySessionItStarted(by signal: Int32) async throws {
        let served = try await greeted()
        defer { served.stop() }
        let acharya = try await orderAtWork(served)

        let before = served.lines.count
        kill(served.process.processIdentifier, signal)
        try await served.exited(with: 0)
        try await TestSupport.eventually(within: 10) { !isAlive(acharya) }
        try await sawTheSessionEnd(served, after: before)
    }
}

/// The process ids of the stand-in sessions that were told to hold on at work.
private func heldSessions(in folder: URL) throws -> [pid_t] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path)
        .filter { $0.hasPrefix("held-") }.compactMap { pid_t($0.dropFirst(5)) }
}

private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

/// The file that standard output of the process `pid` writes to.
private func whereOutputGoes(of pid: pid_t) throws -> String {
    #if os(Linux)
        return try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/fd/1")
    #else
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-a", "-p", "\(pid)", "-d", "1", "-Fn"]
        let output = Pipe()
        lsof.standardOutput = output
        try lsof.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        lsof.waitUntilExit()
        let name = said.split(separator: "\n").first { $0.hasPrefix("n") }
        return try #require(name.map { String($0.dropFirst()) }, "lsof said: \(said)")
    #endif
}

private func realPath(_ url: URL) throws -> String {
    let path = try #require(realpath(url.path, nil))
    defer { free(path) }
    return String(cString: path)
}

/// One `mantri-court serve --stdio`, its lines out collected as they come.
private final class Served: @unchecked Sendable {
    static var program: URL { TestSupport.courtCommand }

    let process = Process()
    private let input = Spawning.pipe()
    private let output = Spawning.pipe()
    let errorsFile: URL
    private let lock = NSLock()
    private var pending = Data()
    private var received: [String] = []
    private var outputEnded = false
    /// Whether its lines out are read: a court nobody reads never ends them.
    private var reads: Bool
    #if os(Linux)
    /// Signalled when the thread reading its lines has stopped.
    private var readerStopped: DispatchSemaphore?
    #endif

    init(fixture: CourtFixture, claude: FakeClaude, reads: Bool = true) throws {
        self.reads = reads
        errorsFile = claude.folder.appendingPathComponent("errors-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: errorsFile.path, contents: nil)
        process.executableURL = Self.program
        process.arguments = ["serve", "--stdio"]
        process.environment = [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
            "HOME": claude.folder.path,
            "MANTRI_DATA_DIR": fixture.records.path,
            "MANTRI_CLAUDE_PATH": claude.folder.appendingPathComponent("claude").path,
            "MANTRI_CODEX_PATH": claude.folder.appendingPathComponent("no-codex").path,
            "MANTRI_CONTEXT_MODE": "off",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = try FileHandle(forWritingTo: errorsFile)
        // The test's own ends: no child started elsewhere in the test run
        // keeps them, and a write to a court that has gone throws instead of
        // ending the run with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(output.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
        if reads { readOutput() }
        try Spawning.run(process)
    }

    /// Reads its lines from now on: at once, or late for a court built not to read.
    func startReading() {
        lock.withLock { reads = true }
        readOutput()
    }

    private func readOutput() {
        #if os(Linux)
        // Linux's Foundation calls a readability handler once each time the
        // pipe is written to, and it reads one piece: what waits behind a
        // full pipe, for a client that reads late, was not all read, nor its
        // end seen. A thread of the test's own reads it instead.
        let handle = output.fileHandleForReading
        let stopped = DispatchSemaphore(value: 0)
        lock.withLock { readerStopped = stopped }
        Thread { [weak self] in
            defer { stopped.signal() }
            var piece = [UInt8](repeating: 0, count: 65_536)
            while true {
                guard let self, self.lock.withLock({ self.reads }) else { return }
                var waiting = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&waiting, 1, 100)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                let count = ready < 0 ? -1 : Glibc.read(handle.fileDescriptor, &piece, piece.count)
                if count > 0 {
                    self.take(Data(piece[..<count]))
                    continue
                }
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                self.endOutput()
                return
            }
        }.start()
        #else
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                self?.endOutput()
                return
            }
            self?.take(data)
        }
        #endif
    }

    private func take(_ data: Data) {
        lock.withLock {
            pending.append(data)
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                received.append(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...end)
            }
        }
    }

    private func endOutput() {
        lock.withLock { outputEnded = true }
    }

    /// Every line the court has written so far.
    var lines: [String] { lock.withLock { received } }

    /// Every event so far: each line after the greeting, or from line `mark` on.
    func events(from mark: Int = 1) throws -> [CourtEvent] {
        try lines.dropFirst(max(mark, 1)).map { try JSONDecoder().decode(CourtEvent.self, from: Data($0.utf8)) }
    }

    func greeting() async throws -> CourtGreeting {
        try await TestSupport.eventually { !self.lines.isEmpty }
        return try JSONDecoder().decode(CourtGreeting.self, from: Data(lines[0].utf8))
    }

    /// Waits for the first event so far, or to come, that `match` finds
    /// something in: of them all, or of those from line `mark` on.
    func first<T>(
        from mark: Int = 1, within seconds: TimeInterval = TestSupport.timeout, _ match: (CourtEvent) -> T?
    ) async throws -> T {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let found = try events(from: mark).lazy.compactMap(match).first { return found }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    func say(_ value: some Encodable) throws {
        try say(line: String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    }

    /// Writes one line of `count` bytes, a megabyte at a time, and then
    /// `lines`, on a thread of its own: a court that stops reading cannot
    /// hold the test, which waits on what the court says instead.
    func say(bytes count: Int, then lines: [String] = []) {
        let handle = input.fileHandleForWriting
        Thread.detachNewThread {
            let block = Data(repeating: UInt8(ascii: "a"), count: 1 << 20)
            var left = count
            do {
                while left > 0 {
                    try handle.write(contentsOf: block.prefix(left))
                    left -= min(left, block.count)
                }
                try handle.write(contentsOf: Data(("\n" + lines.map { $0 + "\n" }.joined()).utf8))
            } catch {
                // The court has gone; what the test waits for says so.
            }
        }
    }

    func say(line: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    func closeInput() {
        try? input.fileHandleForWriting.close()
    }

    /// Stops reading its lines and lets go of them, as a client that has gone.
    func closeOutput() {
        lock.withLock { reads = false }
        output.fileHandleForReading.readabilityHandler = nil
        #if os(Linux)
        // The reading thread is let stop first, so it never reads a file closed under it.
        _ = lock.withLock { readerStopped }?.wait(timeout: .now() + 5)
        #endif
        try? output.fileHandleForReading.close()
    }

    /// Waits for the court to exit and for every line it wrote to be read.
    func exited(with status: Int32, within seconds: TimeInterval = TestSupport.timeout) async throws {
        try await TestSupport.eventually(within: seconds) {
            !self.process.isRunning && self.lock.withLock { !self.reads || self.outputEnded }
        }
        #expect(process.terminationStatus == status, "\(String(describing: try? errors()))")
    }

    func errors() throws -> String {
        try String(contentsOf: errorsFile, encoding: .utf8)
    }

    /// Leaves the court not running, whatever the test found: told to stop,
    /// and killed if it has not within 10 seconds. A stand-in session it
    /// failed to end ends itself within a minute.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }
}
#endif

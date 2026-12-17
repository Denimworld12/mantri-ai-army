import CourtContract
import Foundation
import Testing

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
        #expect(try served.errors().contains("A line is not a court command and was skipped: not a command"))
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

    @Test func beingToldToStopEndsEverySessionItStarted() async throws {
        let served = try await greeted()
        defer { served.stop() }
        let acharya = try await orderAtWork(served)

        let before = served.lines.count
        served.process.terminate()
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

/// One `mantri-court serve --stdio`, its lines out collected as they come.
private final class Served: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errorsFile: URL
    private let lock = NSLock()
    private var pending = Data()
    private var received: [String] = []
    private var outputEnded = false

    init(fixture: CourtFixture, claude: FakeClaude) throws {
        errorsFile = claude.folder.appendingPathComponent("errors-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: errorsFile.path, contents: nil)
        process.executableURL = Bundle(for: FakeBackend.self).bundleURL.deletingLastPathComponent().appendingPathComponent("mantri-court")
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
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                self?.endOutput()
                return
            }
            self?.take(data)
        }
        try process.run()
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

    func say(line: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    func closeInput() {
        try? input.fileHandleForWriting.close()
    }

    /// Waits for the court to exit and for every line it wrote to be read.
    func exited(with status: Int32) async throws {
        try await TestSupport.eventually { !self.process.isRunning && self.lock.withLock { self.outputEnded } }
        #expect(process.terminationStatus == status, "\(String(describing: try? errors()))")
    }

    func errors() throws -> String {
        try String(contentsOf: errorsFile, encoding: .utf8)
    }

    /// Leaves the court not running, whatever the test found. A stand-in
    /// session it failed to end ends itself within a minute.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }
}

import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// One session a `FakeBackend` was asked to run: what it was started with,
/// what was sent to it afterwards, and a way to play events into it.
final class FakeSession: @unchecked Sendable {
    let request: SessionRequest
    private let lock = NSLock()
    private let continuation: AsyncStream<SessionEvent>.Continuation
    private var _sent: [String] = []
    private var _answers: [String: (text: String, isError: Bool)] = [:]
    private var _stopCount = 0
    private var _ended = false
    private var _takesMessages = true

    init(request: SessionRequest, continuation: AsyncStream<SessionEvent>.Continuation) {
        self.request = request
        self.continuation = continuation
    }

    var persona: PersonaID { request.persona.info.id }
    /// Messages sent to the session after it started.
    var sent: [String] { lock.withLock { _sent } }
    var stopCount: Int { lock.withLock { _stopCount } }
    var hasEnded: Bool { lock.withLock { _ended } }

    /// Set to `false` to behave like a session that has already finished its work.
    var takesMessages: Bool {
        get { lock.withLock { _takesMessages } }
        set { lock.withLock { _takesMessages = newValue } }
    }

    /// What the core answered to the tool call with this id.
    func answer(to callID: String) -> (text: String, isError: Bool)? {
        lock.withLock { _answers[callID] }
    }

    /// Plays events into the session. `.ended` closes it.
    func push(_ events: [SessionEvent]) {
        for event in events {
            guard !hasEnded else { return }
            if case .ended = event { lock.withLock { _ended = true } }
            continuation.yield(event)
            if case .ended = event { continuation.finish() }
        }
    }

    fileprivate func receive(_ message: String) -> Bool {
        lock.withLock {
            guard _takesMessages, !_ended else { return false }
            _sent.append(message)
            return true
        }
    }

    fileprivate func noteAnswer(_ callID: String, _ text: String, _ isError: Bool) {
        lock.withLock { _answers[callID] = (text, isError) }
    }

    fileprivate func noteStop() {
        lock.withLock { _stopCount += 1 }
    }
}

/// A model backend that plays back scripted events instead of starting `claude`.
///
/// Each persona has its own queue of scripts: a session started as that
/// persona plays the next one. A script that does not finish with `.ended`
/// leaves its session open until it is stopped or more is pushed into it.
final class FakeBackend: SessionBackend, @unchecked Sendable {
    let id: BackendID
    let displayName: String
    let abilities: BackendAbilities

    /// A stand-in for Claude Code unless told otherwise.
    init(id: BackendID = .claude, displayName: String? = nil, abilities: BackendAbilities = ClaudeCLIBackend.claudeAbilities) {
        self.id = id
        self.displayName = displayName ?? (id == .claude ? "Claude Code" : "Fake \(id.rawValue)")
        self.abilities = abilities
    }

    private let lock = NSLock()
    private var _readiness: BackendReadiness = .ready(version: "test", path: "/fake/claude")
    private var _accountReadiness: [String: BackendReadiness] = [:]
    private var _rooms: [String: AccountRoom] = [:]
    private var _sessions: [FakeSession] = []
    private var _scripts: [PersonaID: [[SessionEvent]]] = [:]
    private var _stopDelay: TimeInterval? = 0
    private var _refuses: Set<PersonaID> = []
    private var _onRun: (@Sendable (SessionRequest) -> Void)?
    private var _ordinaryFolder: URL?
    private var _defaultModel: String?
    private var _copilotToolNames = false

    /// Names the court's tools as Copilot does (`court-ask`) instead of as Claude does.
    var copilotToolNames: Bool {
        get { lock.withLock { _copilotToolNames } }
        set { lock.withLock { _copilotToolNames = newValue } }
    }

    var readiness: BackendReadiness {
        get { lock.withLock { _readiness } }
        set { lock.withLock { _readiness = newValue } }
    }

    /// Every session started so far, in order.
    var sessions: [FakeSession] { lock.withLock { _sessions } }

    func sessions(of persona: PersonaID) -> [FakeSession] {
        sessions.filter { $0.persona == persona }
    }

    /// How long a stopped session takes to end. `nil` means it never ends.
    var stopDelay: TimeInterval? {
        get { lock.withLock { _stopDelay } }
        set { lock.withLock { _stopDelay = newValue } }
    }

    /// Personas whose sessions cannot be started at all.
    var refuses: Set<PersonaID> {
        get { lock.withLock { _refuses } }
        set { lock.withLock { _refuses = newValue } }
    }

    /// The folder the ordinary account signs in from. `nil` for none.
    var ordinaryFolder: URL? {
        get { lock.withLock { _ordinaryFolder } }
        set { lock.withLock { _ordinaryFolder = newValue } }
    }

    func ordinarySignInFolder() -> URL? { ordinaryFolder }

    /// The model its sessions run on unless the King chooses one; `nil` takes no choice.
    var defaultModel: String? {
        get { lock.withLock { _defaultModel } }
        set { lock.withLock { _defaultModel = newValue } }
    }

    func signInCommand(folder: String?) -> String {
        (folder.map { "CONFIG='\($0)' " } ?? "") + "\(id.rawValue) login"
    }

    /// Called with each request, before its session starts.
    var onRun: (@Sendable (SessionRequest) -> Void)? {
        get { lock.withLock { _onRun } }
        set { lock.withLock { _onRun = newValue } }
    }

    /// Queues the events for the next session started as `persona`.
    func script(_ persona: PersonaID, _ events: [SessionEvent]) {
        lock.withLock { _scripts[persona, default: []].append(events) }
    }

    /// The readiness of one account; others are as `readiness` says.
    func setReadiness(_ readiness: BackendReadiness?, of accountID: String) {
        lock.withLock { _accountReadiness[accountID] = readiness }
    }

    /// The room `measureRoom` reports for one account.
    func setRoom(_ room: AccountRoom?, of accountID: String) {
        lock.withLock { _rooms[accountID] = room }
    }

    func checkReadiness(account: BackendAccount) async -> BackendReadiness {
        lock.withLock { _accountReadiness[account.id] ?? _readiness }
    }

    func measureRoom(account: BackendAccount) async -> AccountRoom? {
        lock.withLock { _rooms[account.id] }
    }

    func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        ClaudeCLIBackend.offeredToolNames(for: persona)
    }

    func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        copilotToolNames
            ? Set(persona.courtTools.map(CopilotACPBackend.courtToolName)) : Set(persona.courtTools.map(\.sessionName))
    }

    struct Refused: Error, CustomStringConvertible {
        var description: String { "the fake backend refuses this persona" }
    }

    func run(_ request: SessionRequest) throws -> SessionRun {
        let persona = request.persona.info.id
        if refuses.contains(persona) { throw Refused() }
        onRun?(request)
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        let session = FakeSession(request: request, continuation: continuation)
        let events = lock.withLock { () -> [SessionEvent] in
            _sessions.append(session)
            guard var queue = _scripts[persona], !queue.isEmpty else { return [] }
            let next = queue.removeFirst()
            _scripts[persona] = queue
            return next
        }
        session.push(events)
        return SessionRun(
            events: stream,
            stop: { [weak self] in
                session.noteStop()
                guard let delay = self?.stopDelay else { return }
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    session.push([.ended(exitCode: 15, errorOutput: "")])
                }
            },
            send: { session.receive($0) },
            answer: { session.noteAnswer($0, $1, $2) })
    }
}

/// Remembers what DOOT was asked to post.
final class FakeNotifier: NotificationPosting, @unchecked Sendable {
    struct Posted: Equatable {
        var title: String
        var body: String
    }
    private let lock = NSLock()
    private var _posted: [Posted] = []
    private var _orderIDs: [String] = []
    var posted: [Posted] { lock.withLock { _posted } }
    /// The order each notification is about, in the same order as `posted`.
    var orderIDs: [String] { lock.withLock { _orderIDs } }

    func post(title: String, body: String, identifier: String, orderID: String) async -> Bool {
        lock.withLock {
            _posted.append(Posted(title: title, body: body))
            _orderIDs.append(orderID)
        }
        return true
    }
}

struct TimedOut: Error {}

/// A value set from any thread and read in a test.
/// An awake clock that stands still until a test moves it.
final class StillClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    func read() -> TimeInterval { lock.withLock { seconds } }
    func advance(by delta: TimeInterval) { lock.withLock { seconds += delta } }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool?
    var value: Bool? { lock.withLock { _value } }
    func set(_ value: Bool) { lock.withLock { _value = value } }
}

enum TestSupport {
    /// How long a test waits for an event or condition before it gives up
    /// with `TimedOut`. Each wait polls and returns as soon as what it waits
    /// for has happened, so this costs nothing when a test passes; it is
    /// generous because GitHub's shared runners, running the suites in
    /// parallel, can take many times longer than a local machine.
    static let timeout: TimeInterval = 120

    /// The built `mantri-court`, beside the tests. On the Mac the tests are
    /// a bundle in that folder; on Linux they are a program in it.
    static var courtCommand: URL {
        let tests = Bundle(for: FakeBackend.self).bundleURL
        let besideBundle = tests.deletingLastPathComponent().appendingPathComponent("mantri-court")
        return FileManager.default.isExecutableFile(atPath: besideBundle.path)
            ? besideBundle : tests.appendingPathComponent("mantri-court")
    }

    /// Markdown as a notification shows it. The Mac reads it as plain
    /// words; Linux's Foundation has no markdown reader, so there it stays
    /// as written (see `PlainText.reading`).
    static func readAsPlain(_ markdown: String) -> String {
        #if os(macOS)
        markdown.replacingOccurrences(of: "**", with: "")
        #else
        markdown
        #endif
    }

    /// Writes a program for a test to run, such as a stand-in `claude`,
    /// so that it can be started at once.
    ///
    /// Linux refuses to start a program while any process has it open for
    /// writing ("Text file busy"), and a child another test starts at that
    /// moment holds a copy of every descriptor this process has open until
    /// it closes them on its way to running. So this process never opens
    /// the program itself for writing: it writes a draft, a child of its
    /// own (`cp`) makes the copy, and the copy is renamed into place.
    static func writeProgram(_ text: String, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let draft = folder.appendingPathComponent(".draft-\(UUID().uuidString)")
        let copy = folder.appendingPathComponent(".copy-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: draft)
            try? FileManager.default.removeItem(at: copy)
        }
        try text.write(to: draft, atomically: false, encoding: .utf8)
        let cp = Process()
        cp.executableURL = URL(fileURLWithPath: "/bin/cp")
        cp.arguments = [draft.path, copy.path]
        try Spawning.run(cp)
        cp.waitUntilExit()
        guard cp.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        guard rename(copy.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// A new empty folder, removed when the test ends. See `Scratch`.
    static func temporaryFolder() throws -> URL {
        try Scratch.folder()
    }

    static func court() throws -> CourtDefinition {
        try CourtDefinition.load(from: CourtDefinition.bundledDirectory())
    }

    static func fixture(_ name: String) throws -> [Data] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "jsonl"))
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n").map { Data($0.utf8) }
    }

    /// A core over a fake backend, with its records and its tasks' folders in `folder`.
    static func core(
        in folder: URL, backend: any SessionBackend, notifier: FakeNotifier? = nil, stallAfter: TimeInterval = 60,
        shutdownTimeout: TimeInterval = 120, gitShutdownTimeout: TimeInterval = 120, takesUpWork: Bool = true, git: Git = Git(),
        turnRetryDelays: [TimeInterval] = [], taskLimits: CourtCore.TaskLimits = .standard,
        newFoldersAskBeforeMerging: Bool = false, crashLoop: CourtCore.CrashLoop = .standard,
        stuckWait: TimeInterval = CourtCore.standardStuckWait, roomGauge: RoomGauge? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        windowsPrograms: WindowsPrograms.Finding = .notOnWSL,
        awake: @escaping @Sendable () -> TimeInterval = CourtCore.awakeTime
    ) throws -> CourtCore {
        try CourtCore(
            court: court(), store: CourtStore(url: folder.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: notifier, stallAfter: stallAfter,
            worktreesFolder: folder.appendingPathComponent("worktrees"), takesUpWork: takesUpWork, taskLimits: taskLimits,
            newFoldersAskBeforeMerging: newFoldersAskBeforeMerging, roomGauge: roomGauge, git: git,
            windowsPrograms: windowsPrograms,
            shutdownTimeout: shutdownTimeout, gitShutdownTimeout: gitShutdownTimeout, turnRetryDelays: turnRetryDelays,
            crashLoop: crashLoop, stuckWait: stuckWait, now: now, awake: awake)
    }

    /// A core over several backends, with its records and its tasks' folders in `folder`.
    static func core(
        in folder: URL, registry: BackendRegistry, backendOverride: BackendID? = nil, hostRules: HostRules = .current,
        shutdownTimeout: TimeInterval = 120,
        turnRetryDelays: [TimeInterval] = [], crashLoop: CourtCore.CrashLoop = .standard,
        stuckWait: TimeInterval = CourtCore.standardStuckWait, notifier: FakeNotifier? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> CourtCore {
        try CourtCore(
            court: court(), store: CourtStore(url: folder.appendingPathComponent("court.sqlite")), registry: registry,
            backendOverride: backendOverride, hostRules: hostRules, notifier: notifier, stallAfter: 60,
            worktreesFolder: folder.appendingPathComponent("worktrees"),
            shutdownTimeout: shutdownTimeout, turnRetryDelays: turnRetryDelays, crashLoop: crashLoop, stuckWait: stuckWait, now: now)
    }

    /// Waits until `condition` holds.
    ///
    /// It is asked once more when the time is up, so a test that was not run again until after the
    /// deadline, as on a runner whose threads are all busy with other suites, is judged by what is
    /// true then and not by when it happened to wake.
    static func eventually(within seconds: TimeInterval = TestSupport.timeout, _ condition: @Sendable () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        if try await condition() { return }
        throw TimedOut()
    }
}

/// Collects a core's events so a test can wait for one and look back at the rest.
actor EventLog {
    private(set) var events: [CourtEvent] = []
    private var task: Task<Void, Never>?

    init(_ core: CourtCore) async {
        let stream = await core.events()
        task = Task { [weak self] in
            for await event in stream { await self?.append(event) }
        }
    }

    private func append(_ event: CourtEvent) { events.append(event) }

    /// Waits until an event matches, and returns what `match` made of it.
    /// With `seen`, only events after the first `seen` count.
    func first<T: Sendable>(
        after seen: Int = 0, within seconds: TimeInterval = TestSupport.timeout, _ match: @Sendable (CourtEvent) -> T?
    ) async throws -> T {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            for event in events.dropFirst(seen) {
                if let found = match(event) { return found }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    /// Waits until every event the core has sent so far has come, and
    /// returns how many there are, counting the snapshot this asks for.
    ///
    /// The core handles one command at a time and its events come in the
    /// order it sends them, so the snapshot arrives after everything that
    /// the commands already sent made the core say at once.
    func settled(_ core: CourtCore) async throws -> Int {
        let seen = events.count
        await core.send(.refresh)
        let deadline = Date().addingTimeInterval(TestSupport.timeout)
        while Date() < deadline {
            if let index = events.indices.dropFirst(seen).first(where: {
                if case .snapshot = events[$0] { return true } else { return false }
            }) {
                return index + 1
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    func order(_ status: OrderStatus, within seconds: TimeInterval = TestSupport.timeout) async throws -> Order {
        try await first(within: seconds) { event in
            if case .orderChanged(let order) = event, order.status == status { return order }
            return nil
        }
    }

    var activity: [Activity] {
        events.compactMap {
            if case .activity(let activity) = $0 { return activity }
            return nil
        }
    }

    var notices: [String] {
        events.compactMap {
            switch $0 {
            case .notice(let text), .settingRefused(let text), .orderRefused(_, let text): return text
            default: return nil
            }
        }
    }

    /// Refusals of a setting command alone, which the window says beside that setting.
    var settingRefusals: [String] {
        events.compactMap {
            if case .settingRefused(let text) = $0 { return text }
            return nil
        }
    }

    var folderRefusals: [String] {
        events.compactMap {
            if case .folderRefused(let text) = $0 { return text }
            return nil
        }
    }

    /// Waits for a task to reach `status` and returns it as it was then.
    func delegation(
        _ status: DelegationStatus, persona: PersonaID? = nil, after seen: Int = 0, within seconds: TimeInterval = TestSupport.timeout
    ) async throws -> Delegation {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            for event in events.dropFirst(seen) {
                if case .delegationChanged(let delegation) = event, delegation.status == status,
                    persona == nil || delegation.persona == persona
                {
                    return delegation
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    /// Every task that has been seen to start, in order.
    var tasksGivenOut: [Delegation] {
        var seen: [String] = []
        var tasks: [Delegation] = []
        for case .delegationChanged(let delegation) in events where !seen.contains(delegation.id) {
            seen.append(delegation.id)
            tasks.append(delegation)
        }
        return tasks
    }

    /// Asks for one order's whole record, activity included, and waits for it.
    func record(of orderID: String, from core: CourtCore) async throws -> OrderRecord {
        let seen = events.count
        await core.send(.loadOrder(orderID: orderID))
        let deadline = Date().addingTimeInterval(TestSupport.timeout)
        while Date() < deadline {
            for event in events.dropFirst(seen) {
                if case .orderLoaded(let record) = event, record.id == orderID { return record }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    func snapshot(from core: CourtCore) async throws -> CourtSnapshot {
        let seen = events.count
        await core.send(.refresh)
        let deadline = Date().addingTimeInterval(TestSupport.timeout)
        while Date() < deadline {
            for event in events.dropFirst(seen) {
                if case .snapshot(let snapshot) = event { return snapshot }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }
}

/// A backend that runs a real program in place of `claude`, for checking
/// what happens to an actual process when the court stops or shuts down.
final class ProcessBackend: SessionBackend, @unchecked Sendable {
    private let script: String
    private let lock = NSLock()
    private var _pid: Int32?
    private var _abandoned = false
    private var _hasSpoken = false
    var pid: Int32? { lock.withLock { _pid } }
    /// The script has written its first line, so whatever it does before that, such as setting a trap, is done.
    var hasSpoken: Bool { lock.withLock { _hasSpoken } }
    private var abandoned: Bool { lock.withLock { _abandoned } }

    /// Stands in for the app being killed: the process runs on, and nothing
    /// it does reaches the court any more.
    func abandon() {
        lock.withLock { _abandoned = true }
    }

    /// `script` is run by /bin/sh. Its first line of output marks the session as started.
    init(script: String) {
        self.script = script
    }

    let id = BackendID.claude
    let displayName = "Claude Code"
    let abilities = ClaudeCLIBackend.claudeAbilities

    func checkReadiness(account: BackendAccount) async -> BackendReadiness { .ready(version: "test", path: "/bin/sh") }

    func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        ClaudeCLIBackend.offeredToolNames(for: persona)
    }

    func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(persona.courtTools.map(\.sessionName))
    }

    func run(_ request: SessionRequest) throws -> SessionRun {
        let process = try LineProcess(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: [:],
            workingDirectory: request.folder, input: nil)
        lock.withLock { _pid = process.processIdentifier }
        let (events, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        continuation.yield(.launched(processID: process.processIdentifier, startTime: process.startTime))
        Task {
            for await item in process.output {
                if case .line = item { lock.withLock { _hasSpoken = true } }
                guard !abandoned else { continue }
                switch item {
                case .line: continuation.yield(.started(sessionID: "process", tools: [], sandboxed: true))
                case .exit(let code, let errorOutput): continuation.yield(.ended(exitCode: code, errorOutput: errorOutput))
                }
            }
            continuation.finish()
        }
        return SessionRun(
            events: events, stop: { [weak self] in if self?.abandoned != true { process.stop() } }, send: { _ in false },
            answer: { _, _, _ in })
    }
}

/// A `git` that can be held up: while the gate is shut, every git command
/// the court runs waits at its start, as a command on a slow disk would.
/// Opening the gate lets the commands that are waiting, and later ones, run.
///
/// It is the real git behind a small script found first on the search path.
final class GitGate: Sendable {
    /// Give this to the core under test.
    let git: Git
    private let gate: URL
    private let waiting: URL

    init() throws {
        let folder = try TestSupport.temporaryFolder()
        gate = folder.appendingPathComponent("shut")
        waiting = folder.appendingPathComponent("waiting")
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let real = try #require(
            path.split(separator: ":").map { "\($0)/git" }.first { FileManager.default.isExecutableFile(atPath: $0) })
        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("git")
        // Counted in turns of the loop, so a slow machine waits longer, never less.
        let turns = Int(Self.longestHold / 0.02)
        try TestSupport.writeProgram("""
            #!/bin/sh
            turns=0
            while [ -e '\(gate.path)' ]; do
                held=$(cat '\(gate.path)' 2>/dev/null)
                case " $* " in *"$held"*) ;; *) break ;; esac
                : > '\(waiting.path)'
                if [ "$turns" -ge \(turns) ]; then rm -f '\(gate.path)'; break; fi
                turns=$((turns + 1))
                sleep 0.02
            done
            exec '\(real)' "$@"

            """, to: script)
        git = Git(searchPath: "\(bin.path):\(path)")
    }

    /// A shut gate opens by itself once a command has waited at it at least this
    /// long. A test opens it well before; this is for a test that fails
    /// first, or a court that waits for git on its own actor and so can
    /// never be told to open it. Such a run then fails instead of hanging.
    ///
    /// It is counted from when a command reaches the gate, not from when the
    /// gate was shut: on a busy machine the command can take longer than
    /// this to arrive, and a gate that had opened before it came would hold
    /// nothing.
    static let longestHold: TimeInterval = 20

    /// With `words`, only a command whose arguments hold them waits.
    func shut(on words: String = "") {
        try? FileManager.default.removeItem(at: waiting)
        FileManager.default.createFile(atPath: gate.path, contents: Data(words.utf8))
    }

    func open() {
        try? FileManager.default.removeItem(at: gate)
    }

    /// A git command has reached the shut gate and is waiting there.
    var isHoldingACommand: Bool {
        FileManager.default.fileExists(atPath: gate.path) && FileManager.default.fileExists(atPath: waiting.path)
    }

    /// Waits until a git command is held at the gate.
    func holdsACommand() async throws {
        try await TestSupport.eventually { self.isHoldingACommand }
    }
}

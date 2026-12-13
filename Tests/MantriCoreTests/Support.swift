import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A model backend that plays back scripted events instead of starting `claude`.
final class FakeBackend: SessionBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _readiness: ClaudeReadiness = .ready(version: "test", path: "/fake/claude")
    private var _requests: [SessionRequest] = []
    private var _scripts: [[SessionEvent]] = []
    private var _stopCount = 0
    private var _stopDelay: TimeInterval? = 0
    private var open: [AsyncStream<SessionEvent>.Continuation] = []

    var readiness: ClaudeReadiness {
        get { lock.withLock { _readiness } }
        set { lock.withLock { _readiness = newValue } }
    }
    var requests: [SessionRequest] { lock.withLock { _requests } }
    var stopCount: Int { lock.withLock { _stopCount } }

    /// How long a stopped run takes to end. `nil` means it never ends.
    var stopDelay: TimeInterval? {
        get { lock.withLock { _stopDelay } }
        set { lock.withLock { _stopDelay = newValue } }
    }

    /// Queues the events for the next run. A script that does not finish with
    /// `.ended` leaves its run open until it is stopped or `push` ends it.
    func script(_ events: [SessionEvent]) {
        lock.withLock { _scripts.append(events) }
    }

    /// Sends more events into the most recent run.
    func push(_ events: [SessionEvent]) {
        let continuation = lock.withLock { open.last }
        for event in events {
            continuation?.yield(event)
            if case .ended = event { continuation?.finish() }
        }
    }

    func checkReadiness() async -> ClaudeReadiness { readiness }

    func run(_ request: SessionRequest) throws -> SessionRun {
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        let events = lock.withLock {
            _requests.append(request)
            open.append(continuation)
            return _scripts.isEmpty ? [] : _scripts.removeFirst()
        }
        var ended = false
        for event in events {
            continuation.yield(event)
            if case .ended = event { ended = true }
        }
        if ended { continuation.finish() }
        return SessionRun(
            events: stream,
            stop: { [weak self] in
                let delay = self?.lock.withLock { () -> TimeInterval? in
                    self?._stopCount += 1
                    return self?._stopDelay
                }
                guard let delay else { return }
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    continuation.yield(.ended(exitCode: 15, errorOutput: ""))
                    continuation.finish()
                }
            })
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
    var posted: [Posted] { lock.withLock { _posted } }

    func post(title: String, body: String, identifier: String) async -> Bool {
        lock.withLock { _posted.append(Posted(title: title, body: body)) }
        return true
    }
}

struct TimedOut: Error {}

enum TestSupport {
    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mantri-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // The canonical path, as `pwd -P` and `Workspace` report it.
        let canonical = try #require(realpath(url.path, nil))
        defer { free(canonical) }
        return URL(fileURLWithPath: String(cString: canonical))
    }

    static func court() throws -> CourtDefinition {
        try CourtDefinition.load(from: CourtDefinition.bundledDirectory())
    }

    static func fixture(_ name: String) throws -> [Data] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "jsonl"))
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n").map { Data($0.utf8) }
    }

    /// A core over a fake backend, with its records in `folder`.
    static func core(
        in folder: URL, backend: any SessionBackend, notifier: FakeNotifier? = nil, stallAfter: TimeInterval = 60,
        shutdownTimeout: TimeInterval = 10
    ) throws -> CourtCore {
        try CourtCore(
            court: court(), store: CourtStore(url: folder.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: notifier, stallAfter: stallAfter, shutdownTimeout: shutdownTimeout)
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
    func first<T: Sendable>(within seconds: Double = 5, _ match: @Sendable (CourtEvent) -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            for event in events {
                if let found = match(event) { return found }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    func order(_ status: OrderStatus, within seconds: Double = 5) async throws -> Order {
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
            if case .notice(let text) = $0 { return text }
            return nil
        }
    }

    func snapshot(from core: CourtCore) async throws -> CourtSnapshot {
        let seen = events.count
        await core.send(.refresh)
        let deadline = Date().addingTimeInterval(5)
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
    var pid: Int32? { lock.withLock { _pid } }

    /// `script` is run by /bin/sh. Its first line of output marks the session as started.
    init(script: String) {
        self.script = script
    }

    func checkReadiness() async -> ClaudeReadiness { .ready(version: "test", path: "/bin/sh") }

    func run(_ request: SessionRequest) throws -> SessionRun {
        let process = try LineProcess(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: [:],
            workingDirectory: request.workspace, input: nil)
        lock.withLock { _pid = process.processIdentifier }
        let (events, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        Task {
            for await item in process.output {
                switch item {
                case .line: continuation.yield(.started(sessionID: "process", tools: ["Task"], sandboxed: true))
                case .exit(let code, let errorOutput): continuation.yield(.ended(exitCode: code, errorOutput: errorOutput))
                }
            }
            continuation.finish()
        }
        return SessionRun(events: events, stop: { process.stop() })
    }
}

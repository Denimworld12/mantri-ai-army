import Foundation
import Testing

@testable import MantriCore

/// The temporary folders the tests make, and their removal.
///
/// Every folder `TestSupport.temporaryFolder()` makes, with whatever the
/// test puts in it (records, working folders, git repositories, task
/// copies and their branches), is inside one folder for the whole run,
/// `mantri-test-run-<process id>` in the temporary folder. Each
/// test's folders are removed as it ends, whether it passed, failed or was
/// cancelled: that is the `.removesItsFolders` trait every suite carries.
/// The run's own folder is removed as the run exits, and one left by a run
/// that was killed, or holding what a test failed to remove, by the next run.
///
/// `Scripts/test-leaves-nothing.sh` runs the suites in a temporary folder
/// of their own and fails if anything is left in it.
enum Scratch {
    static let runPrefix = "mantri-test-run-"

    /// The folders one test has made.
    final class Folders: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []

        func add(_ url: URL) {
            lock.withLock { urls.append(url) }
        }

        func removeAll() {
            for url in lock.withLock({ urls }) { Scratch.remove(url) }
        }
    }

    /// The folders of the test running in this task, if it removes its folders.
    @TaskLocal static var current: Folders?

    /// The run's folder, made on first use, in `MANTRI_TEST_TEMP` if that is set.
    static let run: URL = {
        let temporary = canonical(
            ProcessInfo.processInfo.environment["MANTRI_TEST_TEMP"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                ?? FileManager.default.temporaryDirectory)
        removeLeftoversOfEndedRuns(in: temporary)
        let run = temporary.appendingPathComponent("\(runPrefix)\(ownID)")
        // Left by an earlier run that had this process id and was killed.
        remove(run)
        try! FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        // Only when every test has removed its folders: what one left stays
        // to be seen, and is removed by the next run.
        atexit { FileSystem.removeEmptyFolder(Scratch.run.path) }
        return run
    }()

    /// A new empty folder, removed when the test that made it ends.
    static func folder() throws -> URL {
        let url = run.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let current {
            current.add(url)
        } else {
            Issue.record("A temporary folder was made by a test whose suite does not have the .removesItsFolders trait.")
        }
        return url
    }

    /// The canonical path, as `pwd -P` and `Workspace` report it.
    static func canonical(_ url: URL) -> URL {
        FileSystem.canonicalPath(url.path).map { URL(fileURLWithPath: $0) } ?? url
    }

    private static var ownID: Int32 { ProcessInfo.processInfo.processIdentifier }

    /// Whether no process has the id `pid` any more.
    private static func hasEnded(_ pid: Int32) -> Bool {
        #if os(Windows)
        return ProcessTree.startTime(of: pid) == nil
        #else
        return kill(pid, 0) == -1 && errno == ESRCH
        #endif
    }

    /// Removes the folders of runs whose process has ended.
    private static func removeLeftoversOfEndedRuns(in temporary: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        for name in names where name.hasPrefix(runPrefix) {
            guard let pid = Int32(name.dropFirst(runPrefix.count)), pid != ownID else { continue }
            if hasEnded(pid) { remove(temporary.appendingPathComponent(name)) }
        }
    }

    /// Removes a folder and everything in it, even what a test made unreadable.
    static func remove(_ url: URL) {
        let manager = FileManager.default
        guard (try? manager.removeItem(at: url)) == nil, manager.fileExists(atPath: url.path) else { return }
        func open(_ folder: URL) {
            var isFolder: ObjCBool = false
            guard manager.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
                (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            else { return }
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] {
                open(folder.appendingPathComponent(name))
            }
        }
        open(url)
        try? manager.removeItem(at: url)
    }
}

/// Removes the temporary folders each test makes when the test ends,
/// however it ends. Every suite that makes one carries it.
struct RemovesItsFolders: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await TestTurns.run {
            let folders = Scratch.Folders()
            defer { folders.removeAll() }
            try await Scratch.$current.withValue(folders) { try await function() }
        }
    }
}

/// How many tests run at once on Linux: at most twice as many as there are
/// processors, however the run was started, as `Scripts/test-leaves-nothing.sh`
/// asks of every run.
///
/// Plain `swift test` starts every test at once, and many tests hold pipes
/// to programs open while they run: on Linux about a thousand files at once.
/// Linux's Foundation cannot take that. Past the 1024 a Linux shell
/// usually allows, it stops the run (signal 5), and past about two thousand
/// its own `Process.run` reads beyond the end of its list of open files and
/// crashes (signal 11). On the Mac neither happens, and tests run as Swift
/// Testing starts them.
actor TestTurns {
    static let shared = TestTurns(limit: 2 * ProcessInfo.processInfo.activeProcessorCount)

    /// Set while a test holds a turn, so one that two traits wrap takes only one.
    @TaskLocal static var holdsOne = false

    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        free = max(1, limit)
    }

    /// Runs `body` once a turn is free on Linux, at once elsewhere.
    static func run(_ body: @Sendable () async throws -> Void) async throws {
        #if os(Linux)
        try await shared.run(body)
        #else
        try await body()
        #endif
    }

    /// Runs `body` once a turn is free, and gives the turn back however it ends.
    func run(_ body: @Sendable () async throws -> Void) async throws {
        guard !Self.holdsOne else { return try await body() }
        await take()
        do {
            try await Self.$holdsOne.withValue(true) { try await body() }
        } catch {
            give()
            throw error
        }
        give()
    }

    /// The turns no test holds.
    var freeTurns: Int { free }

    private func take() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func give() {
        if waiting.isEmpty {
            free += 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}

@Suite(.removesItsFolders) struct TestTurnsTests {
    @Test func noMoreRunAtOnceThanThereAreTurns() async throws {
        let turns = TestTurns(limit: 2)
        let count = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    try await TestTurns.$holdsOne.withValue(false) {
                        try await turns.run {
                            count.change(by: 1)
                            try await Task.sleep(for: .milliseconds(20))
                            count.change(by: -1)
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(count.most == 2)
    }

    @Test func aTestThatFailsGivesItsTurnBack() async throws {
        let turns = TestTurns(limit: 1)
        struct Failed: Error {}
        await #expect(throws: Failed.self) {
            try await TestTurns.$holdsOne.withValue(false) { try await turns.run { throw Failed() } }
        }
        #expect(await turns.freeTurns == 1)
    }

    /// How many are running now, and the most there have been.
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private(set) var most = 0

        func change(by step: Int) {
            lock.withLock {
                now += step
                most = max(most, now)
            }
        }
    }
}

extension Trait where Self == RemovesItsFolders {
    /// See `RemovesItsFolders`.
    static var removesItsFolders: Self { Self() }
}

import Foundation
import Testing

/// The temporary folders the window tests make, and their removal.
///
/// The same as `Scratch` in MantriCoreTests, which says how it works; test
/// targets cannot share code, so each has its copy. Every folder
/// `Scratch.folder()` makes is inside `mantri-window-test-run-<process id>` in the
/// temporary folder and is removed when its test ends; the run's folder
/// is removed as the run exits, or by the next run if it was killed. The
/// name differs from MantriCoreTests' because both run in one process.
enum Scratch {
    static let runPrefix = "mantri-window-test-run-"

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
        let run = temporary.appendingPathComponent("\(runPrefix)\(getpid())")
        // Left by an earlier run that had this process id and was killed.
        remove(run)
        try! FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        // Only when every test has removed its folders: what one left stays
        // to be seen, and is removed by the next run.
        atexit { rmdir(Scratch.run.path) }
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
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    /// Removes the folders of runs whose process has ended.
    private static func removeLeftoversOfEndedRuns(in temporary: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        for name in names where name.hasPrefix(runPrefix) {
            guard let pid = Int32(name.dropFirst(runPrefix.count)), pid != getpid() else { continue }
            if kill(pid, 0) == -1, errno == ESRCH { remove(temporary.appendingPathComponent(name)) }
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
            chmod(folder.path, 0o700)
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
        let folders = Scratch.Folders()
        defer { folders.removeAll() }
        try await Scratch.$current.withValue(folders) { try await function() }
    }
}

extension Trait where Self == RemovesItsFolders {
    /// See `RemovesItsFolders`.
    static var removesItsFolders: Self { Self() }
}

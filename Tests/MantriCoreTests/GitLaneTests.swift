import Foundation
import Testing

@testable import MantriCore

@Suite(.removesItsFolders) struct GitLaneTests {
    /// What the jobs saw, written from the lane's thread and read from the test's.
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var _running = 0
        private var _mostAtOnce = 0
        private var _finished: [Int] = []

        var mostAtOnce: Int { lock.withLock { _mostAtOnce } }
        var finished: [Int] { lock.withLock { _finished } }

        func begin() {
            lock.withLock {
                _running += 1
                _mostAtOnce = max(_mostAtOnce, _running)
            }
        }

        func end(_ job: Int) {
            lock.withLock {
                _running -= 1
                _finished.append(job)
            }
        }
    }

    @Test func jobsRunOneAtATimeAndEachCallerGetsItsOwnAnswer() async {
        let lane = GitLane()
        let record = Record()

        // All handed over without waiting for any of them.
        let jobs = (0..<8).map { job in
            Task {
                await lane.run {
                    record.begin()
                    Thread.sleep(forTimeInterval: 0.01)
                    record.end(job)
                    return job
                }
            }
        }
        var results: [Int] = []
        for job in jobs { results.append(await job.value) }

        #expect(results == Array(0..<8))
        #expect(record.mostAtOnce == 1)
        #expect(record.finished.count == 8)
    }

    @Test func aJobDoesNotRunOnTheCallersActor() async {
        let lane = GitLane()
        // While the job runs, the caller's actor is free to do other work:
        // the job waits for it to, which a job holding that actor never could.
        let callerWasFree = await Task { @MainActor in
            await lane.run {
                let ran = DispatchSemaphore(value: 0)
                Task { @MainActor in ran.signal() }
                return ran.wait(timeout: .now() + 10) == .success
            }
        }.value
        #expect(callerWasFree)
        #if os(macOS)
        // On the Mac the main actor is the main thread, so this says it too.
        // Linux's test runner does not keep the main actor on the main thread.
        let onMain = await MainActor.run { Thread.isMainThread }
        let jobOnMain = await Task { @MainActor in await lane.run { Thread.isMainThread } }.value
        #expect(onMain)
        #expect(!jobOnMain)
        #endif
    }
}

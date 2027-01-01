// POSIX processes, signals and pipes throughout: not built on Windows (see
// WindowsEngineTests for Windows' own).
#if !os(Windows)
import Foundation
import Testing

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#else
#error("Import this platform's C library for the process calls below.")
#endif

@testable import MantriCore

/// `ProcessTree` against a real process, on every platform.
struct ProcessTreeTests {
    /// A child that has finished, but that its parent has not yet reaped, is
    /// still listed by the system. It runs nothing, so it is neither alive
    /// nor among the processes: otherwise stopping a session would wait out
    /// the whole grace for it, and send signals to a process that is gone.
    @Test func aChildThatHasEndedButIsNotYetReapedIsNotAliveAndNotListed() throws {
        let arguments: [UnsafeMutablePointer<CChar>?] = ["/bin/sleep", "30"].map { $0.withCString { strdup($0) } } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, arguments, environ) == 0)
        defer {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }
        let started = try #require(ProcessTree.startTime(of: pid))
        #expect(ProcessTree.isAlive(pid, startedAt: started))
        #expect(ProcessTree.all().contains { $0.pid == pid })

        kill(pid, SIGKILL)
        // Waits for it to end, and leaves it unreaped.
        var info = siginfo_t()
        try #require(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0)
        // Still there for the system, which is what this test is about.
        #expect(kill(pid, 0) == 0)

        #expect(!ProcessTree.isAlive(pid, startedAt: started))
        #expect(!ProcessTree.all().contains { $0.pid == pid })
    }

    /// The present is told as start times are: a process already running
    /// started no later than it, and one started a moment after, later.
    @Test func nowIsToldAsAStartTimeIs() throws {
        func start() throws -> pid_t {
            let arguments: [UnsafeMutablePointer<CChar>?] = ["/bin/sleep", "30"].map { $0.withCString { strdup($0) } } + [nil]
            defer { arguments.forEach { free($0) } }
            var pid: pid_t = 0
            try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, arguments, environ) == 0)
            return pid
        }
        func end(_ pid: pid_t) {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }
        let before = try start()
        defer { end(before) }
        // Linux counts start times in ticks, usually hundredths of a second.
        Thread.sleep(forTimeInterval: 0.05)
        let now = ProcessTree.now()
        Thread.sleep(forTimeInterval: 0.05)
        let after = try start()
        defer { end(after) }
        let startedBefore = try #require(ProcessTree.startTime(of: before))
        let startedAfter = try #require(ProcessTree.startTime(of: after))
        #expect(startedBefore <= now)
        #expect(startedAfter > now)
    }
}
#endif

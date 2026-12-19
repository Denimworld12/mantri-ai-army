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
}

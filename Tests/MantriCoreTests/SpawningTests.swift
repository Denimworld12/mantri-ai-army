// POSIX processes, signals and pipes throughout: not built on Windows (see
// WindowsEngineTests for Windows' own).
#if !os(Windows)
import Foundation
import Testing

@testable import MantriCore

/// Programs started from several threads at once are each handed only
/// their own pipes, so a pipe ends when its own program does.
@Suite(.removesItsFolders) struct SpawningTests {
    /// While programs that stay a while are started on one thread, another
    /// makes pipes, starts a program that writes to one, reads it to its end
    /// and waits for the program. A pipe handed to one of the programs that
    /// stay would not end until that program did; nor would the program it
    /// was made for be seen to end, on Linux, if what Foundation watches it
    /// by were handed on. Only Linux's Foundation hands on what another
    /// thread opens, so only there can this fail.
    @Test(.enabled(if: SpawningTests.onLinux))
    func aPipeMadeWhileAnotherProgramStartsIsNeverHandedToIt() async throws {
        let staying = Staying()
        let starterDone = DispatchSemaphore(value: 0)
        let starter = Thread {
            defer { starterDone.signal() }
            for _ in 0..<300 where !Thread.current.isCancelled {
                let program = Process()
                program.executableURL = URL(fileURLWithPath: "/bin/sleep")
                program.arguments = ["20"]
                program.standardInput = FileHandle.nullDevice
                program.standardOutput = FileHandle.nullDevice
                program.standardError = FileHandle.nullDevice
                guard (try? Spawning.run(program)) != nil else { continue }
                staying.add(program)
            }
        }
        starter.start()
        defer {
            starter.cancel()
            staying.end(once: starterDone)
        }

        var held = 0
        // Pipes are made for as long as programs are being started.
        while !starter.isFinished, held == 0 {
            let pipe = Spawning.pipe()
            let program = Process()
            program.executableURL = URL(fileURLWithPath: "/bin/echo")
            program.arguments = ["here"]
            program.standardOutput = pipe
            try Spawning.run(program)
            let reader = pipe.fileHandleForReading
            let started = program
            // One still waiting after five seconds is not waited for further.
            let ended = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                let once = Once(done)
                Thread.detachNewThread {
                    _ = reader.readDataToEndOfFile()
                    started.waitUntilExit()
                    once.resume(true)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { once.resume(false) }
            }
            if !ended { held += 1 }
        }
        #expect(held == 0)
    }

    #if os(Linux)
    static let onLinux = true
    #else
    static let onLinux = false
    #endif

    /// The programs that stay, ended when the test is.
    final class Staying: @unchecked Sendable {
        private let lock = NSLock()
        private var programs: [Process] = []

        func add(_ program: Process) {
            lock.withLock { programs.append(program) }
        }

        /// Ends them all once the thread starting them has signalled
        /// `finished`, then waits a few seconds at most for them to be seen
        /// to end, so the test never keeps the run waiting.
        func end(once finished: DispatchSemaphore) {
            _ = finished.wait(timeout: .now() + 60)
            let all = lock.withLock { programs }
            for program in all where program.isRunning {
                kill(program.processIdentifier, SIGKILL)
            }
            let deadline = Date().addingTimeInterval(10)
            while all.contains(where: \.isRunning), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    /// Resumes a continuation the first time only.
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: Bool) {
            lock.withLock {
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
    }
}
#endif

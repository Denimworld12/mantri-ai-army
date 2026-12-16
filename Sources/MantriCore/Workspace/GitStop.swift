import Foundation

/// A way to call off git commands from another thread. Given to a `Git`, it
/// ends the command that is running and refuses every later one.
///
/// Only for work that can be begun again from wherever it was cut short:
/// making a repository and its first commit, and a task's copy of the
/// folder and its dependencies. Bringing a task's work in is never given one.
final class GitStop: @unchecked Sendable {
    /// Thrown by a command that was called off.
    struct Stopped: Error, CustomStringConvertible {
        /// When the command that was cut short had started; `nil` if it never did.
        var commandStart: Date?
        var description: String { "It was stopped." }
    }

    /// How long git has to end by itself, which it does at once and takes
    /// its lock files with it, before it is killed.
    static let grace: TimeInterval = 1

    private let lock = NSLock()
    private var requested = false
    private var running: (pid: pid_t, startTime: TimeInterval)?

    var isRequested: Bool { lock.withLock { requested } }

    func check() throws {
        if isRequested { throw Stopped() }
    }

    /// Returns at once; the running command ends within `grace` or soon after.
    func request() {
        let command = lock.withLock {
            requested = true
            return running
        }
        if let command { Self.end(command) }
    }

    func began(_ pid: pid_t) {
        guard let startTime = ProcessTree.startTime(of: pid) else { return }
        let alreadyRequested = lock.withLock {
            running = (pid, startTime)
            return requested
        }
        if alreadyRequested { Self.end((pid, startTime)) }
    }

    func ended() {
        lock.withLock { running = nil }
    }

    private static func end(_ command: (pid: pid_t, startTime: TimeInterval)) {
        // A thread of its own: it waits, and must not itself wait for a free one.
        Thread.detachNewThread {
            ProcessTree.terminate(command.pid, startedAt: command.startTime, grace: grace)
        }
    }
}

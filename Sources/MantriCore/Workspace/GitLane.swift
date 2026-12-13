import Foundation

/// Where the court's git work runs: off the court's own actor, one job at a time.
///
/// A git command can be slow (a large folder, a slow disk), and the court
/// must go on hearing its sessions, checking for stalls and taking commands
/// while one runs. So the court hands each job here and waits for the
/// answer without holding its actor.
///
/// Jobs run strictly in the order they were handed over, never two at
/// once. Every job works on the King's repository (making a task's
/// worktree, merging a task's branch), and git refuses to run two such
/// commands on one repository together.
///
/// The jobs block a thread while git runs, so they get a queue of their
/// own and not one of Swift concurrency's threads.
final class GitLane: Sendable {
    private let queue = DispatchQueue(label: "mantri.git-lane")

    /// Runs `job` after every job handed over before it, and returns what it made.
    func run<T: Sendable>(_ job: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: job()) }
        }
    }
}

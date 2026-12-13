import CourtContract
import Foundation

/// SARATHI's engine: knows what is running and notices when it goes quiet.
///
/// It is plain code on purpose. A timer never forgets to check on a task.
struct Supervisor: Sendable {
    struct RunningTask: Sendable, Equatable {
        var orderID: String
        var startedAt: Date
        /// When the model session last showed any sign of life.
        var lastEventAt: Date
        var flag: StallFlag?
    }

    /// How long a task may be silent before it is flagged.
    var stallAfter: TimeInterval
    private(set) var running: RunningTask?

    init(stallAfter: TimeInterval) {
        self.stallAfter = stallAfter
    }

    mutating func begin(orderID: String, at date: Date) {
        running = RunningTask(orderID: orderID, startedAt: date, lastEventAt: date, flag: nil)
    }

    mutating func end() {
        running = nil
    }

    /// Records a sign of life. Returns `true` if that cleared a stall flag.
    mutating func noteEvent(at date: Date) -> Bool {
        guard running != nil else { return false }
        running?.lastEventAt = date
        guard running?.flag != nil else { return false }
        running?.flag = nil
        return true
    }

    /// Returns a new flag if the running task has just gone quiet for too
    /// long. A task that is already flagged is not flagged again.
    mutating func check(at date: Date) -> StallFlag? {
        guard let task = running, task.flag == nil else { return nil }
        let quiet = date.timeIntervalSince(task.lastEventAt)
        guard quiet >= stallAfter else { return nil }
        let flag = StallFlag(orderID: task.orderID, quietSeconds: Int(quiet), flaggedAt: date)
        running?.flag = flag
        return flag
    }
}

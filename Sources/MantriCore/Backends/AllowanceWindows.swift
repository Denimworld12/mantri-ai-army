import CourtContract
import Foundation

/// An account's allowance comes in two windows: a short one, called the
/// session, and a week. A tool may report one at a time, so what is known
/// of each is kept until the tool says more of it or it starts over.
extension AllowanceWindow {
    /// Of two reports of the same window, the one that is more used, with
    /// `length` given to it when it did not say. Either may be `nil`.
    static func fuller(_ known: AllowanceWindow?, _ measured: AllowanceWindow, length: TimeInterval?) -> AllowanceWindow {
        var pick = known.map { $0.used >= measured.used ? $0 : measured } ?? measured
        if pick.length == nil { pick.length = length }
        return pick
    }

    /// Whether it still holds at `now`: it has not started over since it was reported.
    func holds(at now: Date) -> Bool {
        resetsAt.map { $0 > now } ?? true
    }

    /// Whether the window has changed enough to tell the King: by a
    /// hundredth or more, or to another time of starting over.
    static func moved(_ before: AllowanceWindow?, _ after: AllowanceWindow?) -> Bool {
        guard let before, let after else { return (before == nil) != (after == nil) }
        return abs(before.used - after.used) >= 0.01 || before.resetsAt != after.resetsAt
    }

    /// What is known of a window after a report: the new report of it, or,
    /// when the report did not carry it, the earlier one while that holds.
    static func after(_ measured: AllowanceWindow?, was known: AllowanceWindow?, at now: Date) -> AllowanceWindow? {
        measured ?? known.flatMap { $0.holds(at: now) ? $0 : nil }
    }
}

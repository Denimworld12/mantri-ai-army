import CourtContract
import Foundation

/// SARATHI's engine: knows every session that is running and notices when
/// one goes quiet.
///
/// It is plain code on purpose. A timer never forgets to check on a task.
struct Supervisor: Sendable {
    /// One session under watch: MANTRI's turn, or a court member's task.
    struct Watched: Sendable, Equatable {
        var orderID: String
        /// The task the session is working on. `nil` for MANTRI's own turn.
        var delegationID: String?
        var persona: PersonaID
        var startedAt: Date
        /// When the session last showed any sign of life.
        var lastEventAt: Date
        var flag: StallFlag?
    }

    /// The key MANTRI's turn is watched under. Tasks are watched under their task id.
    static let orchestratorKey = "mantri"

    /// How long a session may be silent before it is flagged.
    var stallAfter: TimeInterval
    private(set) var watched: [String: Watched] = [:]

    init(stallAfter: TimeInterval) {
        self.stallAfter = stallAfter
    }

    /// Every flagged session, oldest flag first.
    var flags: [StallFlag] {
        watched.values.compactMap(\.flag).sorted { ($0.flaggedAt, $0.delegationID ?? "") < ($1.flaggedAt, $1.delegationID ?? "") }
    }

    /// Every session under watch, oldest first.
    var sessions: [Watched] {
        watched.values.sorted { ($0.startedAt, $0.delegationID ?? "") < ($1.startedAt, $1.delegationID ?? "") }
    }

    mutating func begin(key: String, orderID: String, delegationID: String?, persona: PersonaID, at date: Date) {
        watched[key] = Watched(
            orderID: orderID, delegationID: delegationID, persona: persona, startedAt: date, lastEventAt: date, flag: nil)
    }

    /// Stops watching. Returns `true` if the session was flagged.
    @discardableResult
    mutating func end(key: String) -> Bool {
        watched.removeValue(forKey: key)?.flag != nil
    }

    /// Records a sign of life. Returns `true` if that cleared a stall flag.
    mutating func noteEvent(key: String, at date: Date) -> Bool {
        guard watched[key] != nil else { return false }
        watched[key]?.lastEventAt = date
        guard watched[key]?.flag != nil else { return false }
        watched[key]?.flag = nil
        return true
    }

    /// Returns a flag for each session that has just gone quiet for too
    /// long. A session that is already flagged is not flagged again.
    mutating func check(at date: Date) -> [StallFlag] {
        var raised: [StallFlag] = []
        for (key, session) in watched.sorted(by: { $0.key < $1.key }) where session.flag == nil {
            let quiet = date.timeIntervalSince(session.lastEventAt)
            guard quiet >= stallAfter else { continue }
            let flag = StallFlag(
                orderID: session.orderID, delegationID: session.delegationID, persona: session.persona,
                quietSeconds: Int(quiet), flaggedAt: date)
            watched[key]?.flag = flag
            raised.append(flag)
        }
        return raised
    }
}

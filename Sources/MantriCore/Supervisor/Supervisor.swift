import CourtContract
import Foundation

/// SARATHI's engine: knows every session that is running and notices when
/// one goes quiet.
///
/// It is plain code on purpose. A timer never forgets to check on a task.
///
/// Silence is measured in time the Mac was awake, not on the wall clock:
/// a session cannot say anything while the Mac sleeps, so the hours it
/// slept are not counted against it. Each reading of the clock is a
/// `Moment`: the date, for what is shown, and the awake time, for what is
/// measured.
///
/// A session that is waiting for a tool call to return, such as a build or
/// a test run, is silent by design until it does: the stream carries
/// nothing while a command runs. Such a session is held to `toolStallAfter`,
/// a longer limit, instead of `stallAfter`.
///
/// A session waiting for the King to answer a question it asked is silent
/// by design too, for as long as the King takes. It is never flagged while
/// it waits, and its silence is counted again from the answer.
///
/// A session that is waiting on the King, for a click on a GitHub action it
/// asked for, is not flagged at all: it is silent because the King has not
/// answered, and its card already asks the King.
struct Supervisor: Sendable {
    /// One reading of the clock.
    struct Moment: Sendable, Equatable {
        var date: Date
        /// Seconds the Mac has been awake, from any fixed starting point.
        /// It does not move while the Mac sleeps.
        var awake: TimeInterval
    }

    /// One session under watch: MANTRI's turn, or a court member's task.
    struct Watched: Sendable, Equatable {
        var orderID: String
        /// The task the session is working on. `nil` for MANTRI's own turn.
        var delegationID: String?
        var persona: PersonaID
        var startedAt: Date
        /// When, in awake time, the session last showed any sign of life.
        var lastEventAwake: TimeInterval
        /// Tool calls the session has started that have not returned, by call id.
        var toolsRunning: Set<String> = []
        /// What the session waits on the King for, such as a GitHub action, by id.
        var waitingOnKing: Set<String> = []
        var flag: StallFlag?
        /// The session waits for the King's answer, and is not flagged meanwhile.
        var waitsOnKing = false

        /// Whether the session is waiting for a tool call, such as a command, to return.
        var isRunningATool: Bool { !toolsRunning.isEmpty }
    }

    /// The key MANTRI's turn is watched under. Tasks are watched under their task id.
    static let orchestratorKey = "mantri"

    /// How long a session may be silent before it is flagged.
    var stallAfter: TimeInterval
    /// How long a session may be silent while a tool call it started has
    /// not returned. Never shorter than `stallAfter`.
    var toolStallAfter: TimeInterval
    private(set) var watched: [String: Watched] = [:]

    init(stallAfter: TimeInterval, toolStallAfter: TimeInterval? = nil) {
        self.stallAfter = stallAfter
        self.toolStallAfter = max(stallAfter, toolStallAfter ?? Self.toolStallAfter(for: stallAfter))
    }

    /// The tool-call limit used when none is given: half an hour, or
    /// fifteen times `stallAfter` when that is shorter, so a short test
    /// limit gives a short tool limit too.
    static func toolStallAfter(for stallAfter: TimeInterval) -> TimeInterval {
        min(1800, stallAfter * 15)
    }

    /// Every flagged session, oldest flag first.
    var flags: [StallFlag] {
        watched.values.compactMap(\.flag).sorted { ($0.flaggedAt, $0.delegationID ?? "") < ($1.flaggedAt, $1.delegationID ?? "") }
    }

    /// Every session under watch, oldest first.
    var sessions: [Watched] {
        watched.values.sorted { ($0.startedAt, $0.delegationID ?? "") < ($1.startedAt, $1.delegationID ?? "") }
    }

    mutating func begin(key: String, orderID: String, delegationID: String?, persona: PersonaID, at moment: Moment) {
        watched[key] = Watched(
            orderID: orderID, delegationID: delegationID, persona: persona, startedAt: moment.date,
            lastEventAwake: moment.awake, flag: nil)
    }

    /// Stops watching. Returns `true` if the session was flagged.
    @discardableResult
    mutating func end(key: String) -> Bool {
        watched.removeValue(forKey: key)?.flag != nil
    }

    /// Records a sign of life. Returns `true` if that cleared a stall flag.
    mutating func noteEvent(key: String, at moment: Moment) -> Bool {
        guard watched[key] != nil else { return false }
        watched[key]?.lastEventAwake = moment.awake
        guard watched[key]?.flag != nil else { return false }
        watched[key]?.flag = nil
        return true
    }

    /// The session has started a tool call that has yet to return.
    mutating func toolStarted(key: String, callID: String) {
        watched[key]?.toolsRunning.insert(callID)
    }

    /// A tool call the session started has returned.
    mutating func toolReturned(key: String, callID: String) {
        watched[key]?.toolsRunning.remove(callID)
    }

    /// The session waits for the King to answer it, or has its answer
    /// (`waits` false): from then its silence is counted afresh. Returns
    /// `true` if that cleared a stall flag.
    @discardableResult
    mutating func waitOnKing(key: String, _ waits: Bool, at moment: Moment) -> Bool {
        guard watched[key] != nil else { return false }
        watched[key]?.waitsOnKing = waits
        watched[key]?.lastEventAwake = moment.awake
        guard watched[key]?.flag != nil else { return false }
        watched[key]?.flag = nil
        return true
    }

    /// The session waits on the King for `id`. It is not flagged meanwhile.
    mutating func waitStarted(key: String, id: String) {
        watched[key]?.waitingOnKing.insert(id)
    }

    /// The King answered `id`. The session's silence is counted from now.
    mutating func waitEnded(key: String, id: String, at moment: Moment) {
        guard watched[key]?.waitingOnKing.remove(id) != nil else { return }
        watched[key]?.lastEventAwake = moment.awake
    }

    /// The session under `key`, if it is watched.
    func session(_ key: String) -> Watched? {
        watched[key]
    }

    /// Returns a flag for each session that has just gone quiet for too
    /// long. A session that is already flagged is not flagged again.
    mutating func check(at moment: Moment) -> [StallFlag] {
        var raised: [StallFlag] = []
        for (key, session) in watched.sorted(by: { $0.key < $1.key }) where session.flag == nil && !session.waitsOnKing && session.waitingOnKing.isEmpty {
            let quiet = moment.awake - session.lastEventAwake
            guard quiet >= (session.isRunningATool ? toolStallAfter : stallAfter) else { continue }
            let flag = StallFlag(
                orderID: session.orderID, delegationID: session.delegationID, persona: session.persona,
                quietSeconds: Int(quiet), flaggedAt: moment.date)
            watched[key]?.flag = flag
            raised.append(flag)
        }
        return raised
    }
}

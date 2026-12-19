import Foundation

// MARK: - A task the court stopped trying

/// A task the court has stopped trying by itself: its tool answered every
/// try with an error, or its member's session kept ending abruptly. It is
/// held, its work so far kept, until the King moves it to another tool
/// (`CourtCommand.moveTask`), has it wait and try again
/// (`CourtCommand.waitOnStuckTask`), or stops it (`CourtCommand.stopTask`).
/// See `CourtEvent.stuckTasksChanged`.
public struct StuckTask: Codable, Sendable, Hashable {
    /// Why the court stopped trying.
    public enum Why: String, Codable, Sendable {
        /// The tool answered every try with an error of its own.
        case refused
        /// The tool cut its reply off at its length limit, on the last try.
        case lengthLimit
        /// The member's session ended abruptly, without the tool's answer:
        /// on several of its sessions on the tool in a short span (see
        /// `crashes`), or on this task's last try.
        case crashing
    }

    public var orderID: String
    public var delegationID: String
    public var persona: PersonaID
    /// The tool the task was running on.
    public var backend: BackendID
    public var why: Why
    /// What the tool said last, or what the session wrote as it ended.
    public var lastError: String
    /// How many sessions the task had on this tool before it was held.
    public var tries: Int
    /// For a task held because its member keeps crashing: how many of the
    /// member's sessions on this tool, on any of its tasks, ended abruptly
    /// within `crashSpan` seconds. `nil` when it was held for another reason,
    /// or once its own tries were used up.
    public var crashes: Int?
    public var crashSpan: TimeInterval?
    /// Other tools that are signed in, have room, and may run the member, in
    /// the order the court would try them. Empty when there is none.
    public var movableTo: [BackendID]
    public var since: Date
    /// When the court tries again by itself, once the King has chosen to
    /// wait. `nil` while it waits for the King.
    public var triesAgainAt: Date?

    public init(
        orderID: String, delegationID: String, persona: PersonaID, backend: BackendID, why: Why, lastError: String,
        tries: Int, crashes: Int? = nil, crashSpan: TimeInterval? = nil, movableTo: [BackendID] = [], since: Date,
        triesAgainAt: Date? = nil
    ) {
        self.orderID = orderID
        self.delegationID = delegationID
        self.persona = persona
        self.backend = backend
        self.why = why
        self.lastError = lastError
        self.tries = tries
        self.crashes = crashes
        self.crashSpan = crashSpan
        self.movableTo = movableTo
        self.since = since
        self.triesAgainAt = triesAgainAt
    }
}

// MARK: - A task's processes

/// One process a task started, as the system sees it now.
public struct TaskProcess: Codable, Sendable, Hashable {
    public var pid: Int32
    /// The command it runs, as the system gives it.
    public var command: String
    /// Share of one processor core it uses, in percent: 100 is a whole core.
    public var cpuPercent: Double
    /// Memory it holds, in bytes.
    public var memoryBytes: Int64
    /// The task's own session: the tool the member runs in.
    public var isSession: Bool

    public init(pid: Int32, command: String, cpuPercent: Double, memoryBytes: Int64, isSession: Bool = false) {
        self.pid = pid
        self.command = command
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.isSession = isSession
    }
}

/// The processes one task has running, read at the King's asking
/// (`CourtCommand.readTaskProcesses`). For a task at work, its session and
/// every command it started; for a task that has stopped, whatever it
/// started that is still running, which the King may end
/// (`CourtCommand.endTaskProcesses`).
public struct TaskProcesses: Codable, Sendable, Hashable {
    public var delegationID: String
    /// Whether the task was at work, with a session, when they were read.
    public var isAtWork: Bool
    /// The session first, then the rest by process id.
    public var processes: [TaskProcess]
    public var readAt: Date
    /// Said when they could not all be read, or some could not be ended.
    public var problem: String?

    public init(delegationID: String, isAtWork: Bool, processes: [TaskProcess], readAt: Date, problem: String? = nil) {
        self.delegationID = delegationID
        self.isAtWork = isAtWork
        self.processes = processes
        self.readAt = readAt
        self.problem = problem
    }
}

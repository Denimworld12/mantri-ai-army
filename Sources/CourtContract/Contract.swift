import Foundation

/// The Court Contract: every shape that crosses the seam between a client
/// (the Mac window today, a phone or Windows shell later) and the core.
///
/// Everything here is plain `Codable` data so the same shapes can travel over
/// a wire unchanged. Bump `version` whenever a shape changes incompatibly.
public enum CourtContract {
    public static let version = 3
}

// MARK: - The court

/// The five members of the court.
public enum PersonaID: String, Codable, Sendable, CaseIterable, Hashable {
    case mantri, acharya, senapati, sarathi, doot
}

/// What stands behind a persona.
public enum PersonaKind: String, Codable, Sendable {
    /// The single model session the King talks to.
    case orchestrator
    /// A court member the orchestrator delegates to. Each piece of work it
    /// is given runs as a model session of its own.
    case agent
    /// App code with a face: no model session of its own.
    case service
}

public struct PersonaInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: PersonaID
    /// Display name, for example "MANTRI".
    public var name: String
    /// Court title, for example "Chief minister".
    public var title: String
    public var kind: PersonaKind

    public init(id: PersonaID, name: String, title: String, kind: PersonaKind) {
        self.id = id
        self.name = name
        self.title = title
        self.kind = kind
    }
}

public enum PersonaStatus: String, Codable, Sendable {
    /// Nothing to do.
    case idle
    /// Actively working on the current order.
    case working
    /// Waiting on someone else (MANTRI while the court works).
    case waiting
    /// Needs the King's attention (SARATHI when a session has gone quiet).
    case flagged
}

/// A persona's live state, as shown in the court panel.
public struct PersonaState: Codable, Sendable, Hashable, Identifiable {
    public var persona: PersonaID
    public var status: PersonaStatus
    /// One line saying what the persona is doing right now.
    public var detail: String
    public var since: Date

    public var id: PersonaID { persona }

    public init(persona: PersonaID, status: PersonaStatus, detail: String, since: Date) {
        self.persona = persona
        self.status = status
        self.detail = detail
        self.since = since
    }
}

// MARK: - Work

public enum OrderStatus: String, Codable, Sendable {
    /// The court is working on it. An order stays running across a quit:
    /// its work is taken up again when the app reopens.
    case running
    /// MANTRI reported back.
    case reported
    /// The King stopped it.
    case stopped
    /// It ended without a report.
    case failed
}

/// One order from the King, word for word.
public struct Order: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var text: String
    public var workspacePath: String
    public var status: OrderStatus
    public var createdAt: Date
    public var endedAt: Date?
    /// Why the order failed or was stopped, when it was.
    public var failure: String?

    public init(
        id: String, text: String, workspacePath: String, status: OrderStatus,
        createdAt: Date, endedAt: Date? = nil, failure: String? = nil
    ) {
        self.id = id
        self.text = text
        self.workspacePath = workspacePath
        self.status = status
        self.createdAt = createdAt
        self.endedAt = endedAt
        self.failure = failure
    }
}

public enum DelegationStatus: String, Codable, Sendable {
    case running, completed, failed, stopped
}

/// One piece of work MANTRI handed to a court member: a task. Each task
/// runs as a session of its own, so several can be at work at once.
public struct Delegation: Codable, Sendable, Hashable, Identifiable {
    /// The task id. MANTRI uses it to steer the task while it runs.
    public var id: String
    public var orderID: String
    public var persona: PersonaID
    /// MANTRI's short label for the work.
    public var summary: String
    /// The full brief MANTRI gave the persona.
    public var brief: String
    public var status: DelegationStatus
    /// What the persona handed back, in its own words.
    public var result: String?
    /// The folder the persona works in. For a persona that changes files
    /// this is the task's own copy of the working folder (a git worktree).
    public var folder: String?
    /// The git branch the task's own copy is on, when it has one.
    public var branch: String?
    /// What became of the task's files when it ended, in the app's words:
    /// brought into the working folder, kept on the branch, and so on.
    public var outcome: String?
    public var startedAt: Date
    public var endedAt: Date?

    public init(
        id: String, orderID: String, persona: PersonaID, summary: String, brief: String,
        status: DelegationStatus, result: String? = nil, folder: String? = nil, branch: String? = nil,
        outcome: String? = nil, startedAt: Date, endedAt: Date? = nil
    ) {
        self.id = id
        self.orderID = orderID
        self.persona = persona
        self.summary = summary
        self.brief = brief
        self.status = status
        self.result = result
        self.folder = folder
        self.branch = branch
        self.outcome = outcome
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

/// MANTRI's report to the King for one order.
public struct Report: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var orderID: String
    public var text: String
    public var createdAt: Date

    public init(id: String, orderID: String, text: String, createdAt: Date) {
        self.id = id
        self.orderID = orderID
        self.text = text
        self.createdAt = createdAt
    }
}

public enum ActivityKind: String, Codable, Sendable {
    /// The persona said something.
    case said
    /// The persona used a tool (read a file, ran a command, ...).
    case tool
    /// MANTRI handed work to the persona.
    case assigned
    /// The persona handed its work back.
    case finished
    /// MANTRI sent the persona a new instruction while it worked.
    case steered
    /// A tool use was refused or failed.
    case refused
    /// A note from the app itself (stall flagged, order stopped, ...).
    case note
}

/// One line of live activity, attributed to the persona it belongs to.
public struct Activity: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var orderID: String
    public var persona: PersonaID
    /// The task the line belongs to, when it belongs to one. Tells apart
    /// two tasks the same persona is working on at once.
    public var delegationID: String?
    public var kind: ActivityKind
    public var text: String
    public var at: Date

    public init(
        id: String, orderID: String, persona: PersonaID, delegationID: String? = nil, kind: ActivityKind,
        text: String, at: Date
    ) {
        self.id = id
        self.orderID = orderID
        self.persona = persona
        self.delegationID = delegationID
        self.kind = kind
        self.text = text
        self.at = at
    }
}

/// An order together with everything that happened under it.
///
/// In a snapshot `activity` is left empty: an order's activity can run to
/// thousands of lines, so a client asks for it with `loadOrder` when the
/// order is to be shown, and gets the whole record back in `orderLoaded`.
public struct OrderRecord: Codable, Sendable, Hashable, Identifiable {
    public var order: Order
    public var delegations: [Delegation]
    public var activity: [Activity]
    public var report: Report?

    public var id: String { order.id }

    public init(order: Order, delegations: [Delegation] = [], activity: [Activity] = [], report: Report? = nil) {
        self.order = order
        self.delegations = delegations
        self.activity = activity
        self.report = report
    }
}

// MARK: - Claude Code readiness

/// Result of the first-run check on the user's own Claude Code install.
public enum ClaudeReadiness: Codable, Sendable, Hashable {
    case unknown
    case checking
    /// Installed and signed in.
    case ready(version: String, path: String)
    /// No `claude` program was found.
    case notInstalled
    /// Found, but nobody is signed in.
    case notSignedIn(version: String, path: String)
    /// Found, but it could not be asked (it crashed, timed out, ...).
    case unusable(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

// MARK: - Snapshot

/// Everything a client needs to draw the court from nothing.
public struct CourtSnapshot: Codable, Sendable, Hashable {
    public var contractVersion: Int
    public var court: [PersonaInfo]
    public var personas: [PersonaState]
    public var claude: ClaudeReadiness
    /// The King's chosen working folder, if any.
    public var workspacePath: String?
    /// Oldest first.
    public var orders: [OrderRecord]
    /// The orders the court is working on now, oldest first.
    public var runningOrderIDs: [String]
    /// Every session SARATHI has flagged as gone quiet, oldest flag first.
    public var stalls: [StallFlag]
    /// Task folders kept aside because their work was not brought in, oldest first.
    public var keptWorktrees: [KeptWorktree]

    public init(
        contractVersion: Int = CourtContract.version, court: [PersonaInfo], personas: [PersonaState],
        claude: ClaudeReadiness, workspacePath: String?, orders: [OrderRecord],
        runningOrderIDs: [String], stalls: [StallFlag], keptWorktrees: [KeptWorktree] = []
    ) {
        self.contractVersion = contractVersion
        self.court = court
        self.personas = personas
        self.claude = claude
        self.workspacePath = workspacePath
        self.orders = orders
        self.runningOrderIDs = runningOrderIDs
        self.stalls = stalls
        self.keptWorktrees = keptWorktrees
    }
}

/// The folder and branch of a task whose work was not brought into the
/// King's folder: it was stopped, it failed, or its work clashed. They stay
/// until the King removes them.
public struct KeptWorktree: Codable, Sendable, Hashable, Identifiable {
    /// The task the folder was made for.
    public var delegationID: String
    public var orderID: String
    public var persona: PersonaID
    /// The task's short label.
    public var summary: String
    public var status: DelegationStatus
    /// The top of the task's own copy of the working folder.
    public var path: String
    public var branch: String
    public var endedAt: Date?

    public var id: String { delegationID }

    public init(
        delegationID: String, orderID: String, persona: PersonaID, summary: String, status: DelegationStatus,
        path: String, branch: String, endedAt: Date?
    ) {
        self.delegationID = delegationID
        self.orderID = orderID
        self.persona = persona
        self.summary = summary
        self.status = status
        self.path = path
        self.branch = branch
        self.endedAt = endedAt
    }
}

/// SARATHI's flag on one session that has gone quiet.
public struct StallFlag: Codable, Sendable, Hashable {
    public var orderID: String
    /// The task whose session went quiet. `nil` when it is MANTRI's own turn.
    public var delegationID: String?
    /// Whose session it is.
    public var persona: PersonaID
    /// How long the session had been silent when it was flagged.
    public var quietSeconds: Int
    public var flaggedAt: Date

    public init(orderID: String, delegationID: String?, persona: PersonaID, quietSeconds: Int, flaggedAt: Date) {
        self.orderID = orderID
        self.delegationID = delegationID
        self.persona = persona
        self.quietSeconds = quietSeconds
        self.flaggedAt = flaggedAt
    }
}

// MARK: - The seam

/// Everything a client may ask of the core.
public enum CourtCommand: Codable, Sendable, Hashable {
    /// Send a full `snapshot` event.
    case refresh
    /// Look for Claude Code again and report `claudeChanged`.
    case checkClaude
    /// Set the King's working folder.
    case chooseWorkspace(path: String)
    /// Give MANTRI an order. Orders may be given while earlier ones are
    /// still being worked on; MANTRI hears them in turn.
    case issueOrder(text: String)
    /// Stop a running order and every session working on it.
    case stopOrder(orderID: String)
    /// Stop one running task and leave the rest of its order at work.
    /// MANTRI is told the task did not finish.
    case stopTask(delegationID: String)
    /// Send the whole record of one order, its activity included, as `orderLoaded`.
    case loadOrder(orderID: String)
    /// Remove an order that has ended from the records, along with the
    /// folders and branches its tasks left kept aside.
    case deleteOrder(orderID: String)
    /// Remove the folder and the branch a task's work was kept aside in.
    /// The work on them is gone afterwards.
    case removeKeptWorktree(delegationID: String)
}

/// Everything the core tells its clients.
public enum CourtEvent: Codable, Sendable, Hashable {
    case snapshot(CourtSnapshot)
    case claudeChanged(ClaudeReadiness)
    case workspaceChanged(path: String?)
    case personaChanged(PersonaState)
    /// A new order, or a change to an existing one's status.
    case orderChanged(Order)
    case delegationChanged(Delegation)
    case activity(Activity)
    case reportArrived(Report)
    /// The full list of flagged sessions, whenever it changes. Empty when none are.
    case stallsChanged([StallFlag])
    /// One order's whole record, activity included, as `loadOrder` asked.
    case orderLoaded(OrderRecord)
    /// An order was removed from the records.
    case orderDeleted(orderID: String)
    /// The full list of kept task folders, whenever it changes.
    case keptWorktreesChanged([KeptWorktree])
    /// Something the King should be told that belongs to no order.
    case notice(String)
}

/// The one seam between a client and the core: commands in, events out.
public protocol CourtClient: Sendable {
    func send(_ command: CourtCommand) async
    /// A fresh stream of every event from now on. Each caller gets its own.
    func events() async -> AsyncStream<CourtEvent>
}

/// How DOOT reaches the King outside the window. The shell supplies it,
/// because posting a system notification is a platform matter.
public protocol NotificationPosting: Sendable {
    /// Returns `true` when the notification was handed to the system.
    func post(title: String, body: String, identifier: String) async -> Bool
}

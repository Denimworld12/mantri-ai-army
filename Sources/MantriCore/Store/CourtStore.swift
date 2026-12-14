import CourtContract
import Foundation

/// The court's records. This database, not a model's memory, is the source
/// of truth for what work exists: every order, delegation, line of activity
/// and report is written here as it happens.
///
/// It also holds the inbox: what is waiting to be told to MANTRI. An order
/// or a court member's result goes in the moment it exists and is marked
/// delivered only once MANTRI's turn on it has ended well, so nothing is
/// lost if the app quits in between.
///
/// Times are stored as seconds since the reference date (1 January 2001),
/// which is how `Date` holds them, so a time read back equals the time
/// written. Converting through the Unix epoch loses the last bits.
final class CourtStore {
    private let database: SQLiteDatabase

    /// Newest schema this build writes. Raise it with each migration added to `migrate`.
    private static let schemaVersion: Int64 = 3

    init(url: URL) throws {
        database = try SQLiteDatabase(url: url)
        try migrate()
    }

    private func migrate() throws {
        let current = try database.query("PRAGMA user_version").first?.first?.double.map { Int64($0) } ?? 0
        guard current <= Self.schemaVersion else {
            throw SQLiteError(message: "they were written by a newer version of the app")
        }
        if current < 1 { try createFirstSchema() }
        if current < 2 { try addSessionsAndInbox() }
        if current < 3 { try addSessionProcesses() }
    }

    private func createFirstSchema() throws {
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE orders (
                    id TEXT PRIMARY KEY,
                    text TEXT NOT NULL,
                    workspace_path TEXT NOT NULL,
                    status TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    ended_at REAL,
                    failure TEXT
                )
                """)
            try database.execute(
                """
                CREATE TABLE delegations (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL REFERENCES orders(id),
                    persona TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    brief TEXT NOT NULL,
                    status TEXT NOT NULL,
                    result TEXT,
                    started_at REAL NOT NULL,
                    ended_at REAL
                )
                """)
            try database.execute(
                """
                CREATE TABLE reports (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL UNIQUE REFERENCES orders(id),
                    text TEXT NOT NULL,
                    created_at REAL NOT NULL
                )
                """)
            try database.execute(
                """
                CREATE TABLE activity (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL REFERENCES orders(id),
                    persona TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    text TEXT NOT NULL,
                    at REAL NOT NULL
                )
                """)
            try database.execute("CREATE INDEX activity_by_order ON activity(order_id, at)")
            try database.execute("CREATE INDEX delegations_by_order ON delegations(order_id, started_at)")
            // One model conversation per working folder, continued with --resume.
            try database.execute(
                """
                CREATE TABLE conversations (
                    workspace_path TEXT PRIMARY KEY,
                    session_id TEXT NOT NULL,
                    updated_at REAL NOT NULL
                )
                """)
            try database.execute("CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            try database.execute("PRAGMA user_version = 1")
        }
    }

    /// Version 2: each task is a session of its own, in a folder of its own,
    /// and what MANTRI is owed is kept in an inbox.
    private func addSessionsAndInbox() throws {
        try database.transaction {
            // An order left running by version 1 belongs to a session that
            // cannot be taken up again: version 1 kept nothing to resume it by.
            let date = SQLiteValue.real(Date().timeIntervalSinceReferenceDate)
            try database.execute("UPDATE delegations SET status = 'stopped', ended_at = ? WHERE status = 'running'", [date])
            try database.execute(
                "UPDATE orders SET status = 'stopped', ended_at = ?, failure = ? WHERE status = 'running'",
                [date, .text("The app closed while this order was running.")])

            for column in ["session_id", "folder", "worktree_root", "branch", "outcome"] {
                try database.execute("ALTER TABLE delegations ADD COLUMN \(column) TEXT")
            }
            try database.execute("ALTER TABLE activity ADD COLUMN delegation_id TEXT")
            try database.execute(
                """
                CREATE TABLE inbox (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL REFERENCES orders(id),
                    delegation_id TEXT,
                    text TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    delivered_at REAL
                )
                """)
            try database.execute("CREATE INDEX inbox_waiting ON inbox(delivered_at, created_at)")
            try database.execute("PRAGMA user_version = 2")
        }
    }

    /// Version 3: the process each running session is, so that one the
    /// app lost track of can be ended at the next launch.
    private func addSessionProcesses() throws {
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE session_processes (
                    id TEXT PRIMARY KEY,
                    pid INTEGER NOT NULL,
                    start_time REAL NOT NULL,
                    order_id TEXT NOT NULL,
                    delegation_id TEXT
                )
                """)
            try database.execute("PRAGMA user_version = 3")
        }
    }

    // MARK: Settings

    var workspacePath: String? {
        get throws {
            try database.query("SELECT value FROM settings WHERE key = 'workspace_path'").first?.first?.string
        }
    }

    func setWorkspacePath(_ path: String) throws {
        try database.execute(
            "INSERT INTO settings (key, value) VALUES ('workspace_path', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(path)])
    }

    // MARK: Conversations

    func sessionID(forWorkspace path: String) throws -> String? {
        try database.query("SELECT session_id FROM conversations WHERE workspace_path = ?", [.text(path)])
            .first?.first?.string
    }

    func saveSessionID(_ sessionID: String, forWorkspace path: String, at date: Date) throws {
        try database.execute(
            """
            INSERT INTO conversations (workspace_path, session_id, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(workspace_path) DO UPDATE SET session_id = excluded.session_id, updated_at = excluded.updated_at
            """,
            [.text(path), .text(sessionID), .real(date.timeIntervalSinceReferenceDate)])
    }

    func forgetSession(forWorkspace path: String) throws {
        try database.execute("DELETE FROM conversations WHERE workspace_path = ?", [.text(path)])
    }

    // MARK: Writing

    func save(_ order: Order) throws {
        try database.execute(
            """
            INSERT INTO orders (id, text, workspace_path, status, created_at, ended_at, failure)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status, ended_at = excluded.ended_at, failure = excluded.failure
            """,
            [
                .text(order.id), .text(order.text), .text(order.workspacePath), .text(order.status.rawValue),
                .real(order.createdAt.timeIntervalSinceReferenceDate), Self.value(order.endedAt), Self.value(order.failure),
            ])
    }

    /// Saves a new order together with MANTRI's notice of it: both are
    /// written or neither is, so no order exists that MANTRI will not hear.
    func save(_ order: Order, heardAs item: InboxItem) throws {
        try database.transaction {
            try save(order)
            try enqueue(item)
        }
    }

    /// `worktreeRoot` is the top of the task's own copy of the working
    /// folder, when it has one. It is written when the task is first saved
    /// and kept from then on.
    func save(_ delegation: Delegation, worktreeRoot: String? = nil) throws {
        try database.execute(
            """
            INSERT INTO delegations
                (id, order_id, persona, summary, brief, status, result, started_at, ended_at, folder, branch, outcome, worktree_root)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status, result = excluded.result, ended_at = excluded.ended_at,
                outcome = excluded.outcome
            """,
            [
                .text(delegation.id), .text(delegation.orderID), .text(delegation.persona.rawValue),
                .text(delegation.summary), .text(delegation.brief), .text(delegation.status.rawValue),
                Self.value(delegation.result), .real(delegation.startedAt.timeIntervalSinceReferenceDate),
                Self.value(delegation.endedAt), Self.value(delegation.folder), Self.value(delegation.branch),
                Self.value(delegation.outcome), Self.value(worktreeRoot),
            ])
    }

    /// Remembers the model conversation a task runs in, so the task can be
    /// taken up again after a quit.
    func saveSessionID(_ sessionID: String?, forDelegation id: String) throws {
        try database.execute("UPDATE delegations SET session_id = ? WHERE id = ?", [Self.value(sessionID), .text(id)])
    }

    func delegationExists(_ id: String) throws -> Bool {
        try !database.query("SELECT 1 FROM delegations WHERE id = ?", [.text(id)]).isEmpty
    }

    func save(_ report: Report) throws {
        try database.execute(
            "INSERT INTO reports (id, order_id, text, created_at) VALUES (?, ?, ?, ?)",
            [.text(report.id), .text(report.orderID), .text(report.text), .real(report.createdAt.timeIntervalSinceReferenceDate)])
    }

    func save(_ activity: Activity) throws {
        try database.execute(
            "INSERT INTO activity (id, order_id, persona, kind, text, at, delegation_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
            [
                .text(activity.id), .text(activity.orderID), .text(activity.persona.rawValue),
                .text(activity.kind.rawValue), .text(activity.text), .real(activity.at.timeIntervalSinceReferenceDate),
                Self.value(activity.delegationID),
            ])
    }

    // MARK: The inbox

    /// Something MANTRI is to be told: the King's order, or what became of a task.
    struct InboxItem: Equatable {
        var id: String
        var orderID: String
        /// The task whose result this is. `nil` for the order itself.
        var delegationID: String?
        /// The message as MANTRI will read it.
        var text: String
        var createdAt: Date
    }

    func enqueue(_ item: InboxItem) throws {
        try database.execute(
            "INSERT INTO inbox (id, order_id, delegation_id, text, created_at) VALUES (?, ?, ?, ?, ?)",
            [
                .text(item.id), .text(item.orderID), Self.value(item.delegationID), .text(item.text),
                .real(item.createdAt.timeIntervalSinceReferenceDate),
            ])
    }

    /// What has not yet been delivered, for orders that are still running, oldest first.
    func waitingInbox() throws -> [InboxItem] {
        try database.query(
            """
            SELECT inbox.id, inbox.order_id, inbox.delegation_id, inbox.text, inbox.created_at
            FROM inbox JOIN orders ON orders.id = inbox.order_id
            WHERE inbox.delivered_at IS NULL AND orders.status = 'running'
            ORDER BY inbox.created_at, inbox.rowid
            """
        ).compactMap { row in
            guard let id = row[0].string, let orderID = row[1].string, let text = row[3].string, let createdAt = row[4].double
            else { return nil }
            return InboxItem(
                id: id, orderID: orderID, delegationID: row[2].string, text: text,
                createdAt: Date(timeIntervalSinceReferenceDate: createdAt))
        }
    }

    func markDelivered(_ items: [InboxItem], at date: Date) throws {
        try database.transaction {
            for item in items {
                try database.execute(
                    "UPDATE inbox SET delivered_at = ? WHERE id = ?",
                    [.real(date.timeIntervalSinceReferenceDate), .text(item.id)])
            }
        }
    }

    // MARK: Work in progress

    /// A task as it must be known to take it up again after a quit.
    struct TaskRecord: Equatable {
        var delegation: Delegation
        /// The model conversation it runs in, once that has started.
        var sessionID: String?
        /// The top of its own copy of the working folder, if it has one.
        var worktreeRoot: String?
    }

    /// One order, without what happened under it.
    func order(id: String) throws -> Order? {
        try loadOrders(where: "WHERE id = ?", [.text(id)]).first
    }

    /// Orders the court had not finished, oldest first.
    func runningOrders() throws -> [Order] {
        try loadOrders(where: "WHERE status = 'running'")
    }

    /// Every task of every running order, oldest first, finished or not.
    func tasksOfRunningOrders() throws -> [TaskRecord] {
        try database.query(
            """
            SELECT \(Self.delegationColumns), delegations.session_id, delegations.worktree_root
            FROM delegations JOIN orders ON orders.id = delegations.order_id
            WHERE orders.status = 'running'
            ORDER BY delegations.started_at, delegations.rowid
            """
        ).compactMap { row in
            Self.delegation(from: row).map {
                TaskRecord(delegation: $0, sessionID: row[12].string, worktreeRoot: row[13].string)
            }
        }
    }

    // MARK: Session processes

    /// A session's process, recorded while it runs. A record still here at
    /// launch is a session the last launch did not see end.
    struct SessionProcess: Equatable, Sendable {
        /// The session's own id, distinct for each session.
        var id: String
        var pid: Int32
        /// When the process started, in seconds since 1970, which tells it
        /// apart from a later process given the same id.
        var startTime: TimeInterval
        var orderID: String
        /// The task the session worked on. `nil` for one of MANTRI's turns.
        var delegationID: String?
    }

    func save(_ process: SessionProcess) throws {
        try database.execute(
            """
            INSERT INTO session_processes (id, pid, start_time, order_id, delegation_id) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET pid = excluded.pid, start_time = excluded.start_time
            """,
            [
                .text(process.id), .integer(Int64(process.pid)), .real(process.startTime), .text(process.orderID),
                Self.value(process.delegationID),
            ])
    }

    func forgetSessionProcess(id: String) throws {
        try database.execute("DELETE FROM session_processes WHERE id = ?", [.text(id)])
    }

    /// Every session process recorded and not yet forgotten.
    func sessionProcesses() throws -> [SessionProcess] {
        try database.query(
            "SELECT id, pid, start_time, order_id, delegation_id FROM session_processes ORDER BY rowid"
        ).compactMap { row in
            guard let id = row[0].string, let pid = row[1].double, let startTime = row[2].double, let orderID = row[3].string
            else { return nil }
            return SessionProcess(
                id: id, pid: Int32(pid), startTime: startTime, orderID: orderID, delegationID: row[4].string)
        }
    }

    // MARK: Reading

    /// Every order with what happened under it, oldest first. Without
    /// `activity`, each record's activity is left empty: it is by far the
    /// largest part, and is read for one order at a time with `loadRecord`.
    func loadRecords(activity includeActivity: Bool = true) throws -> [OrderRecord] {
        try loadRecords(orderID: nil, activity: includeActivity)
    }

    /// One order with everything that happened under it, its activity included.
    func loadRecord(orderID: String) throws -> OrderRecord? {
        try loadRecords(orderID: orderID, activity: true).first
    }

    private func loadRecords(orderID: String?, activity includeActivity: Bool) throws -> [OrderRecord] {
        var records: [OrderRecord] = []
        var indexByOrder: [String: Int] = [:]
        let condition = orderID == nil ? "" : "WHERE order_id = ?"
        let arguments: [SQLiteValue] = orderID.map { [.text($0)] } ?? []

        for order in try loadOrders(where: orderID == nil ? "" : "WHERE id = ?", arguments) {
            indexByOrder[order.id] = records.count
            records.append(OrderRecord(order: order))
        }

        for row in try database.query(
            "SELECT \(Self.delegationColumns) FROM delegations \(condition) ORDER BY started_at, rowid", arguments)
        {
            guard let delegation = Self.delegation(from: row), let index = indexByOrder[delegation.orderID] else { continue }
            records[index].delegations.append(delegation)
        }

        if includeActivity {
            for row in try database.query(
                "SELECT id, order_id, persona, kind, text, at, delegation_id FROM activity \(condition) ORDER BY at, rowid",
                arguments)
            {
                guard
                    let id = row[0].string, let orderID = row[1].string, let index = indexByOrder[orderID],
                    let persona = row[2].string.flatMap(PersonaID.init(rawValue:)),
                    let kind = row[3].string.flatMap(ActivityKind.init(rawValue:)),
                    let text = row[4].string, let at = row[5].double
                else { continue }
                records[index].activity.append(
                    Activity(
                        id: id, orderID: orderID, persona: persona, delegationID: row[6].string, kind: kind, text: text,
                        at: Date(timeIntervalSinceReferenceDate: at)))
            }
        }

        for row in try database.query("SELECT id, order_id, text, created_at FROM reports \(condition)", arguments) {
            guard
                let id = row[0].string, let orderID = row[1].string, let index = indexByOrder[orderID],
                let text = row[2].string, let createdAt = row[3].double
            else { continue }
            records[index].report = Report(
                id: id, orderID: orderID, text: text, createdAt: Date(timeIntervalSinceReferenceDate: createdAt))
        }
        return records
    }

    /// A task that has ended and was given a folder of its own.
    struct EndedTaskFolder: Equatable {
        var delegation: Delegation
        /// The top of its own copy of the working folder.
        var worktreeRoot: String
        /// The King's working folder the copy was made from.
        var workspacePath: String
    }

    /// Every task that has ended and was given a folder of its own, oldest
    /// first. Whether the folder is still there is for the caller to look.
    func endedTasksWithOwnFolder() throws -> [EndedTaskFolder] {
        try database.query(
            """
            SELECT \(Self.delegationColumns), delegations.worktree_root, orders.workspace_path
            FROM delegations JOIN orders ON orders.id = delegations.order_id
            WHERE delegations.status != 'running' AND delegations.worktree_root IS NOT NULL
                AND delegations.branch IS NOT NULL
            ORDER BY delegations.ended_at, delegations.rowid
            """
        ).compactMap { row in
            guard let delegation = Self.delegation(from: row), let root = row[12].string, let workspace = row[13].string
            else { return nil }
            return EndedTaskFolder(delegation: delegation, worktreeRoot: root, workspacePath: workspace)
        }
    }

    // MARK: Removing

    /// Removes an order and everything recorded under it.
    func deleteOrder(id: String) throws {
        try database.transaction {
            for table in ["activity", "delegations", "reports", "inbox", "session_processes"] {
                try database.execute("DELETE FROM \(table) WHERE order_id = ?", [.text(id)])
            }
            try database.execute("DELETE FROM orders WHERE id = ?", [.text(id)])
        }
    }

    private func loadOrders(where condition: String, _ arguments: [SQLiteValue] = []) throws -> [Order] {
        try database.query(
            "SELECT id, text, workspace_path, status, created_at, ended_at, failure FROM orders \(condition) ORDER BY created_at, rowid",
            arguments
        ).compactMap { row in
            guard
                let id = row[0].string, let text = row[1].string, let workspace = row[2].string,
                let status = row[3].string.flatMap(OrderStatus.init(rawValue:)), let createdAt = row[4].double
            else { return nil }
            return Order(
                id: id, text: text, workspacePath: workspace, status: status,
                createdAt: Date(timeIntervalSinceReferenceDate: createdAt),
                endedAt: row[5].double.map(Date.init(timeIntervalSinceReferenceDate:)), failure: row[6].string)
        }
    }

    /// The columns `delegation(from:)` reads, in the order it reads them.
    private static let delegationColumns = [
        "id", "order_id", "persona", "summary", "brief", "status", "result", "started_at", "ended_at",
        "folder", "branch", "outcome",
    ].map { "delegations.\($0)" }.joined(separator: ", ")

    private static func delegation(from row: [SQLiteValue]) -> Delegation? {
        guard
            let id = row[0].string, let orderID = row[1].string,
            let persona = row[2].string.flatMap(PersonaID.init(rawValue:)),
            let summary = row[3].string, let brief = row[4].string,
            let status = row[5].string.flatMap(DelegationStatus.init(rawValue:)), let startedAt = row[7].double
        else { return nil }
        return Delegation(
            id: id, orderID: orderID, persona: persona, summary: summary, brief: brief, status: status,
            result: row[6].string, folder: row[9].string, branch: row[10].string, outcome: row[11].string,
            startedAt: Date(timeIntervalSinceReferenceDate: startedAt),
            endedAt: row[8].double.map(Date.init(timeIntervalSinceReferenceDate:)))
    }

    private static func value(_ date: Date?) -> SQLiteValue {
        date.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null
    }

    private static func value(_ text: String?) -> SQLiteValue {
        text.map { .text($0) } ?? .null
    }
}

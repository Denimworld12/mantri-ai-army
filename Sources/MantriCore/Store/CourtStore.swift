import CourtContract
import Foundation

/// The court's records. This database, not a model's memory, is the source
/// of truth for what work exists: every order, delegation, line of activity
/// and report is written here as it happens.
///
/// Times are stored as seconds since the reference date (1 January 2001),
/// which is how `Date` holds them, so a time read back equals the time
/// written. Converting through the Unix epoch loses the last bits.
final class CourtStore {
    private let database: SQLiteDatabase

    /// Newest schema this build writes. Raise it with each migration added to `migrate`.
    private static let schemaVersion: Int64 = 1

    init(url: URL) throws {
        database = try SQLiteDatabase(url: url)
        try migrate()
    }

    private func migrate() throws {
        let current = try database.query("PRAGMA user_version").first?.first?.double.map { Int64($0) } ?? 0
        guard current <= Self.schemaVersion else {
            throw SQLiteError(message: "they were written by a newer version of the app")
        }
        guard current < 1 else { return }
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

    func save(_ delegation: Delegation) throws {
        try database.execute(
            """
            INSERT INTO delegations (id, order_id, persona, summary, brief, status, result, started_at, ended_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status, result = excluded.result, ended_at = excluded.ended_at
            """,
            [
                .text(delegation.id), .text(delegation.orderID), .text(delegation.persona.rawValue),
                .text(delegation.summary), .text(delegation.brief), .text(delegation.status.rawValue),
                Self.value(delegation.result), .real(delegation.startedAt.timeIntervalSinceReferenceDate),
                Self.value(delegation.endedAt),
            ])
    }

    func save(_ report: Report) throws {
        try database.execute(
            "INSERT INTO reports (id, order_id, text, created_at) VALUES (?, ?, ?, ?)",
            [.text(report.id), .text(report.orderID), .text(report.text), .real(report.createdAt.timeIntervalSinceReferenceDate)])
    }

    func save(_ activity: Activity) throws {
        try database.execute(
            "INSERT INTO activity (id, order_id, persona, kind, text, at) VALUES (?, ?, ?, ?, ?, ?)",
            [
                .text(activity.id), .text(activity.orderID), .text(activity.persona.rawValue),
                .text(activity.kind.rawValue), .text(activity.text), .real(activity.at.timeIntervalSinceReferenceDate),
            ])
    }

    /// Closes orders that were still running when the app last quit: their
    /// model session died with it. Returns how many were closed.
    @discardableResult
    func closeInterruptedOrders(at date: Date, reason: String) throws -> Int {
        let running = try database.query("SELECT id FROM orders WHERE status = 'running'")
        guard !running.isEmpty else { return 0 }
        try database.transaction {
            try database.execute(
                "UPDATE delegations SET status = 'stopped', ended_at = ? WHERE status = 'running'",
                [.real(date.timeIntervalSinceReferenceDate)])
            try database.execute(
                "UPDATE orders SET status = 'stopped', ended_at = ?, failure = ? WHERE status = 'running'",
                [.real(date.timeIntervalSinceReferenceDate), .text(reason)])
        }
        return running.count
    }

    // MARK: Reading

    /// Every order with what happened under it, oldest first.
    func loadRecords() throws -> [OrderRecord] {
        var records: [OrderRecord] = []
        var indexByOrder: [String: Int] = [:]

        for row in try database.query(
            "SELECT id, text, workspace_path, status, created_at, ended_at, failure FROM orders ORDER BY created_at, rowid")
        {
            guard
                let id = row[0].string, let text = row[1].string, let workspace = row[2].string,
                let status = row[3].string.flatMap(OrderStatus.init(rawValue:)), let createdAt = row[4].double
            else { continue }
            indexByOrder[id] = records.count
            records.append(
                OrderRecord(
                    order: Order(
                        id: id, text: text, workspacePath: workspace, status: status,
                        createdAt: Date(timeIntervalSinceReferenceDate: createdAt),
                        endedAt: row[5].double.map(Date.init(timeIntervalSinceReferenceDate:)), failure: row[6].string)))
        }

        for row in try database.query(
            """
            SELECT id, order_id, persona, summary, brief, status, result, started_at, ended_at
            FROM delegations ORDER BY started_at, rowid
            """)
        {
            guard
                let id = row[0].string, let orderID = row[1].string, let index = indexByOrder[orderID],
                let persona = row[2].string.flatMap(PersonaID.init(rawValue:)),
                let summary = row[3].string, let brief = row[4].string,
                let status = row[5].string.flatMap(DelegationStatus.init(rawValue:)), let startedAt = row[7].double
            else { continue }
            records[index].delegations.append(
                Delegation(
                    id: id, orderID: orderID, persona: persona, summary: summary, brief: brief, status: status,
                    result: row[6].string, startedAt: Date(timeIntervalSinceReferenceDate: startedAt),
                    endedAt: row[8].double.map(Date.init(timeIntervalSinceReferenceDate:))))
        }

        for row in try database.query("SELECT id, order_id, persona, kind, text, at FROM activity ORDER BY at, rowid") {
            guard
                let id = row[0].string, let orderID = row[1].string, let index = indexByOrder[orderID],
                let persona = row[2].string.flatMap(PersonaID.init(rawValue:)),
                let kind = row[3].string.flatMap(ActivityKind.init(rawValue:)),
                let text = row[4].string, let at = row[5].double
            else { continue }
            records[index].activity.append(
                Activity(
                    id: id, orderID: orderID, persona: persona, kind: kind, text: text,
                    at: Date(timeIntervalSinceReferenceDate: at)))
        }

        for row in try database.query("SELECT id, order_id, text, created_at FROM reports") {
            guard
                let id = row[0].string, let orderID = row[1].string, let index = indexByOrder[orderID],
                let text = row[2].string, let createdAt = row[3].double
            else { continue }
            records[index].report = Report(
                id: id, orderID: orderID, text: text, createdAt: Date(timeIntervalSinceReferenceDate: createdAt))
        }
        return records
    }

    private static func value(_ date: Date?) -> SQLiteValue {
        date.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null
    }

    private static func value(_ text: String?) -> SQLiteValue {
        text.map { .text($0) } ?? .null
    }
}

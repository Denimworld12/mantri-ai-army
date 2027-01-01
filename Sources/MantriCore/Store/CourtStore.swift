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
    /// Open to the store's other files (`CourtStore+Standing`), never beyond the store.
    let database: SQLiteDatabase
    /// The records file. The folder it is in is the court's own.
    let url: URL

    /// Newest schema this build writes. Raise it with each migration added to `migrate`.
    private static let schemaVersion: Int64 = 13

    init(url: URL) throws {
        try AppRecords.guardAgainstOpening(url)
        self.url = url
        database = try SQLiteDatabase(url: url)
        try migrate()
        try addAllowanceWindows()
        try addStanding()
        try addInterruptions()
        try addTaskKeys()
        try addMergeReviews()
        try addPlanParts()
        try addTimeLanes()
        try addFolderNews()
    }

    /// What the King did in a working folder that MANTRI is still to hear,
    /// with its next turn there. Made when missing, as `account_windows` is,
    /// so it takes no schema version; a build without it leaves it alone.
    private func addFolderNews() throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS folder_news (
                id TEXT PRIMARY KEY,
                workspace_path TEXT NOT NULL,
                text TEXT NOT NULL,
                created_at REAL NOT NULL,
                delivered_at REAL
            )
            """)
    }

    /// Which plan a task is a part of and what it waits for
    /// (`Delegation.partOf`, `waitsFor`), as JSON, beside the rest of the
    /// task. Added when missing rather than by a numbered migration, as
    /// `interrupted_at` is: a build without it reads every task as one MANTRI gave out.
    private func addPlanParts() throws {
        let columns = try database.query("PRAGMA table_info(delegations)").compactMap { $0[1].string }
        if !columns.contains("plan_part") {
            try database.execute("ALTER TABLE delegations ADD COLUMN plan_part TEXT")
        }
    }

    /// How a part of a plan is kept in `plan_part`.
    private struct PlanPart: Codable {
        var partOf: String?
        var waitsFor: [String]?
    }

    /// The lane a line of activity starts in a task's timeline
    /// (`Activity.lane`). Added when missing rather than by a numbered
    /// migration, as `interrupted_at` is: a build without it reads and
    /// writes activity as before, and its lines simply have no lane.
    private func addTimeLanes() throws {
        let columns = try database.query("PRAGMA table_info(activity)").compactMap { $0[1].string }
        if !columns.contains("lane") {
            try database.execute("ALTER TABLE activity ADD COLUMN lane TEXT")
        }
    }

    /// ACHARYA's reviews of held work, one to a piece, kept whole as JSON.
    /// Made when missing, as `account_windows` is, so it takes no schema
    /// version; a build without it leaves it alone.
    private func addMergeReviews() throws {
        try database.execute("CREATE TABLE IF NOT EXISTS merge_reviews (delegation_id TEXT PRIMARY KEY, review TEXT NOT NULL)")
    }

    /// Each task's key (`Delegation.key`), and the last number each working
    /// folder gave out, in the settings. Made when missing rather than by a
    /// numbered migration, as `addAllowanceWindows` is. The tasks recorded
    /// before are named then, in the order they were given out.
    private func addTaskKeys() throws {
        let columns = try database.query("PRAGMA table_info(delegations)").compactMap { $0[1].string }
        guard !columns.contains("task_key") else { return }
        try database.transaction {
            try database.execute("ALTER TABLE delegations ADD COLUMN task_key TEXT")
            let unnamed = try database.query(
                """
                SELECT delegations.id, orders.workspace_path FROM delegations JOIN orders ON orders.id = delegations.order_id
                WHERE delegations.task_key IS NULL ORDER BY delegations.started_at, delegations.rowid
                """)
            for row in unnamed {
                guard let id = row[0].string, let folder = row[1].string else { continue }
                let key = try takeTaskKey(in: folder)
                try database.execute("UPDATE delegations SET task_key = ? WHERE id = ?", [.text(key), .text(id)])
            }
        }
    }

    private static func lastTaskNumberKey(_ path: String) -> String { "task.number:\(path)" }

    /// The key of the next task given out in the working folder at `path`,
    /// counted on from the last one that folder gave. Written at once, so a
    /// number is never given twice, even to a task that is then not started.
    func takeTaskKey(in path: String) throws -> String {
        let number = (try setting(Self.lastTaskNumberKey(path)).flatMap { Int($0) } ?? 0) + 1
        try setSetting(Self.lastTaskNumberKey(path), String(number))
        return TaskKey.key(forFolder: path, number: number)
    }

    /// When the King interrupted a task that is still at work, beside the
    /// rest of the task. Added when missing rather than by a numbered
    /// migration, for the same reason as `account_windows`: a build without
    /// it reads and writes the task as before, and only takes an
    /// interrupted task up again at its next launch instead of waiting.
    private func addInterruptions() throws {
        let columns = try database.query("PRAGMA table_info(delegations)").compactMap { $0[1].string }
        if !columns.contains("interrupted_at") {
            try database.execute("ALTER TABLE delegations ADD COLUMN interrupted_at REAL")
        }
    }

    /// Each account's allowance windows, beside `account_usage`. Made when
    /// missing rather than by a numbered migration, so it does not take a
    /// schema version that other work may want; a build without it leaves
    /// it alone.
    private func addAllowanceWindows() throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS account_windows (
                account_id TEXT PRIMARY KEY,
                session_used REAL,
                session_resets_at REAL,
                session_length REAL,
                week_used REAL,
                week_resets_at REAL,
                week_length REAL,
                on_extra_usage INTEGER NOT NULL DEFAULT 0
            )
            """)
    }

    private func migrate() throws {
        let current = try database.query("PRAGMA user_version").first?.first?.double.map { Int64($0) } ?? 0
        guard current <= Self.schemaVersion else {
            throw SQLiteError(message: "they were written by a newer version of the app")
        }
        if current < 1 { try createFirstSchema() }
        if current < 2 { try addSessionsAndInbox() }
        if current < 3 { try addSessionProcesses() }
        if current < 4 { try addBackendsAndAccounts() }
        if current < 5 { try addStartPoints() }
        if current < 6 { try addHandBacks() }
        if current < 7 { try addToolUses() }
        if current < 8 { try addFollowUps() }
        if current < 9 { try addWaitingMerges() }
        if current < 10 { try addQuestions() }
        if current < 11 { try addBuiltOn() }
        if current < 12 { try addDeliveries() }
        if current < 13 { try addHeldWords() }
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

    /// Version 4: more than one CLI tool, and more than one account on each.
    /// Every saved conversation and task records the tool and the account
    /// it belongs to, since one tool cannot continue another's. Everything
    /// saved before this version was Claude Code's, on its ordinary account.
    private func addBackendsAndAccounts() throws {
        try database.transaction {
            try database.execute("ALTER TABLE conversations ADD COLUMN backend TEXT NOT NULL DEFAULT 'claude'")
            try database.execute("ALTER TABLE conversations ADD COLUMN account_id TEXT")
            try database.execute("UPDATE conversations SET account_id = 'claude:ordinary'")
            try database.execute("ALTER TABLE delegations ADD COLUMN backend TEXT")
            try database.execute("ALTER TABLE delegations ADD COLUMN account_id TEXT")
            try database.execute(
                "UPDATE delegations SET backend = 'claude', account_id = 'claude:ordinary' WHERE session_id IS NOT NULL")
            try database.execute(
                """
                CREATE TABLE accounts (
                    id TEXT PRIMARY KEY,
                    backend TEXT NOT NULL,
                    label TEXT NOT NULL,
                    config_path TEXT NOT NULL,
                    created_at REAL NOT NULL
                )
                """)
            // What is known of each account's allowance, the ordinary ones included.
            try database.execute(
                """
                CREATE TABLE account_usage (
                    account_id TEXT PRIMARY KEY,
                    room REAL,
                    resets_at REAL,
                    measured_at REAL,
                    cooling_until REAL,
                    last_used_at REAL
                )
                """)
            // What a session that starts fresh in place of another is told of
            // the work so far, kept beside the work it describes.
            try database.execute(
                """
                CREATE TABLE handoff_briefs (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL,
                    delegation_id TEXT,
                    workspace_path TEXT NOT NULL,
                    from_backend TEXT,
                    from_account TEXT,
                    to_backend TEXT NOT NULL,
                    to_account TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    text TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    consumed_at REAL
                )
                """)
            try database.execute("CREATE INDEX handoff_by_order ON handoff_briefs(order_id, created_at)")
            try database.execute("PRAGMA user_version = 4")
        }
    }

    /// Version 5: what was checked out, as `CheckedOut.recorded`, when a task
    /// started. Not known for a task from before.
    private func addStartPoints() throws {
        try database.transaction {
            try database.execute("ALTER TABLE delegations ADD COLUMN started_from TEXT")
            try database.execute("PRAGMA user_version = 5")
        }
    }

    /// Version 6: what a court member handed back, written as it arrives,
    /// and what became of the files once they are brought in, written
    /// before the task's copy is removed. A task that has handed back is
    /// finished from there after a crash, and not run again. Nothing
    /// before this version had either.
    private func addHandBacks() throws {
        try database.transaction {
            try database.execute("ALTER TABLE delegations ADD COLUMN handed_back TEXT")
            try database.execute("ALTER TABLE delegations ADD COLUMN brought_in TEXT")
            try database.execute("PRAGMA user_version = 6")
        }
    }

    /// Version 7: which tool and model ran each step of an order, and why
    /// the court switched tools when it did. Orders from before have none.
    private func addToolUses() throws {
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE IF NOT EXISTS tool_uses (
                    order_id TEXT NOT NULL,
                    delegation_id TEXT,
                    persona TEXT NOT NULL,
                    backend TEXT NOT NULL,
                    model TEXT,
                    switched_from TEXT,
                    switch_reason TEXT,
                    at REAL NOT NULL
                )
                """)
            try database.execute("CREATE INDEX IF NOT EXISTS tool_uses_by_order ON tool_uses(order_id, at)")
            try database.execute("PRAGMA user_version = 7")
        }
    }

    /// Version 8: the order an order follows up, when the King gave it on
    /// an ended order's card. Orders from before follow up none.
    private func addFollowUps() throws {
        try database.transaction {
            // Records set back to an earlier version may have the column already.
            let columns = try database.query("PRAGMA table_info(orders)").compactMap { $0[1].string }
            if !columns.contains("follow_up_of") {
                try database.execute("ALTER TABLE orders ADD COLUMN follow_up_of TEXT")
            }
            try database.execute("PRAGMA user_version = 8")
        }
    }

    /// Version 9: finished work held on its branch until the King merges or
    /// discards it, for a folder that asks before merging. The task's own
    /// row holds the rest: its branch, its copy and what it handed back.
    private func addWaitingMerges() throws {
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE IF NOT EXISTS waiting_merges (
                    delegation_id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL,
                    commit_id TEXT NOT NULL,
                    files TEXT NOT NULL,
                    checked TEXT NOT NULL,
                    not_checked TEXT NOT NULL,
                    problem TEXT,
                    created_at REAL NOT NULL
                )
                """)
            try database.execute("PRAGMA user_version = 9")
        }
    }

    /// Version 10: what court members put to the King (questions and plans),
    /// open or answered, so that one still open survives a relaunch. The
    /// question itself is kept whole as JSON; the columns beside it are what
    /// it is looked up by.
    private func addQuestions() throws {
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE IF NOT EXISTS questions (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL,
                    delegation_id TEXT NOT NULL,
                    status TEXT NOT NULL,
                    asked_at REAL NOT NULL,
                    payload TEXT NOT NULL
                )
                """)
            try database.execute("CREATE INDEX IF NOT EXISTS questions_by_order ON questions(order_id, asked_at)")
            try database.execute("PRAGMA user_version = 10")
        }
    }

    /// Version 11: the held work a task's copy was made from, as
    /// `BuiltOn.recorded`, when it builds on an earlier task of its order
    /// that waits for the King's merge. No task from before has one.
    private func addBuiltOn() throws {
        try database.transaction {
            // Records rewound to an earlier version by hand may have it already.
            let columns = try database.query("PRAGMA table_info(delegations)").compactMap { $0[1].string }
            if !columns.contains("built_on") { try database.execute("ALTER TABLE delegations ADD COLUMN built_on TEXT") }
            try database.execute("PRAGMA user_version = 11")
        }
    }

    /// Version 12: how a task's work was delivered (`Delegation.delivery`),
    /// as JSON. No task from before has one.
    private func addDeliveries() throws {
        try database.transaction {
            let columns = try database.query("PRAGMA table_info(delegations)").compactMap { $0[1].string }
            if !columns.contains("delivery") { try database.execute("ALTER TABLE delegations ADD COLUMN delivery TEXT") }
            try database.execute("PRAGMA user_version = 12")
        }
    }

    /// Version 13: what the King wrote on the card of a task that had no
    /// session to take it, kept until the task is told.
    private func addHeldWords() throws {
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE IF NOT EXISTS held_words (
                    id TEXT PRIMARY KEY,
                    order_id TEXT NOT NULL,
                    delegation_id TEXT NOT NULL,
                    text TEXT NOT NULL,
                    at REAL NOT NULL
                )
                """)
            try database.execute("PRAGMA user_version = 13")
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

    func setting(_ key: String) throws -> String? {
        try database.query("SELECT value FROM settings WHERE key = ?", [.text(key)]).first?.first?.string
    }

    /// Sets a setting, or removes it when `value` is `nil`.
    func setSetting(_ key: String, _ value: String?) throws {
        guard let value else {
            try database.execute("DELETE FROM settings WHERE key = ?", [.text(key)])
            return
        }
        try database.execute(
            "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(key), .text(value)])
    }

    /// Which tool each persona runs on. `fallback` is the court-wide default
    /// when the King has not chosen one.
    func backendChoice(fallback: BackendID) throws -> BackendChoice {
        var choice = BackendChoice(courtDefault: fallback)
        for row in try database.query("SELECT key, value FROM settings WHERE key LIKE 'backend.%'") {
            guard let key = row[0].string, let value = row[1].string else { continue }
            if key == "backend.default" {
                choice.courtDefault = BackendID(value)
            } else if key == Self.toolSwitchingKey {
                choice.switchesTools = value != "off"
            } else if key.hasPrefix("backend.persona."),
                let persona = PersonaID(rawValue: String(key.dropFirst("backend.persona.".count)))
            {
                choice.overrides[persona] = BackendID(value)
            }
        }
        return choice
    }

    func setCourtBackend(_ backend: BackendID) throws {
        try setSetting("backend.default", backend.rawValue)
    }

    func setBackend(_ backend: BackendID?, for persona: PersonaID) throws {
        try setSetting("backend.persona.\(persona.rawValue)", backend?.rawValue)
    }

    /// Switching tools is on unless it was turned off, so only "off" is kept.
    private static let toolSwitchingKey = "backend.switching"

    func setToolSwitching(_ allowed: Bool) throws {
        try setSetting(Self.toolSwitchingKey, allowed ? nil : "off")
    }

    private static func askBeforeMergingKey(_ path: String) -> String { "merge.ask:\(path)" }

    /// Whether the working folder at `path` asks before merging; `nil` when
    /// that was never decided for it.
    func asksBeforeMerging(in path: String) throws -> Bool? {
        try setting(Self.askBeforeMergingKey(path)).map { $0 == "on" }
    }

    func setAsksBeforeMerging(_ asks: Bool, in path: String) throws {
        try setSetting(Self.askBeforeMergingKey(path), asks ? "on" : "off")
    }

    private static func reviewBeforeMergingKey(_ path: String) -> String { "merge.review:\(path)" }

    /// Whether the working folder at `path` has held work reviewed as soon
    /// as it is held. Off unless it was turned on, so only "on" is kept.
    func reviewsBeforeMerging(in path: String) throws -> Bool {
        try setting(Self.reviewBeforeMergingKey(path)) == "on"
    }

    func setReviewsBeforeMerging(_ reviews: Bool, in path: String) throws {
        try setSetting(Self.reviewBeforeMergingKey(path), reviews ? "on" : nil)
    }

    // MARK: Conversations

    /// MANTRI's conversation in one working folder, and where it was held.
    struct Conversation: Equatable {
        var sessionID: String
        var backend: BackendID
        /// `nil` only for a conversation saved before accounts existed.
        var accountID: String?
    }

    func conversation(forWorkspace path: String) throws -> Conversation? {
        guard
            let row = try database.query(
                "SELECT session_id, backend, account_id FROM conversations WHERE workspace_path = ?", [.text(path)]
            ).first,
            let sessionID = row[0].string
        else { return nil }
        return Conversation(sessionID: sessionID, backend: BackendID(row[1].string ?? "claude"), accountID: row[2].string)
    }

    func sessionID(forWorkspace path: String) throws -> String? {
        try conversation(forWorkspace: path)?.sessionID
    }

    func saveSessionID(
        _ sessionID: String, forWorkspace path: String, at date: Date, backend: BackendID = .claude,
        accountID: String? = nil
    ) throws {
        try database.execute(
            """
            INSERT INTO conversations (workspace_path, session_id, updated_at, backend, account_id) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(workspace_path) DO UPDATE SET session_id = excluded.session_id, updated_at = excluded.updated_at,
                backend = excluded.backend, account_id = excluded.account_id
            """,
            [
                .text(path), .text(sessionID), .real(date.timeIntervalSinceReferenceDate), .text(backend.rawValue),
                .text(accountID ?? BackendAccount.ordinary(backend).id),
            ])
    }

    func forgetSession(forWorkspace path: String) throws {
        try database.execute("DELETE FROM conversations WHERE workspace_path = ?", [.text(path)])
    }

    /// Forgets MANTRI's conversation in every folder: its next order starts a new one.
    func forgetAllSessions() throws {
        try database.execute("DELETE FROM conversations")
    }

    /// Forgets every piece of folder news: nothing it refers to is left on record.
    func forgetAllFolderNews() throws {
        try database.execute("DELETE FROM folder_news")
    }

    // MARK: Writing

    func save(_ order: Order) throws {
        try database.execute(
            """
            INSERT INTO orders (id, text, workspace_path, status, created_at, ended_at, failure, follow_up_of)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status, ended_at = excluded.ended_at, failure = excluded.failure
            """,
            [
                .text(order.id), .text(order.text), .text(order.workspacePath), .text(order.status.rawValue),
                .real(order.createdAt.timeIntervalSinceReferenceDate), Self.value(order.endedAt), Self.value(order.failure),
                Self.value(order.followUpOf),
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
    /// folder, when it has one, `startedFrom` what was checked out when it
    /// was made, and `builtOn` the held work it was made from, if any. They
    /// are written when the task is first saved and kept from then on,
    /// except for a part of a plan that waited: those, its folder and its
    /// branch are written when it starts.
    func save(_ delegation: Delegation, worktreeRoot: String? = nil, startedFrom: String? = nil, builtOn: String? = nil) throws {
        let part =
            delegation.partOf == nil && delegation.waitsFor == nil
            ? nil : String(decoding: try JSONEncoder().encode(PlanPart(partOf: delegation.partOf, waitsFor: delegation.waitsFor)), as: UTF8.self)
        try database.execute(
            """
            INSERT INTO delegations
                (id, order_id, persona, summary, brief, status, result, started_at, ended_at, folder, branch, outcome, worktree_root,
                started_from, built_on, delivery, task_key, interrupted_at, plan_part)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status, result = excluded.result, ended_at = excluded.ended_at,
                outcome = excluded.outcome, delivery = COALESCE(excluded.delivery, delivery),
                interrupted_at = excluded.interrupted_at, started_at = excluded.started_at,
                folder = COALESCE(excluded.folder, folder), branch = COALESCE(excluded.branch, branch),
                worktree_root = COALESCE(excluded.worktree_root, worktree_root),
                started_from = COALESCE(excluded.started_from, started_from), built_on = COALESCE(excluded.built_on, built_on)
            """,
            [
                .text(delegation.id), .text(delegation.orderID), .text(delegation.persona.rawValue),
                .text(delegation.summary), .text(delegation.brief), .text(delegation.status.rawValue),
                Self.value(delegation.result), .real(delegation.startedAt.timeIntervalSinceReferenceDate),
                Self.value(delegation.endedAt), Self.value(delegation.folder), Self.value(delegation.branch),
                Self.value(delegation.outcome), Self.value(worktreeRoot), Self.value(startedFrom), Self.value(builtOn),
                Self.value(delegation.delivery.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }), Self.value(delegation.key),
                Self.value(delegation.interruptedAt), Self.value(part),
            ])
    }

    /// Remembers the model conversation a task runs in, so the task can be
    /// taken up again after a quit.
    func saveSessionID(_ sessionID: String?, forDelegation id: String) throws {
        try database.execute("UPDATE delegations SET session_id = ? WHERE id = ?", [Self.value(sessionID), .text(id)])
    }

    /// Records the tool and account a task's session runs on, written when
    /// the session starts so that a task taken up again returns to them.
    func savePlace(backend: BackendID, accountID: String, forDelegation id: String) throws {
        try database.execute(
            "UPDATE delegations SET backend = ?, account_id = ? WHERE id = ?",
            [.text(backend.rawValue), .text(accountID), .text(id)])
    }

    /// Records what a court member handed back with `report`, as soon as it
    /// arrives and before any of its files are brought in.
    func saveHandedBack(_ result: String, forDelegation id: String) throws {
        try database.execute("UPDATE delegations SET handed_back = ? WHERE id = ?", [.text(result), .text(id)])
    }

    /// Records what became of a task's files once they are in the King's
    /// folder, before its copy is removed.
    func saveBroughtIn(_ outcome: String, forDelegation id: String) throws {
        try database.execute("UPDATE delegations SET brought_in = ? WHERE id = ?", [.text(outcome), .text(id)])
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
            "INSERT INTO activity (id, order_id, persona, kind, text, at, delegation_id, lane) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            [
                .text(activity.id), .text(activity.orderID), .text(activity.persona.rawValue),
                .text(activity.kind.rawValue), .text(activity.text), .real(activity.at.timeIntervalSinceReferenceDate),
                Self.value(activity.delegationID), Self.value(activity.lane?.rawValue),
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

    // MARK: News of a folder

    /// Something the King did in a working folder after MANTRI last heard
    /// of it, such as merging held work. It starts no turn of its own: it
    /// is told with MANTRI's next turn in that folder.
    struct FolderNews: Equatable {
        var id: String
        var workspacePath: String
        /// The news as MANTRI will read it.
        var text: String
        var createdAt: Date
    }

    func addNews(_ news: FolderNews) throws {
        try database.execute(
            "INSERT INTO folder_news (id, workspace_path, text, created_at) VALUES (?, ?, ?, ?)",
            [.text(news.id), .text(news.workspacePath), .text(news.text), .real(news.createdAt.timeIntervalSinceReferenceDate)])
    }

    /// The news of the folder at `path` that MANTRI has not yet heard, oldest first.
    func waitingNews(inWorkspace path: String) throws -> [FolderNews] {
        try database.query(
            """
            SELECT id, text, created_at FROM folder_news
            WHERE workspace_path = ? AND delivered_at IS NULL ORDER BY created_at, rowid
            """, [.text(path)]
        ).compactMap { row in
            guard let id = row[0].string, let text = row[1].string, let createdAt = row[2].double else { return nil }
            return FolderNews(id: id, workspacePath: path, text: text, createdAt: Date(timeIntervalSinceReferenceDate: createdAt))
        }
    }

    func markDelivered(_ news: [FolderNews], at date: Date) throws {
        try database.transaction {
            for item in news {
                try database.execute(
                    "UPDATE folder_news SET delivered_at = ? WHERE id = ?", [.real(date.timeIntervalSinceReferenceDate), .text(item.id)])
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
        /// The tool and account its session ran on, once one started.
        var backend: BackendID? = nil
        var accountID: String? = nil
        /// What was checked out when its copy was made, if that is on record.
        var startedFrom: String? = nil
        /// What the member handed back, once it has.
        var handedBack: String? = nil
        /// What became of its files, once they were brought in and before its copy was removed.
        var broughtIn: String? = nil
        /// The held work its copy was made from, if any, as `BuiltOn.recorded`.
        var builtOn: String? = nil
    }

    /// One order, without what happened under it.
    func order(id: String) throws -> Order? {
        try loadOrders(where: "WHERE id = ?", [.text(id)]).first
    }

    /// Orders the court had not finished, oldest first.
    func runningOrders() throws -> [Order] {
        try loadOrders(where: "WHERE status = 'running'")
    }

    /// Orders the King set aside to come back to later, oldest first.
    func setAsideOrders() throws -> [Order] {
        try loadOrders(where: "WHERE status = ?", [.text(OrderStatus.setAside.rawValue)])
    }

    /// Every task of every running order, oldest first, finished or not.
    func tasksOfRunningOrders() throws -> [TaskRecord] {
        try taskRecords(where: "WHERE orders.status = 'running'")
    }

    /// Every task of one order, oldest first, finished or not.
    func tasks(ofOrder id: String) throws -> [TaskRecord] {
        try taskRecords(where: "WHERE orders.id = ?", [.text(id)])
    }

    private func taskRecords(where filter: String, _ values: [SQLiteValue] = []) throws -> [TaskRecord] {
        try database.query(
            """
            SELECT \(Self.delegationColumns), delegations.session_id, delegations.worktree_root,
                delegations.backend, delegations.account_id, delegations.started_from, delegations.handed_back,
                delegations.brought_in, delegations.built_on
            FROM delegations JOIN orders ON orders.id = delegations.order_id
            \(filter)
            ORDER BY delegations.started_at, delegations.rowid
            """,
            values
        ).compactMap { row in
            Self.delegation(from: row).map {
                TaskRecord(
                    delegation: $0, sessionID: row[16].string, worktreeRoot: row[17].string,
                    backend: row[18].string.map(BackendID.init(rawValue:)), accountID: row[19].string,
                    startedFrom: row[20].string, handedBack: row[21].string, broughtIn: row[22].string,
                    builtOn: row[23].string)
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
                "SELECT id, order_id, persona, kind, text, at, delegation_id, lane FROM activity \(condition) ORDER BY at, rowid",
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
                        at: Date(timeIntervalSinceReferenceDate: at), lane: row[7].string.flatMap(TimeLane.init(rawValue:))))
            }
        }

        for row in try database.query(
            """
            SELECT order_id, persona, delegation_id, backend, model, switched_from, switch_reason, at
            FROM tool_uses \(condition) ORDER BY at, rowid
            """, arguments)
        {
            guard let use = Self.toolUse(from: row), let index = indexByOrder[use.orderID] else { continue }
            records[index].toolUses.append(use)
        }

        for question in try questions(where: condition, arguments) {
            guard let index = indexByOrder[question.orderID] else { continue }
            records[index].questions.append(question)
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

    // MARK: Held words

    func save(_ words: HeldWords) throws {
        try database.execute(
            "INSERT OR REPLACE INTO held_words (id, order_id, delegation_id, text, at) VALUES (?, ?, ?, ?, ?)",
            [
                .text(words.id), .text(words.orderID), .text(words.delegationID), .text(words.text),
                .real(words.at.timeIntervalSinceReferenceDate),
            ])
    }

    /// Forgets the words held for one task.
    func deleteHeldWords(delegationID: String) throws {
        try database.execute("DELETE FROM held_words WHERE delegation_id = ?", [.text(delegationID)])
    }

    /// Every word held for a task, oldest first.
    func heldWords() throws -> [HeldWords] {
        try database.query("SELECT id, order_id, delegation_id, text, at FROM held_words ORDER BY at, rowid").compactMap { row in
            guard let id = row[0].string, let orderID = row[1].string, let delegationID = row[2].string, let text = row[3].string,
                let at = row[4].double
            else { return nil }
            return HeldWords(
                id: id, orderID: orderID, delegationID: delegationID, text: text, at: Date(timeIntervalSinceReferenceDate: at))
        }
    }

    // MARK: Questions for the King

    /// Writes a question as it now stands: when it is asked, and again when
    /// it is answered or withdrawn.
    func save(_ question: CourtQuestion) throws {
        let payload = try String(decoding: JSONEncoder().encode(question), as: UTF8.self)
        try database.execute(
            """
            INSERT INTO questions (id, order_id, delegation_id, status, asked_at, payload) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, payload = excluded.payload
            """,
            [
                .text(question.id), .text(question.orderID), .text(question.delegationID), .text(question.status.rawValue),
                .real(question.askedAt.timeIntervalSinceReferenceDate), .text(payload),
            ])
    }

    /// Every question still waiting on the King, oldest first.
    func openQuestions() throws -> [CourtQuestion] {
        try questions(where: "WHERE status = ?", [.text(QuestionStatus.open.rawValue)])
    }

    /// Everything one task put to the King, oldest first.
    func questions(delegationID: String) throws -> [CourtQuestion] {
        try questions(where: "WHERE delegation_id = ?", [.text(delegationID)])
    }

    private func questions(where condition: String, _ arguments: [SQLiteValue]) throws -> [CourtQuestion] {
        try database.query("SELECT payload FROM questions \(condition) ORDER BY asked_at, rowid", arguments).compactMap { row in
            row[0].string.flatMap { try? JSONDecoder().decode(CourtQuestion.self, from: Data($0.utf8)) }
        }
    }

    /// What the King told one task from its card, oldest first.
    func toldLines(delegationID: String) throws -> [String] {
        try database.query(
            "SELECT text FROM activity WHERE delegation_id = ? AND kind = ? ORDER BY at, rowid",
            [.text(delegationID), .text(ActivityKind.told.rawValue)]
        ).compactMap { $0[0].string }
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
            guard let delegation = Self.delegation(from: row), let root = row[16].string, let workspace = row[17].string
            else { return nil }
            return EndedTaskFolder(delegation: delegation, worktreeRoot: root, workspacePath: workspace)
        }
    }

    // MARK: Removing

    /// Removes an order and everything recorded under it.
    func deleteOrder(id: String) throws {
        try database.transaction {
            try database.execute(
                "DELETE FROM merge_reviews WHERE delegation_id IN (SELECT id FROM delegations WHERE order_id = ?)", [.text(id)])
            for table in [
                "activity", "delegations", "reports", "inbox", "session_processes", "handoff_briefs", "tool_uses", "waiting_merges", "questions", "held_words",
            ] {
                try database.execute("DELETE FROM \(table) WHERE order_id = ?", [.text(id)])
            }
            try database.execute("DELETE FROM orders WHERE id = ?", [.text(id)])
        }
    }

    /// Every order that has ended (reported, stopped or failed), oldest
    /// first. Running and set-aside orders are not among them.
    func endedOrders() throws -> [Order] {
        try loadOrders(where: "WHERE status IN (?, ?, ?)", [OrderStatus.reported, .stopped, .failed].map { .text($0.rawValue) })
    }

    /// Empties every table of the records, settings and accounts included:
    /// the court as it was when first opened. The tables themselves stay.
    func eraseEverything() throws {
        let tables = try database.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
            .compactMap { $0[0].string }
        try database.transaction {
            for table in tables { try database.execute("DELETE FROM \"\(table)\"") }
        }
    }

    /// The orders given in one working folder, oldest first.
    func orders(inWorkspace path: String) throws -> [Order] {
        try loadOrders(where: "WHERE workspace_path = ?", [.text(path)])
    }

    // MARK: Waiting merges

    /// Held work, with what is needed to merge or discard it.
    struct WaitingMergeRecord: Equatable, Sendable {
        var merge: WaitingMerge
        /// The task's own folder, as the persona saw it, and the top of its copy.
        var folder: String
        var worktreeRoot: String
        /// What was checked out in the King's folder when the task began, as recorded.
        var startedFrom: String?
        /// The held work the task's copy was made from, if any, as recorded.
        var builtOn: String? = nil
    }

    /// Holds a task's work for the King's word, or says again what is held.
    /// The task must be on record, with its branch and copy.
    func saveWaitingMerge(
        delegationID: String, orderID: String, commit: String, files: [ChangedFile], checked: [String], notChecked: [String],
        at date: Date
    ) throws {
        let encoder = JSONEncoder()
        func json(_ value: some Encodable) throws -> SQLiteValue { .text(String(decoding: try encoder.encode(value), as: UTF8.self)) }
        try database.execute(
            """
            INSERT INTO waiting_merges (delegation_id, order_id, commit_id, files, checked, not_checked, problem, created_at)
            VALUES (?, ?, ?, ?, ?, ?, NULL, ?)
            ON CONFLICT(delegation_id) DO UPDATE SET
                commit_id = excluded.commit_id, files = excluded.files, checked = excluded.checked,
                not_checked = excluded.not_checked, problem = NULL
            """,
            [
                .text(delegationID), .text(orderID), .text(commit), try json(files), try json(checked), try json(notChecked),
                .real(date.timeIntervalSinceReferenceDate),
            ])
    }

    /// What held work changes, told again.
    func setWaitingMergeFiles(_ files: [ChangedFile], forDelegation id: String) throws {
        let text = String(decoding: try JSONEncoder().encode(files), as: UTF8.self)
        try database.execute("UPDATE waiting_merges SET files = ? WHERE delegation_id = ?", [.text(text), .text(id)])
    }

    /// Why the last try to merge held work did not go through, or `nil` to forget it.
    func setMergeProblem(_ problem: String?, forDelegation id: String) throws {
        try database.execute("UPDATE waiting_merges SET problem = ? WHERE delegation_id = ?", [Self.value(problem), .text(id)])
    }

    /// The work is no longer held: it was merged or discarded. Its review goes with it.
    func removeWaitingMerge(delegationID id: String) throws {
        try database.transaction {
            try database.execute("DELETE FROM waiting_merges WHERE delegation_id = ?", [.text(id)])
            try database.execute("DELETE FROM merge_reviews WHERE delegation_id = ?", [.text(id)])
        }
    }

    /// Keeps the review of held work, in place of any earlier one.
    func saveMergeReview(_ review: MergeReview, forDelegation id: String) throws {
        let text = String(decoding: try JSONEncoder().encode(review), as: UTF8.self)
        try database.execute(
            "INSERT INTO merge_reviews (delegation_id, review) VALUES (?, ?) ON CONFLICT(delegation_id) DO UPDATE SET review = excluded.review",
            [.text(id), .text(text)])
    }

    /// The review of each piece of held work that has one, by task id.
    func mergeReviews() throws -> [String: MergeReview] {
        let decoder = JSONDecoder()
        var reviews: [String: MergeReview] = [:]
        for row in try database.query("SELECT delegation_id, review FROM merge_reviews") {
            guard let id = row[0].string, let text = row[1].string,
                let review = try? decoder.decode(MergeReview.self, from: Data(text.utf8))
            else { continue }
            reviews[id] = review
        }
        return reviews
    }

    /// Every piece of held work, oldest first.
    func waitingMerges() throws -> [WaitingMergeRecord] {
        let decoder = JSONDecoder()
        func decoded<T: Decodable>(_ value: SQLiteValue, as type: T.Type) -> T? {
            value.string.flatMap { try? decoder.decode(T.self, from: Data($0.utf8)) }
        }
        return try database.query(
            """
            SELECT \(Self.delegationColumns), delegations.worktree_root, delegations.started_from, orders.workspace_path,
                orders.text, waiting_merges.commit_id, waiting_merges.files, waiting_merges.checked,
                waiting_merges.not_checked, waiting_merges.problem, waiting_merges.created_at, delegations.built_on
            FROM waiting_merges
                JOIN delegations ON delegations.id = waiting_merges.delegation_id
                JOIN orders ON orders.id = delegations.order_id
            ORDER BY waiting_merges.created_at, waiting_merges.rowid
            """
        ).compactMap { row in
            guard let delegation = Self.delegation(from: row), let branch = delegation.branch, let folder = delegation.folder,
                let root = row[16].string, let workspace = row[18].string, let orderText = row[19].string,
                let commit = row[20].string, let created = row[25].double
            else { return nil }
            return WaitingMergeRecord(
                merge: WaitingMerge(
                    delegationID: delegation.id, orderID: delegation.orderID, persona: delegation.persona,
                    summary: delegation.summary, orderText: orderText, why: delegation.result ?? "", workspacePath: workspace,
                    branch: branch, commit: commit, files: decoded(row[21], as: [ChangedFile].self) ?? [],
                    checked: decoded(row[22], as: [String].self) ?? [], notChecked: decoded(row[23], as: [String].self) ?? [],
                    problem: row[24].string, createdAt: Date(timeIntervalSinceReferenceDate: created)),
                folder: folder, worktreeRoot: root, startedFrom: row[17].string, builtOn: row[26].string)
        }
    }

    /// One task, as it is on record.
    func delegation(id: String) throws -> Delegation? {
        try database.query("SELECT \(Self.delegationColumns) FROM delegations WHERE id = ?", [.text(id)]).first
            .flatMap(Self.delegation(from:))
    }

    // MARK: Accounts

    /// An account the King added. The ordinary ones are never stored.
    struct AccountRecord: Equatable, Sendable {
        var id: String
        var backend: BackendID
        var label: String
        var configPath: String
        var createdAt: Date
    }

    func addedAccounts() throws -> [AccountRecord] {
        try database.query("SELECT id, backend, label, config_path, created_at FROM accounts ORDER BY created_at, rowid")
            .compactMap { row in
                guard let id = row[0].string, let backend = row[1].string, let label = row[2].string,
                    let path = row[3].string, let created = row[4].double
                else { return nil }
                return AccountRecord(
                    id: id, backend: BackendID(backend), label: label, configPath: path,
                    createdAt: Date(timeIntervalSinceReferenceDate: created))
            }
    }

    func save(_ account: AccountRecord) throws {
        try database.execute(
            "INSERT INTO accounts (id, backend, label, config_path, created_at) VALUES (?, ?, ?, ?, ?)",
            [
                .text(account.id), .text(account.backend.rawValue), .text(account.label), .text(account.configPath),
                .real(account.createdAt.timeIntervalSinceReferenceDate),
            ])
    }

    func removeAccount(id: String) throws {
        try database.transaction {
            try database.execute("DELETE FROM accounts WHERE id = ?", [.text(id)])
            try database.execute("DELETE FROM account_usage WHERE account_id = ?", [.text(id)])
            try database.execute("DELETE FROM account_windows WHERE account_id = ?", [.text(id)])
        }
    }

    /// What is known of one account's allowance.
    struct AccountUsage: Equatable, Sendable {
        var room: Double?
        var resetsAt: Date?
        var measuredAt: Date?
        var coolingUntil: Date?
        var lastUsedAt: Date?
        var session: AllowanceWindow?
        var week: AllowanceWindow?
        var onExtraUsage = false
    }

    func accountUsage() throws -> [String: AccountUsage] {
        var usage: [String: AccountUsage] = [:]
        for row in try database.query(
            "SELECT account_id, room, resets_at, measured_at, cooling_until, last_used_at FROM account_usage")
        {
            guard let id = row[0].string else { continue }
            func date(_ value: SQLiteValue) -> Date? { value.double.map(Date.init(timeIntervalSinceReferenceDate:)) }
            usage[id] = AccountUsage(
                room: row[1].double, resetsAt: date(row[2]), measuredAt: date(row[3]), coolingUntil: date(row[4]),
                lastUsedAt: date(row[5]))
        }
        for row in try database.query(
            """
            SELECT account_id, session_used, session_resets_at, session_length, week_used, week_resets_at, week_length,
                on_extra_usage FROM account_windows
            """)
        {
            guard let id = row[0].string, usage[id] != nil else { continue }
            func window(_ at: Int) -> AllowanceWindow? {
                row[at].double.map {
                    AllowanceWindow(
                        used: $0, resetsAt: row[at + 1].double.map(Date.init(timeIntervalSinceReferenceDate:)),
                        length: row[at + 2].double)
                }
            }
            usage[id]?.session = window(1)
            usage[id]?.week = window(4)
            usage[id]?.onExtraUsage = row[7].double == 1
        }
        return usage
    }

    func save(_ usage: AccountUsage, forAccount id: String) throws {
        try database.execute(
            """
            INSERT INTO account_usage (account_id, room, resets_at, measured_at, cooling_until, last_used_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(account_id) DO UPDATE SET room = excluded.room, resets_at = excluded.resets_at,
                measured_at = excluded.measured_at, cooling_until = excluded.cooling_until,
                last_used_at = excluded.last_used_at
            """,
            [
                .text(id), usage.room.map { .real($0) } ?? .null, Self.value(usage.resetsAt), Self.value(usage.measuredAt),
                Self.value(usage.coolingUntil), Self.value(usage.lastUsedAt),
            ])
        func values(_ window: AllowanceWindow?) -> [SQLiteValue] {
            [window.map { .real($0.used) } ?? .null, Self.value(window?.resetsAt), window?.length.map { .real($0) } ?? .null]
        }
        try database.execute(
            """
            INSERT OR REPLACE INTO account_windows (account_id, session_used, session_resets_at, session_length, week_used,
                week_resets_at, week_length, on_extra_usage)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(id)] + values(usage.session) + values(usage.week) + [.integer(usage.onExtraUsage ? 1 : 0)])
    }

    // MARK: Tools used

    /// Records which tool and model a step of an order runs on, unless its
    /// last record says the same. Returns whether it was recorded.
    func save(_ use: ToolUse) throws -> Bool {
        let last = try database.query(
            """
            SELECT backend, model FROM tool_uses WHERE order_id = ? AND persona = ? AND delegation_id IS ?
            ORDER BY at DESC, rowid DESC LIMIT 1
            """, [.text(use.orderID), .text(use.persona.rawValue), Self.value(use.delegationID)]
        ).first
        if let last, last[0].string == use.backend.rawValue, last[1].string == use.model { return false }
        try database.execute(
            """
            INSERT INTO tool_uses (order_id, delegation_id, persona, backend, model, switched_from, switch_reason, at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(use.orderID), Self.value(use.delegationID), .text(use.persona.rawValue), .text(use.backend.rawValue),
                Self.value(use.model), Self.value(use.switchedFrom?.rawValue), Self.value(use.switchReason?.rawValue),
                .real(use.at.timeIntervalSinceReferenceDate),
            ])
        return true
    }

    private static func toolUse(from row: [SQLiteValue]) -> ToolUse? {
        guard let orderID = row[0].string, let persona = row[1].string.flatMap(PersonaID.init(rawValue:)),
            let backend = row[3].string, let at = row[7].double
        else { return nil }
        return ToolUse(
            orderID: orderID, persona: persona, delegationID: row[2].string, backend: BackendID(backend), model: row[4].string,
            switchedFrom: row[5].string.map(BackendID.init(rawValue:)),
            switchReason: row[6].string.flatMap(ToolUse.SwitchReason.init(rawValue:)),
            at: Date(timeIntervalSinceReferenceDate: at))
    }

    // MARK: Handoff briefs

    /// What a session that starts fresh in place of another is told of the
    /// work so far. See `HandoffBrief`.
    struct HandoffRecord: Equatable, Sendable {
        var id: String
        var orderID: String
        /// The task it is for. `nil` for MANTRI's conversation in a folder.
        var delegationID: String?
        var workspacePath: String
        var fromBackend: BackendID?
        var fromAccount: String?
        var toBackend: BackendID
        var toAccount: String
        /// Why the session could not be continued, in a few words.
        var reason: String
        var text: String
        var createdAt: Date
        /// When a session started with it. `nil` until then.
        var consumedAt: Date?
    }

    func save(_ brief: HandoffRecord) throws {
        try database.execute(
            """
            INSERT INTO handoff_briefs (id, order_id, delegation_id, workspace_path, from_backend, from_account, to_backend,
                to_account, reason, text, created_at, consumed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(brief.id), .text(brief.orderID), Self.value(brief.delegationID), .text(brief.workspacePath),
                Self.value(brief.fromBackend?.rawValue), Self.value(brief.fromAccount), .text(brief.toBackend.rawValue),
                .text(brief.toAccount), .text(brief.reason), .text(brief.text),
                .real(brief.createdAt.timeIntervalSinceReferenceDate), Self.value(brief.consumedAt),
            ])
    }

    func markHandoffConsumed(id: String, at date: Date) throws {
        try database.execute(
            "UPDATE handoff_briefs SET consumed_at = ? WHERE id = ? AND consumed_at IS NULL",
            [.real(date.timeIntervalSinceReferenceDate), .text(id)])
    }

    /// Every brief written under one order, oldest first.
    func handoffBriefs(orderID: String) throws -> [HandoffRecord] {
        try database.query(
            """
            SELECT id, order_id, delegation_id, workspace_path, from_backend, from_account, to_backend, to_account, reason,
                text, created_at, consumed_at
            FROM handoff_briefs WHERE order_id = ? ORDER BY created_at, rowid
            """, [.text(orderID)]
        ).compactMap { row in
            guard let id = row[0].string, let orderID = row[1].string, let workspace = row[3].string,
                let to = row[6].string, let toAccount = row[7].string, let reason = row[8].string, let text = row[9].string,
                let created = row[10].double
            else { return nil }
            return HandoffRecord(
                id: id, orderID: orderID, delegationID: row[2].string, workspacePath: workspace,
                fromBackend: row[4].string.map(BackendID.init(rawValue:)), fromAccount: row[5].string, toBackend: BackendID(to),
                toAccount: toAccount, reason: reason, text: text, createdAt: Date(timeIntervalSinceReferenceDate: created),
                consumedAt: row[11].double.map(Date.init(timeIntervalSinceReferenceDate:)))
        }
    }

    private func loadOrders(where condition: String, _ arguments: [SQLiteValue] = []) throws -> [Order] {
        try database.query(
            "SELECT id, text, workspace_path, status, created_at, ended_at, failure, follow_up_of FROM orders \(condition) "
                + "ORDER BY created_at, rowid",
            arguments
        ).compactMap { row in
            guard
                let id = row[0].string, let text = row[1].string, let workspace = row[2].string,
                let status = row[3].string.flatMap(OrderStatus.init(rawValue:)), let createdAt = row[4].double
            else { return nil }
            return Order(
                id: id, text: text, workspacePath: workspace, status: status,
                createdAt: Date(timeIntervalSinceReferenceDate: createdAt),
                endedAt: row[5].double.map(Date.init(timeIntervalSinceReferenceDate:)), failure: row[6].string,
                followUpOf: row[7].string)
        }
    }

    /// The columns `delegation(from:)` reads, in the order it reads them.
    private static let delegationColumns = [
        "id", "order_id", "persona", "summary", "brief", "status", "result", "started_at", "ended_at",
        "folder", "branch", "outcome", "delivery", "task_key", "interrupted_at", "plan_part",
    ].map { "delegations.\($0)" }.joined(separator: ", ")

    private static func delegation(from row: [SQLiteValue]) -> Delegation? {
        guard
            let id = row[0].string, let orderID = row[1].string,
            let persona = row[2].string.flatMap(PersonaID.init(rawValue:)),
            let summary = row[3].string, let brief = row[4].string,
            let status = row[5].string.flatMap(DelegationStatus.init(rawValue:)), let startedAt = row[7].double
        else { return nil }
        let part = row[15].string.flatMap { try? JSONDecoder().decode(PlanPart.self, from: Data($0.utf8)) }
        return Delegation(
            id: id, orderID: orderID, persona: persona, summary: summary, brief: brief, status: status,
            result: row[6].string, folder: row[9].string, branch: row[10].string, outcome: row[11].string,
            startedAt: Date(timeIntervalSinceReferenceDate: startedAt),
            endedAt: row[8].double.map(Date.init(timeIntervalSinceReferenceDate:)),
            key: row[13].string,
            delivery: row[12].string.flatMap { try? JSONDecoder().decode(Delivery.self, from: Data($0.utf8)) },
            interruptedAt: row[14].double.map(Date.init(timeIntervalSinceReferenceDate:)),
            partOf: part?.partOf, waitsFor: part?.waitsFor)
    }

    private static func value(_ date: Date?) -> SQLiteValue {
        date.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null
    }

    private static func value(_ text: String?) -> SQLiteValue {
        text.map { .text($0) } ?? .null
    }
}

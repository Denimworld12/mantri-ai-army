import CourtContract
import Foundation

/// What the King set once: each working folder's standing directions, with
/// every change to them, whether a folder's own rules are given to its
/// tasks, and the King's saved orders.
///
/// The tables are made when missing rather than by a numbered migration, as
/// `account_windows` is, so they take no schema version that other work may
/// want; a build without them leaves them alone.
extension CourtStore {
    func addStanding() throws {
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS directions (
                id TEXT PRIMARY KEY,
                folder TEXT NOT NULL,
                text TEXT NOT NULL,
                created_at REAL NOT NULL,
                changed_at REAL NOT NULL,
                removed_at REAL
            )
            """)
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS direction_changes (
                direction_id TEXT NOT NULL,
                folder TEXT NOT NULL,
                kind TEXT NOT NULL,
                text TEXT NOT NULL,
                before TEXT,
                at REAL NOT NULL
            )
            """)
        try database.execute("CREATE INDEX IF NOT EXISTS direction_changes_by_folder ON direction_changes(folder, at)")
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS order_templates (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                text TEXT NOT NULL,
                created_at REAL NOT NULL,
                changed_at REAL NOT NULL
            )
            """)
    }

    // MARK: Directions

    /// The directions in force in the folder at `path`, oldest first.
    func directions(in path: String) throws -> [Direction] {
        try database.query(
            "SELECT id, text, created_at, changed_at FROM directions WHERE folder = ? AND removed_at IS NULL ORDER BY created_at, rowid",
            [.text(path)]
        ).compactMap { row in
            guard let id = row[0].string, let text = row[1].string, let created = row[2].double, let changed = row[3].double
            else { return nil }
            return Direction(
                id: id, text: text, createdAt: Date(timeIntervalSinceReferenceDate: created),
                changedAt: Date(timeIntervalSinceReferenceDate: changed))
        }
    }

    /// The last `limit` changes to the folder's directions, oldest first.
    func directionHistory(in path: String, limit: Int = DirectionLimits.history) throws -> [DirectionChange] {
        let newestFirst = try database.query(
            """
            SELECT direction_id, kind, text, before, at FROM direction_changes WHERE folder = ?
            ORDER BY at DESC, rowid DESC LIMIT ?
            """,
            [.text(path), .integer(Int64(limit))]
        ).compactMap { row -> DirectionChange? in
            guard let id = row[0].string, let kind = row[1].string.flatMap(DirectionChange.Kind.init(rawValue:)),
                let text = row[2].string, let at = row[4].double
            else { return nil }
            return DirectionChange(
                directionID: id, kind: kind, text: text, before: row[3].string, at: Date(timeIntervalSinceReferenceDate: at))
        }
        return Array(newestFirst.reversed())
    }

    func addDirection(_ direction: Direction, in path: String) throws {
        try database.transaction {
            try database.execute(
                "INSERT INTO directions (id, folder, text, created_at, changed_at) VALUES (?, ?, ?, ?, ?)",
                [
                    .text(direction.id), .text(path), .text(direction.text),
                    .real(direction.createdAt.timeIntervalSinceReferenceDate),
                    .real(direction.changedAt.timeIntervalSinceReferenceDate),
                ])
            try noteChange(DirectionChange(directionID: direction.id, kind: .added, text: direction.text, at: direction.createdAt), in: path)
        }
    }

    /// Changes the words of a direction in force. Returns `false` when there is none with that id in the folder.
    func changeDirection(id: String, to text: String, at date: Date, in path: String) throws -> Bool {
        guard let before = try directions(in: path).first(where: { $0.id == id }) else { return false }
        try database.transaction {
            try database.execute(
                "UPDATE directions SET text = ?, changed_at = ? WHERE id = ?",
                [.text(text), .real(date.timeIntervalSinceReferenceDate), .text(id)])
            try noteChange(DirectionChange(directionID: id, kind: .changed, text: text, before: before.text, at: date), in: path)
        }
        return true
    }

    /// Takes a direction out of force. Returns `false` when there is none in force with that id in the folder.
    func removeDirection(id: String, at date: Date, in path: String) throws -> Bool {
        guard let gone = try directions(in: path).first(where: { $0.id == id }) else { return false }
        try database.transaction {
            try database.execute(
                "UPDATE directions SET removed_at = ? WHERE id = ?", [.real(date.timeIntervalSinceReferenceDate), .text(id)])
            try noteChange(DirectionChange(directionID: id, kind: .removed, text: gone.text, at: date), in: path)
        }
        return true
    }

    /// Writes one change, and lets the oldest go beyond `DirectionLimits.history`.
    private func noteChange(_ change: DirectionChange, in path: String) throws {
        try database.execute(
            "INSERT INTO direction_changes (direction_id, folder, kind, text, before, at) VALUES (?, ?, ?, ?, ?, ?)",
            [
                .text(change.directionID), .text(path), .text(change.kind.rawValue), .text(change.text),
                change.before.map { .text($0) } ?? .null, .real(change.at.timeIntervalSinceReferenceDate),
            ])
        try database.execute(
            """
            DELETE FROM direction_changes WHERE folder = ? AND rowid NOT IN (
                SELECT rowid FROM direction_changes WHERE folder = ? ORDER BY at DESC, rowid DESC LIMIT ?)
            """,
            [.text(path), .text(path), .integer(Int64(DirectionLimits.history))])
    }

    // MARK: The folder's own rules

    private static func folderRulesKey(_ path: String) -> String { "rules.give:\(path)" }

    /// Whether the folder at `path` gives its own rules to its tasks: only
    /// once the King has trusted it. `nil` when the King has not answered for it.
    func givesFolderRules(in path: String) throws -> Bool? {
        try setting(Self.folderRulesKey(path)).map { $0 == "on" }
    }

    func setGivesFolderRules(_ gives: Bool, in path: String) throws {
        try setSetting(Self.folderRulesKey(path), gives ? "on" : "off")
    }

    private static func stepModeKey(_ path: String) -> String { "steps.mode:\(path)" }

    /// Whether the folder at `path` asks before every step, or runs the safe
    /// ones by itself. Asks every time unless the King chose otherwise there.
    func stepMode(in path: String) throws -> StepMode {
        try setting(Self.stepModeKey(path)).flatMap(StepMode.init(rawValue:)) ?? .askEveryTime
    }

    func setStepMode(_ mode: StepMode, in path: String) throws {
        try setSetting(Self.stepModeKey(path), mode == .askEveryTime ? nil : mode.rawValue)
    }

    private static func stepRuleKey(_ kind: GitHubAction.Kind, _ path: String) -> String { "steps.rule:\(kind.rawValue):\(path)" }

    /// The folder at `path`'s switch for each kind of step that is not `.asks`, by kind.
    func stepRules(in path: String) throws -> [String: StepRule] {
        var rules: [String: StepRule] = [:]
        for kind in GitHubAction.Kind.allCases {
            if let rule = try setting(Self.stepRuleKey(kind, path)).flatMap(StepRule.init(rawValue:)), rule != .asks {
                rules[kind.rawValue] = rule
            }
        }
        return rules
    }

    func setStepRule(_ rule: StepRule, for kind: GitHubAction.Kind, in path: String) throws {
        try setSetting(Self.stepRuleKey(kind, path), rule == .asks ? nil : rule.rawValue)
    }

    private static func decisionModeKey(_ path: String) -> String { "decisions.mode:\(path)" }

    /// How the folder at `path` answers its court members' questions. Asks the King unless the King chose otherwise there.
    func decisionMode(in path: String) throws -> DecisionMode {
        try setting(Self.decisionModeKey(path)).flatMap(DecisionMode.init(rawValue:)) ?? .bringToKing
    }

    func setDecisionMode(_ mode: DecisionMode, in path: String) throws {
        try setSetting(Self.decisionModeKey(path), mode == .bringToKing ? nil : mode.rawValue)
    }

    // MARK: Saved orders

    /// Every saved order, by name.
    func templates() throws -> [OrderTemplate] {
        try database.query("SELECT id, name, text, created_at, changed_at FROM order_templates").compactMap { row in
            guard let id = row[0].string, let name = row[1].string, let text = row[2].string, let created = row[3].double,
                let changed = row[4].double
            else { return nil }
            return OrderTemplate(
                id: id, name: name, text: text, createdAt: Date(timeIntervalSinceReferenceDate: created),
                changedAt: Date(timeIntervalSinceReferenceDate: changed))
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.createdAt < $1.createdAt : order == .orderedAscending
        }
    }

    /// Writes a saved order as it now stands: when it is saved, and again when it is changed.
    func save(_ template: OrderTemplate) throws {
        try database.execute(
            """
            INSERT INTO order_templates (id, name, text, created_at, changed_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, text = excluded.text, changed_at = excluded.changed_at
            """,
            [
                .text(template.id), .text(template.name), .text(template.text),
                .real(template.createdAt.timeIntervalSinceReferenceDate), .real(template.changedAt.timeIntervalSinceReferenceDate),
            ])
    }

    func removeTemplate(id: String) throws {
        try database.execute("DELETE FROM order_templates WHERE id = ?", [.text(id)])
    }
}

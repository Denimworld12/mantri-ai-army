import Foundation

// MARK: - What the King set once

/// What the King set once and the court keeps to: the working folder's
/// standing directions, with their history; the folder's own rules, as the
/// court last found them; and the King's saved orders. Sent whole, in the
/// snapshot and in `standingChanged`, whenever any of it changes or another
/// folder is chosen.
public struct Standing: Codable, Sendable, Hashable {
    /// The working folder's directions in force, oldest first. Empty when no folder is chosen.
    public var directions: [Direction]
    /// Every change to the working folder's directions, oldest first, up to `DirectionLimits.history`.
    public var history: [DirectionChange]
    /// What the court found of the working folder's own rules. `nil` when no folder is chosen.
    public var folderRules: FolderRules?
    /// The King's saved orders, in every folder, by name.
    public var templates: [OrderTemplate]
    /// Whether the working folder asks before every step the app runs for a
    /// member, or lets the safe ones run by themselves. `.askEveryTime` until
    /// the King chooses otherwise for the folder; Auto runs nothing in a
    /// folder the King has not trusted (`FolderRules.given`).
    public var stepMode: StepMode
    /// The working folder's switch for each kind of step, by
    /// `GitHubAction.Kind` raw value. A kind not here is `.asks`.
    public var stepRules: [String: StepRule]
    /// How the working folder's court members' questions are answered.
    public var decisionMode: DecisionMode

    public init(
        directions: [Direction] = [], history: [DirectionChange] = [], folderRules: FolderRules? = nil,
        templates: [OrderTemplate] = [], stepMode: StepMode = .askEveryTime, stepRules: [String: StepRule] = [:],
        decisionMode: DecisionMode = .bringToKing
    ) {
        self.directions = directions
        self.history = history
        self.folderRules = folderRules
        self.templates = templates
        self.stepMode = stepMode
        self.stepRules = stepRules
        self.decisionMode = decisionMode
    }

    /// The working folder's switch for one kind of step.
    public func rule(for kind: GitHubAction.Kind) -> StepRule { stepRules[kind.rawValue] ?? .asks }
}

// MARK: - Steps that run by themselves

/// How a working folder treats a step the app runs for a member outside the
/// court's sandbox (today, a GitHub action), chosen per folder.
///
/// - `askEveryTime`: every step waits on the King's click. The default.
/// - `autoForSafeSteps`: in a folder the King trusts, a step runs at once,
///   without a click, when it only reads, or copies a repository the King
///   named in the order into a new or empty folder inside the working folder.
///   Each one is written in the task's activity with the exact command.
///   Every other step still waits on the click: making anything on GitHub,
///   a repository the King did not name, and every step in a folder the King
///   has not trusted. What cannot be asked for at all (pushing, merging,
///   deleting) stays refused in both modes.
public enum StepMode: String, Codable, Sendable, Hashable, CaseIterable {
    case askEveryTime
    case autoForSafeSteps
}

/// The King's switch for one kind of step in a working folder.
///
/// - `asks`: the step waits on the King's click, unless the folder's
///   `StepMode` lets it run by itself. The default.
/// - `off`: the step is refused outright in this folder, whatever the mode;
///   the member is told the King switched it off.
/// - `runs`: the step runs without a click, in a folder the King trusts. Only
///   a step that reads (`GitHubAction.Kind.onlyReads`) can be set to run;
///   one that copies or makes something keeps asking.
public enum StepRule: String, Codable, Sendable, Hashable, CaseIterable {
    case asks
    case off
    case runs
}

/// How far the King's click on a waiting step reaches.
///
/// - `once`: it runs this one step. The default.
/// - `thisTask`: it runs this step, and every later step of the same kind
///   the same task asks for runs without a click, until the task ends.
/// - `thisFolder`: it runs this step, and sets the kind's `StepRule` to
///   `runs` in the order's folder, which must be trusted: a standing word,
///   taken back in Settings, Working folder.
///
/// Only a step that reads can be given more than `once`.
public enum ApprovalScope: String, Codable, Sendable, Hashable, CaseIterable {
    case once
    case thisTask
    case thisFolder
}

/// How a working folder's court members' questions (`ask`) are answered.
///
/// - `bringToKing`: every question waits on the King's answer. The default.
/// - `takeRecommended`: a question is answered at once with the option the
///   member marked recommended (or else its default) for each part; one with
///   a part that has neither waits on the King. The answer is on the card.
/// - `leaveToMember`: the member is told at once to choose as it judges
///   best and to say in its report what it chose.
///
/// A plan (`propose`) waits on the King in every mode.
public enum DecisionMode: String, Codable, Sendable, Hashable, CaseIterable {
    case bringToKing
    case takeRecommended
    case leaveToMember
}

// MARK: - Directions

/// One of the King's standing directions for a working folder, such as
/// "Use pnpm, never npm". MANTRI is given every direction in force with each
/// order, and every task with its brief, so the King says it once.
public struct Direction: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var text: String
    public var createdAt: Date
    /// When its words last changed; `createdAt` until they do.
    public var changedAt: Date

    public init(id: String, text: String, createdAt: Date, changedAt: Date) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.changedAt = changedAt
    }
}

/// One change to a folder's directions, kept so the King can see what was
/// asked of the court, and when, after the words have changed.
public struct DirectionChange: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case added, changed, removed
    }

    public var directionID: String
    public var kind: Kind
    /// The direction's words after the change; for one removed, the words it had.
    public var text: String
    /// For a change of words, what they were before.
    public var before: String?
    public var at: Date

    public init(directionID: String, kind: Kind, text: String, before: String? = nil, at: Date) {
        self.directionID = directionID
        self.kind = kind
        self.text = text
        self.before = before
        self.at = at
    }
}

/// How much the court keeps of directions.
public enum DirectionLimits {
    /// Characters in one direction.
    public static let length = 2_000
    /// Directions in force in one folder.
    public static let count = 40
    /// Changes kept, and sent, for one folder: the oldest go first.
    public static let history = 200
}

// MARK: - The folder's own rules

/// What the court found of a working folder's own rules: the instruction
/// files at its top (such as `AGENTS.md` or `CLAUDE.md`) and the skills kept
/// in it. The court's members are kept from reading these by themselves, on
/// every tool, so that a persona's instructions are the court's. A folder's
/// rules are words from outside the court: a folder cloned from elsewhere can
/// use them to steer its members. So the court gives each task the rules with
/// its brief, the same on every tool, only in a folder the King has trusted
/// after being shown them; in every other folder they are not given.
public struct FolderRules: Codable, Sendable, Hashable {
    /// The rules files found, in the order they are given.
    public var files: [RulesFile]
    /// The skills found, by name.
    public var skills: [FolderSkill]
    /// Whether each task in the folder is given them: only once the King has trusted the folder.
    public var given: Bool
    /// Whether the King has answered for this folder, either way. While not,
    /// and something was found, the window asks once.
    public var isDecided: Bool
    public var checkedAt: Date

    public init(
        files: [RulesFile] = [], skills: [FolderSkill] = [], given: Bool = false, isDecided: Bool = false, checkedAt: Date
    ) {
        self.files = files
        self.skills = skills
        self.given = given
        self.isDecided = isDecided
        self.checkedAt = checkedAt
    }

    /// Whether anything was found to give.
    public var isEmpty: Bool { files.isEmpty && skills.isEmpty }
}

/// A rules file at the top of a working folder.
public struct RulesFile: Codable, Sendable, Hashable {
    /// From the top of the folder, such as `AGENTS.md`.
    public var path: String
    /// Characters in the file.
    public var characters: Int
    /// The file is longer than a task is given: it gets the first `FolderRulesLimits.fileLength`.
    public var isCut: Bool
    /// The words a task would be given, so the King can read them before trusting the folder.
    public var text: String

    public init(path: String, characters: Int, isCut: Bool = false, text: String = "") {
        self.path = path
        self.characters = characters
        self.isCut = isCut
        self.text = text
    }
}

/// A skill kept in a working folder: a folder with a `SKILL.md` that says
/// what it is for. A task is told of each, and reads one when its work comes up.
public struct FolderSkill: Codable, Sendable, Hashable {
    public var name: String
    /// What the skill says it is for; empty when it says nothing.
    public var summary: String
    /// Its `SKILL.md`, from the top of the folder.
    public var path: String

    public init(name: String, summary: String, path: String) {
        self.name = name
        self.summary = summary
        self.path = path
    }
}

/// How much of a folder's rules a task is given.
public enum FolderRulesLimits {
    /// Characters of one rules file.
    public static let fileLength = 20_000
    /// Skills named.
    public static let skills = 30
}

// MARK: - Saved orders

/// An order the King saved to give again, such as a weekly check. Using one
/// puts its words in the order box to look over; nothing is given by itself.
public struct OrderTemplate: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var text: String
    public var createdAt: Date
    public var changedAt: Date

    public init(id: String, name: String, text: String, createdAt: Date, changedAt: Date) {
        self.id = id
        self.name = name
        self.text = text
        self.createdAt = createdAt
        self.changedAt = changedAt
    }
}

/// How much the court keeps of saved orders.
public enum TemplateLimits {
    /// Characters in a name.
    public static let name = 80
    /// Characters in an order's words.
    public static let text = 20_000
    /// Saved orders in all.
    public static let count = 100
}

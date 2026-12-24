import Foundation

/// The Court Contract: every shape that crosses the seam between a client
/// (the Mac window today, a phone or Windows shell later) and the core.
///
/// Everything here is plain `Codable` data so the same shapes can travel over
/// a wire unchanged. Bump `version` whenever a shape changes incompatibly.
public enum CourtContract {
    /// The one place the number is kept: nothing else in the tree repeats it.
    /// Raise it once for each change that lands, even when two branches were
    /// written against the same number, so no two changes share one.
    /// 7 main; 8 GitHub Copilot; 9 the tool each step ran on; 10 replies on a
    /// card and held merges; 11 questions and plans; 12 GitHub actions and
    /// sign-ins from the window; 13 held work built on held work
    /// (`WaitingMerge.builtOn`); 14 the order MANTRI's turn is on
    /// (`PersonaState.orderID`); 15 the question a report ends on
    /// (`Report.asks`); 16 how a task's work was delivered
    /// (`Delegation.delivery`) and held work's changes read line by line
    /// (`readHeldChanges`); 17 a folder's directions, rules and trust, and safe steps that run by
    /// themselves (`CourtState.standing`, `GitHubAction.ranByItself`); 18 plan steps only the
    /// King can do, what each waits for, and those to look at closely (`PlanStep.byKing`,
    /// `after`, `careful`); 19 replies shown as they are written (`CourtEvent.replyWriting`,
    /// `BackendAbilities.streamsReplies`); 20 a switch per step, how far a click reaches, and how
    /// questions are answered (`Standing.stepRules`, `Standing.decisionMode`, `ApprovalScope`,
    /// `GitHubAction.ranBecause`, `QuestionAnswer.byItself`); 21 the files sent with an order
    /// (`OrderRecord.attachments`, `AttachmentInfo`, `loadAttachment`, `attachmentsKept`, `attachmentLoaded`);
    /// 22 an order set aside and taken up again (`OrderStatus.setAside`, `setOrderAside`, `takeUpOrder`);
    /// 23 task keys and the task's record actions (`Delegation.key`, `closeTaskAsDone`, `retryTask`);
    /// 24 ACHARYA's review of held work before a merge, and the folder's rule that waits for it
    /// (`WaitingMerge.review`, `WaitingMerge.awaitsReview`, `MergeReview`, `CourtSnapshot.reviewsBeforeMerging`,
    /// `reviewWork`, `stopReview`, `setReviewBeforeMerging`, `mergeWithoutReview`, `reviewBeforeMergingChanged`);
    /// 25 interrupting a task's turn (`CourtCommand.interruptTask`, `Delegation.interruptedAt`);
    /// 26 tasks waiting for a sign-in, words held for a task, tasks waiting to be tried again, and what
    /// the King means by stopping a task (`CourtSnapshot.signInWaits`, `heldWords`, `retryingTaskIDs`,
    /// `SignInWait`, `HeldWords`, `TaskStopIntent`, `stopTask(intent:)`, `keepWaiting`, `moveTask`,
    /// `signInWaitsChanged`, `heldWordsChanged`, `retryingTasksChanged`); 27 an approved plan's steps
    /// given out as tasks that wait on each other (`DelegationStatus.waiting`, `Delegation.partOf`,
    /// `Delegation.waitsFor`, `startWaitingTask`, and `stopTask` dropping a step before it starts);
    /// 28 a task's timeline lanes (`TimeLane`, `Activity.lane`); 29 held tasks and a task's processes
    /// (`StuckTask`, `stuckTasksChanged`, `waitOnStuckTask`, `SwitchReason.keptFailing`, `TaskProcesses`,
    /// `readTaskProcesses`, `endTaskProcesses`, `taskProcessesRead`);
    /// 30 kept work put back on a Merge card (`KeptWorktree.mergeable`, `putBackOnMergeCard`);
    /// 31 tasks waiting for room on this Mac (`RoomWait`, `CourtSnapshot.roomWaits`, `roomWaitsChanged`,
    /// `startWithoutRoom`);
    /// 32 the records kept and cleared, and the account MANTRI and the members go to first (`setKeepFor`,
    /// `keepForChanged`, `CourtSnapshot.keepForDays`, `deleteAllContent`, `resetEverything`, `courtReset`,
    /// `AccountUse`, `chooseAccount`, `BackendStatus.accountForMantri`, `BackendStatus.accountForMembers`);
    /// 33 a question about one part of its card's words, and new wording it proposes
    /// (`QuestionItem.section`, `QuestionItem.rewording`, `Rewording`);
    /// 34 taking back an order just given (`CourtCommand.takeBackOrder`, `CourtContract.takeBackSeconds`).
    public static let version = 34

    /// How many seconds after it is given an order may be taken back (`CourtCommand.takeBackOrder`).
    public static let takeBackSeconds: TimeInterval = 10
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
    /// The order the line is about, when it is about one: for MANTRI, the
    /// order its turn is on. `nil` between turns and for the other members.
    public var orderID: String?

    public var id: PersonaID { persona }

    public init(persona: PersonaID, status: PersonaStatus, detail: String, since: Date, orderID: String? = nil) {
        self.persona = persona
        self.status = status
        self.detail = detail
        self.since = since
        self.orderID = orderID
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
    /// The King set it aside to come back to later. Nothing of it is at
    /// work, but each of its tasks keeps its own copy of the folder and its
    /// conversation, and goes on from there when the King takes it up again.
    case setAside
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
    /// The order this one follows up: the King answered that order's card
    /// after it ended. `nil` for an order given in the order box.
    public var followUpOf: String?

    public init(
        id: String, text: String, workspacePath: String, status: OrderStatus,
        createdAt: Date, endedAt: Date? = nil, failure: String? = nil, followUpOf: String? = nil
    ) {
        self.id = id
        self.text = text
        self.workspacePath = workspacePath
        self.status = status
        self.createdAt = createdAt
        self.endedAt = endedAt
        self.failure = failure
        self.followUpOf = followUpOf
    }
}

public enum DelegationStatus: String, Codable, Sendable {
    case running, completed, failed, stopped
    /// Given out but not started: one part of an approved plan, it starts by
    /// itself once every task in `Delegation.waitsFor` has been merged.
    case waiting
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
    /// The task's short name for the King, such as `ALM-12`: its working
    /// folder's letters and how many tasks that folder has been given, this
    /// one included. Given once and never given again, even when its order
    /// is deleted. See `TaskKey`. `nil` for a task the court has not named.
    public var key: String?
    /// How its finished work was delivered, once it was merged or kept
    /// aside. `nil` while it is at work or waits for the King's word, for a
    /// task that changed nothing, and for one from before this was recorded.
    public var delivery: Delivery?
    /// When the King interrupted the task's turn, while it waits for the
    /// King's word with no session at work. `nil` when it is not
    /// interrupted. See `CourtCommand.interruptTask`.
    public var interruptedAt: Date?
    /// The task whose approved plan this task is one part of. `nil` for a
    /// task MANTRI gave out.
    public var partOf: String?
    /// The tasks of the same plan this one waits for, by id: it starts once
    /// each of them has been merged. Kept after it starts, as a record of
    /// what held it. `nil` or empty for a task that waited for nothing.
    public var waitsFor: [String]?

    public init(
        id: String, orderID: String, persona: PersonaID, summary: String, brief: String,
        status: DelegationStatus, result: String? = nil, folder: String? = nil, branch: String? = nil,
        outcome: String? = nil, startedAt: Date, endedAt: Date? = nil, key: String? = nil,
        delivery: Delivery? = nil, interruptedAt: Date? = nil, partOf: String? = nil, waitsFor: [String]? = nil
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
        self.key = key
        self.interruptedAt = interruptedAt
        self.delivery = delivery
        self.partOf = partOf
        self.waitsFor = waitsFor
    }
}

/// How a task's key is made: the working folder's letters, a dash, and the
/// task's number in that folder, counted from 1.
public enum TaskKey {
    /// The letters for a working folder, from its name: the first letter of
    /// each word for a name of several words (`mantri-ai-army` is `MAA`), or
    /// the first three letters of a name of one (`almanac` is `ALM`). Only
    /// the letters A to Z are used; a name with none gives `TASK`.
    public static func prefix(forFolder path: String) -> String {
        let name = (path as NSString).lastPathComponent
        // Words are split at anything but a letter or a digit, and where a small letter meets a capital.
        var words: [String] = []
        var word = ""
        var last: Character?
        for character in name {
            let isWordPart = character.isASCII && (character.isLetter || character.isNumber)
            if !isWordPart || (character.isUppercase && last?.isLowercase == true) {
                if !word.isEmpty { words.append(word) }
                word = ""
            }
            if isWordPart { word.append(character) }
            last = character
        }
        if !word.isEmpty { words.append(word) }
        let lettered = words.map { String($0.filter(\.isLetter)).uppercased() }.filter { !$0.isEmpty }
        let letters =
            lettered.count > 1
            ? String(lettered.prefix(4).compactMap(\.first))
            : String((lettered.first ?? "").prefix(3))
        return letters.isEmpty ? "TASK" : letters
    }

    /// The key of a folder's `number`th task.
    public static func key(forFolder path: String, number: Int) -> String {
        "\(prefix(forFolder: path))-\(number)"
    }
}

/// How a task's finished work was delivered: merged into the King's folder,
/// or kept on its branch, and who said so. It keeps the facts its Merge card
/// showed, so that work merged without a card can be told the same way.
public struct Delivery: Codable, Sendable, Hashable {
    public enum Way: String, Codable, Sendable {
        /// Merged into the King's folder.
        case merged
        /// Kept on its branch and not merged: the King chose not to merge
        /// it, or it could not be merged.
        case kept
    }

    public var way: Way
    /// The King's click on its Merge card decided it. `false` when the court
    /// did it on its own, in a folder that does not hold work for the King's seal.
    public var byKing: Bool
    /// The King's folder it was merged into, or was to be.
    public var workspacePath: String
    public var branch: String
    /// The tip of the branch, shortened.
    public var commit: String
    public var files: [ChangedFile]
    /// What the member said it checked, and what it said it did not. The
    /// court runs no check of its own: these are as the member stated them.
    public var checked: [String]
    public var notChecked: [String]
    public var at: Date

    public init(
        way: Way, byKing: Bool, workspacePath: String, branch: String, commit: String, files: [ChangedFile],
        checked: [String] = [], notChecked: [String] = [], at: Date
    ) {
        self.way = way
        self.byKing = byKing
        self.workspacePath = workspacePath
        self.branch = branch
        self.commit = commit
        self.files = files
        self.checked = checked
        self.notChecked = notChecked
        self.at = at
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

    /// The question the report ends on, in plain words, when it ends on one
    /// (see `ClosingQuestion`). It is worked out from the text, so it is
    /// always the question of this report and of no other.
    public var asks: String? { ClosingQuestion.of(text) }

    private enum CodingKeys: String, CodingKey { case id, orderID, text, createdAt, asks }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id), orderID: try values.decode(String.self, forKey: .orderID),
            text: try values.decode(String.self, forKey: .text), createdAt: try values.decode(Date.self, forKey: .createdAt))
    }

    /// `asks` goes with the report, so the window shows the very question the court read.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(orderID, forKey: .orderID)
        try values.encode(text, forKey: .text)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encodeIfPresent(asks, forKey: .asks)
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
    /// The King told the persona something from its task's card while it
    /// worked, straight into its session. See `CourtCommand.tellTask`.
    case told
    /// A court member asked the King something, or proposed a plan, and
    /// waits for the answer. See `CourtQuestion`.
    case asked
    /// The King answered a question or a plan. See `CourtCommand.answerQuestion`.
    case answered
    /// The King interrupted the persona's turn. See `CourtCommand.interruptTask`.
    case interrupted
    /// A tool use was refused or failed.
    case refused
    /// A note from the app itself (stall flagged, order stopped, ...).
    case note
}

/// Where a task's time goes from a line of activity on, for the task's
/// timeline, when the line's kind does not already say so. A client reads
/// most of a task's time from what its lines are (a question asked waits
/// on the King, an answer sets it to work again); the court marks the
/// lines where nothing else tells it: a pause before the task is tried
/// again, the work being brought in, and ACHARYA's review of held work.
public enum TimeLane: String, Codable, Sendable, CaseIterable {
    /// At work on the task.
    case working
    /// Waiting for the King: an answer, a word after an interruption, or
    /// a click on held work.
    case waiting
    /// ACHARYA reading held work before it is merged.
    case review
    /// Waiting its turn to run again: after an error, or while its order
    /// is set aside.
    case queued
    /// Its work being brought into the King's folder, or held there.
    case merging
}

/// One entry of live activity, attributed to the persona it belongs to.
public struct Activity: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var orderID: String
    public var persona: PersonaID
    /// The task the line belongs to, when it belongs to one. Tells apart
    /// two tasks the same persona is working on at once.
    public var delegationID: String?
    public var kind: ActivityKind
    /// May run to many lines: a command a persona ran is not shortened for
    /// display, and one too long to keep in full says where it was cut.
    public var text: String
    public var at: Date
    /// From this line on, the task's time counts in this lane, until a
    /// later line says otherwise. On a line of the order's own (no
    /// `delegationID`), it is so for every task of the order at work then.
    /// `nil` on most lines: see `TimeLane`.
    public var lane: TimeLane?

    public init(
        id: String, orderID: String, persona: PersonaID, delegationID: String? = nil, kind: ActivityKind,
        text: String, at: Date, lane: TimeLane? = nil
    ) {
        self.id = id
        self.orderID = orderID
        self.persona = persona
        self.delegationID = delegationID
        self.kind = kind
        self.text = text
        self.at = at
        self.lane = lane
    }

    private enum CodingKeys: String, CodingKey { case id, orderID, persona, delegationID, kind, text, at, lane }

    /// A lane this build does not know, from a newer sender, reads as no
    /// lane: the line still arrives, and its task's time is read from its
    /// kind, as on a line from before lanes were marked.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id), orderID: try values.decode(String.self, forKey: .orderID),
            persona: try values.decode(PersonaID.self, forKey: .persona),
            delegationID: try values.decodeIfPresent(String.self, forKey: .delegationID),
            kind: try values.decode(ActivityKind.self, forKey: .kind), text: try values.decode(String.self, forKey: .text),
            at: try values.decode(Date.self, forKey: .at), lane: try? values.decodeIfPresent(TimeLane.self, forKey: .lane))
    }
}

/// What a member has written so far of a message it is still writing, so a
/// client can show the words as they come. Never kept in the records: the
/// finished message arrives as an `Activity` of kind `said`, and the draft
/// is then over. A draft with empty `text` is over too: its message was
/// finished, or its session ended before it was.
public struct ReplyDraft: Codable, Sendable, Hashable {
    public var orderID: String
    public var persona: PersonaID
    /// The task the words belong to. `nil` for MANTRI's own words on the order.
    public var delegationID: String?
    /// Everything written so far, whole each time rather than the newest
    /// part, so a client that missed one draft loses nothing.
    public var text: String

    public init(orderID: String, persona: PersonaID, delegationID: String? = nil, text: String) {
        self.orderID = orderID
        self.persona = persona
        self.delegationID = delegationID
        self.text = text
    }
}

/// Which tool, and which model, ran one step of an order: MANTRI's part in
/// it, or one task. A step is recorded when its first session starts, and
/// again only when a later session of it runs on another tool or model.
public struct ToolUse: Codable, Sendable, Hashable {
    /// Why a step ran on a tool other than the one chosen for its member.
    public enum SwitchReason: String, Codable, Sendable {
        /// Every signed-in account of the chosen tool was at its limit.
        case limit
        /// No account of the chosen tool was signed in.
        case signedOut
        /// The chosen tool kept failing the task, and the King moved it.
        case keptFailing
        /// The chosen tool cannot confine the member's commands on this
        /// computer (native Windows).
        case notOnThisComputer
    }

    public var orderID: String
    public var persona: PersonaID
    /// The task the step is. `nil` for MANTRI's part in the order.
    public var delegationID: String?
    public var backend: BackendID
    /// The model the session ran on, when it is known. `nil` when the tool
    /// chose its own default.
    public var model: String?
    /// The member's own tool, when the court switched away from it.
    public var switchedFrom: BackendID?
    public var switchReason: SwitchReason?
    public var at: Date

    public init(
        orderID: String, persona: PersonaID, delegationID: String? = nil, backend: BackendID, model: String? = nil,
        switchedFrom: BackendID? = nil, switchReason: SwitchReason? = nil, at: Date
    ) {
        self.orderID = orderID
        self.persona = persona
        self.delegationID = delegationID
        self.backend = backend
        self.model = model
        self.switchedFrom = switchedFrom
        self.switchReason = switchReason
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
    /// Which tool ran each step, oldest first. Empty for an order from
    /// before this was recorded.
    public var toolUses: [ToolUse]
    /// What the order's tasks asked the King, open or not, oldest first.
    public var questions: [CourtQuestion]
    /// The files the King sent with the order, in the order given; their
    /// bytes come one at a time with `loadAttachment`.
    public var attachments: [AttachmentInfo]

    public var id: String { order.id }

    public init(
        order: Order, delegations: [Delegation] = [], activity: [Activity] = [], report: Report? = nil,
        toolUses: [ToolUse] = [], questions: [CourtQuestion] = [], attachments: [AttachmentInfo] = []
    ) {
        self.order = order
        self.delegations = delegations
        self.activity = activity
        self.report = report
        self.toolUses = toolUses
        self.questions = questions
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case order, delegations, activity, report, toolUses, questions, attachments
    }

    /// A record written before tools, questions, or files were recorded has none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        order = try container.decode(Order.self, forKey: .order)
        delegations = try container.decode([Delegation].self, forKey: .delegations)
        activity = try container.decode([Activity].self, forKey: .activity)
        report = try container.decodeIfPresent(Report.self, forKey: .report)
        toolUses = try container.decodeIfPresent([ToolUse].self, forKey: .toolUses) ?? []
        questions = try container.decodeIfPresent([CourtQuestion].self, forKey: .questions) ?? []
        attachments = try container.decodeIfPresent([AttachmentInfo].self, forKey: .attachments) ?? []
    }
}

// MARK: - Questions and plans for the King

/// What a court member puts to the King in the middle of its task: one or
/// more questions with options (`choice`), or a plan of steps (`plan`). The
/// member's session waits for the answer; the rest of the court works on.
public enum QuestionKind: String, Codable, Sendable {
    case choice, plan
}

public enum QuestionStatus: String, Codable, Sendable {
    /// Waiting on the King.
    case open
    /// The King answered, and the answer went to the task.
    case answered
    /// The task ended, or its order did, before the King answered.
    case withdrawn
}

/// One option of a question, as a tile on its card.
public struct QuestionOption: Codable, Sendable, Hashable {
    public var label: String
    /// A line saying what choosing it means.
    public var detail: String?
    /// The member recommends it.
    public var isRecommended: Bool
    /// What the member does if the King does not choose otherwise.
    public var isDefault: Bool

    public init(label: String, detail: String? = nil, isRecommended: Bool = false, isDefault: Bool = false) {
        self.label = label
        self.detail = detail
        self.isRecommended = isRecommended
        self.isDefault = isDefault
    }
}

/// The trade-off between a question's options, as a small table.
public struct Tradeoff: Codable, Sendable, Hashable {
    public var columns: [String]
    public var rows: [[String]]

    public init(columns: [String], rows: [[String]]) {
        self.columns = columns
        self.rows = rows
    }
}

/// Words a member proposes in place of words that are there now: a line of
/// a README, a rule, a message. The card shows the words taken out struck
/// through and the words put in marked.
public struct Rewording: Codable, Sendable, Hashable {
    /// The words as they are now.
    public var current: String
    /// The words the member would put in their place.
    public var proposed: String

    public init(current: String, proposed: String) {
        self.current = current
        self.proposed = proposed
    }
}

/// One numbered question of a choice card.
public struct QuestionItem: Codable, Sendable, Hashable {
    public var prompt: String
    /// Two or more. The King may also answer with words of their own (the "Your own answer" tile).
    public var options: [QuestionOption]
    public var tradeoff: Tradeoff?
    /// The heading of the card's context this question is about, as it is
    /// written there: the card draws the question inside that part. `nil`
    /// for a question about the whole card, drawn after the context.
    public var section: String?
    /// The new wording the question is about, if it is about one.
    public var rewording: Rewording?

    public init(prompt: String, options: [QuestionOption], tradeoff: Tradeoff? = nil, section: String? = nil, rewording: Rewording? = nil) {
        self.prompt = prompt
        self.options = options
        self.tradeoff = tradeoff
        self.section = section
        self.rewording = rewording
    }

    /// The option the member falls back on, if it named one.
    public var defaultIndex: Int? { options.firstIndex(where: \.isDefault) }
}

/// One step of a proposed plan.
public struct PlanStep: Codable, Sendable, Hashable {
    public var title: String
    public var detail: String?
    /// Only the King can do it (a sign-in, a secret, a payment, a word with
    /// someone): the member leaves it for the King, who is asked to do it
    /// once the work is merged.
    public var byKing: Bool
    /// The steps it waits for, by number from 1, all before it. `nil` when
    /// the member said nothing: it follows the step before it. Empty: it
    /// starts at once.
    public var after: [Int]?
    /// The member asks for a careful look at this step's work before it is merged.
    public var careful: Bool

    public init(title: String, detail: String? = nil, byKing: Bool = false, after: [Int]? = nil, careful: Bool = false) {
        self.title = title
        self.detail = detail
        self.byKing = byKing
        self.after = after
        self.careful = careful
    }

    private enum CodingKeys: String, CodingKey { case title, detail, byKing, after, careful }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        // Steps recorded before these were kept read as the plain, in-order steps they were.
        byKing = try container.decodeIfPresent(Bool.self, forKey: .byKing) ?? false
        after = try container.decodeIfPresent([Int].self, forKey: .after)
        careful = try container.decodeIfPresent(Bool.self, forKey: .careful) ?? false
    }
}

/// What the King made of a plan.
public enum PlanVerdict: String, Codable, Sendable {
    /// Carry it out.
    case approve
    /// Not yet: the King's words say what to change.
    case critique
    /// Do not carry it out.
    case abandon
}

/// The King's answer to one question: one of its options, by index, or
/// words of the King's own.
public struct QuestionChoice: Codable, Sendable, Hashable {
    public var option: Int?
    public var other: String?

    public init(option: Int? = nil, other: String? = nil) {
        self.option = option
        self.other = other
    }
}

public struct QuestionAnswer: Codable, Sendable, Hashable {
    /// One for each question of a choice card, in order. Empty for a plan.
    public var choices: [QuestionChoice]
    /// The King's verdict on a plan. `nil` for a choice card.
    public var verdict: PlanVerdict?
    /// Words the King added: the critique of a plan, or a note with a choice.
    public var note: String?
    public var answeredAt: Date
    /// The court answered for the King, because the folder takes the
    /// recommended answer (`DecisionMode.takeRecommended`). `nil` when the King answered.
    public var byItself: Bool?

    public init(
        choices: [QuestionChoice] = [], verdict: PlanVerdict? = nil, note: String? = nil, answeredAt: Date, byItself: Bool? = nil
    ) {
        self.choices = choices
        self.verdict = verdict
        self.note = note
        self.answeredAt = answeredAt
        self.byItself = byItself
    }
}

/// A question or plan from a court member, shown to the King as a decision
/// card, and kept in the records so that an open one survives a relaunch.
public struct CourtQuestion: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var orderID: String
    /// The task that asks. Its session waits for the answer.
    public var delegationID: String
    public var persona: PersonaID
    public var kind: QuestionKind
    /// A few words naming the decision.
    public var title: String
    /// Why the member asks, or how the plan fits, in its words.
    public var context: String?
    /// The questions of a choice card. Empty for a plan.
    public var items: [QuestionItem]
    /// The steps of a plan. Empty for a choice card.
    public var steps: [PlanStep]
    public var status: QuestionStatus
    public var answer: QuestionAnswer?
    /// Why it was withdrawn, when it was.
    public var withdrawnBecause: String?
    public var askedAt: Date
    public var endedAt: Date?

    public init(
        id: String, orderID: String, delegationID: String, persona: PersonaID, kind: QuestionKind, title: String,
        context: String? = nil, items: [QuestionItem] = [], steps: [PlanStep] = [], status: QuestionStatus = .open,
        answer: QuestionAnswer? = nil, withdrawnBecause: String? = nil, askedAt: Date, endedAt: Date? = nil
    ) {
        self.id = id
        self.orderID = orderID
        self.delegationID = delegationID
        self.persona = persona
        self.kind = kind
        self.title = title
        self.context = context
        self.items = items
        self.steps = steps
        self.status = status
        self.answer = answer
        self.withdrawnBecause = withdrawnBecause
        self.askedAt = askedAt
        self.endedAt = endedAt
    }
}

/// The "Tools used" part of an order's report: for each member, in the order
/// it first worked, each change of the tool it ran on, in sequence (a switch
/// back to its own tool is listed again), and any switch the court made.
public enum ToolsUsed {
    public struct Line: Sendable, Hashable {
        public var persona: PersonaID
        /// "Claude Code (claude-opus-5-5), then Codex (gpt-5.5)".
        public var tools: String
        /// "Claude Code reached its limit, so it went on on Codex.", one per switch.
        public var switches: [String]
    }

    /// The lines for `uses`, naming each tool with `toolName`. Empty when
    /// nothing was recorded.
    public static func lines(_ uses: [ToolUse], toolName: (BackendID) -> String) -> [Line] {
        var order: [PersonaID] = []
        var tools: [PersonaID: [String]] = [:]
        var switches: [PersonaID: [String]] = [:]
        for use in uses {
            if tools[use.persona] == nil { order.append(use.persona) }
            let name = toolName(use.backend) + (use.model.map { " (\($0))" } ?? "")
            if tools[use.persona, default: []].last != name { tools[use.persona, default: []].append(name) }
            if let from = use.switchedFrom, let why = use.switchReason {
                let said =
                    switch why {
                    case .limit: "\(toolName(from)) reached its limit, so it went on on \(toolName(use.backend))."
                    case .signedOut: "No \(toolName(from)) account was signed in, so it went on on \(toolName(use.backend))."
                    case .keptFailing: "\(toolName(from)) kept failing, so it went on on \(toolName(use.backend))."
                    case .notOnThisComputer:
                        "\(toolName(from)) cannot be relied on to confine commands on this PC, so it went on on "
                            + "\(toolName(use.backend))."
                    }
                if switches[use.persona, default: []].contains(said) == false { switches[use.persona, default: []].append(said) }
            }
        }
        return order.map {
            Line(persona: $0, tools: (tools[$0] ?? []).joined(separator: ", then "), switches: switches[$0] ?? [])
        }
    }
}

// MARK: - Backends

/// Result of checking one CLI tool, or one account on it: is it installed,
/// and is somebody signed in?
public enum BackendReadiness: Codable, Sendable, Hashable {
    case unknown
    case checking
    /// Installed and signed in.
    case ready(version: String, path: String)
    /// The tool's program was not found.
    case notInstalled
    /// Found, but nobody is signed in.
    case notSignedIn(version: String, path: String)
    /// Found, but it could not be asked (it crashed, timed out, ...).
    case unusable(reason: String)
    /// An environment setting names the program to use, and there is no
    /// program at that path that can be run. Installing the tool elsewhere
    /// does not mend it: the setting has to be corrected or removed.
    case badProgramSetting(variable: String, path: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// The name this result had when Claude Code was the only tool.
public typealias ClaudeReadiness = BackendReadiness

/// Stable name of one CLI tool: "claude", "codex", "copilot".
public struct BackendID: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public static let claude = BackendID("claude")
    public static let codex = BackendID("codex")
    public static let copilot = BackendID("copilot")

    public var description: String { rawValue }
    public static func < (lhs: BackendID, rhs: BackendID) -> Bool { lhs.rawValue < rhs.rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What a tool can do. The core reads these and never asks "is this Claude?".
public struct BackendAbilities: Sendable, Codable, Hashable {
    public enum Steering: String, Codable, Sendable {
        /// A message reaches a session in the middle of its work.
        case whileWorking
        /// A message waits until the current stretch of work ends.
        case betweenStretches
        case none
    }

    public enum Confinement: String, Codable, Sendable {
        /// The session's first event shows it.
        case proven
        /// The flags were passed; the tool does not confirm them.
        case declared
        /// The tool has no confinement of its own.
        case none
    }

    public var steering: Steering
    public var commandConfinement: Confinement
    public var editConfinement: Confinement
    /// MANTRI needs this: it may run nothing.
    public var canRemoveBuiltInTools: Bool
    public var resumes: Bool
    public var listsModels: Bool
    /// The tool hands over a reply part-way through, so it can be shown as
    /// it is written. Without it a reply is shown once it is finished.
    public var streamsReplies: Bool

    public init(
        steering: Steering, commandConfinement: Confinement, editConfinement: Confinement,
        canRemoveBuiltInTools: Bool, resumes: Bool, listsModels: Bool, streamsReplies: Bool = false
    ) {
        self.steering = steering
        self.commandConfinement = commandConfinement
        self.editConfinement = editConfinement
        self.canRemoveBuiltInTools = canRemoveBuiltInTools
        self.resumes = resumes
        self.listsModels = listsModels
        self.streamsReplies = streamsReplies
    }

    private enum CodingKeys: String, CodingKey {
        case steering, commandConfinement, editConfinement, canRemoveBuiltInTools, resumes, listsModels, streamsReplies
    }

    /// A tool described before `streamsReplies` was known is taken not to stream.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            steering: try values.decode(Steering.self, forKey: .steering),
            commandConfinement: try values.decode(Confinement.self, forKey: .commandConfinement),
            editConfinement: try values.decode(Confinement.self, forKey: .editConfinement),
            canRemoveBuiltInTools: try values.decode(Bool.self, forKey: .canRemoveBuiltInTools),
            resumes: try values.decode(Bool.self, forKey: .resumes),
            listsModels: try values.decode(Bool.self, forKey: .listsModels),
            streamsReplies: try values.decodeIfPresent(Bool.self, forKey: .streamsReplies) ?? false)
    }
}

/// One model a tool offers.
public struct ModelChoice: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    public var isDefault: Bool

    public init(id: String, displayName: String, isDefault: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.isDefault = isDefault
    }
}

/// One sign-in on one tool. Every tool has its ordinary account, the one
/// its own program uses when run in the Terminal; the King may add more,
/// each kept in a configuration folder of its own.
public struct AccountStatus: Codable, Sendable, Hashable, Identifiable {
    /// Stable id, for example "claude:ordinary".
    public var id: String
    public var backend: BackendID
    /// The King's name for it.
    public var label: String
    /// The tool's configuration folder for this sign-in. `nil` for the ordinary account.
    public var configPath: String?
    public var readiness: BackendReadiness
    /// The share of its allowance left, from 0 to 1, when it was last measured.
    public var room: Double?
    public var roomMeasuredAt: Date?
    /// The account reported its limit reached; it is not picked until then.
    public var coolingUntil: Date?
    /// When a session was last started on it.
    public var lastUsedAt: Date?
    /// The exact command that signs in to it in the Terminal.
    public var signInCommand: String
    /// Whether the app can sign in to it without the Terminal: the tool's
    /// sign-in page opens in the browser instead. See `CourtCommand.signIn`.
    public var signsInFromApp: Bool
    /// The short window of its allowance (five hours on Claude Code and
    /// Codex), as its tool last reported it. `nil` when never reported.
    public var session: AllowanceWindow?
    /// The week-long window of its allowance, as its tool last reported it.
    public var week: AllowanceWindow?
    /// The tool said the account was going on past its allowance on paid
    /// extra use when it last reported.
    public var onExtraUsage: Bool?

    public var isOrdinary: Bool { configPath == nil }

    public init(
        id: String, backend: BackendID, label: String, configPath: String?, readiness: BackendReadiness,
        room: Double? = nil, roomMeasuredAt: Date? = nil, coolingUntil: Date? = nil, lastUsedAt: Date? = nil,
        signInCommand: String = "", signsInFromApp: Bool = false,
        session: AllowanceWindow? = nil, week: AllowanceWindow? = nil, onExtraUsage: Bool? = nil
    ) {
        self.id = id
        self.backend = backend
        self.label = label
        self.configPath = configPath
        self.readiness = readiness
        self.room = room
        self.roomMeasuredAt = roomMeasuredAt
        self.coolingUntil = coolingUntil
        self.lastUsedAt = lastUsedAt
        self.signInCommand = signInCommand
        self.signsInFromApp = signsInFromApp
        self.session = session
        self.week = week
        self.onExtraUsage = onExtraUsage
    }
}

/// One window of an account's allowance: a share that is used up by work
/// and starts over at a set time.
public struct AllowanceWindow: Codable, Sendable, Hashable {
    /// How much of it is used, from 0 (none) to 1 (all).
    public var used: Double
    /// When it starts over, if the tool said.
    public var resetsAt: Date?
    /// How long it runs from one start to the next, in seconds, if known.
    public var length: TimeInterval?

    public init(used: Double, resetsAt: Date? = nil, length: TimeInterval? = nil) {
        self.used = used
        self.resetsAt = resetsAt
        self.length = length
    }

    public static let sessionLength: TimeInterval = 5 * 3600
    public static let weekLength: TimeInterval = 7 * 24 * 3600
}

/// One tool the app knows, as the settings screen shows it.
public struct BackendStatus: Codable, Sendable, Hashable, Identifiable {
    public var id: BackendID
    /// "Claude Code", "Codex".
    public var displayName: String
    /// Ready when at least one of its accounts is.
    public var readiness: BackendReadiness
    public var abilities: BackendAbilities
    public var models: [ModelChoice]
    public var accounts: [AccountStatus]
    /// How to sign in to another account on it, in one line.
    public var signInHint: String
    /// The model every session on the tool runs on unless the King chooses
    /// another. `nil` for a tool that takes no choice of model, whose
    /// personas run on the models the court names for them.
    public var defaultModel: String?
    /// The model the King chose for the tool, if any. See `CourtCommand.chooseModel`.
    public var chosenModel: String?
    /// The account MANTRI's own sessions on this tool go to first, when the
    /// King chose one. `nil`: the account with most room, as for anyone.
    public var accountForMantri: String?
    /// The account the members' work on this tool goes to first, when the
    /// King chose one. See `CourtCommand.chooseAccount`.
    public var accountForMembers: String?
    /// How well it keeps the court's work inside the working folder on this
    /// computer, and so which members may use it, in plain words. `nil`
    /// from a court that does not say.
    public var protection: String?

    public init(
        id: BackendID, displayName: String, readiness: BackendReadiness, abilities: BackendAbilities,
        models: [ModelChoice] = [], accounts: [AccountStatus] = [], signInHint: String = "",
        defaultModel: String? = nil, chosenModel: String? = nil, accountForMantri: String? = nil,
        accountForMembers: String? = nil, protection: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.readiness = readiness
        self.abilities = abilities
        self.models = models
        self.accounts = accounts
        self.signInHint = signInHint
        self.defaultModel = defaultModel
        self.chosenModel = chosenModel
        self.accountForMantri = accountForMantri
        self.accountForMembers = accountForMembers
        self.protection = protection
    }

    /// The model the tool's sessions run on: the King's choice, or the default.
    public var modelInUse: String? { chosenModel ?? defaultModel }
}

/// Whose sessions an account choice is for: MANTRI's own, or the work
/// MANTRI gives the other members. See `CourtCommand.chooseAccount`.
public enum AccountUse: String, Codable, Sendable, Hashable, CaseIterable {
    case mantri
    case members
}

/// Which tool each persona runs on: one court-wide default, and an
/// optional override for each persona.
public struct BackendChoice: Codable, Sendable, Hashable {
    public var courtDefault: BackendID
    public var overrides: [PersonaID: BackendID]
    /// Whether a persona whose tool has no account left to use (every one
    /// at its limit, or none signed in) may go on on another tool that
    /// can take the work. On unless the King turns it off.
    public var switchesTools: Bool

    public init(courtDefault: BackendID = .claude, overrides: [PersonaID: BackendID] = [:], switchesTools: Bool = true) {
        self.courtDefault = courtDefault
        self.overrides = overrides
        self.switchesTools = switchesTools
    }

    private enum CodingKeys: String, CodingKey {
        case courtDefault, overrides, switchesTools
    }

    /// A choice written before tools could be switched has it on.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        courtDefault = try container.decode(BackendID.self, forKey: .courtDefault)
        overrides = try container.decode([PersonaID: BackendID].self, forKey: .overrides)
        switchesTools = try container.decodeIfPresent(Bool.self, forKey: .switchesTools) ?? true
    }

    /// The tool a persona's sessions run on.
    public func backend(for persona: PersonaID) -> BackendID {
        overrides[persona] ?? courtDefault
    }
}

// MARK: - GitHub

/// What the app knows of GitHub's own program, `gh`, and who is signed in
/// to it. The app asks `gh` itself, outside every sandbox; no token is ever
/// read, kept or shown.
public struct GitHubStatus: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// Not asked yet.
        case unknown
        case checking
        /// `gh` was not found on this Mac.
        case notInstalled
        /// `gh` is there and nobody is signed in to it.
        case signedOut
        /// At least one sign-in works.
        case signedIn
        /// `gh` could not be asked, or every sign-in it has failed its check.
        case unusable
    }

    /// One sign-in `gh` holds.
    public struct Login: Codable, Sendable, Hashable {
        public var host: String
        public var login: String
        /// The one `gh` uses for this host.
        public var isActive: Bool
        /// Whether `gh` found it working when it was checked.
        public var works: Bool
        /// What the sign-in may do, as `gh` lists it ("repo, read:org").
        public var scopes: String?

        public init(host: String, login: String, isActive: Bool, works: Bool, scopes: String? = nil) {
            self.host = host
            self.login = login
            self.isActive = isActive
            self.works = works
            self.scopes = scopes
        }
    }

    public var state: State
    /// "2.96.0", when `gh` was found.
    public var version: String?
    /// Where `gh` was found.
    public var path: String?
    public var logins: [Login]
    /// Why `gh` could not be asked, when it could not.
    public var problem: String?
    public var checkedAt: Date?

    public init(
        state: State = .unknown, version: String? = nil, path: String? = nil, logins: [Login] = [], problem: String? = nil,
        checkedAt: Date? = nil
    ) {
        self.state = state
        self.version = version
        self.path = path
        self.logins = logins
        self.problem = problem
        self.checkedAt = checkedAt
    }

    /// The sign-in `gh` uses for github.com, if there is one that works.
    public var activeLogin: Login? {
        logins.first { $0.host == "github.com" && $0.isActive && $0.works }
    }
}

/// One GitHub action a court member asked the King to run: the court's
/// `github` tool. The app never runs it by itself. The window shows the exact
/// command, and the app runs it with the King's own `gh` sign-in only after
/// the King's click, outside every sandbox, and hands the result back to the
/// task. No token ever reaches a model's session.
public struct GitHubAction: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// List an owner's repositories.
        case listRepos = "list_repos"
        /// Show one repository: its description and README.
        case viewRepo = "view_repo"
        /// Copy a repository into the King's working folder.
        case cloneRepo = "clone_repo"
        /// Make a new, empty repository on GitHub.
        case createRepo = "create_repo"

        /// Whether the step only reads from GitHub: only such a step can be
        /// let run without a click by a `StepRule` or an `ApprovalScope`.
        public var onlyReads: Bool { self == .listRepos || self == .viewRepo }
    }

    public enum Status: String, Codable, Sendable {
        /// Shown to the King; nothing has been run.
        case waiting
        /// The King clicked, or it runs by itself; `gh` is running.
        case running
        case done
        /// `gh` ran and did not succeed.
        case failed
        /// The King chose not to run it.
        case declined
        /// The task ended, or was stopped, before the King clicked.
        case withdrawn
    }

    public var id: String
    public var orderID: String
    public var delegationID: String
    public var persona: PersonaID
    public var kind: Kind
    /// The exact command that runs on the King's click, as one line.
    public var command: String
    /// What it does, in a few plain words: "Copy Denimworld12/finder
    /// into your working folder, as finder".
    public var summary: String
    /// Why the member asked, in its own words.
    public var reason: String
    /// The folder a clone goes into, when it is a clone.
    public var folder: String?
    /// It ran without the King's click, because the folder runs safe steps
    /// by themselves (`StepMode.autoForSafeSteps`).
    public var ranByItself: Bool
    /// For one that ran by itself, what let it, in a few words: "Auto for
    /// safe steps", or the King's word for the task or the folder.
    public var ranBecause: String?
    /// In a folder set to run safe steps by themselves, why this one still
    /// waits for the King's click. `nil` in a folder that asks every time.
    public var whyItWaits: String?
    public var status: Status
    /// What `gh` said, when it ran, or why it did not.
    public var result: String?
    public var createdAt: Date
    public var endedAt: Date?

    public init(
        id: String, orderID: String, delegationID: String, persona: PersonaID, kind: Kind, command: String,
        summary: String, reason: String, folder: String? = nil, ranByItself: Bool = false, ranBecause: String? = nil,
        whyItWaits: String? = nil, status: Status = .waiting,
        result: String? = nil, createdAt: Date, endedAt: Date? = nil
    ) {
        self.id = id
        self.orderID = orderID
        self.delegationID = delegationID
        self.persona = persona
        self.kind = kind
        self.command = command
        self.summary = summary
        self.reason = reason
        self.folder = folder
        self.ranByItself = ranByItself
        self.ranBecause = ranBecause
        self.whyItWaits = whyItWaits
        self.status = status
        self.result = result
        self.createdAt = createdAt
        self.endedAt = endedAt
    }

    /// Whether it changes anything on GitHub, rather than only reading.
    public var writesToGitHub: Bool { kind == .createRepo }
}

/// A sign-in the King started from the window, for one account of a tool or
/// for `gh`.
public struct SignInProgress: Codable, Sendable, Hashable, Identifiable {
    public enum Stage: String, Codable, Sendable {
        /// The Terminal opened with the sign-in command; the King finishes
        /// there, then chooses Check again.
        case inTerminal
        /// The tool's sign-in page opened in the browser; the app waits for
        /// the tool to say it is done.
        case inBrowser
        /// The tool said the sign-in is done.
        case done
        case failed
    }

    /// The account's id, or `github` for `gh`.
    public var id: String
    public var stage: Stage
    /// The exact command the Terminal was opened with, when it was.
    public var command: String?
    /// The address of the sign-in page, when it opened in the browser.
    public var address: String?
    /// What to do next, or why it failed.
    public var detail: String
    public var at: Date

    public init(id: String, stage: Stage, command: String? = nil, address: String? = nil, detail: String, at: Date) {
        self.id = id
        self.stage = stage
        self.command = command
        self.address = address
        self.detail = detail
        self.at = at
    }

    /// The id a `gh` sign-in is kept under.
    public static let githubID = "github"
}

// MARK: - Snapshot

/// Everything a client needs to draw the court from nothing.
public struct CourtSnapshot: Codable, Sendable, Hashable {
    public var contractVersion: Int
    public var court: [PersonaInfo]
    public var personas: [PersonaState]
    /// Whether the tool MANTRI runs on is ready. Orders wait for it.
    public var readiness: BackendReadiness
    /// Every tool the app knows, with its accounts.
    public var backends: [BackendStatus]
    /// Which tool each persona runs on.
    public var backendChoice: BackendChoice
    /// The King's chosen working folder, if any.
    public var workspacePath: String?
    /// Oldest first.
    public var orders: [OrderRecord]
    /// The orders the court is working on now, oldest first.
    public var runningOrderIDs: [String]
    /// The running orders MANTRI has not taken up yet, because it is busy
    /// with another order's turn, oldest first.
    public var waitingOrderIDs: [String]
    /// Every session SARATHI has flagged as gone quiet, oldest flag first.
    public var stalls: [StallFlag]
    /// Task folders kept aside (`KeptWorktree` says why), oldest first.
    public var keptWorktrees: [KeptWorktree]
    /// Whether the working folder asks before a task's work is merged into
    /// it. `false` when no folder is chosen.
    public var asksBeforeMerging: Bool
    /// Finished work held on its branch for the King to merge or discard, oldest first.
    public var waitingMerges: [WaitingMerge]
    /// Whether the working folder has ACHARYA review each piece of held
    /// work as soon as it is held. `false` when no folder is chosen.
    public var reviewsBeforeMerging: Bool
    /// Who is signed in to GitHub's own program, `gh`, as last checked.
    public var github: GitHubStatus
    /// The GitHub actions court members asked the King to run in this
    /// launch, oldest first: those waiting for a click, and those done.
    public var githubActions: [GitHubAction]
    /// The sign-ins the King started from the window, by account id.
    public var signIns: [SignInProgress]
    /// The working folder's directions and rules, and the King's saved
    /// orders. `nil` from a court that does not keep them.
    public var standing: Standing?
    /// Tasks waiting for a sign-in to their member's tool, oldest first.
    public var signInWaits: [SignInWait]
    /// Words the King wrote for tasks that could not take them yet, oldest first.
    public var heldWords: [HeldWords]
    /// Tasks whose failed session waits to be tried again, oldest first.
    public var retryingTaskIDs: [String]
    /// How long ended orders are kept, in days. `nil`: for as long as the King keeps them.
    public var keepForDays: Int?
    /// Tasks the court stopped trying, for the King to move, wait on or stop, oldest first.
    public var stuckTasks: [StuckTask]
    /// Tasks that wait for room on this Mac before they start, oldest first.
    /// They are also among `retryingTaskIDs`: each has no session yet.
    public var roomWaits: [RoomWait]

    public init(
        contractVersion: Int = CourtContract.version, court: [PersonaInfo], personas: [PersonaState],
        readiness: BackendReadiness, backends: [BackendStatus] = [], backendChoice: BackendChoice = BackendChoice(),
        workspacePath: String?, orders: [OrderRecord],
        runningOrderIDs: [String], waitingOrderIDs: [String] = [], stalls: [StallFlag],
        keptWorktrees: [KeptWorktree] = [], asksBeforeMerging: Bool = false, waitingMerges: [WaitingMerge] = [],
        reviewsBeforeMerging: Bool = false, github: GitHubStatus = GitHubStatus(), githubActions: [GitHubAction] = [],
        signIns: [SignInProgress] = [], standing: Standing? = nil,
        signInWaits: [SignInWait] = [], heldWords: [HeldWords] = [], retryingTaskIDs: [String] = [],
        stuckTasks: [StuckTask] = [], roomWaits: [RoomWait] = [], keepForDays: Int? = nil
    ) {
        self.contractVersion = contractVersion
        self.court = court
        self.personas = personas
        self.readiness = readiness
        self.backends = backends
        self.backendChoice = backendChoice
        self.workspacePath = workspacePath
        self.orders = orders
        self.runningOrderIDs = runningOrderIDs
        self.waitingOrderIDs = waitingOrderIDs
        self.stalls = stalls
        self.keptWorktrees = keptWorktrees
        self.github = github
        self.githubActions = githubActions
        self.signIns = signIns
        self.signInWaits = signInWaits
        self.heldWords = heldWords
        self.retryingTaskIDs = retryingTaskIDs
        self.stuckTasks = stuckTasks
        self.roomWaits = roomWaits
        self.keepForDays = keepForDays
        self.asksBeforeMerging = asksBeforeMerging
        self.waitingMerges = waitingMerges
        self.reviewsBeforeMerging = reviewsBeforeMerging
        self.standing = standing
    }
}

/// One file a task's work changes, with its lines added and removed.
public struct ChangedFile: Codable, Sendable, Hashable {
    /// From the top of the King's repository.
    public var path: String
    /// `nil` for a file git does not count in lines, such as an image.
    public var added: Int?
    public var removed: Int?
    /// Whether the work deletes the file. A file told before this was kept reads as not deleted.
    public var deleted: Bool

    public init(path: String, added: Int?, removed: Int?, deleted: Bool = false) {
        self.path = path
        self.added = added
        self.removed = removed
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey { case path, added, removed, deleted }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        added = try container.decodeIfPresent(Int.self, forKey: .added)
        removed = try container.decodeIfPresent(Int.self, forKey: .removed)
        deleted = try container.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

/// Something about held work that could go wrong once it is merged, named
/// in plain words for its Merge card: what it is, why, in one line, and how
/// much it weighs. The court reads most from the work itself (the files it
/// changes); the member may name more at the end of its report.
public struct MergeRisk: Codable, Sendable, Hashable {
    public enum Level: String, Codable, Sendable, Comparable {
        case low, medium, high

        private var rank: Int {
            switch self {
            case .low: 0
            case .medium: 1
            case .high: 2
            }
        }

        public static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
    }

    /// What could go wrong, in a few words, such as "Changes stored data".
    public var name: String
    /// Why, in one line: the files that make it so, or the member's words.
    public var reason: String
    public var level: Level
    /// Whether the member named it in its report, rather than the court reading it from the work.
    public var byMember: Bool

    public init(name: String, reason: String, level: Level, byMember: Bool = false) {
        self.name = name
        self.reason = reason
        self.level = level
        self.byMember = byMember
    }
}

/// A task's finished work, committed on its own branch and held there,
/// because its working folder asks before merging. It stays until the King
/// merges it into the folder or discards it, across relaunches.
public struct WaitingMerge: Codable, Sendable, Hashable, Identifiable {
    /// The task whose work it is.
    public var delegationID: String
    public var orderID: String
    public var persona: PersonaID
    /// The task's short label.
    public var summary: String
    /// The King's order the task was given under, word for word.
    public var orderText: String
    /// What the member handed back, in its own words: why the work is as it is.
    public var why: String
    /// The King's folder it would be merged into.
    public var workspacePath: String
    public var branch: String
    /// The tip of the branch, shortened.
    public var commit: String
    public var files: [ChangedFile]
    /// What the member said it checked, and what it said it did not, one
    /// item each. Empty when it did not say.
    public var checked: [String]
    public var notChecked: [String]
    /// Why the last try to merge it did not go through, if one did not.
    public var problem: String?
    public var createdAt: Date
    /// The task of the same order whose held work this task's copy was made
    /// from, while that work is held too. Its branch holds that work, so
    /// merging it brings that work in as well, and `files` counts both.
    /// Work held one on another this way is a stack, merged as one from its top.
    public var builtOn: String?
    /// ACHARYA's careful read of the work, asked for by the King or by the
    /// folder, under way or given. `nil` when none was asked for.
    public var review: MergeReview?
    /// Whether the work waits on ACHARYA before it may be merged: its folder
    /// has each piece reviewed before merging, and no review has passed it
    /// (none given, one under way or unfinished, or a verdict other than
    /// sound). It is then merged only with `mergeWithoutReview`.
    public var awaitsReview: Bool
    /// What could go wrong once it is merged, weightiest first. Empty when
    /// nothing stands out, which the card says in one line.
    public var risks: [MergeRisk]

    public var id: String { delegationID }

    public init(
        delegationID: String, orderID: String, persona: PersonaID, summary: String, orderText: String, why: String,
        workspacePath: String, branch: String, commit: String, files: [ChangedFile], checked: [String] = [],
        notChecked: [String] = [], problem: String? = nil, createdAt: Date, builtOn: String? = nil, review: MergeReview? = nil,
        awaitsReview: Bool = false, risks: [MergeRisk] = []
    ) {
        self.delegationID = delegationID
        self.orderID = orderID
        self.persona = persona
        self.summary = summary
        self.orderText = orderText
        self.why = why
        self.workspacePath = workspacePath
        self.branch = branch
        self.commit = commit
        self.files = files
        self.checked = checked
        self.notChecked = notChecked
        self.problem = problem
        self.createdAt = createdAt
        self.builtOn = builtOn
        self.review = review
        self.awaitsReview = awaitsReview
        self.risks = risks
    }
}

/// A careful second read of held work by the court's member who changes
/// nothing (ACHARYA), before the King merges it. It reads the task's own
/// copy and its changes, and says in plain words whether the work is fit
/// to merge and what it found. It only advises: the work still waits for
/// the King's click, whatever it says.
public struct MergeReview: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// The reviewer is reading the work now.
        case underway
        /// The reviewer handed back its word.
        case given
        /// It ended without a word: stopped, failed, or cut off by a relaunch.
        case unfinished
    }

    /// What the reviewer advises, in its own one word.
    public enum Verdict: String, Codable, Sendable {
        /// Fit to merge as it is.
        case sound
        /// Fit to merge once what it found is put right.
        case needsChanges
        /// Should not be merged.
        case doNotMerge
    }

    public var state: State
    public var reviewer: PersonaID
    /// The tip of the branch it read, shortened.
    public var commit: String
    /// `nil` until it is given, and when the reviewer named none of the three.
    public var verdict: Verdict?
    /// Each thing it found wrong or missing, most serious first, as it said it.
    public var findings: [String]
    /// The rest of what it said, in its own words.
    public var note: String
    /// Why it did not finish, when it is `unfinished`.
    public var problem: String?
    /// The folder asked for it (`setReviewBeforeMerging`), not the King's click.
    public var byFolder: Bool
    public var startedAt: Date
    public var endedAt: Date?

    public init(
        state: State, reviewer: PersonaID = .acharya, commit: String, verdict: Verdict? = nil, findings: [String] = [],
        note: String = "", problem: String? = nil, byFolder: Bool = false, startedAt: Date, endedAt: Date? = nil
    ) {
        self.state = state
        self.reviewer = reviewer
        self.commit = commit
        self.verdict = verdict
        self.findings = findings
        self.note = note
        self.problem = problem
        self.byFolder = byFolder
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

/// What held work changes, line by line: what merging it would bring into
/// the King's folder, as git tells it against where the two part. It is
/// only read: nothing in it is run, and nothing is changed by reading it.
public struct HeldChanges: Codable, Sendable, Hashable {
    /// The task whose held work it is.
    public var delegationID: String
    /// The tip of the branch it was read at, shortened.
    public var commit: String
    /// In the order of `WaitingMerge.files`.
    public var files: [FileChanges]
    /// Some files were left out, or cut short, because there is too much to show.
    public var isCut: Bool
    /// Why the changes could not be read, when they could not.
    public var problem: String?

    public init(delegationID: String, commit: String, files: [FileChanges], isCut: Bool = false, problem: String? = nil) {
        self.delegationID = delegationID
        self.commit = commit
        self.files = files
        self.isCut = isCut
        self.problem = problem
    }
}

/// What one task's work changes, file by file and line by line, as
/// `readTaskChanges` asked: while it works, what it has written in its own
/// copy so far, committed or not; once it is held, merged or kept, what its
/// commits change. Like `HeldChanges` it is only read: nothing in it is run,
/// and nothing is changed by reading it.
public struct TaskChanges: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable {
        /// The task's own copy as it is now, while the task works.
        case soFar
        /// Its work held for the King's word, on its branch.
        case held
        /// Its work merged into the King's folder, or kept on its branch.
        case delivered
        /// Its member works without a copy of the folder of its own (it
        /// only reads, say), so it has no files of its own: `counts` and
        /// `files` are empty, and this is no `problem`.
        case noCopy
    }

    /// The task whose work it is.
    public var delegationID: String
    public var source: Source
    /// Each file with its lines added and removed, in the order git tells them.
    public var counts: [ChangedFile]
    /// The same files, in the same order, each with its changed lines.
    public var files: [FileChanges]
    /// Some files were left out, or cut short, because there is too much to show.
    public var isCut: Bool
    /// Why the changes could not be read, when they could not.
    public var problem: String?
    public var readAt: Date

    public init(
        delegationID: String, source: Source, counts: [ChangedFile], files: [FileChanges], isCut: Bool = false, problem: String? = nil,
        readAt: Date
    ) {
        self.delegationID = delegationID
        self.source = source
        self.counts = counts
        self.files = files
        self.isCut = isCut
        self.problem = problem
        self.readAt = readAt
    }
}

/// One file's changes, as `git diff` tells them.
public struct FileChanges: Codable, Sendable, Hashable {
    public var path: String
    /// The changed lines with the lines around them, from the first "@@"
    /// on, as git writes them. `nil` when they are not shown: for a file git
    /// does not tell in lines (`isBinary`), or one left out as too long.
    public var lines: String?
    public var isBinary: Bool

    public init(path: String, lines: String?, isBinary: Bool = false) {
        self.path = path
        self.lines = lines
        self.isBinary = isBinary
    }
}

/// The folder and branch of a task whose work, or some of it, was not
/// brought into the King's folder: it was stopped, it failed, its work
/// clashed, or it wrote in a folder that is a repository of its own. They
/// stay until the King removes them.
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
    /// Its task finished and its work is committed on the branch, but was
    /// not merged: it could not be merged on its own, or the King chose not
    /// to. It can go back on a Merge card (`putBackOnMergeCard`).
    public var mergeable: Bool

    public var id: String { delegationID }

    public init(
        delegationID: String, orderID: String, persona: PersonaID, summary: String, status: DelegationStatus,
        path: String, branch: String, endedAt: Date?, mergeable: Bool = false
    ) {
        self.delegationID = delegationID
        self.orderID = orderID
        self.persona = persona
        self.summary = summary
        self.status = status
        self.path = path
        self.branch = branch
        self.endedAt = endedAt
        self.mergeable = mergeable
    }

    private enum CodingKeys: String, CodingKey { case delegationID, orderID, persona, summary, status, path, branch, endedAt, mergeable }

    /// From a sender that does not say, the folder's work is not offered for merging.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            delegationID: try values.decode(String.self, forKey: .delegationID), orderID: try values.decode(String.self, forKey: .orderID),
            persona: try values.decode(PersonaID.self, forKey: .persona), summary: try values.decode(String.self, forKey: .summary),
            status: try values.decode(DelegationStatus.self, forKey: .status), path: try values.decode(String.self, forKey: .path),
            branch: try values.decode(String.self, forKey: .branch), endedAt: try values.decodeIfPresent(Date.self, forKey: .endedAt),
            mergeable: try values.decodeIfPresent(Bool.self, forKey: .mergeable) ?? false)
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

/// A task that cannot go on because nobody is signed in to its member's
/// tool, and no other tool may take it. It waits, its work so far kept,
/// until the King signs in (it then carries on where it stopped) or moves
/// it to another tool (`CourtCommand.moveTask`). See `CourtEvent.signInWaitsChanged`.
public struct SignInWait: Codable, Sendable, Hashable {
    public var orderID: String
    public var delegationID: String
    public var persona: PersonaID
    /// The tool that needs a sign-in.
    public var backend: BackendID
    /// The account to sign in to: the one the task last ran on, or the tool's ordinary account.
    public var accountID: String
    /// Other tools that are signed in, have room, and may run the member, in
    /// the order the court would try them. Empty when there is none.
    public var movableTo: [BackendID]
    public var since: Date

    public init(
        orderID: String, delegationID: String, persona: PersonaID, backend: BackendID, accountID: String,
        movableTo: [BackendID] = [], since: Date
    ) {
        self.orderID = orderID
        self.delegationID = delegationID
        self.persona = persona
        self.backend = backend
        self.accountID = accountID
        self.movableTo = movableTo
        self.since = since
    }
}

/// A task that waits to start because this Mac is short of room: little
/// memory free, or its processors already busy. It starts by itself once
/// there is room again, or at once at the King's word
/// (`CourtCommand.startWithoutRoom`). See `CourtEvent.roomWaitsChanged`.
public struct RoomWait: Codable, Sendable, Hashable {
    public var orderID: String
    public var delegationID: String
    public var persona: PersonaID
    /// What the Mac is short of, in plain words, as last measured.
    public var short: String
    public var since: Date

    public init(orderID: String, delegationID: String, persona: PersonaID, short: String, since: Date) {
        self.orderID = orderID
        self.delegationID = delegationID
        self.persona = persona
        self.short = short
        self.since = since
    }
}

/// Words the King wrote on a task's card while it had no session to take
/// them: it was waiting for a sign-in, or to start again after an error.
/// They are kept, and told to the task first when it carries on.
public struct HeldWords: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var orderID: String
    public var delegationID: String
    public var text: String
    public var at: Date

    public init(id: String, orderID: String, delegationID: String, text: String, at: Date) {
        self.id = id
        self.orderID = orderID
        self.delegationID = delegationID
        self.text = text
        self.at = at
    }
}

/// What the King means by stopping a task, when the card says.
public enum TaskStopIntent: String, Codable, Sendable {
    /// Stop it and hand it back to MANTRI, who may give it out again.
    case giveBack
    /// Stop it for good: MANTRI is told not to give it out again.
    case discard
    /// Stop a task waiting for a sign-in that nobody can give: MANTRI is told
    /// which tool needs one, and not to give the work out again until the King signs in.
    case signInNeeded
}

// MARK: - The seam

/// Everything a client may ask of the core.
public enum CourtCommand: Codable, Sendable, Hashable {
    /// Send a full `snapshot` event.
    case refresh
    /// Check every tool and account again, and report `backendsChanged`
    /// and `readinessChanged`.
    case checkBackends
    /// `checkBackends`, asked for by the King. When every signed-in account
    /// of a tool is resting at its limit, those whose room the tool cannot
    /// say may be tried again.
    case checkBackendsAgain
    /// Run `persona`'s sessions on `backend`. With no persona, sets the
    /// court-wide default; with a persona and no backend, removes that
    /// persona's override so it follows the default again.
    case chooseBackend(persona: PersonaID?, backend: BackendID?)
    /// Let a persona whose tool has no account left to use go on on another
    /// tool, or keep every persona on its own tool. See `BackendChoice.switchesTools`.
    case allowToolSwitching(allowed: Bool)
    /// Run every session on `backend` on `model`, or on the tool's default
    /// model when it is `nil`. Only for a tool that takes a choice of model
    /// (`BackendStatus.defaultModel`).
    case chooseModel(backend: BackendID, model: String?)
    /// Register another sign-in on a tool, kept in `configPath`, a folder
    /// of the tool's own configuration. The app makes the folder if needed.
    case addAccount(backend: BackendID, label: String, configPath: String)
    /// Forget an added account. The ordinary account cannot be removed.
    case removeAccount(accountID: String)
    /// Set the King's working folder.
    case chooseWorkspace(path: String)
    /// Give MANTRI an order. Orders may be given while earlier ones are
    /// still being worked on; MANTRI hears them in turn. `attachments` go
    /// with it, within `AttachmentLimits`: MANTRI is shown them, and every
    /// task it gives out for the order is handed them. Optional so that a
    /// client that sends none may leave the field out.
    case issueOrder(text: String, attachments: [OrderAttachment]? = nil)
    /// Stop a running order and every session working on it.
    case stopOrder(orderID: String)
    /// Take back an order the King has just given, as if it had never been
    /// given: allowed within `CourtContract.takeBackSeconds` of its giving,
    /// and only while no court member has been given work for it. MANTRI's
    /// turn on it, if it has begun, is stopped, and MANTRI's next turn in
    /// the folder is told to let it go. Answered with `orderDeleted` once it
    /// is gone from the records, or refused with a `notice` that says why.
    case takeBackOrder(orderID: String)
    /// Sets a running order aside: its sessions stop, and its tasks keep
    /// their copies and conversations until the King takes it up again.
    case setOrderAside(orderID: String)
    /// Takes up again an order the King set aside, in the folder it was given in.
    case takeUpOrder(orderID: String)
    /// Stop one running task and leave the rest of its order at work.
    /// MANTRI is told the task did not finish, and, with an `intent`, what
    /// the King wants done about it. A waiting part of a plan is dropped
    /// before it starts, and the parts that wait for it ask the King.
    case stopTask(delegationID: String, intent: TaskStopIntent? = nil)
    /// Tell SARATHI the King gives a session that has gone quiet more
    /// time: its flag is lifted and its silence counted again from now, so
    /// it is flagged again if it stays quiet. `delegationID` is `nil` for
    /// MANTRI's own turn.
    case keepWaiting(orderID: String, delegationID: String?)
    /// Carry a task that waits for a sign-in (`SignInWait`), or that the
    /// court stopped trying (`StuckTask`), on to another tool that is signed
    /// in. It starts afresh there with a summary of the work so far, as when
    /// the court switches tools by itself.
    case moveTask(delegationID: String, backend: BackendID)
    /// Have a task the court stopped trying (`StuckTask`) wait a while on
    /// its tool, then try again there, as many times as at first.
    case waitOnStuckTask(delegationID: String)
    /// Read the processes a task has running now: answered with `taskProcessesRead`.
    case readTaskProcesses(delegationID: String)
    /// End whatever a task that has stopped left running. Refused, with a
    /// notice, for a task still at work: stop the task for that. Answered
    /// with `taskProcessesRead`, read again once they are ended.
    case endTaskProcesses(delegationID: String)
    /// Start a task that waits for room on this Mac (`RoomWait`) now, short
    /// of room or not.
    case startWithoutRoom(delegationID: String)
    /// End one running task as done at the King's word, before its member
    /// has handed the work back: its session is stopped, and what it wrote
    /// is brought into the King's folder (or held for a Merge card) as if it
    /// had handed it back. MANTRI is told the King closed it. The rest of
    /// its order goes on.
    case closeTaskAsDone(delegationID: String)
    /// Start a task of a running order again that failed or that the King
    /// stopped: its member takes it up again in the same folder, carrying on
    /// its conversation where it can, and MANTRI hears of it when it ends.
    /// Refused with a `notice` when it cannot start again now.
    case retryTask(delegationID: String)
    /// Start a waiting part of a plan now, at the King's word, though a task
    /// it waits for was stopped, failed or was not merged. It starts from the
    /// King's folder as it is. To drop it instead, `stopTask` it. Refused
    /// with a `notice` when it cannot start now.
    case startWaitingTask(delegationID: String)
    /// Say something to one running task, from its card: it goes straight
    /// into the task's session, without waiting for MANTRI, who hears of it
    /// with the task's result. Other tasks are not told. A task with no
    /// session for now (waiting for a sign-in, or to start again after an
    /// error) is told it first when it carries on: see `HeldWords`. Refused
    /// with `replyRefused` when the task cannot be told at all.
    case tellTask(delegationID: String, text: String)
    /// Interrupt one running task's turn at once, without ending the task.
    /// Its session is stopped; its conversation, its folder and whatever it
    /// wrote there stay, and the task stays at work with
    /// `Delegation.interruptedAt` set, waiting for the King's word. The
    /// King's next `tellTask` to it, or `carryOnTask`, takes it up again in
    /// the same conversation. Refused with a `notice` when it cannot be
    /// interrupted now.
    case interruptTask(delegationID: String)
    /// Let an interrupted task carry on where it stopped, with no new words.
    case carryOnTask(delegationID: String)
    /// Answer the card of an order that has ended: MANTRI is given `text` as
    /// a new order that follows that one up, in the same conversation. The
    /// new order names the old one in `Order.followUpOf`. Refused with
    /// `replyRefused` when it cannot be given now.
    case followUp(orderID: String, text: String)
    /// Answer a question or a plan a court member put to the King, from its
    /// card. The answer goes straight into that task's session, which was
    /// waiting for it; no other task is told. For a choice card, `choices`
    /// holds one choice per question; for a plan, `verdict` says what to do
    /// with it, and `note` holds a critique. Refused with `answerRefused`
    /// when the question cannot be answered now.
    case answerQuestion(questionID: String, choices: [QuestionChoice], verdict: PlanVerdict?, note: String?)
    /// Send the whole record of one order, its activity included, as `orderLoaded`.
    case loadOrder(orderID: String)
    /// Send one file the King sent with an order, whole, as `attachmentLoaded`.
    /// `index` counts from 0 in `OrderRecord.attachments`.
    case loadAttachment(orderID: String, index: Int)
    /// Remove an order that has ended from the records, along with the
    /// folders and branches its tasks left kept aside.
    case deleteOrder(orderID: String)
    /// Remove the folder and the branch a task's work was kept aside in.
    /// The work on them is gone afterwards.
    case removeKeptWorktree(delegationID: String)
    /// Put the work of a kept task folder that `KeptWorktree.mergeable` back
    /// on its Merge card, as held work, so that the King can merge it there
    /// with the same checks as any other, or discard it again. Nothing is
    /// merged by it.
    case putBackOnMergeCard(delegationID: String)
    /// Whether the working folder asks before a task's work is merged into
    /// it. When it asks, finished work is committed on its branch and held
    /// there as a `WaitingMerge`. Work already held stays held.
    case setAskBeforeMerging(asks: Bool)
    /// Merge held work into its folder, the way work that does not wait is.
    /// If it cannot go through it stays held, and says why. Held work it was
    /// built on (`WaitingMerge.builtOn`) comes in with it. Work that
    /// `awaitsReview` is not merged by it, and stays held, saying why.
    case mergeWork(delegationID: String)
    /// Merge held work as `mergeWork` does, though its folder asks for
    /// ACHARYA's word first and no review has passed it: the King's own
    /// choice to go ahead without it.
    case mergeWithoutReview(delegationID: String)
    /// Do not merge held work. Its folder and branch stay, under the kept
    /// folders. Held work built on it is not merged either, since its branch
    /// holds this work too.
    case discardWork(delegationID: String)
    /// Read what held work changes, line by line, and send it as
    /// `heldChangesRead`. Only git's own diff of the branch is read: no
    /// outside diff program or conversion runs, and nothing is changed.
    case readHeldChanges(delegationID: String)
    /// Read what a task's work changes, line by line, and send it as
    /// `taskChangesRead`: for a task at work, what it has written in its own
    /// copy so far; for one whose work is held, merged or kept, what its
    /// commits change. Git only reads, as for `readHeldChanges`.
    case readTaskChanges(delegationID: String)
    /// Have ACHARYA review held work carefully, reading only, and give its
    /// word on the work's Merge card (`WaitingMerge.review`). A review
    /// already given is replaced by the new one. Nothing is merged by it.
    case reviewWork(delegationID: String)
    /// Stop a review of held work that is under way. The work stays held.
    case stopReview(delegationID: String)
    /// Whether the working folder has ACHARYA review each piece of held work
    /// as soon as it is held. Work already held is not reviewed by it.
    case setReviewBeforeMerging(reviews: Bool)
    /// Ask `gh` again who is signed in to GitHub, and report `githubChanged`.
    case checkGitHub
    /// Start signing in to one account of a tool, by `AccountStatus.id`.
    /// Where the tool can sign in from the app (Codex), its sign-in page
    /// opens in the browser; otherwise the Terminal opens with the tool's
    /// own sign-in command, for the King to finish. See `SignInProgress`.
    case signIn(accountID: String)
    /// Open the Terminal with `gh auth login`, for the King to finish.
    case signInToGitHub
    /// Run a GitHub action a court member asked for, exactly as its card
    /// shows it, with the King's own `gh` sign-in. Nothing is run before this.
    /// `scope` says how far the click reaches (`ApprovalScope`); none is `once`.
    case runGitHubAction(actionID: String, scope: ApprovalScope? = nil)
    /// Do not run a GitHub action a court member asked for. The member is told.
    case declineGitHubAction(actionID: String)
    /// Add a standing direction to the working folder's, within
    /// `DirectionLimits`. MANTRI is given it with every later order there,
    /// and every task with its brief. Answered with `standingChanged`, or
    /// `settingRefused` with the reason.
    case addDirection(text: String)
    /// Change the words of one of the working folder's directions.
    case changeDirection(id: String, text: String)
    /// Take one of the working folder's directions out of force. It stays in the history.
    case removeDirection(id: String)
    /// Look at the working folder's own rules again, and report `standingChanged`.
    case checkFolderRules
    /// Whether each task in the working folder is given the folder's own rules with its brief.
    case giveFolderRules(gives: Bool)
    /// Whether the working folder asks before every step the app runs for a
    /// member, or runs the safe ones by itself (see `StepMode`). Auto is
    /// refused in a folder the King has not trusted. Answered with
    /// `standingChanged`, or `settingRefused` with the reason.
    case setStepMode(mode: StepMode)
    /// The working folder's switch for one kind of step (`StepRule`). `runs`
    /// is refused for a step that does more than read, and in a folder the
    /// King has not trusted. Answered with `standingChanged`, or `settingRefused`.
    case setStepRule(kind: GitHubAction.Kind, rule: StepRule)
    /// How the working folder's court members' questions are answered (`DecisionMode`).
    case setDecisionMode(mode: DecisionMode)
    /// Save an order to give again, within `TemplateLimits`.
    case saveTemplate(name: String, text: String)
    /// Change a saved order's name and words.
    case changeTemplate(id: String, name: String, text: String)
    /// Forget a saved order.
    case removeTemplate(id: String)
    /// Keep ended orders for `days`, or for as long as the King keeps them
    /// with `nil`. Older ones are removed each time the court opens.
    case setKeepFor(days: Int?)
    /// Remove every order from the records, with its report, tasks,
    /// activity, files and kept task folders. Refused while any order is
    /// running or set aside, or any work waits for the King's seal.
    case deleteAllContent
    /// Everything `deleteAllContent` removes, and every setting, added
    /// account, direction and saved order besides: the court as it was
    /// first opened. Refused when `deleteAllContent` would be.
    case resetEverything
    /// Sends MANTRI's sessions (`.mantri`), or the members' work
    /// (`.members`), on `backend` to `accountID` first, while it can be
    /// used. `nil` goes back to the account with most room.
    case chooseAccount(backend: BackendID, use: AccountUse, accountID: String?)
}

/// Everything the core tells its clients.
public enum CourtEvent: Codable, Sendable, Hashable {
    case snapshot(CourtSnapshot)
    /// Whether the tool MANTRI runs on is ready.
    case readinessChanged(BackendReadiness)
    /// Every tool, its accounts, and which persona runs on which.
    case backendsChanged([BackendStatus], BackendChoice)
    case workspaceChanged(path: String?)
    case personaChanged(PersonaState)
    /// A new order, or a change to an existing one's status.
    case orderChanged(Order)
    case delegationChanged(Delegation)
    case activity(Activity)
    case reportArrived(Report)
    /// What a member has written so far of a message it is still writing, or
    /// an empty draft once that message is finished or will not be. Comes
    /// often while words arrive; the finished message is an `activity`.
    case replyWriting(ReplyDraft)
    /// The full list of flagged sessions, whenever it changes. Empty when none are.
    case stallsChanged([StallFlag])
    /// The full list of running orders MANTRI has not taken up yet, whenever it changes.
    case waitingOrdersChanged([String])
    /// One order's whole record, activity included, as `loadOrder` asked.
    case orderLoaded(OrderRecord)
    /// The files kept with a new order, right after its `orderChanged`.
    case attachmentsKept(orderID: String, attachments: [AttachmentInfo])
    /// One file of an order, whole, as `loadAttachment` asked. `nil` when
    /// the order or the file is no longer kept.
    case attachmentLoaded(orderID: String, index: Int, attachment: OrderAttachment?)
    /// A step of an order started on a tool or model it had not run on yet.
    case toolUsed(ToolUse)
    /// An order was removed from the records.
    case orderDeleted(orderID: String)
    /// The full list of kept task folders, whenever it changes.
    case keptWorktreesChanged([KeptWorktree])
    /// Whether the working folder asks before merging, whenever it changes
    /// or another folder is chosen.
    case askBeforeMergingChanged(asks: Bool)
    /// The full list of work held for the King's word, whenever it changes.
    case waitingMergesChanged([WaitingMerge])
    /// What held work changes, line by line, as `readHeldChanges` asked.
    case heldChangesRead(HeldChanges)
    /// What a task's work changes, line by line, as `readTaskChanges` asked.
    case taskChangesRead(TaskChanges)
    /// Whether the working folder has held work reviewed as soon as it is
    /// held, whenever it changes or another folder is chosen.
    case reviewBeforeMergingChanged(reviews: Bool)
    /// Who is signed in to `gh`, whenever it is checked.
    case githubChanged(GitHubStatus)
    /// A GitHub action a court member asked for, or a change to one.
    case githubActionChanged(GitHubAction)
    /// A sign-in the King started from the window, or a change to one.
    case signInChanged(SignInProgress)
    /// The full list of tasks waiting for a sign-in, whenever it changes.
    case signInWaitsChanged([SignInWait])
    /// The full list of the King's words held for tasks, whenever it changes.
    case heldWordsChanged([HeldWords])
    /// The full list of tasks waiting to be tried again after an error, whenever it changes.
    case retryingTasksChanged([String])
    /// The full list of tasks the court stopped trying, whenever it changes.
    case stuckTasksChanged([StuckTask])
    /// A task's processes, as the King asked for them.
    case taskProcessesRead(TaskProcesses)
    /// The full list of tasks waiting for room on this Mac, whenever it changes.
    case roomWaitsChanged([RoomWait])
    /// Something the King should be told that belongs to no order.
    case notice(String)
    /// The court's answer to a change to a setting that it did not take, or took with a word of warning.
    case settingRefused(String)
    /// The working folder the King chose was refused, and why.
    case folderRefused(String)
    /// An order was refused before it was put on record, and why. `text` is
    /// the order as it was given, so a client can let the King give it again.
    case orderRefused(text: String, reason: String)
    /// What the King wrote on a card was refused, and why: `tellTask` when
    /// `delegationID` is set, `followUp` when it is not. `text` is what was
    /// written, so the card can hold it again.
    case replyRefused(orderID: String, delegationID: String?, text: String, reason: String)
    /// A question or plan was put to the King, answered, or withdrawn.
    case questionChanged(CourtQuestion)
    /// An answer the King gave on a card was refused, and why. The card keeps the King's picks.
    case answerRefused(questionID: String, reason: String)
    /// The working folder's directions or rules, or the King's saved orders,
    /// changed, or another folder was chosen. Always the whole of them.
    case standingChanged(Standing)
    /// How long ended orders are kept changed. See `CourtCommand.setKeepFor`.
    case keepForChanged(days: Int?)
    /// The court was reset to how it was when first opened: a client
    /// forgets what it kept of its own too. A snapshot follows.
    case courtReset
}

/// The first line each side writes when a client reaches the court over a
/// stream of JSON lines, as with `mantri-court serve --stdio`: the court says
/// `hello` with the contract it speaks, the client answers `hello` with the
/// one it speaks, and from then on every line is one `CourtCommand` (from
/// the client) or one `CourtEvent` (from the court). When the court cannot
/// open, or the client speaks another contract, the court's line is
/// `refused` instead and nothing follows it.
public enum CourtGreeting: Codable, Sendable, Hashable {
    case hello(contractVersion: Int)
    case refused(reason: String)
}

extension CourtGreeting {
    /// The longest line the court reads from a client, in bytes, its end not
    /// counted: room for the largest order there may be (`AttachmentLimits`),
    /// its files as base64 with every character escaped, as an encoder that
    /// writes `/` as `\/` may, and words to spare. A longer line is passed
    /// over unread, with a note, and the court goes on with the next.
    public static let longestLine =
        (AttachmentLimits.pictures + AttachmentLimits.files) / 3 * 4 * 2 + 8 * AttachmentLimits.megabyte
}

/// The one seam between a client and the core: commands in, events out.
public protocol CourtClient: Sendable {
    func send(_ command: CourtCommand) async
    /// A fresh stream of every event from now on. Each caller gets its own.
    func events() async -> AsyncStream<CourtEvent>
}

/// What only the desktop can do for a sign-in: open the Terminal with a
/// command for the King to finish, or a sign-in page in the browser. The
/// shell supplies it, because both are platform matters. A court without
/// one (the terminal client) says what to run instead.
public protocol DesktopOpening: Sendable {
    /// Opens a new Terminal window that runs `command` in the King's login
    /// shell. Returns `true` when the Terminal was asked to open.
    func openTerminal(running command: String) async -> Bool
    /// Opens `url` in the King's browser. Returns `true` when it was handed over.
    func openInBrowser(_ url: URL) async -> Bool
}

/// How DOOT reaches the King outside the window. The shell supplies it,
/// because posting a system notification is a platform matter.
public protocol NotificationPosting: Sendable {
    /// Returns `true` when the notification was handed to the system.
    /// `orderID` is the order it is about, which a click on it opens.
    func post(title: String, body: String, identifier: String, orderID: String) async -> Bool
}

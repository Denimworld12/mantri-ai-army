import CourtContract
import Foundation

/// The court with no window: the one object a client talks to.
///
/// Commands come in through `send`, everything that happens goes out through
/// `events`. Nothing else about the core is visible to a client.
///
/// How work moves through it:
///
/// - The King's order goes into the inbox (see `CourtStore`).
/// - MANTRI hears the inbox one turn at a time, each turn a session of its
///   own (`CourtCore+Mantri`). MANTRI's only tools are the court's:
///   `delegate` starts a court member on a task and returns at once.
/// - Each task is a session of its own, watched by SARATHI
///   (`CourtCore+Tasks`). Several run at once. When one hands its work
///   back, that goes into the inbox too, and MANTRI hears it in a later turn.
/// - An order is finished when MANTRI ends a turn with none of its tasks at
///   work and nothing in the inbox for it. What MANTRI said is the report.
public actor CourtCore: CourtClient {
    public struct Configuration: Sendable {
        /// Where the court's records are kept.
        public var databaseURL: URL
        /// Where each task's own copy of the working folder is made.
        public var worktreesURL: URL
        /// How long a session may be silent before SARATHI flags it.
        public var stallAfter: TimeInterval
        /// How long a session may be silent while a tool call it started,
        /// such as a build or a test run, has not returned. `nil` for the
        /// default, see `Supervisor.toolStallAfter(for:)`.
        public var toolStallAfter: TimeInterval?
        /// Use this exact `claude` program instead of searching for one.
        public var claudePath: String?
        /// Run every persona on this model instead of its own. For cheap test runs.
        public var modelOverride: String?
        /// Use this exact `codex` program instead of searching for one.
        public var codexPath: String?
        /// Run every persona on Codex on this model. For cheap test runs.
        public var codexModelOverride: String?
        /// Use this exact `copilot` program instead of searching for one.
        public var copilotPath: String?
        /// Run every persona on GitHub Copilot on this model, whatever the
        /// King chose. For cheap test runs.
        public var copilotModelOverride: String?
        /// Run every persona on this tool, whatever the King chose. For development.
        public var backendOverride: String?
        /// Use this exact `gh` program instead of searching for one.
        public var ghPath: String?
        /// Whether this court carries work out. `false` for a client that
        /// only looks at the records or checks on Claude Code: it takes up
        /// nothing the last launch left unfinished, tells MANTRI nothing,
        /// and refuses orders, so looking never changes what it looks at.
        public var takesUpWork = true
        /// `off` to run sessions without Context Mode. Otherwise the user's
        /// own install is used if there is one.
        public var contextMode: String?
        /// How many tasks one order may give out, and how many may be at work at once.
        public var taskLimits = TaskLimits.standard
        /// Whether a working folder the court has had no order in asks
        /// before merging a task's work into it. A folder already in use
        /// does not, until the King says so. See `CourtCore+Merges`.
        public var newFoldersAskBeforeMerging = true
        /// Whether a task whose member runs commands waits to start while
        /// this Mac is short of memory or its processors are busy. See `RoomRule`.
        public var waitsForRoom = true

        public init(
            databaseURL: URL, stallAfter: TimeInterval = 120, claudePath: String? = nil, modelOverride: String? = nil
        ) {
            self.databaseURL = databaseURL
            self.worktreesURL = databaseURL.deletingLastPathComponent().appendingPathComponent("worktrees")
            self.stallAfter = stallAfter
            self.claudePath = claudePath
            self.modelOverride = modelOverride
        }

        /// The configuration the app runs with. A debug build refuses the app's
        /// own records (see `AppRecords`), so give it `MANTRI_DATA_DIR`.
        /// Developer overrides, all optional:
        /// `MANTRI_DATA_DIR`, `MANTRI_STALL_SECONDS`, `MANTRI_TOOL_STALL_SECONDS`,
        /// `MANTRI_CLAUDE_PATH`, `MANTRI_MODEL`, `MANTRI_CONTEXT_MODE`, `MANTRI_CODEX_PATH`,
        /// `MANTRI_CODEX_MODEL`, `MANTRI_COPILOT_PATH`, `MANTRI_COPILOT_MODEL`, `MANTRI_BACKEND`,
        /// `MANTRI_MAX_TASKS_PER_ORDER`, `MANTRI_MAX_TASKS_AT_ONCE`, `MANTRI_GH_PATH`,
        /// `MANTRI_WAIT_FOR_ROOM` (`off` to start heavy tasks whatever the room).
        public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> Configuration {
            let folder: URL
            if let override = environment["MANTRI_DATA_DIR"], !override.isEmpty {
                folder = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            } else {
                folder = AppRecords.folder
            }
            var configuration = Configuration(databaseURL: folder.appendingPathComponent("court.sqlite"))
            if let seconds = environment["MANTRI_STALL_SECONDS"].flatMap(TimeInterval.init), seconds > 0 {
                configuration.stallAfter = seconds
            }
            if let seconds = environment["MANTRI_TOOL_STALL_SECONDS"].flatMap(TimeInterval.init), seconds > 0 {
                configuration.toolStallAfter = seconds
            }
            configuration.claudePath = environment["MANTRI_CLAUDE_PATH"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.modelOverride = environment["MANTRI_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.contextMode = environment["MANTRI_CONTEXT_MODE"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.codexPath = environment["MANTRI_CODEX_PATH"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.codexModelOverride = environment["MANTRI_CODEX_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.copilotPath = environment["MANTRI_COPILOT_PATH"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.copilotModelOverride = environment["MANTRI_COPILOT_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.backendOverride = environment["MANTRI_BACKEND"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.ghPath = environment["MANTRI_GH_PATH"].flatMap { $0.isEmpty ? nil : $0 }
            if let count = environment["MANTRI_MAX_TASKS_PER_ORDER"].flatMap(Int.init), count > 0 {
                configuration.taskLimits.perOrder = count
            }
            if let count = environment["MANTRI_MAX_TASKS_AT_ONCE"].flatMap(Int.init), count > 0 {
                configuration.taskLimits.atOnce = count
            }
            if environment["MANTRI_WAIT_FOR_ROOM"]?.trimmingCharacters(in: .whitespaces).lowercased() == "off" {
                configuration.waitsForRoom = false
            }
            return configuration
        }
    }

    /// The most tasks the court gives out: per order, and at work at once.
    ///
    /// A confused MANTRI can give work out on every result it hears, and
    /// each task is a session that spends the account's allowance (and for
    /// SENAPATI a copy of the folder). Past either limit `delegate` is
    /// refused, with a message, rather than queued.
    public struct TaskLimits: Sendable, Equatable {
        /// Tasks one order may give out, counting those that have ended.
        public var perOrder: Int
        /// Tasks of all orders that may be at work at the same moment.
        public var atOnce: Int

        public init(perOrder: Int, atOnce: Int) {
            self.perOrder = perOrder
            self.atOnce = atOnce
        }

        public static let standard = TaskLimits(perOrder: 30, atOnce: 12)
    }

    let court: CourtDefinition
    let store: CourtStore
    let taskLimits: TaskLimits
    /// Every CLI tool the court can run a session on.
    let registry: BackendRegistry
    let dispatch: Dispatch
    let git: Git
    /// Where git runs, so that a slow command never holds this actor.
    let gitLane = GitLane()
    let worktreesFolder: URL
    let now: @Sendable () -> Date
    /// Seconds the Mac has been awake. SARATHI measures silence with it.
    let awake: @Sendable () -> TimeInterval
    /// See `Configuration.takesUpWork`.
    let takesUpWork: Bool
    /// See `Configuration.newFoldersAskBeforeMerging`.
    let newFoldersAskBeforeMerging: Bool
    /// GitHub's own program, run for the King after a click. See `CourtCore+GitHub`.
    let gitHubCLI: GitHubCLI
    /// Opens the Terminal or the browser for a sign-in. `nil` in a court with no window.
    let desktop: (any DesktopOpening)?
    /// Whether a command run here can start a Windows program, as proven
    /// when the court opened. In WSL2, a persona whose commands must stay in
    /// the working folder is refused unless none can (`WindowsPrograms`).
    let windowsPrograms: WindowsPrograms.Finding
    /// Held for as long as this court is open, when it takes up work, so no
    /// other process takes up the same work. See `CourtLock`.
    private let lock: CourtLock?
    /// Measures the room on this Mac before a heavy task starts. `nil` to
    /// start every task whatever the room. See `CourtCore+Room`.
    let roomGauge: RoomGauge?

    /// How long `shutdown` waits for sessions to end. Longer than the time
    /// a stopped process is given before it is killed and its output drained.
    private let shutdownTimeout: TimeInterval
    /// How long `shutdown` waits for git work under way, which is longer so
    /// that a landing can finish and have its result recorded.
    private let gitShutdownTimeout: TimeInterval
    /// How long to wait before each new try of a turn of MANTRI's, or of a
    /// court member's session, that ended with an error. Once every one has
    /// been used the order, or the task, fails.
    let turnRetryDelays: [TimeInterval]

    var supervisor: Supervisor
    private var personas: [PersonaID: PersonaState] = [:]
    /// Whether the tool MANTRI runs on is ready. Orders wait for it.
    var readiness: BackendReadiness = .unknown
    /// Which tool each persona runs on, as the King chose.
    var choice = BackendChoice()
    /// Every persona on this tool whatever the King chose (`MANTRI_BACKEND`).
    let backendOverride: BackendID?
    /// What this computer lets each tool do (see `HostRules`).
    let hostRules: HostRules
    /// Each account's readiness, by account id, as last checked.
    var accountReadiness: [String: BackendReadiness] = [:]
    var accountsBeingChecked: Set<String> = []
    /// The models each tool offers, as last asked.
    var backendModels: [BackendID: [ModelChoice]] = [:]
    /// The model the King chose for each tool, kept in memory so starting a
    /// session never waits on the records.
    var chosenModels: [BackendID: String] = [:]
    /// Accounts the King added. Every tool also has its ordinary account.
    var addedAccounts: [CourtStore.AccountRecord] = []
    /// What is known of each account's allowance, by account id.
    var accountUsage: [String: CourtStore.AccountUsage] = [:]
    /// The account the King chose on each tool for MANTRI and for the members, by account id.
    var accountChoices: [AccountUse: [BackendID: String]] = [:]
    var workspace: Workspace?
    private var workspaceChoices = 0
    private var ticker: Task<Void, Never>?
    private var listeners: [UUID: AsyncStream<CourtEvent>.Continuation] = [:]

    /// Orders the court has not finished, by id.
    var orders: [String: Order] = [:]
    /// Every task of those orders, finished or not, by task id.
    var delegations: [String: Delegation] = [:]
    /// The top of a task's own copy of the working folder, by task id.
    var worktreeRoots: [String: String] = [:]
    /// What was checked out in the King's folder when a task began, by task id.
    var startPoints: [String: CheckedOut] = [:]
    /// The held work a task's copy was made from, by task id, when it builds
    /// on an earlier task of its order (see `CourtCore+Merges`).
    var builtOns: [String: BuiltOn] = [:]
    /// Commits of the King's folder that a copy built on held work lacks, by task id.
    var commitsNotInCopy: [String: Int] = [:]
    /// Folders a task's copy has no files for, because each is a repository of its own, by task id.
    var repositoriesLeftEmpty: [String: [String]] = [:]
    /// The installed dependencies in a task's copy, by task id.
    var dependencies: [String: CopiedDependencies] = [:]
    /// Where a task from the last launch can be taken up again, by task id.
    var resumable: [String: ResumePoint] = [:]
    /// Tasks of the last launch that had handed their work back, with how
    /// far bringing it in had gone, by task id. They are finished from
    /// there, not run again.
    var handedBack: [String: HandBack] = [:]
    /// MANTRI's turn, while there is one. There is never more than one.
    var turn: MantriTurn?
    /// The running orders MANTRI has not taken up yet, as last told to the clients.
    var waitingOrderIDs: [String] = []
    /// The tasks that have a session running now, by task id.
    var tasks: [String: TaskSession] = [:]
    /// Tasks whose folder git is still making, by the id they will have.
    /// Such a task is not yet in the records.
    var preparing: [String: Preparation] = [:]
    /// Tasks whose session has ended and whose work is being brought into
    /// the King's folder, by task id. Still the order's work until that is done.
    var landing: Set<String> = []
    /// Git jobs handed to the lane and not yet finished.
    private var gitJobs = 0
    /// Orders that are being stopped or have failed, until their sessions are gone.
    var endings: [String: Ending] = [:]
    /// How long after it is given an order may be taken back. See `CourtCore+TakeBack`.
    var takeBackWindow = CourtContract.takeBackSeconds
    /// What each running task is doing right now, by task id.
    var latestLine: [String: String] = [:]
    /// The message each session is part-way through writing, as last told
    /// to the clients, by session key: the orchestrator's, or a task id.
    var drafts: [String: ReplyDraft] = [:]
    /// The task each court member was last seen working on.
    var lastActiveTask: [PersonaID: String] = [:]
    /// Work left by the last launch has been taken up again.
    var recovered = false
    /// Session processes the last launch recorded and did not see end.
    /// They are ended before any work is taken up again.
    private var leftoverProcesses: [CourtStore.SessionProcess] = []
    /// Ending them, while that is under way.
    private var endingLeftovers: Task<Void, Never>?
    var shuttingDown = false
    /// Turns of MANTRI's that ended with an error and were tried again, by
    /// order id, since the order's last turn that ended well.
    var turnRetries: [String: Int] = [:]
    /// Orders whose failed turn waits to be tried again, by order id.
    var retryWaits: [String: Task<Void, Never>] = [:]
    /// Sessions of a task that ended with an error and were tried again, by task id.
    var taskRetries: [String: Int] = [:]
    /// Tasks whose failed session waits to be tried again, by task id. Such
    /// a task is at work as far as anyone outside is concerned.
    var taskRetryWaits: [String: Task<Void, Never>] = [:]
    /// Tasks whose session reached its account's limit and were moved to
    /// another account. A task is moved once.
    var movedForLimit: Set<String> = []
    /// How many times each task's conversation filled up and it went on in
    /// a new session, by task id. See `CourtCore.mostFreshStarts`.
    var freshStarts: [String: Int] = [:]
    /// Tasks the King had started again after they failed or were stopped,
    /// until MANTRI hears how the new try ended. See `retryTask`.
    var retriedByKing: Set<String> = []
    /// Waiting parts of plans whose King has been asked, in this launch,
    /// what becomes of them now that a task they wait for was dropped.
    var partsAskedAbout: Set<String> = []
    /// Tasks and orders whose work went on on another tool because its own
    /// had nothing left, keyed as `switchKey` makes them. A task, or
    /// MANTRI's part in an order, moves to another tool once.
    var switchedTools: Set<String> = []
    /// What went on on another tool under each order, in words for its report, by order id.
    var toolSwitches: [String: [String]] = [:]
    /// Orders that have been told they reached a task limit, by order id
    /// and limit, so the King's notice is shown once.
    var limitsNoted: Set<String> = []
    /// Questions and plans court members put to the King that wait for an answer, by question id.
    var questions: [String: CourtQuestion] = [:]
    /// The tool call each open question was asked with, by question id. See `AskCall`.
    var askCalls: [String: AskCall] = [:]
    /// The King's answers that could not reach a task's session and are told
    /// to its next one, by task id.
    var pendingAnswers: [String: String] = [:]
    /// The King's words to an interrupted task that wait for its next
    /// session, by task id, oldest first. They are on record as told only
    /// once a session starts with them. See `CourtCore+Interrupt`.
    var wordsForInterrupted: [String: [String]] = [:]
    /// Orders being deleted, and tasks whose kept folder is being removed.
    var deleting: Set<String> = []
    var discarding: Set<String> = []
    /// Tasks whose held work is being merged at the King's word.
    var merging: Set<String> = []
    /// Held work whose review is being set up or is under way, by task id.
    var reviewing: Set<String> = []
    /// The review sessions running now, by the id of the task whose work they read.
    var reviewSessions: [String: ReviewSession] = [:]
    /// Who is signed in to `gh`, as last checked.
    var github = GitHubStatus()
    /// The GitHub actions court members asked for in this launch, by id.
    var githubActions: [String: GitHubAction] = [:]
    /// The members' calls that wait on the King's click, by action id.
    var githubWaits: [String: GitHubWait] = [:]
    /// The kinds of step the King let run without a click for the rest of a task, by task id (`ApprovalScope.thisTask`).
    var taskApprovals: [String: Set<GitHubAction.Kind>] = [:]
    /// The sign-ins the King started from the window, by account id.
    var signIns: [String: SignInProgress] = [:]
    /// In-app sign-ins whose tool has not yet said they are done, by account id.
    var signInsUnderWay: [String: AppSignIn] = [:]
    /// Tasks waiting for a sign-in to their member's tool, by task id. See `SignInWait`.
    var signInHolds: [String: SignInHold] = [:]
    /// The King's words for tasks that had no session to take them, by task
    /// id, oldest first. Each task is told them first when it carries on.
    var heldWords: [String: [HeldWords]] = [:]
    /// The tasks between tries, as last announced.
    var announcedRetrying: [String] = []
    /// Tasks that wait for room on this Mac before they start, by task id.
    /// Each also has its wait in `taskRetryWaits`. See `CourtCore+Room`.
    var roomHolds: [String: RoomHold] = [:]
    /// The tasks waiting for room, as last announced.
    var announcedRoomWaits: [RoomWait] = []
    /// When a measured task last started, so that the next waits an interval:
    /// the load a start adds takes a while to show.
    var lastMeasuredStart: Date?
    /// How many times a task has come to wait for room, to keep the queue in the order they came.
    var roomArrivals = 0
    /// Tasks the court stopped trying, held for the King, by task id. See `CourtCore+Stuck`.
    var stuckHolds: [String: StuckHold] = [:]
    /// When each member's sessions ended abruptly lately, by member and tool (`crashKey`).
    var memberCrashes: [String: [Date]] = [:]
    /// How many abrupt ends, how close together, hold a task. See `CrashLoop`.
    let crashLoop: CrashLoop
    /// How long a held task waits, at the King's word, before it is tried again.
    let stuckWait: TimeInterval
    /// The processes seen under each task's sessions, by task id, so that
    /// those still running once the task has stopped can be found again.
    /// See `CourtCore+Processes`.
    var seenProcesses: [String: [ProcessTree.Entry]] = [:]
    /// When each process group led by one of those was last seen with
    /// something in it, by task id and the leader's id, in seconds since
    /// 1970. See `ProcessStatus.find`.
    var seenGroups: [String: [pid_t: TimeInterval]] = [:]
    /// When that was last looked at.
    var lastProcessLook = Date.distantPast

    /// The pauses before a failed turn of MANTRI's, or a member's failed session, is tried again.
    public static let standardTurnRetryDelays: [TimeInterval] = [3, 8, 20]

    /// Where a task's last session ran: its conversation, tool and account.
    struct ResumePoint {
        var sessionID: String?
        var backend: BackendID?
        var accountID: String?
    }

    /// What a task had handed back, as the records keep it until the task is recorded as ended.
    struct HandBack {
        var result: String
        /// What became of its files, once they were in the King's folder
        /// and its copy was to be removed.
        var broughtIn: String?
    }

    /// One of MANTRI's turns: a session that hears what the inbox holds for one order.
    struct MantriTurn {
        /// Tells this turn's events apart from a turn that was replaced.
        var token = UUID()
        var orderID: String
        /// What the turn was started to tell MANTRI. Marked delivered only if the turn ends well.
        var items: [CourtStore.InboxItem]
        /// What the King did in the folder that the turn told MANTRI too. Marked delivered with `items`.
        var news: [CourtStore.FolderNews] = []
        var run: SessionRun
        /// The tool and account the turn runs on.
        var backend: BackendID
        var accountID: String
        /// The brief the turn was opened with, when it replaced a conversation.
        var handoffID: String?
        /// The turn continued an earlier conversation.
        var resumed: Bool
        /// The conversation it tried to continue no longer exists.
        var conversationLost = false
        /// Nobody is signed in to the account it ran on any more.
        var signedOut = false
        /// The turn's account said it reached its usage limit.
        var reachedLimit = false
        /// Its conversation holds as much as the model can take.
        var contextFull = false
        /// Set when a safety check on the session failed; the order fails with it.
        var guardFailure: String?
        var lastResult: (text: String, isError: Bool)?
        var lastWords: String?
    }

    /// The session working on one task.
    struct TaskSession {
        var token = UUID()
        var delegationID: String
        var run: SessionRun
        /// The tool and account the session runs on.
        var backend: BackendID
        var accountID: String
        /// The brief the session was opened with, when it replaced another.
        var handoffID: String?
        var resumed: Bool
        var conversationLost = false
        var guardFailure: String?
        /// The King stopped this one task; the rest of its order goes on.
        var stoppedByKing = false
        /// The King interrupted this session's turn: once it ends, the task
        /// waits for the King's word. See `CourtCore+Interrupt`.
        var interruptedByKing = false
        /// What the task is to be told when it is taken up again as soon as
        /// this interrupted session ends, because the King has already said
        /// to go on. `nil` while it is to wait.
        var carryOnWhenEnded: String?
        /// The King closed this task as done: what it wrote is brought in as
        /// if it had handed the work back. See `closeTaskAsDone`.
        var closedByKing = false
        /// What the King wants done about the task, if the card said.
        var stopIntent: TaskStopIntent?
        /// What the court member handed back with the `report` tool.
        var reported: String?
        /// The session's account said it reached its usage limit.
        var reachedLimit = false
        /// Nobody is signed in to the account it ran on any more.
        var signedOut = false
        /// Its conversation holds as much as the model can take.
        var contextFull = false
        var lastResult: (text: String, isError: Bool)?
        /// The session's own process, once it is running.
        var process: ProcessTree.Entry?
    }

    /// ACHARYA's session reading held work for the King (see `CourtCore+Review`).
    struct ReviewSession {
        var token = UUID()
        var run: SessionRun
        var backend: BackendID
        var accountID: String
        var orderID: String
        /// As it was when it began; the finished review is made from it.
        var review: MergeReview
        var guardFailure: String?
        var stoppedByKing = false
        var reported: String?
        var signedOut = false
        var lastResult: (text: String, isError: Bool)?
    }

    /// A task that MANTRI has given out and that waits for its folder.
    struct Preparation {
        var orderID: String
        /// The turn of MANTRI's that gave the task out. It is not over until
        /// `work` is. `nil` for a part of a plan, which no turn gave out.
        var turn: UUID?
        /// Ends when the task has been started, or given up and its folder taken away.
        var work: Task<Void, Never>
        /// Calls off the work the wait is for.
        var stop: GitStop
    }

    /// How an order that is being wound up will be recorded.
    struct Ending {
        var status: OrderStatus
        var reason: String
        /// The King took the order back: once its sessions are gone it leaves the records.
        var takesBack = false
    }

    /// Opens the court with its bundled personas, its records at
    /// `configuration.databaseURL`, and the user's `claude` CLI as the model.
    ///
    /// A court that takes up work refuses to open, with a plain message,
    /// while another process has a court at work on the same records.
    public init(
        configuration: Configuration, notifier: (any NotificationPosting)?, desktop: (any DesktopOpening)? = nil
    ) throws {
        // Before anything is made there: no lock, no records, no Codex or Copilot homes.
        try AppRecords.guardAgainstOpening(configuration.databaseURL)
        try AppRecords.guardAgainstOpening(configuration.worktreesURL)
        // Taken before the records are read, so that what this court finds
        // unfinished is not also being carried out by another.
        let lock = configuration.takesUpWork ? try CourtLock(beside: configuration.databaseURL) : nil
        let locator = ClaudeLocator(explicitPath: configuration.claudePath)
        try self.init(
            court: CourtDefinition.load(from: CourtDefinition.bundledDirectory()),
            store: CourtStore(url: configuration.databaseURL),
            registry: BackendRegistry(Self.standardBackends(configuration, claude: locator)),
            backendOverride: configuration.backendOverride.map(BackendID.init(rawValue:)),
            notifier: notifier,
            gitHubCLI: GitHubCLI(locator: ProgramLocator(program: "gh", explicitPath: configuration.ghPath)),
            desktop: desktop,
            stallAfter: configuration.stallAfter,
            toolStallAfter: configuration.toolStallAfter,
            worktreesFolder: configuration.worktreesURL,
            takesUpWork: configuration.takesUpWork,
            taskLimits: configuration.taskLimits,
            newFoldersAskBeforeMerging: configuration.newFoldersAskBeforeMerging,
            lock: lock,
            roomGauge: configuration.waitsForRoom ? .live : nil,
            // An app started from the Dock has a bare PATH; look where the locator looks.
            git: Git(searchPath: locator.searchPath(for: URL(fileURLWithPath: "/usr/bin/git"))),
            // Proven at each launch, in the folder SENAPATI's copies are made beside.
            windowsPrograms: WindowsPrograms.probe(scratch: configuration.databaseURL.deletingLastPathComponent()))
    }

    /// The tools the app's court runs on. Their order is the switching
    /// order: Claude Code, then Codex, then GitHub Copilot. Making them
    /// starts nothing and makes no folder.
    static func standardBackends(_ configuration: Configuration, claude locator: ClaudeLocator) -> [any SessionBackend] {
        let dataFolder = configuration.databaseURL.deletingLastPathComponent()
        return [
            ClaudeCLIBackend(
                locator: locator, modelOverride: configuration.modelOverride,
                contextMode: ContextModeLocator(choice: .init(setting: configuration.contextMode))),
            CodexAppServerBackend(
                locator: ProgramLocator(program: "codex", explicitPath: configuration.codexPath),
                homesFolder: dataFolder.appendingPathComponent("codex-homes"),
                modelOverride: configuration.codexModelOverride),
            // Last in the switching order: after Claude Code and Codex.
            CopilotACPBackend(
                locator: ProgramLocator(program: "copilot", explicitPath: configuration.copilotPath),
                homesFolder: dataFolder.appendingPathComponent("copilot-homes"),
                modelOverride: configuration.copilotModelOverride),
        ]
    }

    /// A court over one backend, as the tests run it. Unlike the app's,
    /// its new folders merge by themselves unless a test says otherwise.
    init(
        court: CourtDefinition, store: sending CourtStore, backend: any SessionBackend,
        notifier: (any NotificationPosting)?, gitHubCLI: GitHubCLI = GitHubCLI(), desktop: (any DesktopOpening)? = nil,
        stallAfter: TimeInterval, toolStallAfter: TimeInterval? = nil,
        worktreesFolder: URL, takesUpWork: Bool = true, taskLimits: TaskLimits = .standard,
        newFoldersAskBeforeMerging: Bool = false, lock: CourtLock? = nil, roomGauge: RoomGauge? = nil, git: Git = Git(),
        windowsPrograms: WindowsPrograms.Finding = .notOnWSL,
        shutdownTimeout: TimeInterval = LineProcess.killGrace + LineProcess.drainGrace + 5,
        gitShutdownTimeout: TimeInterval = 120,
        turnRetryDelays: [TimeInterval] = CourtCore.standardTurnRetryDelays,
        crashLoop: CrashLoop = .standard, stuckWait: TimeInterval = CourtCore.standardStuckWait,
        now: @escaping @Sendable () -> Date = { Date() },
        awake: @escaping @Sendable () -> TimeInterval = CourtCore.awakeTime
    ) throws {
        try self.init(
            court: court, store: store, registry: BackendRegistry([backend]), notifier: notifier, gitHubCLI: gitHubCLI,
            desktop: desktop, stallAfter: stallAfter,
            toolStallAfter: toolStallAfter, worktreesFolder: worktreesFolder, takesUpWork: takesUpWork, taskLimits: taskLimits,
            newFoldersAskBeforeMerging: newFoldersAskBeforeMerging, lock: lock, roomGauge: roomGauge, git: git,
            windowsPrograms: windowsPrograms,
            shutdownTimeout: shutdownTimeout, gitShutdownTimeout: gitShutdownTimeout, turnRetryDelays: turnRetryDelays,
            crashLoop: crashLoop, stuckWait: stuckWait, now: now, awake: awake)
    }

    init(
        court: CourtDefinition, store: sending CourtStore, registry: BackendRegistry, backendOverride: BackendID? = nil,
        hostRules: HostRules = .current,
        notifier: (any NotificationPosting)?, gitHubCLI: GitHubCLI = GitHubCLI(), desktop: (any DesktopOpening)? = nil,
        stallAfter: TimeInterval, toolStallAfter: TimeInterval? = nil,
        worktreesFolder: URL, takesUpWork: Bool = true, taskLimits: TaskLimits = .standard,
        newFoldersAskBeforeMerging: Bool = false, lock: CourtLock? = nil, roomGauge: RoomGauge? = nil, git: Git = Git(),
        windowsPrograms: WindowsPrograms.Finding = .notOnWSL,
        shutdownTimeout: TimeInterval = LineProcess.killGrace + LineProcess.drainGrace + 5,
        gitShutdownTimeout: TimeInterval = 120,
        turnRetryDelays: [TimeInterval] = CourtCore.standardTurnRetryDelays,
        crashLoop: CrashLoop = .standard, stuckWait: TimeInterval = CourtCore.standardStuckWait,
        now: @escaping @Sendable () -> Date = { Date() },
        awake: @escaping @Sendable () -> TimeInterval = CourtCore.awakeTime
    ) throws {
        self.crashLoop = crashLoop
        self.stuckWait = stuckWait
        self.newFoldersAskBeforeMerging = newFoldersAskBeforeMerging
        self.windowsPrograms = windowsPrograms
        self.shutdownTimeout = shutdownTimeout
        self.gitShutdownTimeout = max(gitShutdownTimeout, shutdownTimeout)
        self.turnRetryDelays = turnRetryDelays
        self.takesUpWork = takesUpWork
        self.taskLimits = taskLimits
        self.lock = lock
        self.roomGauge = roomGauge
        self.court = court
        self.store = store
        self.registry = registry
        self.backendOverride = backendOverride.flatMap { registry.backend($0) == nil ? nil : $0 }
        self.hostRules = hostRules
        self.dispatch = Dispatch(poster: notifier)
        self.gitHubCLI = gitHubCLI
        self.desktop = desktop
        self.git = git
        self.worktreesFolder = worktreesFolder
        self.now = now
        self.awake = awake
        self.supervisor = Supervisor(stallAfter: stallAfter, toolStallAfter: toolStallAfter)

        let start = now()
        for info in court.infos {
            personas[info.id] = PersonaState(persona: info.id, status: .idle, detail: "", since: start)
        }
        // Work the last launch left unfinished. It is taken up again once
        // Claude Code is known to be ready (see `recover`).
        for order in try store.runningOrders() {
            orders[order.id] = order
        }
        // As `remember` holds them, which an initializer cannot call.
        for record in try store.tasksOfRunningOrders() {
            delegations[record.delegation.id] = record.delegation
            worktreeRoots[record.delegation.id] = record.worktreeRoot
            startPoints[record.delegation.id] = record.startedFrom.map(CheckedOut.init(recorded:))
            builtOns[record.delegation.id] = record.builtOn.flatMap(BuiltOn.init(recorded:))
            resumable[record.delegation.id] = ResumePoint(
                sessionID: record.sessionID, backend: record.backend, accountID: record.accountID)
            if record.delegation.status == .running, let result = record.handedBack {
                handedBack[record.delegation.id] = HandBack(result: result, broughtIn: record.broughtIn)
            }
        }
        // A set-aside order's questions stay open until it is taken up again.
        let setAside = Set(try store.setAsideOrders().map(\.id))
        for var question in try store.openQuestions() {
            if delegations[question.delegationID]?.status == .running {
                questions[question.id] = question
            } else if setAside.contains(question.orderID) {
                continue
            } else if takesUpWork {
                // Its task ended as the last launch closed, before the question could be withdrawn.
                question.status = .withdrawn
                question.withdrawnBecause = "The task had ended when the app reopened."
                question.endedAt = now()
                try store.save(question)
            }
        }
        for words in try store.heldWords() {
            if delegations[words.delegationID]?.status == .running {
                heldWords[words.delegationID, default: []].append(words)
            } else if setAside.contains(words.orderID) {
                // Kept for when the order is taken up again (takeUpOrder).
                continue
            } else if takesUpWork {
                try store.deleteHeldWords(delegationID: words.delegationID)
            }
        }
        choice = try store.backendChoice(fallback: registry.fallback)
        for backend in registry.backends {
            if let model = try store.setting(Self.modelSettingKey(backend.id)) { chosenModels[backend.id] = model }
        }
        // Ended orders older than the King keeps them go before the accounts are read and
        // the court opens. Only ended orders go, and nothing read so far holds one.
        if takesUpWork { Self.removeOrdersPastKeeping(store: store, worktreesFolder: worktreesFolder, now: now()) }
        addedAccounts = try store.addedAccounts()
        accountUsage = try store.accountUsage()
        accountChoices = try Self.readAccountChoices(store: store, backends: registry.ids)
        // Read before any session of this launch is recorded beside them.
        leftoverProcesses = try store.sessionProcesses()
        // A folder that holds the court's own records, chosen before that was
        // refused, is not taken up again: the King chooses another.
        if let saved = try store.workspacePath, let restored = try? Workspace.validated(path: saved),
            (try? restored.checkApart(from: [store.url.deletingLastPathComponent(), worktreesFolder])) != nil
        {
            workspace = restored
            // Decided now for a folder in use since before folders asked, so
            // that it goes on merging by itself as it did.
            _ = try Self.decideAsksBeforeMerging(
                in: restored.path, store: store, newFoldersAsk: newFoldersAskBeforeMerging, recording: takesUpWork)
        }
    }

    /// Holds a task of a running order in memory, as the records keep it.
    func remember(_ record: CourtStore.TaskRecord) {
        delegations[record.delegation.id] = record.delegation
        worktreeRoots[record.delegation.id] = record.worktreeRoot
        startPoints[record.delegation.id] = record.startedFrom.map(CheckedOut.init(recorded:))
        builtOns[record.delegation.id] = record.builtOn.flatMap(BuiltOn.init(recorded:))
        resumable[record.delegation.id] = ResumePoint(
            sessionID: record.sessionID, backend: record.backend, accountID: record.accountID)
        if record.delegation.status == .running, let result = record.handedBack {
            handedBack[record.delegation.id] = HandBack(result: result, broughtIn: record.broughtIn)
        }
    }

    // MARK: - The seam

    public func events() -> AsyncStream<CourtEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<CourtEvent>.makeStream(bufferingPolicy: .unbounded)
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        return stream
    }

    public func send(_ command: CourtCommand) async {
        switch command {
        case .refresh:
            emit(.snapshot(snapshot()))
        case .checkBackends:
            await checkBackends()
        case .checkBackendsAgain:
            await checkBackends(retryingResting: true)
        case .chooseBackend(let persona, let backend):
            chooseBackend(backend, for: persona)
        case .allowToolSwitching(let allowed):
            allowToolSwitching(allowed)
        case .chooseModel(let backend, let model):
            chooseModel(model, for: backend)
        case .addAccount(let backend, let label, let configPath):
            await addAccount(backend: backend, label: label, configPath: configPath)
        case .removeAccount(let accountID):
            removeAccount(accountID)
        case .chooseWorkspace(let path):
            await chooseWorkspace(path: path)
        case .issueOrder(let text, let attachments):
            issueOrder(text: text, attachments: attachments ?? [])
        case .stopOrder(let orderID):
            stopOrder(orderID: orderID)
        case .takeBackOrder(let orderID):
            takeBackOrder(orderID: orderID)
        case .setOrderAside(let orderID):
            setOrderAside(orderID: orderID)
        case .takeUpOrder(let orderID):
            takeUpOrder(orderID: orderID)
        case .stopTask(let delegationID, let intent):
            stopTask(delegationID: delegationID, intent: intent)
        case .keepWaiting(let orderID, let delegationID):
            keepWaiting(orderID: orderID, delegationID: delegationID)
        case .moveTask(let delegationID, let backend):
            moveTask(delegationID: delegationID, to: backend)
        case .startWithoutRoom(let delegationID):
            startWithoutRoom(delegationID: delegationID)
        case .waitOnStuckTask(let delegationID):
            waitOnStuckTask(delegationID: delegationID)
        case .readTaskProcesses(let delegationID):
            await readTaskProcesses(delegationID: delegationID)
        case .endTaskProcesses(let delegationID):
            await endTaskProcesses(delegationID: delegationID)
        case .closeTaskAsDone(let delegationID):
            closeTaskAsDone(delegationID: delegationID)
        case .retryTask(let delegationID):
            retryTask(delegationID: delegationID)
        case .startWaitingTask(let delegationID):
            startWaitingTask(delegationID: delegationID)
        case .tellTask(let delegationID, let text):
            tellTask(delegationID: delegationID, text: text)
        case .interruptTask(let delegationID):
            interruptTask(delegationID: delegationID)
        case .carryOnTask(let delegationID):
            carryOnTask(delegationID: delegationID)
        case .followUp(let orderID, let text):
            followUp(orderID: orderID, text: text)
        case .answerQuestion(let questionID, let choices, let verdict, let note):
            answerQuestion(questionID: questionID, choices: choices, verdict: verdict, note: note)
        case .loadOrder(let orderID):
            loadOrder(orderID: orderID)
        case .loadAttachment(let orderID, let index):
            loadAttachment(orderID: orderID, index: index)
        case .deleteOrder(let orderID):
            await deleteOrder(orderID: orderID)
        case .removeKeptWorktree(let delegationID):
            await removeKeptWorktree(delegationID: delegationID)
        case .putBackOnMergeCard(let delegationID):
            await putBackOnMergeCard(delegationID: delegationID)
        case .setAskBeforeMerging(let asks):
            setAskBeforeMerging(asks)
        case .mergeWork(let delegationID):
            await mergeWork(delegationID: delegationID)
        case .mergeWithoutReview(let delegationID):
            await mergeWork(delegationID: delegationID, withoutReview: true)
        case .discardWork(let delegationID):
            discardWork(delegationID: delegationID)
        case .readHeldChanges(let delegationID):
            await readHeldChanges(delegationID: delegationID)
        case .readTaskChanges(let delegationID):
            await readTaskChanges(delegationID: delegationID)
        case .reviewWork(let delegationID):
            await reviewWork(delegationID: delegationID)
        case .stopReview(let delegationID):
            stopReview(delegationID: delegationID)
        case .setReviewBeforeMerging(let reviews):
            setReviewBeforeMerging(reviews)
        case .checkGitHub:
            await checkGitHub()
        case .signIn(let accountID):
            await signIn(accountID: accountID)
        case .signInToGitHub:
            await signInToGitHub()
        case .runGitHubAction(let actionID, let scope):
            await runGitHubAction(actionID: actionID, scope: scope ?? .once)
        case .declineGitHubAction(let actionID):
            declineGitHubAction(actionID: actionID)
        case .addDirection(let text):
            addDirection(text)
        case .changeDirection(let id, let text):
            changeDirection(id: id, to: text)
        case .removeDirection(let id):
            removeDirection(id: id)
        case .checkFolderRules:
            emitStanding()
        case .giveFolderRules(let gives):
            giveFolderRules(gives)
        case .setStepMode(let mode):
            setStepMode(mode)
        case .setStepRule(let kind, let rule):
            setStepRule(rule, for: kind)
        case .setDecisionMode(let mode):
            setDecisionMode(mode)
        case .saveTemplate(let name, let text):
            saveTemplate(name: name, text: text)
        case .changeTemplate(let id, let name, let text):
            changeTemplate(id: id, name: name, text: text)
        case .setKeepFor(let days):
            setKeepFor(days: days)
        case .deleteAllContent:
            await deleteAllContent()
        case .resetEverything:
            await resetEverything()
        case .chooseAccount(let backend, let use, let accountID):
            chooseAccount(accountID, for: use, on: backend)
        case .removeTemplate(let id):
            removeTemplate(id: id)
        }
    }

    /// Stops every running session and waits until each `claude` process is
    /// really gone. Call before the app exits.
    ///
    /// The orders themselves are not ended. A task that had not handed its
    /// work back stays recorded as running, with the conversation it was
    /// in, and is taken up again at the next launch; what MANTRI had not yet
    /// heard stays in the inbox.
    ///
    /// The wait matters: a session that ignores the polite stop is only
    /// killed a few seconds later, by code in this process. An app that quit
    /// straight after asking would exit before that could happen and leave
    /// the session running with nobody watching it.
    ///
    /// Git work that is under way is waited for in the same way, so that a
    /// task's work is not left half brought in. It does not delay the
    /// stopping of the sessions, which are told to stop at once.
    ///
    /// Returns `false` if a session or a git command was still there when
    /// the wait ran out.
    @discardableResult
    public func shutdown() async -> Bool {
        shuttingDown = true
        cancelSignIns()
        for wait in retryWaits.values { wait.cancel() }
        retryWaits = [:]
        for wait in taskRetryWaits.values { wait.cancel() }
        taskRetryWaits = [:]
        turn?.run.stop()
        for session in tasks.values { session.run.stop() }
        for review in reviewSessions.values { review.run.stop() }
        let started = Date()
        let sessionsDeadline = started.addingTimeInterval(shutdownTimeout)
        let gitDeadline = started.addingTimeInterval(gitShutdownTimeout)
        while turn != nil || !tasks.isEmpty || !reviewSessions.isEmpty, Date() < sessionsDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        while gitJobs > 0, Date() < gitDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        ticker?.cancel()
        ticker = nil
        return turn == nil && tasks.isEmpty && reviewSessions.isEmpty && gitJobs == 0
    }

    /// Runs a piece of git work off this actor and waits for what it made.
    ///
    /// The actor is free while it waits: other sessions are heard, SARATHI
    /// checks for stalls, commands are taken. So whatever the caller knew
    /// before the wait may have changed after it, and must be looked at again.
    func offActor<T: Sendable>(_ job: @escaping @Sendable () -> T) async -> T {
        gitJobs += 1
        defer { gitJobs -= 1 }
        return await gitLane.run(job)
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    func emit(_ event: CourtEvent) {
        for listener in listeners.values { listener.yield(event) }
    }

    /// Every order with its tasks and report, but not its activity: a
    /// client asks for that one order at a time (`loadOrder`).
    func snapshot() -> CourtSnapshot {
        var records: [OrderRecord] = []
        persist { records = try store.loadRecords(activity: false) }
        return CourtSnapshot(
            court: court.infos,
            personas: court.infos.compactMap { personas[$0.id] },
            readiness: readiness,
            backends: backendStatuses(),
            backendChoice: effectiveChoice,
            workspacePath: workspace?.path,
            orders: withAttachments(records),
            runningOrderIDs: records.map(\.id).filter { orders[$0] != nil },
            waitingOrderIDs: waitingOrderIDs,
            stalls: supervisor.flags,
            keptWorktrees: keptWorktrees(),
            asksBeforeMerging: workspaceAsksBeforeMerging(),
            waitingMerges: waitingMerges(),
            reviewsBeforeMerging: workspaceReviewsBeforeMerging(),
            github: github,
            githubActions: githubActionList(),
            signIns: signIns.values.sorted { $0.id < $1.id },
            standing: standing(),
            signInWaits: signInWaitList(),
            heldWords: heldWordList(), retryingTaskIDs: tasksBetweenTries().map(\.id), stuckTasks: stuckTaskList(),
            roomWaits: roomWaitList(), keepForDays: keepForDays())
    }

    // MARK: - Commands

    private func chooseWorkspace(path: String) async {
        workspaceChoices += 1
        let choice = workspaceChoices
        do {
            let chosen = try Workspace.validated(path: path)
            guard canChange(to: chosen) else { return }
            try chosen.checkApart(from: [store.url.deletingLastPathComponent(), worktreesFolder])
            // Git looks through the folder off the actor: it may be a large one.
            let git = git
            let problem = await offActor { () -> Workspace.Problem? in
                do { try chosen.checkIsNotAFolderOfRepositories(git: git) } catch { return error as? Workspace.Problem }
                return nil
            }
            guard choice == workspaceChoices else { return }
            if let problem { throw problem }
            // An order may have been given meanwhile.
            guard canChange(to: chosen) else { return }
            workspace = chosen
            persist { try store.setWorkspacePath(chosen.path) }
            emit(.workspaceChanged(path: chosen.path))
            emit(.askBeforeMergingChanged(asks: asksBeforeMerging(in: chosen.path)))
            emitStanding()
            emit(.reviewBeforeMergingChanged(reviews: reviewsBeforeMerging(in: chosen.path)))
        } catch {
            emit(.folderRefused("\(error)"))
        }
    }

    /// Why work cannot go on in the King's folder at `path`, if the folder
    /// was moved or deleted. The court then has no working folder, as it has
    /// none at a launch that finds the folder gone, so that the King is
    /// offered the choice of one.
    func folderGone(_ path: String) -> String? {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return nil }
        if workspace?.path == path {
            workspace = nil
            emit(.workspaceChanged(path: nil))
        }
        return "The working folder is no longer at \(path)."
    }

    /// Whether the working folder may be `chosen` now. Says so when it may not.
    private func canChange(to chosen: Workspace) -> Bool {
        guard orders.isEmpty || chosen == workspace else {
            emit(.folderRefused("The working folder cannot change while an order is running."))
            return false
        }
        return true
    }

    private func issueOrder(text: String, attachments given: [OrderAttachment] = []) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !shuttingDown else { return }
        if let reason = newOrderRefusal() {
            emit(.orderRefused(text: text, reason: reason))
            return
        }
        guard let workspace else { return }
        // An order the King gives to one member alone is heard as such (CourtCore+Addressed.swift).
        let heard = addressee(of: text).map { addressedNote(for: $0) + "\n\n" + text } ?? text
        startOrder(text: text, in: workspace.path, heardAs: heard, attachments: given)
    }

    /// Why no new order can be given now, or `nil` if one can.
    func newOrderRefusal() -> String? {
        guard takesUpWork else {
            return "This court is only looking at the records, so it cannot take an order."
        }
        guard readiness.isReady else {
            let tool = registry.backend(for: .mantri, choice: effectiveChoice).displayName
            return "\(tool) is not ready yet, so \(name(.mantri)) cannot take an order."
        }
        guard let workspace else {
            return "Choose a working folder before giving an order."
        }
        if let gone = folderGone(workspace.path) {
            // The folder cannot be changed under an order that is running.
            return gone + (orders.isEmpty ? " Choose it again." : " Choose it again once the orders at work have ended.")
        }
        // Every session of the order would be refused: say when that ends
        // instead. Unless the order can go on on another tool.
        let mantriTool = backend(for: .mantri)
        if let freeAt = everyAccountResting(on: mantriTool.id),
            toolToSwitchTo(for: court.orchestrator, leaving: mantriTool.id) == nil
        {
            return "Every \(mantriTool.displayName) account is at its usage limit, so \(name(.mantri)) cannot take an order "
                + "now. The first one frees up \(Self.describeTime(freeAt, from: now())). Give the order again then, "
                + "or check the tools again if the limit was lifted sooner."
        }
        return nil
    }

    /// The King's working folder, if one is chosen.
    var chosenFolder: String? { workspace?.path }

    /// Puts a new order on record, with what MANTRI is to hear of it, and
    /// lets MANTRI take it up, with the files `given` with it kept beside it.
    /// Returns `false` if it could not be written, or its files not kept.
    @discardableResult
    func startOrder(
        text: String, in folder: String, heardAs heard: String, followUpOf: String? = nil, attachments given: [OrderAttachment] = []
    ) -> Bool {
        let order = Order(
            id: UUID().uuidString, text: text, workspacePath: folder, status: .running, createdAt: now(),
            followUpOf: followUpOf)
        // Kept before the order is saved, so an order on record always has its files.
        if !given.isEmpty, let refusal = keepAttachments(given, for: order.id) {
            emit(.orderRefused(text: text, reason: refusal))
            return false
        }
        let saved = persist {
            try store.save(
                order,
                heardAs: CourtStore.InboxItem(
                    id: UUID().uuidString, orderID: order.id, delegationID: nil, text: heard, createdAt: now()))
        }
        guard saved else {
            attachments.remove(for: order.id)
            return false
        }
        orders[order.id] = order
        emit(.orderChanged(order))
        let kept = attachments.files(for: order.id)
        if !kept.isEmpty {
            emit(.attachmentsKept(orderID: order.id, attachments: attachmentInfos(for: order.id)))
            note(.mantri, Self.attachmentsLine(kept), orderID: order.id)
        }
        // MANTRI takes the order up at once if it is free, so the order is
        // shown waiting only when it really waits.
        pump()
        refreshCourt()
        return true
    }

    private func stopOrder(orderID: String) {
        // A court that only looks is not the one running the order.
        guard takesUpWork, orders[orderID] != nil, endings[orderID] == nil else { return }
        note(.sarathi, "Stopping the order.", orderID: orderID)
        tellMantriOfStop(orderID)
        end(orderID, as: .stopped, reason: "Stopped before it finished.")
    }

    /// Keeps word for MANTRI that the King stopped an order it had taken
    /// up, so that it does not take the order's work for still at work.
    /// A turn that failed and waits to be tried again may have reached
    /// MANTRI's conversation in part, so it counts as taken up.
    private func tellMantriOfStop(_ orderID: String) {
        guard let order = orders[orderID],
            turn?.orderID == orderID || turnRetries[orderID] != nil || retryWaits[orderID] != nil
                || delegations.values.contains(where: { $0.orderID == orderID })
        else { return }
        func named(_ tasks: [(id: String, summary: String)]) -> String {
            tasks.map { "task \($0.id) (\"\($0.summary)\")" }.joined(separator: ", ")
        }
        var words =
            "The King stopped the order \"\(ClaudeStreamParser.shorten(order.text, to: 200))\" before it finished. "
            + "It is over, and nothing more will come of it."
        // Work being brought in is not cut short: what became of it is told once git is done (`bringInAndClose`).
        let atWork = tasksAtWork(on: orderID).filter { !landing.contains($0.id) }.map { (id: $0.id, summary: $0.summary) }
        if !atWork.isEmpty {
            words +=
                " Its tasks still at work were stopped, and nothing they wrote was merged; it is kept in their own copies: "
                + named(atWork) + "."
        }
        let held = waitingMerges().filter { $0.orderID == orderID }.map { (id: $0.delegationID, summary: $0.summary) }
        if !held.isEmpty {
            words += " Its work that waits on a Merge card still waits there for the King: " + named(held) + "."
        }
        tellMantriLater(words, in: order.workspacePath)
    }

    // MARK: - Ending an order

    /// Winds an order up early: stops every session working on it, and
    /// records it as `status` once they are gone.
    func end(_ orderID: String, as status: OrderStatus, reason: String) {
        guard orders[orderID] != nil, endings[orderID] == nil else { return }
        endings[orderID] = Ending(status: status, reason: reason)
        if turn?.orderID == orderID { turn?.run.stop() }
        for session in tasks.values where delegations[session.delegationID]?.orderID == orderID {
            session.run.stop()
        }
        for preparation in preparing.values where preparation.orderID == orderID { preparation.stop.request() }
        settleEnding(of: orderID)
    }

    /// Records an order that is being wound up, once none of its sessions is left.
    func settleEnding(of orderID: String) {
        guard let ending = endings[orderID], let order = orders[orderID] else { return }
        guard turn?.orderID != orderID,
            !tasks.values.contains(where: { delegations[$0.delegationID]?.orderID == orderID }),
            // Work that is being brought in is finished first: git is not cut short.
            !landing.contains(where: { delegations[$0]?.orderID == orderID })
        else { return }
        if ending.takesBack {
            endings[orderID] = nil
            withdraw(order)
            return
        }
        // Set aside: its tasks stay on record as at work, to be taken up again.
        if ending.status == .setAside {
            endings[orderID] = nil
            shelve(order)
            return
        }
        // Tasks left by an earlier launch that were never taken up again.
        for delegation in tasksAtWork(on: orderID) {
            closeDelegation(delegation, as: .stopped, result: nil, tellMantri: false)
        }
        endings[orderID] = nil
        close(order, as: ending.status, failure: ending.reason)
        pump()
    }

    /// Writes the order's final state and forgets its work in progress.
    func close(_ order: Order, as status: OrderStatus, failure: String?) {
        var order = order
        order.status = status
        order.endedAt = now()
        order.failure = failure
        persist { try store.save(order) }
        forget(order.id)
        emit(.orderChanged(order))
        if let failure { note(.mantri, failure, orderID: order.id) }
        refreshCourt()
        // An order the King stopped is no news to the King.
        if status == .failed, let failure {
            Task { await deliverFailure(failure, of: order) }
        }
    }

    /// Forgets an order's work in progress, once it is no longer running.
    func forget(_ orderID: String) {
        orders[orderID] = nil
        turnRetries[orderID] = nil
        retryWaits.removeValue(forKey: orderID)?.cancel()
        limitsNoted = limitsNoted.filter { !$0.hasPrefix(orderID + ":") }
        switchedTools.remove(Self.switchKey(order: orderID))
        toolSwitches[orderID] = nil
        var waitsChanged = false
        var stuckChanged = false
        for id in delegations.values.filter({ $0.orderID == orderID }).map(\.id) {
            // Its sign-in wait and held words go with it; held words stay in the records for a set-aside order.
            if signInHolds.removeValue(forKey: id) != nil { waitsChanged = true }
            if let hold = stuckHolds.removeValue(forKey: id) {
                hold.wait?.cancel()
                stuckChanged = true
            }
            if heldWords.removeValue(forKey: id) != nil { emit(.heldWordsChanged(heldWordList())) }
            movedForLimit.remove(id)
            freshStarts[id] = nil
            switchedTools.remove(Self.switchKey(task: id))
            delegations[id] = nil
            worktreeRoots[id] = nil
            startPoints[id] = nil
            builtOns[id] = nil
            commitsNotInCopy[id] = nil
            repositoriesLeftEmpty[id] = nil
            dependencies[id] = nil
            resumable[id] = nil
            handedBack[id] = nil
            latestLine[id] = nil
            taskRetries[id] = nil
            taskRetryWaits.removeValue(forKey: id)?.cancel()
        }
        if waitsChanged { announceSignInWaits() }
        if stuckChanged { announceStuckTasks() }
    }

    func deliver(_ report: Report, for order: Order) async {
        set(.doot, .working, "Carrying \(name(.mantri))'s report")
        let posted = await dispatch.deliver(report, for: order, from: court.orchestrator.info)
        note(
            .doot,
            posted ? "Posted a notification for the report." : "Could not post a notification; the report is in the window.",
            orderID: order.id)
        set(.doot, .idle, posted ? "Delivered the last report" : "Last report not notified")
    }

    private func deliverFailure(_ reason: String, of order: Order) async {
        set(.doot, .working, "Carrying word of a failed order")
        let posted = await dispatch.deliverFailure(of: order, reason: reason)
        note(
            .doot,
            posted
                ? "Posted a notification that the order failed."
                : "Could not post a notification; why the order failed is in the window.",
            orderID: order.id)
        set(.doot, .idle, posted ? "Told of the last failed order" : "Last failed order not notified")
    }

    /// An order's tasks that have not ended, oldest first: those at work,
    /// and the parts of plans that wait to start.
    func tasksAtWork(on orderID: String) -> [Delegation] {
        delegations.values
            .filter { $0.orderID == orderID && ($0.status == .running || $0.status == .waiting) }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    /// The tasks whose failed session waits to be tried again, oldest first.
    func tasksBetweenTries() -> [Delegation] {
        taskRetryWaits.keys.compactMap { delegations[$0] }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    // MARK: - SARATHI

    /// Reads the clock: the date, and the time the Mac has been awake.
    func moment() -> Supervisor.Moment {
        Supervisor.Moment(date: now(), awake: awake())
    }

    /// Seconds the Mac has been awake since it started. It stands still
    /// while the Mac sleeps, unlike the wall clock.
    @Sendable static func awakeTime() -> TimeInterval {
        #if os(macOS)
        return TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
        #elseif os(Linux)
        // Linux's monotonic clock also stands still while the system sleeps.
        var now = timespec()
        clock_gettime(CLOCK_MONOTONIC, &now)
        return TimeInterval(now.tv_sec) + TimeInterval(now.tv_nsec) / 1_000_000_000
        #elseif os(Windows)
        // Windows' unbiased interrupt time leaves out the time asleep, in
        // tenths of a millionth of a second.
        return Windows.awakeTime()
        #else
        #error("Read a clock that stands still while this platform sleeps.")
        #endif
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let interval = max(0.05, min(1, supervisor.stallAfter / 4))
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                await self?.tick()
            }
        }
    }

    private func tick() {
        lookAtSessionProcesses()
        let raised = supervisor.check(at: moment())
        guard !raised.isEmpty else { return }
        emit(.stallsChanged(supervisor.flags))
        for flag in raised {
            let runningATool = supervisor.session(flag.delegationID ?? Supervisor.orchestratorKey)?.isRunningATool == true
            note(
                .sarathi,
                runningATool
                    ? "Flagged: no word from \(name(flag.persona)) for \(flag.quietSeconds) seconds, while one command ran."
                    : "Flagged: no word from \(name(flag.persona)) for \(flag.quietSeconds) seconds.",
                orderID: flag.orderID, delegationID: flag.delegationID)
        }
        refreshCourt()
    }

    /// What any session's event tells SARATHI and the records, whoever's
    /// session it is. `session` names the session among all others.
    func observe(
        _ event: SessionEvent, key: String, session: UUID, persona: PersonaID, orderID: String, delegationID: String?
    ) {
        noteSignOfLife(key: key, persona: persona, orderID: orderID, delegationID: delegationID)
        switch event {
        case .toolStarted(let callID):
            supervisor.toolStarted(key: key, callID: callID)
        case .toolReturned(let callID):
            supervisor.toolReturned(key: key, callID: callID)
        case .launched(let processID, let startTime):
            persist {
                try store.save(
                    CourtStore.SessionProcess(
                        id: session.uuidString, pid: processID, startTime: startTime, orderID: orderID,
                        delegationID: delegationID))
            }
        case .ended:
            persist { try store.forgetSessionProcess(id: session.uuidString) }
        default:
            break
        }
    }

    /// A session showed it is alive. Clears its flag if it had one.
    private func noteSignOfLife(key: String, persona: PersonaID, orderID: String, delegationID: String?) {
        guard supervisor.noteEvent(key: key, at: moment()) else { return }
        emit(.stallsChanged(supervisor.flags))
        // A session's last gasp after it was told to stop is not the court moving again.
        if endings[orderID] == nil, !shuttingDown {
            note(.sarathi, "\(name(persona)) is moving again.", orderID: orderID, delegationID: delegationID)
        }
        refreshCourt()
    }

    /// Ends the sessions the last launch left running, with every command
    /// they started, so that work taken up again never runs twice. A
    /// session the app was killed in the middle of is still running, with
    /// nobody watching it, until this ends it. Runs once; a second caller
    /// waits for the first.
    func endLeftoverSessions() async {
        if endingLeftovers == nil, !leftoverProcesses.isEmpty {
            let leftovers = leftoverProcesses
            leftoverProcesses = []
            let grace = LineProcess.killGrace
            endingLeftovers = Task {
                let ended = await Task.detached {
                    leftovers.filter { ProcessTree.terminate($0.pid, startedAt: $0.startTime, grace: grace) }
                }.value
                for leftover in leftovers {
                    persist { try store.forgetSessionProcess(id: leftover.id) }
                }
                for leftover in ended where orders[leftover.orderID] != nil {
                    note(
                        .sarathi, "Ended a session the last launch left running, before taking its work up again.",
                        orderID: leftover.orderID, delegationID: leftover.delegationID)
                }
            }
        }
        await endingLeftovers?.value
    }

    /// Stops watching a session, and says so if it had been flagged.
    func stopWatching(key: String) {
        if supervisor.end(key: key) { emit(.stallsChanged(supervisor.flags)) }
    }

    /// Whether a command run here can start a Windows program, in one
    /// line; `nil` outside WSL2, where none is within reach.
    public func windowsProgramsStatus() -> String? {
        windowsPrograms.onWSL ? windowsPrograms.summary : nil
    }

    /// Proves whether a command run here can start a Windows program, as a
    /// court does when it opens, without opening the records. For
    /// `mantri-court probe`, which MANTRI's installer for Windows runs.
    public static func probeWindowsPrograms(configuration: Configuration) throws -> WindowsPrograms.Finding {
        let folder = configuration.databaseURL.deletingLastPathComponent()
        try AppRecords.guardAgainstOpening(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return WindowsPrograms.probe(scratch: folder)
    }

    /// Whether court members' sessions run with Context Mode, in one line.
    public func contextModeStatus() async -> String {
        guard let inUse = await (registry.backend(.claude) ?? registry.backends[0]).contextModeInUse() else {
            return "Context Mode: not in use"
        }
        return "Context Mode: \(inUse)"
    }

    /// Sets up Codex's Windows sandbox (see `CodexWindowsSandbox`) for each
    /// Codex account, one after the other, then checks the tools again.
    /// Windows asks the user to allow each one. Returns a line for each
    /// account, and whether every one is set up.
    public func setUpCodexWindowsSandbox() async -> (allSetUp: Bool, lines: [String]) {
        guard let codex = registry.backend(.codex) as? CodexAppServerBackend, codex.windowsSandbox != nil else {
            return (false, ["Codex's Windows sandbox is needed only on Windows; there is nothing to set up on \(Host.thisComputer)."])
        }
        var lines: [String] = []
        var allSetUp = true
        for account in accounts(of: .codex) {
            if let failure = await codex.setUpWindowsSandbox(account: account) {
                allSetUp = false
                lines.append("\(account.label): \(failure)")
            } else {
                lines.append("\(account.label): Codex's Windows sandbox is set up.")
            }
        }
        await send(.checkBackendsAgain)
        return (allSetUp, lines)
    }

    /// Why a session that has just started must not carry on, if it must not.
    func confinementFailure(
        of persona: CourtDefinition.Persona, on backend: BackendID, tools: [String], sandboxed: Bool
    ) -> String? {
        let offered = registry.backend(backend)?.offeredToolNames(for: persona) ?? []
        let extra = tools.filter { !offered.contains($0) }.sorted()
        if !extra.isEmpty {
            return "Stopped for safety: \(persona.info.name) was offered tools it should not have (\(extra.joined(separator: ", ")))."
        }
        // A tool that cannot confine commands on this computer may run a
        // persona that runs none (see `HostRules`); its own tools were
        // checked above.
        if !sandboxed, !(hostRules.cannotConfineCommands(of: backend) && !persona.changesFiles) {
            return Self.unconfinedFailure
        }
        return nil
    }

    /// Why a session whose commands would not be confined to its folder was stopped.
    static let unconfinedFailure = "Stopped for safety: commands could not be confined to the working folder."

    /// The same, for a tool that refused to start for that reason, with its
    /// own words, which may say how to set its sandbox up.
    static func unconfinedFailure(said: String) -> String {
        said.isEmpty ? unconfinedFailure : "\(unconfinedFailure) Claude Code said: \(said)"
    }

    // MARK: - What the court panel shows

    /// Works out each persona's line from what is running now.
    func refreshCourt() {
        let atWork = tasks.values
            .compactMap { delegations[$0.delegationID] }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let beingBroughtIn = landing.compactMap { delegations[$0] }
        let betweenTries = tasksBetweenTries()
        let parked = delegations.values.filter { isParked($0.id) }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let signingIn = tasksWaitingForSignIn()
        let interrupted = delegations.values.filter { isInterrupted($0.id) }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let held = stuckDelegations()

        for persona in court.agents.map(\.info.id) {
            let mine = atWork.filter { $0.persona == persona }
            guard let newest = mine.last else {
                if let waiting = betweenTries.first(where: { $0.persona == persona }), roomHolds[waiting.id] != nil {
                    set(persona, .waiting, "Waiting for room on this Mac")
                } else if betweenTries.contains(where: { $0.persona == persona }) {
                    set(persona, .waiting, "Retrying: the last session ended with an error")
                } else if interrupted.contains(where: { $0.persona == persona }) {
                    set(persona, .waiting, "Interrupted: waits for your word")
                } else if let waiting = parked.first(where: { $0.persona == persona }) {
                    set(persona, .waiting, "Awaits your word: \(openQuestion(of: waiting.id)?.title ?? waiting.summary)")
                } else if let waiting = signingIn.first(where: { $0.persona == persona }), let hold = signInHolds[waiting.id] {
                    set(persona, .waiting, "Waiting for a sign-in to \(registry.backend(hold.backend)?.displayName ?? hold.backend.rawValue)")
                } else if let waiting = held.first(where: { $0.persona == persona }), let hold = stuckHolds[waiting.id] {
                    set(
                        persona, .waiting,
                        hold.triesAgainAt == nil
                            ? "Held: \(toolDisplayName(hold.backend)) kept failing; waits for your word"
                            : "Held: tries \(toolDisplayName(hold.backend)) again after a wait")
                } else {
                    set(persona, .idle, "")
                }
                continue
            }
            let shown = mine.first { $0.id == lastActiveTask[persona] } ?? newest
            let line = latestLine[shown.id] ?? shown.summary
            // A member whose one task waits on the King is waiting, not working.
            let waits = mine.count == 1 && openQuestion(of: shown.id) != nil
            set(persona, waits ? .waiting : .working, mine.count == 1 ? line : "\(mine.count) tasks at work. Latest: \(line)")
        }

        if turn == nil {
            if orders.isEmpty {
                set(.mantri, .idle, "")
            } else if !retryWaits.isEmpty {
                set(.mantri, .waiting, "Retrying: the last turn ended with an error")
            } else {
                var waitingOn: [String] = []
                for delegation in atWork + betweenTries + parked + interrupted + signingIn + held {
                    let who =
                        openQuestion(of: delegation.id) != nil
                        ? "your answer to \(name(delegation.persona))"
                        : isInterrupted(delegation.id)
                            ? "your word to \(name(delegation.persona))"
                            : signInHolds[delegation.id] != nil
                                ? "a sign-in for \(name(delegation.persona))"
                                : stuckHolds[delegation.id] != nil
                                    ? "your word on \(name(delegation.persona))'s held task"
                                    : roomHolds[delegation.id] != nil
                                        ? "room on this Mac for \(name(delegation.persona))" : name(delegation.persona)
                    if !waitingOn.contains(who) { waitingOn.append(who) }
                }
                if !beingBroughtIn.isEmpty { waitingOn.append("work being brought in") }
                if delegations.values.contains(where: { $0.status == .waiting }) { waitingOn.append("steps that wait for earlier work") }
                set(.mantri, .waiting, waitingOn.isEmpty ? "Waiting" : "Waiting for \(waitingOn.joined(separator: ", "))")
            }
        }

        let flags = supervisor.flags
        let watched = supervisor.sessions
        if let flag = flags.first {
            set(
                .sarathi, .flagged,
                flags.count == 1
                    ? "No word from \(name(flag.persona)) for \(flag.quietSeconds) seconds"
                    : "\(flags.count) sessions have gone quiet")
        } else if watched.isEmpty {
            set(.sarathi, .idle, "")
        } else {
            var counts: [(name: String, count: Int)] = []
            for session in watched {
                if let index = counts.firstIndex(where: { $0.name == name(session.persona) }) {
                    counts[index].count += 1
                } else {
                    counts.append((name(session.persona), 1))
                }
            }
            let who = counts.map { $0.count == 1 ? $0.name : "\($0.name) ×\($0.count)" }.joined(separator: ", ")
            set(.sarathi, .working, "Watching: \(who) at work")
        }

        if watched.isEmpty {
            ticker?.cancel()
            ticker = nil
        } else {
            startTicker()
        }

        let waiting = ordersWaitingForMantri()
        if waiting != waitingOrderIDs {
            waitingOrderIDs = waiting
            emit(.waitingOrdersChanged(waiting))
        }

        let retrying = betweenTries.map(\.id)
        if retrying != announcedRetrying {
            announcedRetrying = retrying
            emit(.retryingTasksChanged(retrying))
        }
        announceRoomWaits()
    }

    /// The running orders MANTRI has not taken up yet: the order itself is
    /// still unheard in the inbox, and MANTRI's turn, if any, is on another
    /// order. An order whose turn waits to be tried again is not among them,
    /// nor is one MANTRI has already given out work for.
    private func ordersWaitingForMantri() -> [String] {
        var inbox: [CourtStore.InboxItem] = []
        persist { inbox = try store.waitingInbox() }
        var waiting: [String] = []
        for item in inbox where item.delegationID == nil {
            let id = item.orderID
            guard orders[id] != nil, endings[id] == nil, retryWaits[id] == nil, turn?.orderID != id,
                !delegations.values.contains(where: { $0.orderID == id }), !waiting.contains(id)
            else { continue }
            waiting.append(id)
        }
        return waiting
    }

    // MARK: - Helpers

    func name(_ persona: PersonaID) -> String {
        court.persona(persona)?.info.name ?? persona.rawValue.uppercased()
    }

    func set(_ persona: PersonaID, _ status: PersonaStatus, _ detail: String, orderID: String? = nil) {
        guard let current = personas[persona],
            current.status != status || current.detail != detail || current.orderID != orderID
        else { return }
        let since = current.status == status ? current.since : now()
        let state = PersonaState(persona: persona, status: status, detail: detail, since: since, orderID: orderID)
        personas[persona] = state
        emit(.personaChanged(state))
    }

    /// Saves one entry of activity and tells the clients. `lane` is where
    /// the task's time goes from this line on, where the line's kind does
    /// not say so already (see `TimeLane`).
    func record(
        _ persona: PersonaID, _ kind: ActivityKind, _ text: String, orderID: String, delegationID: String? = nil,
        lane: TimeLane? = nil
    ) {
        let activity = Activity(
            id: UUID().uuidString, orderID: orderID, persona: persona, delegationID: delegationID, kind: kind,
            text: text, at: now(), lane: lane)
        persist { try store.save(activity) }
        emit(.activity(activity))
    }

    /// Tells the clients what a session has written so far of the message
    /// it is writing. Kept nowhere: only the finished message is recorded.
    func showDraft(_ text: String, key: String, persona: PersonaID, orderID: String, delegationID: String? = nil) {
        let draft = ReplyDraft(orderID: orderID, persona: persona, delegationID: delegationID, text: text)
        guard !text.isEmpty, drafts[key] != draft else { return }
        drafts[key] = draft
        emit(.replyWriting(draft))
    }

    /// The session's message being written is over: it was said in full,
    /// or the session ended first. Clients drop what they showed of it.
    func endDraft(key: String) {
        guard var draft = drafts.removeValue(forKey: key) else { return }
        draft.text = ""
        emit(.replyWriting(draft))
    }

    func note(_ persona: PersonaID, _ text: String, orderID: String, delegationID: String? = nil, lane: TimeLane? = nil) {
        record(persona, .note, text, orderID: orderID, delegationID: delegationID, lane: lane)
    }

    /// Runs a store operation; a failure is told to the King, not swallowed.
    /// Returns `false` if it failed.
    @discardableResult
    func persist(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            emit(.notice("\(error)"))
            return false
        }
    }
}

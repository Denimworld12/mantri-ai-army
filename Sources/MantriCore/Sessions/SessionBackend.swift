import CourtContract
import Foundation

/// One session of one persona: a message in, a stream of events out.
///
/// MANTRI's turn and a court member's task are the same thing here, run as
/// different personas.
struct SessionRequest: Sendable {
    /// Who the session runs as. Its tools are the persona's and nothing more.
    var persona: CourtDefinition.Persona
    /// The first message: the King's order, or the brief for a task.
    var message: String
    /// The folder the session runs in and may not write outside.
    var folder: URL
    /// Conversation to continue, if there is one. It always belongs to
    /// this backend and this account: the core never asks one tool to
    /// continue another's conversation.
    var resumeSessionID: String?
    /// The sign-in the session runs under. The ordinary one when not set.
    var account: BackendAccount = .ordinary(.claude)
    /// The King's working folder, when `folder` is a copy of it made for a
    /// task. The runtime treats the two as one project and may leave its
    /// housekeeping in either, so both are tidied when the session ends.
    var kingsFolder: URL? = nil
    /// The model the King chose for this tool, if any. A tool that takes no
    /// choice of model ignores it.
    var model: String? = nil
    /// Files the King sent, handed over with the first message only: a
    /// session that continues a conversation has had them already.
    var attachments: [SessionAttachment] = []
    /// How much of `attachments` the session is given.
    var attachmentPolicy: AttachmentPolicy = .task

    /// The first message with its attachments, in parts, as far as a tool
    /// that can be shown what `reading` says.
    func opening(_ reading: AttachmentReading) -> [AttachmentPart] {
        AttachmentInput.parts(message: message, attachments: attachments, policy: attachmentPolicy, reading: reading)
    }
}

/// Who an event in the stream belongs to.
enum SessionActor: Sendable, Equatable {
    /// The persona the session runs as.
    case orchestrator
    /// A sub-agent of the model runtime's own. The court offers no such
    /// tool, so this is only ever seen if the runtime changed underneath it.
    case delegate(id: String)
}

/// What a model session reports while it runs. Backend-neutral: the Claude
/// CLI produces these today, another backend can produce them later.
enum SessionEvent: Sendable, Equatable {
    /// The session is up. `tools` is what the persona was offered, in the
    /// backend's own names (see `SessionBackend.offeredToolNames`);
    /// `sandboxed` says whether commands are confined to the working folder.
    /// A backend whose tool does not list what it offers reports what it
    /// asked for, and says so in `BackendAbilities`.
    case started(sessionID: String, tools: [String], sandboxed: Bool)
    case said(SessionActor, text: String)
    /// The actor is part-way through a message: `text` is all of it written
    /// so far, never only the newest words. The message ends in `said` with
    /// the whole of it, or in nothing if the session ends first. A tool that
    /// hands over no partial words (see `BackendAbilities.streamsReplies`)
    /// sends `said` alone.
    case saying(SessionActor, text: String)
    /// The session used the model runtime's own delegation, which the court
    /// does not offer. See `SessionActor.delegate`.
    case delegated(id: String, agentType: String, summary: String, brief: String)
    case delegateStarted(id: String)
    /// The delegation never ran (unknown court member, ...).
    case delegateRejected(id: String, reason: String)
    case delegateFinished(id: String, succeeded: Bool, summary: String)
    case toolUsed(SessionActor, tool: String, detail: String)
    /// The persona started a tool call, such as a command, and it has not
    /// returned. Nothing more may arrive on the stream until it does.
    case toolStarted(callID: String)
    /// A tool call the persona started has returned, whatever its outcome.
    case toolReturned(callID: String)
    case toolRefused(SessionActor, reason: String)
    /// The session asks the app to carry out one of the court's tools. It
    /// waits until `SessionRun.answer` is called with the same `callID`.
    case toolCalled(callID: String, tool: CourtTool, arguments: [String: String])
    /// The session took in a message that was sent to it.
    case inputAcknowledged
    /// The session is alive but has nothing to show.
    case heartbeat
    /// The session's process is running, as `processID`, which started at
    /// `startTime` (seconds since 1970). Lets a session the app lost track
    /// of, because it was killed, be found and ended at the next launch.
    case launched(processID: Int32, startTime: TimeInterval)
    /// The persona finished a stretch of work. A session that is sent
    /// another message afterwards has several; only `ended` closes it.
    case turnResult(text: String, isError: Bool)
    /// The conversation the request asked to continue no longer exists.
    case conversationLost
    /// The conversation had grown past the size the tool summarises at, and
    /// the tool summarised it to make room; the session carries on.
    /// `tokensBefore` is how large it had grown, when the tool said.
    case summarised(tokensBefore: Int?)
    /// The conversation holds as much as the model can take, and the tool
    /// could not make room: this session can do no more. Comes before the
    /// `turnResult` it explains.
    case contextFull
    /// The tool said how much of the account's allowance is left.
    case roomObserved(AccountRoom)
    /// The tool refused to work because nobody is signed in to the account
    /// any more. Only reported for the tool's own words on that, so that no
    /// other error is taken for it. Comes before the `turnResult` it explains.
    case signedOut
    /// The tool refused to start because it could not confine commands to
    /// the working folder on this machine. `said` is the tool's own line on
    /// it, which may say how to set the sandbox up. Comes in place of
    /// `started`: after any `turnResult` that carried the refusal, and
    /// before `ended`.
    case sandboxUnavailable(said: String)
    /// The session process is gone. Always the last event.
    case ended(exitCode: Int32, errorOutput: String)
}

/// A running session.
struct SessionRun: Sendable {
    var events: AsyncStream<SessionEvent>
    /// Ends the session early. Safe to call more than once.
    var stop: @Sendable () -> Void
    /// Sends the session another message while it runs, without stopping
    /// it. Returns `false` if the session has already finished its work.
    var send: @Sendable (_ message: String) -> Bool
    /// Answers a `toolCalled` event.
    var answer: @Sendable (_ callID: String, _ text: String, _ isError: Bool) -> Void
}

/// A way of reaching a model: one CLI tool the user installed and signed in to.
///
/// The core reads `abilities` and never asks which tool it is talking to.
protocol SessionBackend: Sendable {
    var id: BackendID { get }
    /// "Claude Code", "Codex".
    var displayName: String { get }
    var abilities: BackendAbilities { get }
    /// Is the tool installed, and is the account signed in?
    func checkReadiness(account: BackendAccount) async -> BackendReadiness
    /// The models the account may use. Empty if the tool cannot say.
    func models(account: BackendAccount) async -> [ModelChoice]
    /// How much of the account's allowance is left, if the tool can say
    /// without spending any of it. `nil` when it cannot.
    func measureRoom(account: BackendAccount) async -> AccountRoom?
    func run(_ request: SessionRequest) throws -> SessionRun
    /// Every tool name a session running as `persona` may report, in this
    /// backend's own names. Anything beyond these, in `started` or
    /// `toolUsed`, means the session is not confined as intended.
    func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String>
    /// The names under which the court's own tools appear in `toolUsed`.
    /// They are carried out through `toolCalled`, never directly.
    func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String>
    /// The command that signs in to an account whose configuration is kept
    /// in `folder`, or to the ordinary account when there is none.
    func signInCommand(folder: String?) -> String
    /// The configuration folder the ordinary account signs in from, or
    /// `nil` if the tool keeps no such folder.
    func ordinarySignInFolder() -> URL?
    /// Starts signing in to `account` from the app, where the tool can
    /// (see `AppSignIn`). `nil` for a tool that signs in only from the Terminal.
    func startAppSignIn(account: BackendAccount) async -> AppSignInStart?
    /// Whether `startAppSignIn` can sign in without the Terminal.
    var signsInFromApp: Bool { get }
    /// The Context Mode its sessions run with, in a few words, or `nil` if none.
    func contextModeInUse() async -> String?
    /// The model its sessions run on unless the King chooses another, or
    /// `nil` when the tool takes no choice of model.
    var defaultModel: String? { get }
    /// The model a session started with `request` runs on, as far as the
    /// court can tell. `nil` when the tool picks its own.
    func modelInUse(for request: SessionRequest) -> String?
}

extension SessionBackend {
    func contextModeInUse() async -> String? { nil }
    func checkReadiness() async -> BackendReadiness { await checkReadiness(account: .ordinary(id)) }
    func models(account: BackendAccount) async -> [ModelChoice] { [] }
    func measureRoom(account: BackendAccount) async -> AccountRoom? { nil }
    func signInCommand(folder: String?) -> String { "\(id.rawValue) login" }
    /// One line on how to sign in to another account on this tool, with its
    /// configuration kept in `folder`.
    func signInHint(folder: String) -> String { "In the Terminal, run: \(signInCommand(folder: folder))" }
    func ordinarySignInFolder() -> URL? { nil }
    var defaultModel: String? { nil }
    func modelInUse(for request: SessionRequest) -> String? { request.model ?? defaultModel }
}

/// One sign-in on one tool, as a session is run under it.
struct BackendAccount: Sendable, Hashable {
    /// Stable id: "<backend>:ordinary" for the ordinary account.
    var id: String
    var backend: BackendID
    var label: String
    /// The tool's configuration folder for this sign-in. `nil` for the
    /// ordinary account, which uses the tool's own default.
    var configDirectory: URL?

    static func ordinary(_ backend: BackendID) -> BackendAccount {
        BackendAccount(id: "\(backend.rawValue):ordinary", backend: backend, label: "Ordinary sign-in", configDirectory: nil)
    }

    var isOrdinary: Bool { configDirectory == nil }
}

/// How much of an account's allowance is left, as a tool reported it.
struct AccountRoom: Sendable, Equatable {
    /// From 0 (used up) to 1 (untouched): the tightest of the tool's windows.
    var remaining: Double
    /// When the tightest window starts over, if the tool said.
    var resetsAt: Date?
    /// The tool refuses work on this account until `resetsAt`.
    var limitReached: Bool
    /// The short window and the week-long one, each when the tool said how
    /// much of it is used. A report may carry only one of them.
    var session: AllowanceWindow? = nil
    var week: AllowanceWindow? = nil
    /// Work goes on past the allowance on paid extra use.
    var onExtraUsage = false
}

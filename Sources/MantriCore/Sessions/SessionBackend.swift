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
    /// Conversation to continue, if there is one.
    var resumeSessionID: String?
    /// The King's working folder, when `folder` is a copy of it made for a
    /// task. The runtime treats the two as one project and may leave its
    /// housekeeping in either, so both are tidied when the session ends.
    var kingsFolder: URL? = nil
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
    /// The session is up. `tools` is what the persona was offered;
    /// `sandboxed` says whether commands are confined to the working folder.
    case started(sessionID: String, tools: [String], sandboxed: Bool)
    case said(SessionActor, text: String)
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

/// A way of reaching a model. There is one: the user's own `claude` CLI.
protocol SessionBackend: Sendable {
    /// Is the backend installed and signed in?
    func checkReadiness() async -> ClaudeReadiness
    func run(_ request: SessionRequest) throws -> SessionRun
    /// The Context Mode its sessions run with, in a few words, or `nil` if none.
    func contextModeInUse() async -> String?
}

extension SessionBackend {
    func contextModeInUse() async -> String? { nil }
}

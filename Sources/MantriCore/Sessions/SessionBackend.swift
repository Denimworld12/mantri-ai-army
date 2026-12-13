import CourtContract
import Foundation

/// One turn of the orchestrator: an order in, a stream of events out.
struct SessionRequest: Sendable {
    var orderText: String
    /// The King's working folder. The session runs inside it.
    var workspace: URL
    /// Conversation to continue, if there is one for this folder.
    var resumeSessionID: String?
    var court: CourtDefinition
}

/// Who an event in the stream belongs to.
enum SessionActor: Sendable, Equatable {
    case orchestrator
    /// A court member working on the delegation with this id.
    case delegate(id: String)
}

/// What a model session reports while it runs. Backend-neutral: the Claude
/// CLI produces these today, another backend can produce them later.
enum SessionEvent: Sendable, Equatable {
    /// The session is up. `tools` is what the orchestrator itself was offered;
    /// `sandboxed` says whether commands are confined to the working folder.
    case started(sessionID: String, tools: [String], sandboxed: Bool)
    case said(SessionActor, text: String)
    /// The orchestrator handed work to `agentType`.
    case delegated(id: String, agentType: String, summary: String, brief: String)
    case delegateStarted(id: String)
    /// The delegation never ran (unknown court member, ...).
    case delegateRejected(id: String, reason: String)
    case delegateFinished(id: String, succeeded: Bool, summary: String)
    case toolUsed(SessionActor, tool: String, detail: String)
    case toolRefused(SessionActor, reason: String)
    /// The session is alive but has nothing to show.
    case heartbeat
    /// The orchestrator finished a stretch of its turn. A turn that delegates
    /// in the background has several; only `ended` closes the turn.
    case turnResult(text: String, isError: Bool)
    /// The conversation the request asked to continue no longer exists.
    case conversationLost
    /// The session process is gone. Always the last event.
    case ended(exitCode: Int32, errorOutput: String)
}

/// A running turn.
struct SessionRun: Sendable {
    var events: AsyncStream<SessionEvent>
    /// Ends the turn early. Safe to call more than once.
    var stop: @Sendable () -> Void
}

/// A way of reaching a model. M1 has one: the user's own `claude` CLI.
protocol SessionBackend: Sendable {
    /// Is the backend installed and signed in?
    func checkReadiness() async -> ClaudeReadiness
    func run(_ request: SessionRequest) throws -> SessionRun
}

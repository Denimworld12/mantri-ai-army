import Foundation

/// The court's own tools: the typed actions a persona's session may ask the
/// app to carry out. They are the app's, not the model runtime's. A session
/// asks; the core does the work and answers.
///
/// Which persona is offered which tool is written in `court.json`.
enum CourtTool: String, Sendable, CaseIterable, Codable {
    /// MANTRI gives a piece of work to a court member, who works on it in a
    /// session of their own. Returns at once with a task id.
    case delegate
    /// MANTRI asks what is running.
    case courtStatus = "court_status"
    /// MANTRI sends a running task a new instruction.
    case steer
    /// A court member hands their result back.
    case report
    /// A court member asks the King to have the app run one GitHub action
    /// (list, view, clone or create a repository). Nothing is run before the
    /// King's click; the answer comes when it has run, or was declined.
    case github

    /// The name the tools are grouped under when offered to a session.
    static let server = "court"

    /// The tool's name as a `claude` session sees it.
    var sessionName: String { "mcp__\(Self.server)__\(rawValue)" }

    /// What the model is told the tool is for.
    var summary: String {
        switch self {
        case .delegate:
            "Give a piece of work to a member of the court. They work on it on their own, in their own session, "
                + "and this returns at once with a task id. Their result is brought to you later as a message. "
                + "Call it once for each piece of work; pieces that do not depend on each other can be given out together."
        case .courtStatus:
            "List the tasks that are running now: the task id, who has it, what it is, and how long it has been going."
        case .steer:
            "Send a new instruction to a task that is still running, without starting it again. "
                + "The court member receives it while they work."
        case .report:
            "Hand your finished work back to MANTRI. Call it once, when the work is done, with your complete answer."
        case .github:
            "Ask the King to have the app run one GitHub action for you. Your own commands cannot reach GitHub. "
                + "The King sees the exact command, and the app runs it with the King's own GitHub sign-in only after "
                + "the King clicks; this call waits until then and answers with what GitHub said, or that it was not run. "
                + "Actions: list_repos (owner), view_repo (repository), clone_repo (repository, and folder: a name inside "
                + "the King's working folder; defaults to the repository's name), create_repo (repository or name, "
                + "visibility private or public, description). Nothing else can be asked for: no push, merge or delete."
        }
    }

    /// The tool's arguments: name, what it is, and whether it must be given.
    /// Every argument is text.
    var parameters: [(name: String, summary: String, required: Bool)] {
        switch self {
        case .delegate:
            [
                ("to", "The court member to give the work to, by id.", true),
                ("summary", "A few words naming the work, shown to the King.", true),
                ("brief", "Everything the court member needs. They see only this, never your conversation.", true),
            ]
        case .courtStatus:
            []
        case .steer:
            [
                ("task", "The task id, as `delegate` or `court_status` gave it.", true),
                ("instruction", "The new instruction, complete in itself.", true),
            ]
        case .report:
            [("result", "Your complete answer: what you found or did, and anything that failed or was refused.", true)]
        case .github:
            [
                ("action", "One of: list_repos, view_repo, clone_repo, create_repo.", true),
                ("reason", "One sentence for the King: why the work needs this.", true),
                ("repository", "owner/name, such as Denimworld12/lead-finder. For create_repo, name or owner/name.", false),
                ("owner", "For list_repos: the account or organisation. Leave it out for the King's own.", false),
                ("folder", "For clone_repo: the folder's name inside the King's working folder.", false),
                ("visibility", "For create_repo: private (the default) or public.", false),
                ("description", "For create_repo: one line describing the repository.", false),
            ]
        }
    }

    /// The arguments as a JSON Schema object.
    var inputSchema: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = ["type": "string", "description": parameter.summary]
        }
        return [
            "type": "object",
            "properties": properties,
            "required": parameters.filter(\.required).map(\.name),
        ]
    }
}

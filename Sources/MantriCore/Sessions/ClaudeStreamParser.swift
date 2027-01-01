import CourtContract
import Foundation

/// Turns the `claude` CLI's stream-json output, one JSON object per line,
/// into backend-neutral `SessionEvent`s.
///
/// The shapes handled here were read off real runs of CLI 2.1.346; samples
/// are kept in `Tests/MantriCoreTests/Fixtures`. Lines the parser does not
/// know still count as a sign of life, so they become `heartbeat`.
struct ClaudeStreamParser {
    /// Names the CLI has used for its delegation tool.
    private static let delegationTools: Set<String> = ["Agent", "Task"]

    /// What the CLI calls an error that has to do with the sign-in.
    private static let signInError = "authentication_failed"

    /// How the CLI's `result` begins when the conversation is more than the
    /// model can take and summarising it did not make room. Read off CLI 2.1.353.
    static let contextFullWords = "Prompt is too long"

    /// Delegations the orchestrator has made, by tool-use id.
    private var delegationIDs: Set<String> = []
    /// The last message was the CLI's own, about an error with the sign-in.
    private var signInFailed = false
    /// The words of the message being written, by content block, from the
    /// partial messages `--include-partial-messages` adds to the stream.
    /// Kept apart for each writer (see `writer(of:)`): a delegate's message
    /// may be written while the orchestrator's is.
    private var writing: [String: [Int: String]] = [:]
    /// Blocks whose message has already come whole: what still trickles in
    /// for them is not shown again.
    private var spoken: [String: Set<Int>] = [:]

    mutating func parse(line: Data) -> [SessionEvent] {
        guard
            let object = try? JSONSerialization.jsonObject(with: line),
            let event = object as? [String: Any]
        else { return [] }
        return parse(event: event)
    }

    /// As `parse(line:)`, for a line that has already been read as JSON.
    mutating func parse(event: [String: Any]) -> [SessionEvent] {
        guard let type = event["type"] as? String else { return [] }

        switch type {
        case "system": return parseSystem(event)
        case "assistant": return parseAssistant(event)
        case "stream_event": return parsePartial(event)
        case "user": return parseUser(event)
        case "result":
            let text = event["result"] as? String ?? ""
            let isError = event["is_error"] as? Bool ?? false
            let result = SessionEvent.turnResult(text: text, isError: isError)
            if isError, text.hasPrefix(Self.contextFullWords) { return [.contextFull, result] }
            return isError && signInFailed && Self.saysSignedOut(event) ? [.signedOut, result] : [result]
        case "rate_limit_event":
            return [Self.room(from: event).map(SessionEvent.roomObserved) ?? .heartbeat]
        default:
            return [.heartbeat]
        }
    }

    /// Whether a `result` line that ends in a sign-in error says the sign-in
    /// is gone, rather than something signing in again would not mend.
    ///
    /// Read off CLI 2.1.348: "Not logged in · Please run /login" with nobody
    /// signed in, "Failed to authenticate: OAuth session expired and could
    /// not be refreshed" for one that ran out, and "Failed to authenticate.
    /// API Error: 401 ..." for one the service no longer takes. A wrong API
    /// key in the environment ("Invalid API key ...") is also a 401, and a
    /// firewall may answer 403; neither means the sign-in has ended.
    private static func saysSignedOut(_ result: [String: Any]) -> Bool {
        let text = result["result"] as? String ?? ""
        let status = result["api_error_status"] as? Int
        guard status == nil || status == 401 else { return false }
        return result["api_error"] as? String == "no_credential" || text.contains("Please run /login")
            || text.contains("OAuth session expired") || (status == 401 && text.hasPrefix("Failed to authenticate"))
    }

    /// The account's allowance, from a `rate_limit_event` line: the CLI
    /// reports how much of each window is used and whether work is refused.
    /// Work past a window that is served on paid extra usage is not refused;
    /// such an account can be used, after any with more room.
    ///
    /// The windows come either all together, under `unifiedWindows`, or one
    /// to a line, named by `rateLimitType` beside its `utilization`. The
    /// five-hour window is the session one; the seven-day ones (all models,
    /// or one model only) make the week, the fullest of them counting.
    static func room(from event: [String: Any]) -> AccountRoom? {
        guard let info = event["rate_limit_info"] as? [String: Any] else { return nil }
        let onExtraUsage = info["isUsingOverage"] as? Bool == true
        let refused = (info["status"] as? String) == "rejected" && !onExtraUsage
        let date = { (value: Any?) in (value as? Double).map { Date(timeIntervalSince1970: $0) } }
        var used: Double?
        var resetsAt = date(info["resetsAt"])
        var windows = (info["unifiedWindows"] as? [String: Any] ?? [:]).compactMap { name, window in
            (window as? [String: Any]).map { (name, $0) }
        }
        if let name = info["rateLimitType"] as? String, let utilization = info["utilization"] as? Double {
            windows.append((name, ["utilization": utilization, "resetsAt": info["resetsAt"] as Any]))
        }
        var session: AllowanceWindow?
        var week: AllowanceWindow?
        for (name, window) in windows where name != "overage" {
            guard let utilization = window["utilization"] as? Double else { continue }
            if used == nil || utilization > used! {
                used = utilization
                resetsAt = date(window["resetsAt"]) ?? resetsAt
            }
            let measured = AllowanceWindow(used: max(0, min(1, utilization)), resetsAt: date(window["resetsAt"]))
            if name == "five_hour" {
                session = AllowanceWindow.fuller(session, measured, length: AllowanceWindow.sessionLength)
            } else if name.hasPrefix("seven_day") {
                week = AllowanceWindow.fuller(week, measured, length: AllowanceWindow.weekLength)
            }
        }
        guard used != nil || refused || onExtraUsage else { return nil }
        let left = refused ? 0 : max(0, min(1, 1 - (used ?? 1)))
        let remaining = onExtraUsage ? max(AccountPicker.lowRoom, left) : left
        return AccountRoom(
            remaining: remaining, resetsAt: resetsAt, limitReached: refused, session: session, week: week,
            onExtraUsage: onExtraUsage)
    }

    private mutating func parseSystem(_ event: [String: Any]) -> [SessionEvent] {
        switch event["subtype"] as? String {
        case "init":
            guard let sessionID = event["session_id"] as? String else { return [.heartbeat] }
            return [
                .started(
                    sessionID: sessionID,
                    tools: event["tools"] as? [String] ?? [],
                    sandboxed: event["sandbox_enabled"] as? Bool ?? false
                )
            ]
        case "compact_boundary":
            // The CLI summarised the conversation, by itself or as told:
            // `{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"auto","pre_tokens":N}}`.
            let metadata = event["compact_metadata"] as? [String: Any]
            return [.summarised(tokensBefore: (metadata?["pre_tokens"] as? NSNumber)?.intValue)]
        case "task_started":
            guard let id = event["tool_use_id"] as? String, delegationIDs.contains(id) else { return [.heartbeat] }
            return [.delegateStarted(id: id)]
        case "task_notification":
            guard let id = event["tool_use_id"] as? String, delegationIDs.contains(id) else { return [.heartbeat] }
            let status = event["status"] as? String ?? ""
            return [
                .delegateFinished(id: id, succeeded: status == "completed", summary: event["summary"] as? String ?? "")
            ]
        default:
            return [.heartbeat]
        }
    }

    /// One piece of a message still being written. Read off CLI 2.1.351:
    /// `{"type":"stream_event","event":{...},"parent_tool_use_id":...}`,
    /// where the inner event is the model service's own streaming event.
    /// A text block opens with `content_block_start`, grows with
    /// `content_block_delta` (`text_delta`), and the whole message follows
    /// as an `assistant` line before the block is closed.
    private mutating func parsePartial(_ line: [String: Any]) -> [SessionEvent] {
        guard let event = line["event"] as? [String: Any] else { return [.heartbeat] }
        let writer = writer(of: line)
        switch event["type"] as? String {
        case "message_start":
            writing[writer] = nil
            spoken[writer] = nil
        case "content_block_start":
            guard let index = event["index"] as? Int,
                let block = event["content_block"] as? [String: Any], block["type"] as? String == "text"
            else { break }
            spoken[writer]?.remove(index)
            writing[writer, default: [:]][index] = block["text"] as? String ?? ""
        case "content_block_delta":
            guard let index = event["index"] as? Int, spoken[writer]?.contains(index) != true,
                let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                let piece = delta["text"] as? String
            else { break }
            writing[writer, default: [:]][index, default: ""] += piece
            let blocks = writing[writer] ?? [:]
            let text = blocks.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return [.saying(actor(of: line), text: text)] }
        default:
            break
        }
        return [.heartbeat]
    }

    private mutating func parseAssistant(_ event: [String: Any]) -> [SessionEvent] {
        let actor = actor(of: event)
        // The words written so far have come whole: they are no longer being written.
        if contentBlocks(of: event).contains(where: { $0["type"] as? String == "text" }) {
            let writer = writer(of: event)
            spoken[writer, default: []].formUnion((writing[writer] ?? [:]).keys)
            writing[writer] = nil
        }
        // Not something the persona said: it is the CLI's own words, meant
        // for its own window, and the `result` line that follows has them too.
        signInFailed = event["error"] as? String == Self.signInError
        guard !signInFailed else { return [.heartbeat] }
        var events: [SessionEvent] = []
        for block in contentBlocks(of: event) {
            switch block["type"] as? String {
            case "text":
                let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { events.append(.said(actor, text: text)) }
            case "tool_use":
                let name = block["name"] as? String ?? "tool"
                let input = block["input"] as? [String: Any] ?? [:]
                if actor == .orchestrator, Self.delegationTools.contains(name), let id = block["id"] as? String {
                    delegationIDs.insert(id)
                    events.append(
                        .delegated(
                            id: id,
                            agentType: input["subagent_type"] as? String ?? "",
                            summary: input["description"] as? String ?? "",
                            brief: input["prompt"] as? String ?? ""
                        )
                    )
                } else {
                    events.append(.toolUsed(actor, tool: name, detail: Self.describe(tool: name, input: input)))
                }
                if actor == .orchestrator, let id = block["id"] as? String {
                    events.append(.toolStarted(callID: id))
                }
            default:
                break
            }
        }
        return events.isEmpty ? [.heartbeat] : events
    }

    private mutating func parseUser(_ event: [String: Any]) -> [SessionEvent] {
        let actor = actor(of: event)
        var events: [SessionEvent] = []
        // A message that was sent in comes back when the session takes it
        // in (`--replay-user-messages`). Tool results come back as `user`
        // lines too, but hold no text of their own.
        if actor == .orchestrator, contentBlocks(of: event).contains(where: { $0["type"] as? String == "text" }) {
            events.append(.inputAcknowledged)
        }
        for block in contentBlocks(of: event) where block["type"] as? String == "tool_result" {
            if actor == .orchestrator, let id = block["tool_use_id"] as? String {
                events.append(.toolReturned(callID: id))
            }
            guard block["is_error"] as? Bool == true else { continue }
            let reason = Self.shorten(Self.text(of: block["content"]), to: 300)
            if actor == .orchestrator, let id = block["tool_use_id"] as? String, delegationIDs.contains(id) {
                events.append(.delegateRejected(id: id, reason: reason))
            } else {
                events.append(.toolRefused(actor, reason: reason))
            }
        }
        return events.isEmpty ? [.heartbeat] : events
    }

    /// A message with `parent_tool_use_id` belongs to the court member working
    /// on that delegation; one without belongs to the orchestrator.
    private func actor(of event: [String: Any]) -> SessionActor {
        if let parent = event["parent_tool_use_id"] as? String, !parent.isEmpty {
            return .delegate(id: parent)
        }
        return .orchestrator
    }

    /// Whose message a line belongs to, as a key: the delegation's id, or
    /// empty for the orchestrator.
    private func writer(of event: [String: Any]) -> String {
        if case .delegate(let id) = actor(of: event) { return id }
        return ""
    }

    private func contentBlocks(of event: [String: Any]) -> [[String: Any]] {
        guard let message = event["message"] as? [String: Any] else { return [] }
        if let blocks = message["content"] as? [[String: Any]] { return blocks }
        if let text = message["content"] as? String { return [["type": "text", "text": text]] }
        return []
    }

    /// A tool result's content is either a string or a list of text blocks.
    private static func text(of content: Any?) -> String {
        if let text = content as? String { return text }
        if let blocks = content as? [[String: Any]] {
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    /// What a tool call is doing, for the activity feed: a command in full,
    /// anything else in one line.
    static func describe(tool: String, input: [String: Any]) -> String {
        let keysByTool: [String: [String]] = [
            "Bash": ["command"],
            "Read": ["file_path"],
            "Write": ["file_path"],
            "Edit": ["file_path"],
            "Glob": ["pattern"],
            "Grep": ["pattern"],
            "WebSearch": ["query"],
            "WebFetch": ["url"],
        ]
        if tool == ContextMode.searchTool {
            // What is searched for, not which stored output it is searched in.
            let queries = (input["queries"] as? [String] ?? []).filter { !$0.isEmpty }
            return shorten(queries.joined(separator: ", "), to: 200)
        }
        let keys = keysByTool[tool] ?? ["file_path", "command", "pattern", "query", "url", "description"]
        for key in keys {
            if let value = input[key] as? String, !value.isEmpty {
                return key == "command" ? wholeCommand(value) : shorten(value, to: 200)
            }
        }
        return ""
    }

    /// The most characters of one command that are kept in the records.
    static let commandLimit = 20_000

    /// `command` with all of its lines, for the records. One longer than
    /// `commandLimit` is cut there, and says so.
    static func wholeCommand(_ command: String) -> String {
        let whole = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = whole.count
        guard length > commandLimit else { return whole }
        return whole.prefix(commandLimit)
            + "\n… (cut here: the first \(commandLimit) of the command's \(length) characters are kept)"
    }

    /// First line of `text`, cut to `limit` characters.
    static func shorten(_ text: String, to limit: Int) -> String {
        let firstLine =
            text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard firstLine.count > limit else { return firstLine }
        return String(firstLine.prefix(limit - 1)) + "…"
    }
}

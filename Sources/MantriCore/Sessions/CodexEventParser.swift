import Foundation

/// Turns the notifications of Codex's `app-server` into backend-neutral
/// `SessionEvent`s.
///
/// The shapes handled here were read off real runs of Codex 0.166.0;
/// samples are kept in `Tests/MantriCoreTests/Fixtures`. Every message, command
/// and tool call is an `item/started` / `item/completed` pair. Notifications
/// the parser does not know still count as a sign of life.
struct CodexEventParser {
    /// What Codex's own tools are called in the court's records and in the
    /// safety checks. Codex reads files with commands, so reading,
    /// searching and running commands are all `shell`.
    enum Tool {
        static let shell = "shell"
        static let edit = "apply_patch"
        static let web = "web_search"
    }

    /// The last thing the persona said in the current stretch of work: the
    /// stretch's result, as Claude Code's `result` line carries it.
    private var lastWords = ""
    /// An error Codex reported and will not retry.
    private var lastError: String?
    /// That error was the service refusing the account's sign-in.
    private var lastErrorWasSignIn = false

    mutating func parse(method: String, params: [String: Any]) -> [SessionEvent] {
        switch method {
        case "item/started":
            return started(params["item"] as? [String: Any] ?? [:])
        case "item/completed":
            return completed(params["item"] as? [String: Any] ?? [:])
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            let status = turn["status"] as? String ?? "completed"
            let details = turn["error"] as? [String: Any]
            let error = details?["message"] as? String
            defer {
                lastWords = ""
                lastError = nil
                lastErrorWasSignIn = false
            }
            switch status {
            case "failed":
                let result = SessionEvent.turnResult(
                    text: error ?? lastError ?? "Codex ended the turn with an error.", isError: true)
                return details.map(Self.isSignedOut) == true || lastErrorWasSignIn ? [.signedOut, result] : [result]
            case "interrupted":
                return [.turnResult(text: lastWords.isEmpty ? "The work was interrupted." : lastWords, isError: true)]
            default:
                return [.turnResult(text: lastWords, isError: false)]
            }
        case "error":
            if params["willRetry"] as? Bool != true, let error = params["error"] as? [String: Any],
                let message = error["message"] as? String
            {
                lastError = message
                lastErrorWasSignIn = Self.isSignedOut(error)
            }
            return [.heartbeat]
        case "account/rateLimits/updated":
            return [Self.room(from: params["rateLimits"] as? [String: Any] ?? [:]).map(SessionEvent.roomObserved) ?? .heartbeat]
        default:
            return [.heartbeat]
        }
    }

    /// Whether an error is the service refusing the account's sign-in, by
    /// the kind Codex gives it: `"unauthorized"`, or an HTTP status of 401 in
    /// `{"httpConnectionFailed": {"httpStatusCode": 401}}` and its like. The
    /// message is never read, since it may quote anything.
    static func isSignedOut(_ error: [String: Any]) -> Bool {
        if let kind = error["codexErrorInfo"] as? String { return kind == "unauthorized" }
        let kinds = error["codexErrorInfo"] as? [String: Any] ?? [:]
        return kinds.values.contains { ($0 as? [String: Any])?["httpStatusCode"] as? Int == 401 }
    }

    private func started(_ item: [String: Any]) -> [SessionEvent] {
        let id = item["id"] as? String ?? ""
        switch item["type"] as? String {
        case "commandExecution":
            return [
                .toolUsed(.orchestrator, tool: Tool.shell, detail: Self.command(item["command"] as? String ?? "")),
                .toolStarted(callID: id),
            ]
        case "fileChange":
            let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            return [
                .toolUsed(.orchestrator, tool: Tool.edit, detail: ClaudeStreamParser.shorten(paths.joined(separator: ", "), to: 200)),
                .toolStarted(callID: id),
            ]
        case "webSearch":
            return [.toolUsed(.orchestrator, tool: Tool.web, detail: ClaudeStreamParser.shorten(item["query"] as? String ?? "", to: 200))]
        case "mcpToolCall":
            // The court offers no tool server to Codex; the court's own tools
            // come as `item/tool/call`. Reported so the safety check sees it.
            let server = item["server"] as? String ?? "?"
            let tool = item["tool"] as? String ?? "?"
            return [.toolUsed(.orchestrator, tool: "mcp:\(server)/\(tool)", detail: "")]
        case "collabAgentToolCall", "subAgentActivity":
            // Codex's own helpers, which the court does not offer.
            return [
                .delegated(
                    id: id, agentType: item["agentPath"] as? String ?? item["tool"] as? String ?? "codex-agent", summary: "",
                    brief: item["prompt"] as? String ?? "")
            ]
        case "imageView":
            return [.toolUsed(.orchestrator, tool: "view_image", detail: item["path"] as? String ?? "")]
        case "imageGeneration":
            return [.toolUsed(.orchestrator, tool: "image_generation", detail: "")]
        default:
            return [.heartbeat]
        }
    }

    private mutating func completed(_ item: [String: Any]) -> [SessionEvent] {
        let id = item["id"] as? String ?? ""
        let status = item["status"] as? String ?? "completed"
        switch item["type"] as? String {
        case "commandExecution":
            var events: [SessionEvent] = [.toolReturned(callID: id)]
            let exitCode = item["exitCode"] as? Int
            if status == "failed" || status == "declined" || (exitCode ?? 0) != 0 {
                let output = (item["aggregatedOutput"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let reason =
                    status == "declined"
                    ? "The command was not allowed."
                    : output.isEmpty ? "The command failed (exit code \(exitCode ?? -1))." : output
                events.append(.toolRefused(.orchestrator, reason: ClaudeStreamParser.shorten(reason, to: 300)))
            }
            return events
        case "fileChange":
            var events: [SessionEvent] = [.toolReturned(callID: id)]
            if status == "failed" || status == "declined" {
                events.append(.toolRefused(.orchestrator, reason: "The file change was not allowed."))
            }
            return events
        case "agentMessage":
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [.heartbeat] }
            lastWords = text
            return [.said(.orchestrator, text: text)]
        default:
            return [.heartbeat]
        }
    }

    /// The command a persona ran, without the shell Codex wraps it in.
    static func command(_ command: String) -> String {
        for prefix in ["/bin/zsh -lc '", "/bin/bash -lc '", "/bin/sh -lc '", "/bin/zsh -c '", "/bin/bash -c '"]
        where command.hasPrefix(prefix) && command.hasSuffix("'") {
            let inner = command.dropFirst(prefix.count).dropLast()
            return ClaudeStreamParser.wholeCommand(inner.replacingOccurrences(of: "'\\''", with: "'"))
        }
        for prefix in ["/bin/zsh -lc \"", "/bin/bash -lc \"", "/bin/sh -lc \"", "/bin/zsh -c \"", "/bin/bash -c \""]
        where command.hasPrefix(prefix) && command.hasSuffix("\"") {
            let inner = command.dropFirst(prefix.count).dropLast()
            return ClaudeStreamParser.wholeCommand(inner.replacingOccurrences(of: "\\\"", with: "\""))
        }
        if let inner = windowsShellBody(command) { return ClaudeStreamParser.wholeCommand(inner) }
        return ClaudeStreamParser.wholeCommand(command)
    }

    /// The command inside a Windows shell's wrapper, as Codex on Windows
    /// reports it: `powershell.exe -NoProfile -Command "..."`, `pwsh -c ...`,
    /// `cmd.exe /c ...`, the program possibly a full, quoted path. `nil`
    /// when `command` is not so wrapped.
    static func windowsShellBody(_ command: String) -> String? {
        var rest = Substring(command)
        let program: Substring
        if rest.hasPrefix("\"") {
            guard let close = rest.dropFirst().firstIndex(of: "\"") else { return nil }
            program = rest[rest.index(after: rest.startIndex)..<close]
            rest = rest[rest.index(after: close)...]
        } else {
            guard let space = rest.firstIndex(of: " ") else { return nil }
            program = rest[..<space]
            rest = rest[space...]
        }
        let name = (program.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? "").lowercased()
        let markers: [String]
        switch name {
        case "powershell.exe", "powershell", "pwsh.exe", "pwsh": markers = ["-command", "-c"]
        case "cmd.exe", "cmd": markers = ["/c", "/s /c"]
        default: return nil
        }
        // Options before the marker, such as `-NoProfile` or `/d`, are passed over.
        var words = rest.split(separator: " ", omittingEmptySubsequences: true)[...]
        while let word = words.first, !markers.contains(word.lowercased()) {
            guard word.hasPrefix("-") || word.hasPrefix("/") else { return nil }
            words = words.dropFirst()
        }
        guard let marker = words.first, let at = rest.range(of: " " + marker + " ") else { return nil }
        var body = rest[at.upperBound...].trimmingCharacters(in: .whitespaces)
        if body.count >= 2, body.hasPrefix("\""), body.hasSuffix("\"") { body = String(body.dropFirst().dropLast()) }
        return body.isEmpty ? nil : body
    }

    /// The account's allowance from one rate-limit snapshot: the tighter of
    /// its two windows, and whether Codex says the limit is reached.
    static func room(from snapshot: [String: Any]) -> AccountRoom? {
        var used: Double?
        var resetsAt: Date?
        for key in ["primary", "secondary"] {
            guard let window = snapshot[key] as? [String: Any], let percent = (window["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            if used == nil || percent > used! {
                used = percent
                resetsAt = (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            }
        }
        let reached = !(snapshot["rateLimitReachedType"] is NSNull) && snapshot["rateLimitReachedType"] != nil
        guard used != nil || reached else { return nil }
        let remaining = reached ? 0 : max(0, min(1, 1 - (used ?? 0) / 100))
        return AccountRoom(remaining: remaining, resetsAt: resetsAt, limitReached: reached)
    }
}

import CourtContract
import Foundation

/// One `copilot --acp` session: the JSON-RPC conversation with Copilot, the
/// court's relay, and the check of the session's confinement.
///
/// Nothing Copilot says reaches the core, and none of its requests to run a
/// command or change a file is answered, until the tools it was given and
/// its sandbox policy have been read from the session's folder for the
/// current stretch of work. The first such reading is the session's
/// `.started`; a later one that fails stops the session.
final class CopilotSession: @unchecked Sendable {
    private enum Pending {
        case initialize
        case openSession
        case prompt
        case steer(String)
        case other
    }

    private let lock = NSLock()
    private let request: SessionRequest
    private let home: CopilotHome
    private let model: String
    private let offered: Set<String>
    private let evidenceTimeout: TimeInterval
    private let continuation: AsyncStream<SessionEvent>.Continuation
    private var process: LineProcess?
    private var relay: CourtRelay?
    private var nextID = 1
    private var pending: [String: Pending] = [:]
    private var sessionID: String?
    private var folder: CopilotSessionFolder?
    /// A conversation being continued replays its history first; that is not new.
    private var loading = false
    private var promptRunning = false
    /// Messages to give Copilot once it can take them, in order. The first is the request's own.
    private var queued: [String]
    /// The first message with its attachments, when it has any. Used once.
    private var opening: [[String: Any]]?
    private var stopRequested = false
    private var inputClosed = false
    private var finished = false
    private var failure: String?
    /// Whether this stretch of work's confinement was read and found good.
    private var verified = false
    private var everVerified = false
    /// The session was found not confined: nothing more is allowed.
    private var refusesAll = false
    private var stretch = 0
    /// What waits for the reading: events for the core, and Copilot's requests.
    private var held: [SessionEvent] = []
    private var heldPermissions: [(id: Any, params: [String: Any])] = []
    /// What the persona has said since its last tool call.
    private var words = ""
    private var lastWords = ""
    /// The tool calls seen, so their ends are reported once.
    private var calls: Set<String> = []

    init(
        request: SessionRequest, home: CopilotHome, model: String, offered: Set<String>, evidenceTimeout: TimeInterval,
        continuation: AsyncStream<SessionEvent>.Continuation
    ) {
        self.request = request
        self.home = home
        self.model = model
        self.offered = offered
        self.evidenceTimeout = evidenceTimeout
        self.continuation = continuation
        self.queued = [request.message]
        // The first message carries the attachments, in place of its words alone.
        self.opening = request.attachments.isEmpty ? nil : AttachmentInput.copilotPrompt(request.opening(.copilot))
    }

    func failedToStart(_ reason: String) {
        lock.withLock { finished = true }
        continuation.yield(.ended(exitCode: -1, errorOutput: reason))
        continuation.finish()
    }

    func attach(_ process: LineProcess, relay: CourtRelay) {
        relay.start { [weak self] call in self?.relayCalled(call) }
        lock.lock()
        self.process = process
        self.relay = relay
        let stopNow = stopRequested
        if !stopNow { send(.initialize, "initialize", CopilotACPBackend.initializeParameters) }
        lock.unlock()
        if stopNow { process.stop() }
    }

    // MARK: What the core asks

    func stop() {
        lock.lock()
        stopRequested = true
        let process = self.process
        if let sessionID, promptRunning, !inputClosed {
            write(CodexRPC.notification("session/cancel", ["sessionId": sessionID]))
        }
        lock.unlock()
        process?.stop()
    }

    func send(_ message: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !inputClosed, !finished, !stopRequested else { return false }
        guard let sessionID, !loading else {
            queued.append(message)
            return true
        }
        if promptRunning {
            send(.steer(message), "_session/steering", ["sessionId": sessionID, "prompt": Self.prompt([message])])
        } else {
            startPrompt([message])
        }
        return true
    }

    func answer(callID: String, text: String, isError: Bool) {
        let relay = lock.withLock { self.relay }
        relay?.answer(callID: callID, text: text, isError: isError)
    }

    private func relayCalled(_ call: CourtRelay.Call) {
        emit([.toolCalled(callID: call.callID, tool: call.tool, arguments: call.arguments)])
    }

    // MARK: What Copilot says

    func receive(_ line: Data) {
        guard let message = CodexRPC.decode(line) else { return }
        lock.lock()
        var events: [SessionEvent] = []
        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            if let id = message["id"], !(id is NSNull) {
                events = agentRequest(method, id: id, params: params)
            } else if method == "session/update" {
                events = loading ? [.heartbeat] : update(params["update"] as? [String: Any] ?? [:])
            } else {
                events = [.heartbeat]
            }
        } else if let id = CodexRPC.id(of: message), let waiting = pending.removeValue(forKey: id) {
            // Copilot numbers its own requests as the app does: an answer is
            // known by having no method.
            events = response(to: waiting, message)
        }
        lock.unlock()
        emit(events)
    }

    func exited(code: Int32, errorOutput: String) {
        // A stretch that ended before its reading was due is read now, if Copilot wrote it.
        let stretch = lock.withLock { self.stretch }
        _ = checkEvidence(stretch: stretch, finalTry: false)
        lock.lock()
        finished = true
        inputClosed = true
        let reason = failure ?? (code == 0 || stopRequested ? "" : String(errorOutput.suffix(2_000)))
        // What was never shown to be confined is dropped, but for why the work ended.
        let why = verified ? [] : held.filter(Self.saysWhyItEnded)
        held = []
        lock.unlock()
        for event in why { continuation.yield(event) }
        continuation.yield(.ended(exitCode: code, errorOutput: reason))
    }

    private static func saysWhyItEnded(_ event: SessionEvent) -> Bool {
        switch event {
        case .signedOut, .roomObserved, .conversationLost: true
        case .turnResult(_, let isError): isError
        default: false
        }
    }

    /// Passes events on, or holds them while the stretch is unread.
    private func emit(_ events: [SessionEvent]) {
        guard !events.isEmpty else { return }
        lock.lock()
        // Once confinement is refused, only what says why the work ended is passed on.
        if refusesAll {
            let why = events.filter(Self.saysWhyItEnded)
            lock.unlock()
            for event in why { continuation.yield(event) }
            return
        }
        // Until the first stretch of work is asked for, nothing is done that needs confining.
        if stretch > 0, !verified, !finished {
            held.append(contentsOf: events.filter { $0 != .heartbeat })
            lock.unlock()
            continuation.yield(.heartbeat)
            return
        }
        lock.unlock()
        for event in events { continuation.yield(event) }
    }

    // MARK: Reading the session's confinement

    /// Waits for Copilot to write the stretch's tools and sandbox policy,
    /// then lets the stretch go on, or stops it.
    private func awaitEvidence(stretch: Int) {
        let deadline = Date().addingTimeInterval(evidenceTimeout)
        Task { [weak self] in
            while let self {
                if self.checkEvidence(stretch: stretch, finalTry: Date() >= deadline) { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Reads the evidence for `stretch`. Returns `true` once there is
    /// nothing more to wait for.
    private func checkEvidence(stretch: Int, finalTry: Bool) -> Bool {
        lock.lock()
        guard stretch == self.stretch, !verified, !finished, !stopRequested, let folder, let sessionID else {
            lock.unlock()
            return true
        }
        let tools = folder.tools()
        let policies = folder.policies()
        let needsPolicy = request.persona.abilities.contains(.shell)
        guard let tools, !needsPolicy || policies != nil else {
            guard finalTry else {
                lock.unlock()
                return false
            }
            // Copilot never said how the stretch is confined: it is not.
            return judge(sessionID: sessionID, tools: tools ?? [], confined: false)
        }
        let confined = policies.map { CopilotSessionFolder.isConfined($0, allowed: writableAllowed) } ?? true
        return judge(sessionID: sessionID, tools: tools, confined: confined)
    }

    /// Lets the stretch go on, or stops it. Called with the lock held; unlocks it.
    private func judge(sessionID: String, tools: [String], confined: Bool) -> Bool {
        let good = confined && Set(tools).isSubset(of: offered)
        let first = !everVerified
        var out: [SessionEvent] = []
        if first {
            // The core judges the first reading and stops the session if it is not good.
            out.append(.started(sessionID: sessionID, tools: tools, sandboxed: confined))
        }
        if good {
            verified = true
            everVerified = true
            out += held
            held = []
            let waiting = heldPermissions
            heldPermissions = []
            for permission in waiting {
                out += answerPermission(id: permission.id, params: permission.params)
            }
        } else {
            refusesAll = true
            held = []
            for permission in heldPermissions { write(Self.choice(permission.id, allow: false)) }
            heldPermissions = []
            if !first {
                out += fail("Stopped for safety: GitHub Copilot was given tools or a sandbox the court did not ask for.")
            } else {
                // The core stops the session on seeing `.started`; nothing more is done meanwhile.
                verified = true
            }
        }
        lock.unlock()
        for event in out { continuation.yield(event) }
        return true
    }

    /// Whether commands may write in `path`: the working folder, the
    /// session's own folder in the app's Copilot folder, or the temporary
    /// folders, which Copilot always adds.
    private func writableAllowed(_ path: String) -> Bool {
        let resolved = Self.resolved(path)
        var roots = [Self.resolved(request.folder.path), "/private/tmp", "/tmp"]
        if let folder { roots.append(Self.resolved(folder.folder.path)) }
        let temporary = Self.resolved(NSTemporaryDirectory())
        roots.append(temporary)
        // `/private/var/folders/xx/yyyy/T/`: Copilot allows the folder above, the user's own.
        let userTemporary = (temporary as NSString).deletingLastPathComponent
        if userTemporary.hasPrefix("/private/var/folders/"), userTemporary.split(separator: "/").count >= 5 {
            roots.append(userTemporary)
        }
        return roots.contains { resolved == $0 || resolved.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    static func resolved(_ path: String) -> String {
        var url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        if url.path.hasPrefix("/var/") || url.path.hasPrefix("/tmp/") || url.path == "/tmp" {
            url = URL(fileURLWithPath: "/private" + url.path)
        }
        let text = url.path
        return text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    // MARK: Call with the lock held

    private func agentRequest(_ method: String, id: Any, params: [String: Any]) -> [SessionEvent] {
        switch method {
        case "session/request_permission":
            if refusesAll || stopRequested {
                write(Self.choice(id, allow: false))
                return [.heartbeat]
            }
            guard verified else {
                heldPermissions.append((id, params))
                return [.heartbeat]
            }
            return answerPermission(id: id, params: params)
        default:
            write(CodexRPC.error(id: id, code: -32601, message: "MANTRI does not answer \(method)."))
            return [.heartbeat]
        }
    }

    /// Answers Copilot's request to use a tool.
    ///
    /// - Commands are allowed: the sandbox, not this answer, confines them,
    ///   and a command it refuses fails without ending the work. A refusal
    ///   here would end the whole stretch of work.
    /// - A web address is allowed: Copilot asks for one even for a command,
    ///   which the sandbox keeps off the network; a web tool is there only
    ///   for a persona offered one.
    /// - A file change is allowed only for a persona that changes files, and
    ///   only inside the working folder. Copilot's own check refuses changes
    ///   outside the folder before asking; this is a second check.
    /// - The court's own tools are allowed.
    private func answerPermission(id: Any, params: [String: Any]) -> [SessionEvent] {
        // Policies are written again as tools run; each is read before a tool is allowed.
        if let policies = folder?.policies(), !CopilotSessionFolder.isConfined(policies, allowed: writableAllowed) {
            write(Self.choice(id, allow: false))
            return fail("Stopped for safety: commands could not be confined to the working folder.")
        }
        let call = params["toolCall"] as? [String: Any] ?? [:]
        let callID = call["toolCallId"] as? String ?? ""
        let name = folder?.toolName(of: callID)
        let allow: Bool
        var refusal = "GitHub Copilot asked to go beyond the session's limits and was refused."
        switch call["kind"] as? String {
        case "execute":
            allow = request.persona.abilities.contains(.shell)
        case "fetch":
            allow = true
        case "read", "search":
            allow = true
        case "edit", "delete", "move":
            let paths = Self.paths(of: call)
            let inside = !paths.isEmpty && paths.allSatisfy { Self.isInside($0, request.folder) }
            allow = request.persona.changesFiles && inside
            if request.persona.changesFiles, !inside {
                refusal = "A change outside the working folder was refused: \(paths.joined(separator: ", "))"
            }
        default:
            let title = call["title"] as? String ?? ""
            let court = request.persona.courtTools
            allow =
                name.map { tool in court.contains { CopilotACPBackend.courtToolName($0) == tool } }
                ?? court.contains { $0.rawValue == title || CopilotACPBackend.courtToolName($0) == title }
        }
        write(Self.choice(id, allow: allow))
        return allow ? [.heartbeat] : [.toolRefused(.orchestrator, reason: ClaudeStreamParser.shorten(refusal, to: 300))]
    }

    private static func choice(_ id: Any, allow: Bool) -> Data {
        CodexRPC.response(
            id: id, result: ["outcome": ["outcome": "selected", "optionId": allow ? "allow_once" : "reject_once"]])
    }

    /// The files a change names.
    static func paths(of call: [String: Any]) -> [String] {
        var paths = (call["locations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        let input = call["rawInput"] as? [String: Any] ?? [:]
        for key in ["fileName", "path", "file_path", "filePath"] {
            if let path = input[key] as? String { paths.append(path) }
        }
        if paths.isEmpty, let patch = input["input"] as? String ?? input["patch"] as? String {
            for line in patch.split(separator: "\n") {
                for marker in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "]
                where line.hasPrefix(marker) {
                    paths.append(String(line.dropFirst(marker.count)))
                }
            }
        }
        return paths
    }

    static func isInside(_ path: String, _ folder: URL) -> Bool {
        let root = resolved(folder.path)
        let full = path.hasPrefix("/") ? path : folder.appendingPathComponent(path).path
        // A file not made yet: its folder is resolved, then its name added.
        let url = URL(fileURLWithPath: full).standardizedFileURL
        let parent = resolved(url.deletingLastPathComponent().path)
        let candidate = resolved(parent + "/" + url.lastPathComponent)
        return candidate.hasPrefix(root + "/")
    }

    private func update(_ update: [String: Any]) -> [SessionEvent] {
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            // Copilot hands its words over only in pieces: each is shown as
            // the message so far, and the whole is `said` at the next tool
            // call or at the end of the stretch.
            let content = update["content"] as? [String: Any] ?? [:]
            words += content["text"] as? String ?? ""
            let shown = words.trimmingCharacters(in: .whitespacesAndNewlines)
            return shown.isEmpty ? [.heartbeat] : [.saying(.orchestrator, text: shown)]
        case "tool_call":
            let callID = update["toolCallId"] as? String ?? UUID().uuidString
            var events = flushWords()
            guard calls.insert(callID).inserted else { return events + [.heartbeat] }
            let kind = update["kind"] as? String ?? "other"
            let title = update["title"] as? String ?? ""
            let name = folder?.toolName(of: callID) ?? Self.toolName(kind: kind, title: title)
            events.append(.toolUsed(.orchestrator, tool: name, detail: Self.detail(update, kind: kind)))
            events.append(.toolStarted(callID: callID))
            if let status = update["status"] as? String, status == "completed" || status == "failed" {
                events += finished(callID, update)
            }
            return events
        case "tool_call_update":
            let callID = update["toolCallId"] as? String ?? ""
            guard let status = update["status"] as? String, status == "completed" || status == "failed",
                calls.contains(callID)
            else { return [.heartbeat] }
            return finished(callID, update)
        default:
            return [.heartbeat]
        }
    }

    private func finished(_ callID: String, _ update: [String: Any]) -> [SessionEvent] {
        calls.remove(callID)
        var events: [SessionEvent] = [.toolReturned(callID: callID)]
        if update["status"] as? String == "failed" {
            let output = update["rawOutput"] as? [String: Any]
            let reason = output?["message"] as? String ?? Self.text(of: update["content"]) ?? "The tool failed."
            events.append(.toolRefused(.orchestrator, reason: ClaudeStreamParser.shorten(reason, to: 300)))
        }
        return events
    }

    /// The name Copilot's tool goes by, when its session folder did not say.
    static func toolName(kind: String, title: String) -> String {
        switch kind {
        case "execute": "bash"
        case "edit", "delete", "move": "apply_patch"
        case "read": "view"
        case "search": "rg"
        case "fetch": "web_fetch"
        default: title.isEmpty ? "unknown" : title
        }
    }

    static func detail(_ update: [String: Any], kind: String) -> String {
        let input = update["rawInput"] as? [String: Any] ?? [:]
        switch kind {
        case "execute":
            return ClaudeStreamParser.wholeCommand(input["command"] as? String ?? update["title"] as? String ?? "")
        case "edit", "delete", "move":
            return ClaudeStreamParser.shorten(paths(of: update).joined(separator: ", "), to: 200)
        case "fetch":
            return ClaudeStreamParser.shorten(input["url"] as? String ?? update["title"] as? String ?? "", to: 200)
        default:
            let path = (update["locations"] as? [[String: Any]])?.first?["path"] as? String
            return ClaudeStreamParser.shorten(path ?? update["title"] as? String ?? "", to: 200)
        }
    }

    private static func text(of content: Any?) -> String? {
        let parts = (content as? [[String: Any]] ?? []).compactMap { item -> String? in
            if let text = item["text"] as? String { return text }
            return (item["content"] as? [String: Any])?["text"] as? String
        }
        let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private func flushWords() -> [SessionEvent] {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        words = ""
        guard !text.isEmpty else { return [] }
        lastWords = text
        return [.said(.orchestrator, text: text)]
    }

    private func response(to waiting: Pending, _ message: [String: Any]) -> [SessionEvent] {
        let result = message["result"] as? [String: Any]
        let error = message["error"] as? [String: Any]
        let errorText = error?["message"] as? String
        switch waiting {
        case .initialize:
            guard let result else { return fail("GitHub Copilot did not start: \(errorText ?? "no answer")") }
            let version = (result["agentInfo"] as? [String: Any])?["version"] as? String ?? "unknown"
            let steering = ((result["_meta"] as? [String: Any])?["steering"] as? [String: Any])?["supported"] as? Bool
            if let tooOld = CopilotACPBackend.tooOld(version: version, steers: steering == true) {
                return fail(tooOld)
            }
            openSession()
        case .openSession:
            guard let result else {
                if request.resumeSessionID != nil {
                    stopRequested = true
                    process?.stop()
                    return [.conversationLost]
                }
                return fail("GitHub Copilot could not open the conversation: \(errorText ?? "no answer")")
            }
            loading = false
            let id = result["sessionId"] as? String ?? request.resumeSessionID ?? ""
            guard !id.isEmpty else { return fail("GitHub Copilot opened no conversation.") }
            sessionID = id
            folder = CopilotSessionFolder(folder: home.sessionFolder(id))
            // Copilot lists the account's models only when somebody is signed in.
            guard let models = result["models"] as? [String: Any] else {
                failure = "GitHub Copilot is not signed in."
                stopRequested = true
                process?.stop()
                return [.signedOut, .turnResult(text: "GitHub Copilot is not signed in.", isError: true)]
            }
            let available = CopilotACPBackend.modelChoices(models).map(\.id)
            if !available.contains(model) {
                return fail(
                    "The model \(model) is not one this GitHub Copilot account offers. Choose another in Tools and Accounts.")
            }
            if let current = models["currentModelId"] as? String, current != model {
                return fail("GitHub Copilot did not run on the model asked for (\(model)); it chose \(current).")
            }
            let messages = queued
            queued = []
            startPrompt(messages)
        case .prompt:
            promptRunning = false
            var events = flushWords()
            if let result {
                let stop = result["stopReason"] as? String ?? "end_turn"
                switch stop {
                case "end_turn":
                    events.append(.turnResult(text: lastWords, isError: false))
                case "cancelled":
                    events.append(.turnResult(text: lastWords.isEmpty ? "The work was interrupted." : lastWords, isError: true))
                default:
                    events.append(.turnResult(text: "GitHub Copilot stopped early (\(stop)).", isError: true))
                }
            } else {
                events += Self.errorEvents(error ?? [:])
            }
            lastWords = ""
            if !queued.isEmpty, !stopRequested {
                let messages = queued
                queued = []
                startPrompt(messages)
            } else {
                closeIfAnswered()
            }
            return events
        case .steer(let text):
            if (result?["outcome"] as? String) == "injected" { return [.inputAcknowledged] }
            // The stretch of work ended just before the message arrived: it starts the next one.
            if !inputClosed, !stopRequested {
                if promptRunning { queued.append(text) } else { startPrompt([text]) }
            }
            return []
        case .other:
            break
        }
        return []
    }

    /// What an error ending a stretch of work means: the sign-in refused,
    /// the account's allowance used up, or a plain failure.
    static func errorEvents(_ error: [String: Any]) -> [SessionEvent] {
        let message = error["message"] as? String ?? "GitHub Copilot ended the work with an error."
        let code = error["code"] as? Int
        let data = "\(error["data"] ?? "")".lowercased()
        let lowered = message.lowercased()
        var events: [SessionEvent] = []
        if code == -32000 || data.contains("auth") || lowered.contains("not authenticated") || lowered.contains("sign in") {
            events.append(.signedOut)
        } else if ["rate limit", "rate_limit", "quota", "premium request", "usage limit"].contains(where: {
            lowered.contains($0) || data.contains($0)
        }) {
            events.append(.roomObserved(AccountRoom(remaining: 0, resetsAt: nil, limitReached: true)))
        }
        events.append(.turnResult(text: ClaudeStreamParser.shorten(message, to: 2_000), isError: true))
        return events
    }

    private func openSession() {
        let servers: [[String: Any]] = request.persona.courtTools.isEmpty ? [] : relay.map { [$0.serverDeclaration] } ?? []
        var params: [String: Any] = ["cwd": request.folder.path, "mcpServers": servers]
        if let resume = request.resumeSessionID {
            params["sessionId"] = resume
            loading = true
            send(.openSession, "session/load", params)
        } else {
            send(.openSession, "session/new", params)
        }
    }

    private func startPrompt(_ messages: [String]) {
        guard let sessionID, !messages.isEmpty else { return }
        stretch += 1
        verified = false
        folder?.markStretch()
        promptRunning = true
        var prompt = Self.prompt(messages)
        if let opening {
            prompt = opening + Self.prompt(Array(messages.dropFirst()))
            self.opening = nil
        }
        send(.prompt, "session/prompt", ["sessionId": sessionID, "prompt": prompt])
        // Acknowledged once Copilot has the message: the prompt went out on its input.
        held.append(contentsOf: Array(repeating: .inputAcknowledged, count: messages.count))
        awaitEvidence(stretch: stretch)
    }

    /// Closes the input once nothing is owed an answer.
    private func closeIfAnswered() {
        guard !promptRunning, !inputClosed, sessionID != nil, queued.isEmpty else { return }
        let owed = pending.values.contains {
            switch $0 {
            case .prompt, .steer: true
            default: false
            }
        }
        guard !owed else { return }
        inputClosed = true
        process?.closeInput()
        relay?.close()
        // Copilot exits when its input closes; one that does not is ended.
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { process?.stop() }
    }

    private func fail(_ reason: String) -> [SessionEvent] {
        failure = failure ?? reason
        stopRequested = true
        process?.stop()
        return []
    }

    private func send(_ waiting: Pending, _ method: String, _ params: [String: Any]?) {
        let id = nextID
        nextID += 1
        pending[String(id)] = waiting
        write(CodexRPC.request(id: id, method, params))
    }

    private func write(_ line: Data) {
        guard !inputClosed else { return }
        process?.write(line)
    }

    private static func prompt(_ messages: [String]) -> [[String: Any]] {
        messages.map { ["type": "text", "text": $0] }
    }
}

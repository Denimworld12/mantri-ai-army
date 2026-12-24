import CourtContract
import Foundation

/// Reaches OpenAI's models through the `codex` program the user installed
/// and signed in to, in its `app-server` mode: a JSON-RPC conversation over
/// standard input and output. Codex marks that mode experimental; the
/// shapes used here were read off real runs of Codex 0.166.0.
///
/// One `codex app-server` process is started per session, with the same
/// lifetime as a Claude Code session: one for each of MANTRI's turns, one
/// for each task. In it:
///
/// - `thread/start` runs the persona: its instructions, a sandbox that
///   lets it write only inside its folder (or nowhere), no approval prompts,
///   and the court's tools as `dynamicTools`, which Codex calls back over
///   the same pipe (`item/tool/call`). `thread/resume` continues one.
/// - `turn/start` gives it the message; `turn/steer` sends a running task
///   a new instruction; `turn/interrupt` and ending the process stop it.
/// - Codex runs in a `CODEX_HOME` the app owns (see `CodexHome`), so the
///   user's own Codex settings never reach the court.
///
/// What keeps the persona inside its limits:
///
/// - A persona that may change files runs in Codex's `workspace-write`
///   sandbox, others in `read-only`. Either way commands have no network,
///   and `approvalPolicy: never` means nothing can ask its way out: a write
///   outside the folder fails. `thread/start` answers with the sandbox it
///   applied, and the session is reported unconfined unless it is the one
///   asked for.
/// - Codex's own tools are switched off unless the persona's abilities need
///   them: the shell for reading, searching and commands, `apply_patch` for
///   edits, web search for the web. MANTRI has none. Codex's helpers,
///   plugins and other extras are off in the app's configuration.
/// - Skills Codex finds in the working folder are switched off one by one
///   before the thread starts, and the session refuses to start if any is
///   still on.
/// - On native Windows, Codex must use its elevated Windows sandbox (see
///   `CodexWindowsSandbox`): the account is not ready, and a session stops
///   before its thread opens, while that sandbox is not set up.
struct CodexAppServerBackend: SessionBackend {
    let id = BackendID.codex
    let displayName = "Codex"
    /// The sandbox is applied by Codex to commands and file edits alike, and
    /// `thread/start` reports the one in force. Codex does not list the tools
    /// a thread was given; the core learns them from what is used.
    let abilities = BackendAbilities(
        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven,
        canRemoveBuiltInTools: true, resumes: true, listsModels: true, streamsReplies: true)

    var locator: ProgramLocator
    /// Where the app-owned `CODEX_HOME` of each account is made.
    var homesFolder: URL
    /// Replaces every persona's model. For cheap test runs only.
    var modelOverride: String?
    /// The Windows sandbox Codex must use and have set up, on native
    /// Windows; `nil` elsewhere. Set in tests to follow Windows' rules.
    var windowsSandbox: String?
    /// Whether each home hard links the sign-in rather than linking it symbolically: on Windows.
    var hardLinksSignIn: Bool

    init(
        locator: ProgramLocator = ProgramLocator(program: "codex"), homesFolder: URL, modelOverride: String? = nil,
        windowsSandbox: String? = CodexWindowsSandbox.current, hardLinksSignIn: Bool = Host.isNativeWindows
    ) {
        self.locator = locator
        self.homesFolder = homesFolder
        self.modelOverride = modelOverride
        self.windowsSandbox = windowsSandbox
        self.hardLinksSignIn = hardLinksSignIn
    }

    /// What Codex says when `thread/resume` names a thread it does not have.
    static let lostConversationMarker = "no rollout found"

    func home(for account: BackendAccount) -> CodexHome {
        CodexHome.forAccount(
            account, under: homesFolder, environment: locator.environment, homeDirectory: locator.homeDirectory,
            windowsSandbox: windowsSandbox, hardLinksSignIn: hardLinksSignIn)
    }

    /// The environment `codex` runs in: the app-owned home, and none of the
    /// credentials Codex would spend in place of the account's sign-in.
    func environment(for program: URL, home: CodexHome) -> [String: String] {
        var environment = locator.environment
        Host.set("PATH", to: locator.searchPath(for: program), in: &environment)
        Host.set("CODEX_HOME", to: home.folder.path, in: &environment)
        for name in ["CODEX_API_KEY", "CODEX_ACCESS_TOKEN"] { Host.set(name, to: nil, in: &environment) }
        return environment
    }

    // MARK: - Readiness, models, room

    func checkReadiness(account: BackendAccount) async -> BackendReadiness {
        guard let program = await locator.locate() else {
            if let explicitPath = locator.explicitPath {
                return .badProgramSetting(variable: "MANTRI_CODEX_PATH", path: explicitPath)
            }
            return .notInstalled
        }
        let home = home(for: account)
        guard home.prepare() else {
            return .unusable(reason: "The app could not make its Codex folder at \(home.folder.path).")
        }
        let environment = environment(for: program, home: home)
        guard
            let versionResult = await LineProcess.capture(
                executable: program, arguments: ["--version"], environment: environment, timeout: 20),
            versionResult.exitCode == 0
        else {
            return .unusable(reason: "\(program.path) did not answer when asked for its version.")
        }
        let version = versionResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "codex-cli ", with: "")
        guard
            let status = await LineProcess.capture(
                executable: program, arguments: ["login", "status"], environment: environment, timeout: 30)
        else {
            return .unusable(reason: "\(program.path) did not answer when asked who is signed in.")
        }
        // `login status` prints "Logged in using ..." or "Not logged in", and exits 1 when signed out.
        let said = status.output + "\n" + status.errorOutput
        guard status.exitCode == 0, said.contains("Logged in") else {
            return .notSignedIn(version: version, path: program.path)
        }
        if windowsSandbox != nil {
            let answer = await ask(CodexWindowsSandbox.readinessMethod, nil, account: account)
            let sandbox = answer?["status"] as? String
            guard sandbox == CodexWindowsSandbox.ready else {
                return .unusable(reason: CodexWindowsSandbox.notReady(status: sandbox))
            }
        }
        return .ready(version: version, path: program.path)
    }

    /// Sets up Codex's Windows sandbox in `account`'s home, and waits until
    /// Codex says it is done. Windows asks the user to allow it. Returns
    /// why it failed, or `nil` once it is set up.
    func setUpWindowsSandbox(account: BackendAccount, timeout: TimeInterval = CodexWindowsSandbox.setupTimeout) async -> String? {
        guard let form = windowsSandbox else { return "Codex's Windows sandbox is set up only on Windows." }
        guard let program = await locator.locate() else { return "Codex was not found on \(Host.thisComputer)." }
        let home = home(for: account)
        guard home.prepare() else { return "The app could not make its Codex folder at \(home.folder.path)." }
        let process: LineProcess
        do {
            process = try LineProcess(
                executable: program, arguments: ["app-server"], environment: environment(for: program, home: home),
                workingDirectory: home.folder, input: nil, keepInputOpen: true)
        } catch {
            return "Codex could not be started: \(error.localizedDescription)"
        }
        let timedOut = LineProcess.TimedOutFlag()
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            timedOut.set()
            process.stop()
        }
        defer { watchdog.cancel() }
        process.write(CodexRPC.request(id: 1, "initialize", Self.initializeParameters))
        process.write(CodexRPC.notification("initialized"))
        process.write(CodexRPC.request(id: 2, CodexWindowsSandbox.setupMethod, ["mode": form, "cwd": home.folder.path]))
        var outcome: String? = "Codex ended before it had set up its Windows sandbox."
        func finish(_ result: String?) {
            outcome = result
            process.closeInput()
            process.stop()
        }
        for await item in process.output {
            guard case .line(let line) = item, let message = CodexRPC.decode(line) else { continue }
            if message["method"] == nil, CodexRPC.id(of: message) == "2" {
                if let error = (message["error"] as? [String: Any])?["message"] as? String {
                    finish("Codex would not set up its Windows sandbox: \(error)")
                } else if (message["result"] as? [String: Any])?["started"] as? Bool != true {
                    finish("Codex did not start setting up its Windows sandbox.")
                }
                continue
            }
            guard message["method"] as? String == CodexWindowsSandbox.setupCompleted else { continue }
            let params = message["params"] as? [String: Any] ?? [:]
            if params["success"] as? Bool == true {
                finish(nil)
            } else {
                let reason = (params["error"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Codex gave no reason."
                finish("Setting up Codex's Windows sandbox failed: " + reason + (reason.hasSuffix(".") ? "" : "."))
            }
        }
        if timedOut.isSet, outcome != nil {
            return "Setting up Codex's Windows sandbox did not finish within \(Int(timeout / 60)) minutes. "
                + "Was the Windows prompt allowed?"
        }
        return outcome
    }

    func models(account: BackendAccount) async -> [ModelChoice] {
        guard let result = await ask("model/list", [:], account: account),
            let data = result["data"] as? [[String: Any]]
        else { return [] }
        return data.compactMap { model in
            guard model["hidden"] as? Bool != true, let id = model["model"] as? String ?? model["id"] as? String else {
                return nil
            }
            return ModelChoice(
                id: id, displayName: model["displayName"] as? String ?? id, isDefault: model["isDefault"] as? Bool ?? false)
        }
    }

    /// Codex says how much of each window is used without spending any of it.
    func measureRoom(account: BackendAccount) async -> AccountRoom? {
        guard let result = await ask("account/rateLimits/read", nil, account: account) else { return nil }
        var room = CodexEventParser.room(from: result["rateLimits"] as? [String: Any] ?? [:])
        if result["ordinaryUsageAllowed"] as? Bool == false {
            room = AccountRoom(remaining: 0, resetsAt: room?.resetsAt, limitReached: true)
        }
        return room
    }

    func signInCommand(folder: String?) -> String {
        #if os(Windows)
        // As PowerShell, Windows' terminal, takes it.
        (folder.map { "$env:CODEX_HOME='\($0.replacingOccurrences(of: "'", with: "''"))'; " } ?? "") + "codex login"
        #else
        (folder.map { "CODEX_HOME=\(ContextMode.quoted($0)) " } ?? "") + "codex login"
        #endif
    }

    /// `CODEX_HOME` as the app was started with it, or `~/.codex`.
    func ordinarySignInFolder() -> URL? {
        home(for: .ordinary(id)).signInFolder
    }

    /// Asks a short-lived `app-server` one question and returns its answer.
    private func ask(_ method: String, _ params: [String: Any]?, account: BackendAccount) async -> [String: Any]? {
        guard let program = await locator.locate() else { return nil }
        let home = home(for: account)
        guard home.prepare(),
            let process = try? LineProcess(
                executable: program, arguments: ["app-server"], environment: environment(for: program, home: home),
                workingDirectory: home.folder, input: nil, keepInputOpen: true)
        else { return nil }
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            process.stop()
        }
        defer { watchdog.cancel() }
        process.write(CodexRPC.request(id: 1, "initialize", Self.initializeParameters))
        process.write(CodexRPC.notification("initialized"))
        process.write(CodexRPC.request(id: 2, method, params))
        var answer: [String: Any]?
        for await item in process.output {
            guard case .line(let line) = item, let message = CodexRPC.decode(line), message["method"] == nil,
                CodexRPC.id(of: message) == "2"
            else { continue }
            answer = message["result"] as? [String: Any]
            process.closeInput()
            process.stop()
        }
        return answer
    }

    static var initializeParameters: [String: Any] { [
        "clientInfo": ["name": "mantri", "title": "MANTRI AI Army", "version": "1"],
        "capabilities": ["experimentalApi": true],
    ] }

    // MARK: - What a persona is given

    func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(Self.codexTools(for: persona) + persona.courtTools.map(\.rawValue))
    }

    func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(persona.courtTools.map(\.rawValue))
    }

    /// Codex's own tools the persona's abilities need, by the names the
    /// court gives them (see `CodexEventParser.Tool`).
    static func codexTools(for persona: CourtDefinition.Persona) -> [String] {
        let abilities = Set(persona.abilities)
        var tools: [String] = []
        if !abilities.isDisjoint(with: [.read, .search, .shell]) { tools.append(CodexEventParser.Tool.shell) }
        if abilities.contains(.edit) { tools.append(CodexEventParser.Tool.edit) }
        if abilities.contains(.web) { tools.append(CodexEventParser.Tool.web) }
        return tools
    }

    /// The sandbox a persona's sessions run in, as asked for and as
    /// `thread/start` reports it back.
    static func sandbox(for persona: CourtDefinition.Persona) -> (asked: String, reported: String) {
        persona.changesFiles ? ("workspace-write", "workspaceWrite") : ("read-only", "readOnly")
    }

    /// The configuration that switches Codex's own tools on or off for one persona.
    static func configuration(for persona: CourtDefinition.Persona) -> [String: Any] {
        let tools = Set(codexTools(for: persona))
        let shell = tools.contains(CodexEventParser.Tool.shell)
        return [
            "features": ["shell_tool": shell, "unified_exec": shell],
            "include_apply_patch_tool": tools.contains(CodexEventParser.Tool.edit),
            "web_search": tools.contains(CodexEventParser.Tool.web) ? "live" : "disabled",
        ]
    }

    /// The court's tools, as Codex is told about them.
    static func dynamicTools(for persona: CourtDefinition.Persona) -> [[String: Any]] {
        persona.courtTools.map { tool in
            ["type": "function", "name": tool.rawValue, "description": tool.summary, "inputSchema": tool.inputSchema]
        }
    }

    /// The model a persona's sessions run on: the one its court entry names
    /// for Codex, or else the account's own default, which Codex chooses.
    static func model(for persona: CourtDefinition.Persona, modelOverride: String?) -> String? {
        modelOverride ?? persona.models[.codex]
    }

    func modelInUse(for request: SessionRequest) -> String? {
        Self.model(for: request.persona, modelOverride: modelOverride)
    }

    /// The parameters of `thread/start`, or of `thread/resume` when the
    /// request continues a thread.
    static func threadParameters(for request: SessionRequest, modelOverride: String? = nil) -> [String: Any] {
        let persona = request.persona
        var parameters: [String: Any] = [
            "cwd": request.folder.path,
            "sandbox": sandbox(for: persona).asked,
            "approvalPolicy": "never",
            "config": configuration(for: persona),
            "developerInstructions": persona.prompt ?? "",
        ]
        if let model = model(for: persona, modelOverride: modelOverride) { parameters["model"] = model }
        if let thread = request.resumeSessionID {
            parameters["threadId"] = thread
            parameters["excludeTurns"] = true
        } else {
            parameters["dynamicTools"] = dynamicTools(for: persona)
            parameters["ephemeral"] = false
        }
        return parameters
    }

    /// Whether `thread/start`'s answer shows the sandbox the persona must have.
    static func isConfined(_ result: [String: Any], for persona: CourtDefinition.Persona) -> Bool {
        guard let sandbox = result["sandbox"] as? [String: Any], result["approvalPolicy"] as? String == "never" else {
            return false
        }
        let expected = self.sandbox(for: persona).reported
        guard sandbox["type"] as? String == expected, sandbox["networkAccess"] as? Bool != true else { return false }
        if expected == "workspaceWrite" {
            // Nothing writable beyond the folder itself and the temporary folders.
            return (sandbox["writableRoots"] as? [Any] ?? []).isEmpty
        }
        return true
    }

    // MARK: - A session

    func run(_ request: SessionRequest) throws -> SessionRun {
        let (events, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        let session = CodexSession(
            request: request, threadParameters: Self.threadParameters(for: request, modelOverride: modelOverride),
            offered: offeredToolNames(for: request.persona).sorted(), checksWindowsSandbox: windowsSandbox != nil,
            continuation: continuation)
        let locator = self.locator
        let home = home(for: request.account)
        let backend = self
        Task {
            guard let program = await locator.locate() else {
                session.failedToStart("Codex was not found on \(Host.thisComputer).")
                return
            }
            guard home.prepare() else {
                session.failedToStart("The app could not make its Codex folder at \(home.folder.path).")
                return
            }
            let process: LineProcess
            do {
                process = try LineProcess(
                    executable: program, arguments: ["app-server"], environment: backend.environment(for: program, home: home),
                    workingDirectory: request.folder, input: nil, keepInputOpen: true)
            } catch {
                session.failedToStart("Codex could not be started: \(error.localizedDescription)")
                return
            }
            continuation.yield(.launched(processID: process.processIdentifier, startTime: process.startTime))
            session.attach(process)
            for await item in process.output {
                switch item {
                case .line(let line):
                    session.receive(line)
                case .exit(let code, let errorOutput):
                    // Codex may have replaced the link to the sign-in while refreshing it.
                    home.relink()
                    session.exited(code: code, errorOutput: errorOutput)
                }
            }
            continuation.finish()
        }
        return SessionRun(
            events: events,
            stop: { session.stop() },
            send: { session.send($0) },
            answer: { session.answer(callID: $0, text: $1, isError: $2) })
    }
}

/// Lines of Codex's JSON-RPC.
enum CodexRPC {
    static func request(id: Int, _ method: String, _ params: [String: Any]?) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { object["params"] = params }
        return line(object)
    }

    static func notification(_ method: String, _ params: [String: Any]? = nil) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { object["params"] = params }
        return line(object)
    }

    static func response(id: Any, result: [String: Any]) -> Data {
        line(["jsonrpc": "2.0", "id": id, "result": result])
    }

    static func error(id: Any, code: Int, message: String) -> Data {
        line(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    static func decode(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// A message's id as text, whether Codex sent a number or a string.
    static func id(of message: [String: Any]) -> String? {
        switch message["id"] {
        case let number as NSNumber: number.stringValue
        case let text as String: text
        default: nil
        }
    }

    private static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }
}

/// One Codex session: the conversation with its `app-server`, from the
/// handshake to the process's end.
///
/// The process ends when its input is closed, so the input stays open
/// exactly as long as a message is still owed an answer: once a stretch of
/// work ends with every message taken in, the input is closed.
final class CodexSession: @unchecked Sendable {
    private enum Pending {
        case initialize
        case checkWindowsSandbox
        case listSkills(attempt: Int)
        case switchOffSkill
        case openThread
        case startTurn(isFirst: Bool, messages: [String])
        case steer(String)
        case other
    }

    private let lock = NSLock()
    private let request: SessionRequest
    private let threadParameters: [String: Any]
    private let offered: [String]
    /// Whether Codex must say its Windows sandbox is ready before any work starts.
    private let checksWindowsSandbox: Bool
    private let continuation: AsyncStream<SessionEvent>.Continuation
    private var parser = CodexEventParser()
    private var process: LineProcess?
    private var nextID = 1
    private var pending: [String: Pending] = [:]
    private var skillWritesLeft = 0
    private var threadID: String?
    private var activeTurn: String?
    /// Messages sent before the thread was open, in order. The first is the request's own.
    private var queued: [String]
    private var stopRequested = false
    private var inputClosed = false
    private var finished = false
    /// Why the session could not do its work, when Codex said.
    private var failure: String?
    /// The court's tool calls awaiting an answer: Codex's request id, by call id.
    private var openCalls: [String: Any] = [:]

    init(
        request: SessionRequest, threadParameters: [String: Any], offered: [String], checksWindowsSandbox: Bool = false,
        continuation: AsyncStream<SessionEvent>.Continuation
    ) {
        self.request = request
        self.threadParameters = threadParameters
        self.offered = offered
        self.checksWindowsSandbox = checksWindowsSandbox
        self.continuation = continuation
        self.queued = [request.message]
        // The first message carries the attachments, in place of its words alone.
        self.opening = request.attachments.isEmpty ? nil : AttachmentInput.codexInput(request.opening(.codex))
    }

    /// The first message with its attachments, when it has any.
    private var opening: [[String: Any]]?

    func failedToStart(_ reason: String) {
        lock.withLock { finished = true }
        continuation.yield(.ended(exitCode: -1, errorOutput: reason))
        continuation.finish()
    }

    func attach(_ process: LineProcess) {
        lock.lock()
        self.process = process
        let stopNow = stopRequested
        if !stopNow { send(.initialize, "initialize", CodexAppServerBackend.initializeParameters) }
        lock.unlock()
        if stopNow { process.stop() }
    }

    // MARK: What the core asks

    func stop() {
        lock.lock()
        stopRequested = true
        let process = self.process
        if let threadID, let activeTurn, !inputClosed {
            send(.other, "turn/interrupt", ["threadId": threadID, "turnId": activeTurn])
        }
        lock.unlock()
        process?.stop()
    }

    func send(_ message: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !inputClosed, !finished, !stopRequested else { return false }
        guard let threadID else {
            queued.append(message)
            return true
        }
        if let activeTurn {
            send(.steer(message), "turn/steer", ["threadId": threadID, "expectedTurnId": activeTurn, "input": Self.input([message])])
        } else {
            startTurn([message], isFirst: false)
        }
        return true
    }

    func answer(callID: String, text: String, isError: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let id = openCalls.removeValue(forKey: callID) else { return }
        write(CodexRPC.response(id: id, result: Self.toolResult(text, success: !isError)))
    }

    // MARK: What Codex says

    func receive(_ line: Data) {
        guard let message = CodexRPC.decode(line) else { return }
        lock.lock()
        var events: [SessionEvent] = []
        if let method = message["method"] as? String {
            if message["id"] != nil {
                events = serverRequest(method, id: message["id"]!, params: message["params"] as? [String: Any] ?? [:])
            } else {
                events = notification(method, params: message["params"] as? [String: Any] ?? [:])
            }
        } else if let id = CodexRPC.id(of: message), let waiting = pending.removeValue(forKey: id) {
            events = response(to: waiting, message)
        }
        lock.unlock()
        for event in events { continuation.yield(event) }
    }

    func exited(code: Int32, errorOutput: String) {
        lock.lock()
        finished = true
        inputClosed = true
        let reason = failure ?? (code == 0 || stopRequested ? "" : String(errorOutput.suffix(2_000)))
        lock.unlock()
        continuation.yield(.ended(exitCode: code, errorOutput: reason))
    }

    // MARK: Call with the lock held

    private func notification(_ method: String, params: [String: Any]) -> [SessionEvent] {
        switch method {
        case "turn/started":
            activeTurn = (params["turn"] as? [String: Any])?["id"] as? String ?? activeTurn
        case "turn/completed":
            activeTurn = nil
            let events = parser.parse(method: method, params: params)
            closeIfAnswered()
            return events
        default:
            break
        }
        return parser.parse(method: method, params: params)
    }

    private func serverRequest(_ method: String, id: Any, params: [String: Any]) -> [SessionEvent] {
        switch method {
        case "item/tool/call":
            let name = params["tool"] as? String ?? ""
            guard let tool = CourtTool(rawValue: name), request.persona.courtTools.contains(tool) else {
                write(CodexRPC.response(id: id, result: Self.toolResult("There is no tool named \(name).", success: false)))
                return [.heartbeat]
            }
            let arguments = CourtTool.arguments(params["arguments"] as? [String: Any] ?? [:])
            let callID = "codex-\(CodexRPC.id(of: ["id": id]) ?? UUID().uuidString)"
            openCalls[callID] = id
            return [.toolCalled(callID: callID, tool: tool, arguments: arguments)]
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            // With `approvalPolicy: never` these should not come; nothing is approved if they do.
            write(CodexRPC.response(id: id, result: ["decision": "decline"]))
            return [.toolRefused(.orchestrator, reason: "Codex asked to go beyond the session's limits and was refused.")]
        case "applyPatchApproval", "execCommandApproval":
            write(CodexRPC.response(id: id, result: ["decision": "denied"]))
            return [.toolRefused(.orchestrator, reason: "Codex asked to go beyond the session's limits and was refused.")]
        case "mcpServer/elicitation/request":
            write(CodexRPC.response(id: id, result: ["action": "decline"]))
            return [.heartbeat]
        case "currentTime/read":
            write(CodexRPC.response(id: id, result: ["currentTimeAt": Int(Date().timeIntervalSince1970)]))
            return [.heartbeat]
        default:
            write(CodexRPC.error(id: id, code: -32601, message: "MANTRI does not answer \(method)."))
            return [.heartbeat]
        }
    }

    private func response(to waiting: Pending, _ message: [String: Any]) -> [SessionEvent] {
        let result = message["result"] as? [String: Any]
        let error = (message["error"] as? [String: Any])?["message"] as? String
        switch waiting {
        case .initialize:
            guard result != nil else { return fail("Codex did not start: \(error ?? "no answer")") }
            write(CodexRPC.notification("initialized"))
            if checksWindowsSandbox {
                send(.checkWindowsSandbox, CodexWindowsSandbox.readinessMethod, nil)
            } else {
                listSkills()
            }
        case .checkWindowsSandbox:
            // Asked again for every session: the sandbox may have been
            // undone, or Codex updated, since the account was checked.
            let status = result?["status"] as? String
            guard status == CodexWindowsSandbox.ready else {
                return fail("Stopped for safety: " + CodexWindowsSandbox.notReady(status: status))
            }
            listSkills()
        case .listSkills(let attempt):
            guard let result else {
                // A Codex without skills has nothing to switch off.
                if (message["error"] as? [String: Any])?["code"] as? Int == -32601 {
                    openThread()
                    return []
                }
                return fail("Codex could not say which skills it found: \(error ?? "no answer")")
            }
            let found = (result["data"] as? [[String: Any]] ?? []).flatMap { $0["skills"] as? [[String: Any]] ?? [] }
            let enabled = found.filter { $0["enabled"] as? Bool != false }.compactMap { $0["path"] as? String }
            guard !enabled.isEmpty else {
                openThread()
                return []
            }
            guard attempt < 3 else {
                return fail("Stopped for safety: Codex would not switch off the skills it found in the folder.")
            }
            skillWritesLeft = enabled.count
            for path in enabled {
                send(.switchOffSkill, "skills/config/write", ["path": path, "enabled": false])
            }
            pendingAttempt = attempt + 1
        case .switchOffSkill:
            skillWritesLeft -= 1
            if skillWritesLeft == 0 {
                send(.listSkills(attempt: pendingAttempt), "skills/list", ["cwds": [request.folder.path], "forceReload": true])
            }
        case .openThread:
            guard let result, let thread = (result["thread"] as? [String: Any])?["id"] as? String else {
                if request.resumeSessionID != nil, error?.contains(CodexAppServerBackend.lostConversationMarker) == true {
                    stopRequested = true
                    process?.stop()
                    return [.conversationLost]
                }
                return fail("Codex could not open the conversation: \(error ?? "no answer")")
            }
            threadID = thread
            let confined = CodexAppServerBackend.isConfined(result, for: request.persona)
            let messages = queued
            queued = []
            startTurn(messages, isFirst: true)
            return [.started(sessionID: thread, tools: offered, sandboxed: confined)]
        case .startTurn(let isFirst, let messages):
            guard let turn = (result?["turn"] as? [String: Any])?["id"] as? String else {
                if isFirst { return fail("Codex did not take the message: \(error ?? "no answer")") }
                closeIfAnswered()
                return [.toolRefused(.orchestrator, reason: "A message could not be delivered: \(error ?? "no answer")")]
            }
            activeTurn = turn
            return Array(repeating: .inputAcknowledged, count: messages.count)
        case .steer(let text):
            guard result != nil else {
                // The stretch of work ended just before the message arrived: it starts the next one.
                if !inputClosed { startTurn([text], isFirst: false) }
                return []
            }
            return [.inputAcknowledged]
        case .other:
            break
        }
        return []
    }

    private var pendingAttempt = 0

    private func listSkills() {
        send(.listSkills(attempt: 0), "skills/list", ["cwds": [request.folder.path], "forceReload": true])
    }

    private func openThread() {
        let method = request.resumeSessionID == nil ? "thread/start" : "thread/resume"
        send(.openThread, method, threadParameters)
    }

    private func startTurn(_ messages: [String], isFirst: Bool) {
        guard let threadID else { return }
        var input = Self.input(messages)
        if isFirst, let opening, !messages.isEmpty {
            input = opening + Self.input(Array(messages.dropFirst()))
            self.opening = nil
        }
        send(.startTurn(isFirst: isFirst, messages: messages), "turn/start", ["threadId": threadID, "input": input])
    }

    /// Closes the input once nothing is owed an answer: no stretch of work
    /// running, no message on its way in.
    private func closeIfAnswered() {
        guard activeTurn == nil, !inputClosed, threadID != nil else { return }
        let owed = pending.values.contains {
            switch $0 {
            case .startTurn, .steer: true
            default: false
            }
        }
        guard !owed else { return }
        inputClosed = true
        process?.closeInput()
        // Codex exits when its input closes; one that does not is ended.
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

    private static func input(_ messages: [String]) -> [[String: Any]] {
        messages.map { ["type": "text", "text": $0] }
    }

    private static func toolResult(_ text: String, success: Bool) -> [String: Any] {
        ["contentItems": [["type": "inputText", "text": text]], "success": success]
    }
}

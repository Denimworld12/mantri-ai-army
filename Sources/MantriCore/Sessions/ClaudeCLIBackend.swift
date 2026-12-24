import CourtContract
import Foundation

/// Reaches Claude through the `claude` program the user installed and signed
/// in to. The app never sees or stores a token.
///
/// One process is started per session, in headless stream-json mode: one
/// for each of MANTRI's turns, one for each task a court member is given.
/// Its input stays open while it works, which is how it is offered the
/// court's tools and how a running task is sent a new instruction. The
/// flags were checked against CLI 2.1.346.
struct ClaudeCLIBackend: SessionBackend {
    let id = BackendID.claude
    let displayName = "Claude Code"
    /// Everything is shown by the session itself: its first event lists the
    /// tools and says whether the sandbox is on. File edits are kept inside
    /// the folder by the permission mode, which the session does not report.
    ///
    /// On native Windows Claude Code's own sandbox is new and not proven on
    /// the PC, so MANTRI does not rely on it and counts none here; see
    /// `HostRules` for what it may still do there.
    var abilities: BackendAbilities { Self.claudeAbilities }
    static let claudeAbilities = BackendAbilities(
        steering: .whileWorking, commandConfinement: Host.isNativeWindows ? .none : .proven, editConfinement: .declared,
        canRemoveBuiltInTools: true, resumes: true, listsModels: false, streamsReplies: true)
    var locator: ClaudeLocator
    /// Replaces every persona's model. For cheap test runs only.
    var modelOverride: String?
    /// Shared by every session of this backend, since sessions overlap in a folder.
    private let leftovers = ClaudeLeftovers.Shared()
    /// The user's Context Mode, looked for once. See `ContextMode`.
    private let contextMode: ContextModeLocator.Shared

    init(
        locator: ClaudeLocator = ClaudeLocator(), modelOverride: String? = nil,
        contextMode: ContextModeLocator = ContextModeLocator(choice: .off)
    ) {
        self.locator = locator
        self.modelOverride = modelOverride
        self.contextMode = ContextModeLocator.Shared(contextMode)
    }

    /// The Context Mode that sessions are run with, if the user has one.
    func locateContextMode() async -> ContextMode? {
        guard let program = await locator.locate() else { return nil }
        return await contextMode.locate(searchPath: locator.searchPath(for: program))
    }

    func contextModeInUse() async -> String? {
        await locateContextMode().map { "\($0.version) at \($0.folder.path)" }
    }

    func checkReadiness(account: BackendAccount) async -> BackendReadiness {
        guard let program = await locator.locate() else {
            // Told to use one exact program that is not there: the setting is
            // what is wrong, and installing Claude Code would not mend it.
            if let explicitPath = locator.explicitPath {
                return .badProgramSetting(variable: "MANTRI_CLAUDE_PATH", path: explicitPath)
            }
            return .notInstalled
        }
        let environment = environment(for: program, account: account)

        guard
            let versionResult = await LineProcess.capture(
                executable: program, arguments: ["--version"], environment: environment, timeout: 20),
            versionResult.exitCode == 0
        else {
            return .unusable(reason: "\(program.path) did not answer when asked for its version.")
        }
        let version = versionResult.output.trimmingCharacters(in: .whitespacesAndNewlines)

        guard
            let status = await LineProcess.capture(
                executable: program, arguments: ["auth", "status", "--json"], environment: environment, timeout: 30)
        else {
            return .unusable(reason: "\(program.path) did not answer when asked who is signed in.")
        }
        // `auth status` prints {"loggedIn": true|false, ...} and exits 1 when signed out.
        if let data = status.output.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let loggedIn = object["loggedIn"] as? Bool
        {
            return loggedIn
                ? .ready(version: version, path: program.path)
                : .notSignedIn(version: version, path: program.path)
        }
        return status.exitCode == 0
            ? .ready(version: version, path: program.path)
            : .notSignedIn(version: version, path: program.path)
    }

    func run(_ request: SessionRequest) throws -> SessionRun {
        let (events, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        // Worked out here so that a persona that cannot be run fails the call itself.
        let plainArguments = try Self.arguments(for: request, modelOverride: modelOverride)
        let modelOverride = self.modelOverride
        let contextMode = self.contextMode
        let courtTools = request.persona.courtTools
        let locator = self.locator
        let leftovers = self.leftovers
        let account = request.account
        let io = SessionIO()
        // Held until the process exists, then written in this order.
        io.write(CourtToolBridge.openingLine())
        _ = io.send(CourtToolBridge.messageLine(content: AttachmentInput.claudeContent(request.opening(.claude))))

        let task = Task {
            guard let program = await locator.locate() else {
                io.finished()
                continuation.yield(.ended(exitCode: -1, errorOutput: "Claude Code was not found on \(Host.thisComputer)."))
                continuation.finish()
                return
            }
            var arguments = plainArguments
            if ContextMode.applies(to: request.persona),
                let found = await contextMode.locate(searchPath: locator.searchPath(for: program)),
                let wired = try? Self.arguments(for: request, modelOverride: modelOverride, contextMode: found)
            {
                arguments = wired
            }
            let tidied = [request.folder] + (request.kingsFolder.map { [$0] } ?? [])
            tidied.forEach(leftovers.sessionStarts(in:))
            let process: LineProcess
            do {
                process = try LineProcess(
                    executable: program, arguments: arguments, environment: environment(for: program, account: account),
                    workingDirectory: request.folder, input: nil, keepInputOpen: true)
            } catch {
                io.finished()
                tidied.forEach(leftovers.sessionEnded(in:))
                continuation.yield(.ended(exitCode: -1, errorOutput: "Claude Code could not be started: \(error.localizedDescription)"))
                continuation.finish()
                return
            }
            io.attach(process)
            continuation.yield(.launched(processID: process.processIdentifier, startTime: process.startTime))

            var parser = ClaudeStreamParser()
            var started = false
            /// Claude Code's line refusing to start without its sandbox, if it said one.
            var refusal: String?
            for await item in process.output {
                switch item {
                case .line(let line):
                    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                    // The court's tools travel on the same stream as the session's events.
                    if event["type"] as? String == "control_request" {
                        switch CourtToolBridge.read(event, offering: courtTools) {
                        case .reply(let answer):
                            io.write(answer)
                        case .call(let call):
                            io.expectAnswer(to: call)
                            continuation.yield(.toolCalled(callID: call.requestID, tool: call.tool, arguments: call.arguments))
                        case nil:
                            break
                        }
                        continue
                    }
                    for event in parser.parse(event: event) {
                        if case .started = event { started = true }
                        if !started, case .turnResult(let text, true) = event, let line = Self.sandboxRefusal(in: text) {
                            refusal = line
                        }
                        if event == .inputAcknowledged { io.messageWasTakenIn() }
                        continuation.yield(event)
                        if case .turnResult = event { io.stretchOfWorkEnded() }
                    }
                case .exit(let code, let errorOutput):
                    io.finished()
                    // Before `ended`, so the folder is already tidy when the session is settled.
                    tidied.forEach(leftovers.sessionEnded(in:))
                    if request.resumeSessionID != nil, errorOutput.contains(Self.lostConversationMarker) {
                        continuation.yield(.conversationLost)
                    }
                    if !started, let said = refusal ?? Self.sandboxRefusal(in: errorOutput) {
                        continuation.yield(.sandboxUnavailable(said: said))
                    }
                    continuation.yield(.ended(exitCode: code, errorOutput: errorOutput))
                }
            }
            continuation.finish()
        }
        _ = task
        return SessionRun(
            events: events,
            stop: { io.stop() },
            send: { io.send($0) },
            answer: { io.answer(callID: $0, text: $1, isError: $2) })
    }

    /// How full a session's conversation may grow, as a share of what its
    /// model can take, before the CLI summarises it to make room. The CLI's
    /// own point is close to full, where one long command output can be more
    /// than is left; summarising earlier leaves that room.
    static let summariseAtPercent = 80
    /// The setting the CLI reads it from. Read off CLI 2.1.353.
    static let summariseAtVariable = "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"

    /// The environment `claude` runs in. An added account is its own
    /// configuration folder, named by `CLAUDE_CONFIG_DIR`; any credential in
    /// the app's environment that would be spent in its place is left out.
    /// The ordinary account runs with the environment as it is, but for the
    /// size its sessions are summarised at (`summariseAtPercent`), unless
    /// the user set one of their own.
    func environment(for program: URL, account: BackendAccount = .ordinary(.claude)) -> [String: String] {
        var environment = locator.environment
        Host.set("PATH", to: locator.searchPath(for: program), in: &environment)
        if (Host.value(of: Self.summariseAtVariable, in: environment) ?? "").isEmpty {
            Host.set(Self.summariseAtVariable, to: String(Self.summariseAtPercent), in: &environment)
        }
        if let folder = account.configDirectory {
            Host.set("CLAUDE_CONFIG_DIR", to: folder.path, in: &environment)
            for name in Self.credentialVariables { Host.set(name, to: nil, in: &environment) }
        }
        return environment
    }

    /// Variables that would make `claude` spend something other than the
    /// account's own sign-in.
    static let credentialVariables = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"]

    func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Self.offeredToolNames(for: persona)
    }

    func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(persona.courtTools.map(\.sessionName))
    }

    func signInCommand(folder: String?) -> String {
        #if os(Windows)
        // As PowerShell, Windows' terminal, takes it.
        (folder.map { "$env:CLAUDE_CONFIG_DIR='\($0.replacingOccurrences(of: "'", with: "''"))'; " } ?? "") + "claude auth login"
        #else
        (folder.map { "CLAUDE_CONFIG_DIR=\(ContextMode.quoted($0)) " } ?? "") + "claude auth login"
        #endif
    }

    /// `CLAUDE_CONFIG_DIR` as the app was started with it, or `~/.claude`.
    func ordinarySignInFolder() -> URL? {
        if let configured = Host.value(of: "CLAUDE_CONFIG_DIR", in: locator.environment), !configured.isEmpty {
            return URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)
        }
        return locator.homeDirectory.appendingPathComponent(".claude")
    }

    /// The session's standard input: what is written to it, and when it is closed.
    ///
    /// A session ends when its input is closed and its work is done, so the
    /// input must stay open exactly as long as a message is still owed an
    /// answer. The CLI echoes each message back when it takes it in, and
    /// reports a `result` when it has nothing left to do. A message sent
    /// while the session is busy is taken in during that same stretch of
    /// work; one sent just as it finishes starts another stretch. Either
    /// way: once a `result` arrives with every sent message taken in, the
    /// session has answered everything, and its input is closed.
    private final class SessionIO: @unchecked Sendable {
        private let lock = NSLock()
        private var process: LineProcess?
        /// Lines written before the process existed.
        private var held: [Data] = []
        private var stopRequested = false
        private var inputClosed = false
        private var messagesSent = 0
        private var messagesTakenIn = 0
        /// The tool message id to echo back, by call id.
        private var openCalls: [String: Any?] = [:]

        func attach(_ process: LineProcess) {
            lock.lock()
            self.process = process
            let lines = held
            held = []
            let (stopNow, closeNow) = (stopRequested, inputClosed)
            lock.unlock()
            for line in lines { process.write(line) }
            if closeNow { process.closeInput() }
            if stopNow { process.stop() }
        }

        func stop() {
            lock.lock()
            stopRequested = true
            let process = self.process
            lock.unlock()
            process?.stop()
        }

        func write(_ line: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard !inputClosed else { return }
            if let process { process.write(line) } else { held.append(line) }
        }

        func send(_ message: String) -> Bool {
            send(CourtToolBridge.messageLine(message))
        }

        /// Sends one message, already written as a line.
        func send(_ line: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !inputClosed else { return false }
            messagesSent += 1
            if let process { process.write(line) } else { held.append(line) }
            return true
        }

        func messageWasTakenIn() {
            lock.lock()
            messagesTakenIn += 1
            lock.unlock()
        }

        func stretchOfWorkEnded() {
            lock.lock()
            defer { lock.unlock() }
            guard !inputClosed, messagesTakenIn >= messagesSent else { return }
            inputClosed = true
            process?.closeInput()
        }

        func expectAnswer(to call: CourtToolBridge.Call) {
            lock.lock()
            openCalls[call.requestID] = .some(call.messageID)
            lock.unlock()
        }

        func answer(callID: String, text: String, isError: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard let messageID = openCalls.removeValue(forKey: callID) else { return }
            process?.write(CourtToolBridge.answer(requestID: callID, messageID: messageID, text: text, isError: isError))
        }

        /// The process is gone (or never started): nothing more can be sent.
        func finished() {
            lock.lock()
            inputClosed = true
            lock.unlock()
        }
    }
}

// MARK: - The command line

extension ClaudeCLIBackend {
    /// What the CLI prints when `--resume` names a conversation it no longer has.
    static let lostConversationMarker = "No conversation found"

    /// The CLI's own tools for each ability, in the order they are offered.
    static let toolsByAbility: [CourtDefinition.Ability: [String]] = [
        .read: ["Read"],
        .search: ["Glob", "Grep"],
        .edit: ["Edit", "Write"],
        .shell: [Host.claudeShellTool],
        .web: ["WebSearch", "WebFetch"],
    ]

    /// The model for each tier, unless the persona names one for this CLI.
    static let modelsByTier: [CourtDefinition.ModelTier: String] = [
        .strong: "claude-opus-5-5",
        .fast: "claude-sonnet-5-5",
    ]

    /// The CLI's own tools the persona may use, by name.
    static func tools(for persona: CourtDefinition.Persona) -> [String] {
        var tools: [String] = []
        for ability in persona.abilities {
            for tool in toolsByAbility[ability] ?? [] where !tools.contains(tool) {
                tools.append(tool)
            }
        }
        return tools
    }

    /// The model a persona's sessions run on.
    static func model(for persona: CourtDefinition.Persona) -> String? {
        persona.models[.claude] ?? persona.tier.flatMap { modelsByTier[$0] }
    }

    func modelInUse(for request: SessionRequest) -> String? {
        modelOverride ?? Self.model(for: request.persona)
    }

    /// Every tool name a session running as this persona may be offered.
    /// Anything beyond these means the session is not confined as intended.
    ///
    /// A persona with tools of the runtime's own may also be offered
    /// Context Mode's search tool, and no other tool of Context Mode's:
    /// see `ContextMode`.
    static func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(
            tools(for: persona) + persona.courtTools.map(\.sessionName)
                + (ContextMode.applies(to: persona) ? [ContextMode.searchTool] : []))
    }

    /// The full `claude` command line for one session.
    ///
    /// What keeps the persona inside its limits:
    ///
    /// - `--agent <persona>` runs the session *as* that persona, with the
    ///   prompt, model and tools from its court entry and nothing else.
    /// - `--tools` is the complete set of the CLI's own tools the session
    ///   may use. For MANTRI it is empty: MANTRI can read no file and run
    ///   no command. No persona is given the CLI's own delegation tool, so
    ///   no session can start a helper the court does not know about.
    /// - `--mcp-config` declares the court's tools, which this app answers
    ///   (see `CourtToolBridge`). The persona is offered only the ones in
    ///   its court entry.
    /// - `--permission-mode acceptEdits` with `--permission-prompts none` lets
    ///   file edits through inside the session's folder and refuses anything
    ///   that would need a person to approve it, such as a write outside it.
    /// - The sandbox setting confines commands to the session's folder (and
    ///   the system's temporary folder), and `allowUnsandboxedCommands: false`
    ///   removes the way out of it.
    /// - `--setting-sources ''`, `--strict-mcp-config` and
    ///   `--disable-slash-commands` keep the user's own Claude Code settings,
    ///   servers and skills out of the court.
    /// - `--replay-user-messages` makes the CLI say when it has taken in a
    ///   message, which is how the app knows a steered task has heard it.
    ///
    /// With `contextMode`, a persona that has tools of the runtime's own
    /// is also given Context Mode's search tool, and the hooks that shorten
    /// long output are added to the settings. Nothing above changes: see
    /// `ContextMode` for what is taken from it and what is left out.
    static func arguments(
        for request: SessionRequest, modelOverride: String? = nil, contextMode: ContextMode? = nil,
        onNativeWindows: Bool = Host.isNativeWindows
    ) throws -> [String] {
        let persona = request.persona
        let contextMode = ContextMode.applies(to: persona) ? contextMode : nil
        let added = contextMode == nil ? [] : [ContextMode.searchTool]
        var arguments = [
            "-p",
            "--agent", persona.info.id.rawValue,
            "--agents", try agentJSON(for: persona, modelOverride: modelOverride, adding: added),
            "--tools", builtInTools(for: persona).joined(separator: ","),
            "--allowedTools", (preapprovedTools(for: persona) + added).joined(separator: ","),
            "--mcp-config", try CourtToolBridge.configuration(with: contextMode),
            "--output-format", "stream-json",
            "--input-format", "stream-json",
            "--verbose",
            // Words as they are written, so the window can show a reply growing.
            "--include-partial-messages",
            "--replay-user-messages",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--permission-mode", "acceptEdits",
            "--permission-prompts", "none",
            "--settings",
            try settings(
                with: contextMode, mayStartWithoutSandbox: Self.mayStartWithoutSandbox(persona, onNativeWindows: onNativeWindows)),
        ]
        if contextMode != nil {
            arguments += ["--append-system-prompt", ContextMode.note]
        }
        if let sessionID = request.resumeSessionID {
            arguments += ["--resume", sessionID]
        }
        return arguments
    }

    /// Every command runs in Claude Code's sandbox, with no way out of it.
    /// `failIfUnavailable` makes Claude Code refuse to start where its
    /// sandbox is not available, such as native Windows without its sandbox
    /// installed, rather than start with commands unconfined; where the
    /// sandbox works it changes nothing.
    static let sandboxSettings =
        #"{"sandbox":{"enabled":true,"autoAllowBashIfSandboxed":true,"allowUnsandboxedCommands":false,"failIfUnavailable":true}}"#

    /// Claude Code's line saying it would not start because the sandbox
    /// could not be applied (see `failIfUnavailable`), or nil if it said no
    /// such thing. Only read from a session that ended before it started.
    static func sandboxRefusal(in text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { line in refusalMarkers.contains { line.lowercased().contains($0) } }
        return line.map { ClaudeStreamParser.shorten($0, to: 300) }
    }

    /// Claude Code's own words when it refuses to start without its sandbox.
    static let refusalMarkers = ["failifunavailable", "sandbox is required", "sandbox required"]

    /// Whether a session of `persona` may start where Claude Code's sandbox
    /// cannot be applied. Only on native Windows, and only for a persona
    /// that has no shell and edits nothing (MANTRI, ACHARYA): MANTRI does not
    /// rely on Claude Code's sandbox there (see `HostRules`), so their
    /// sessions must not need it to start. Everywhere else, and for any
    /// persona that changes files, Claude Code refuses to start without it
    /// (`failIfUnavailable`).
    static func mayStartWithoutSandbox(_ persona: CourtDefinition.Persona, onNativeWindows: Bool = Host.isNativeWindows) -> Bool {
        onNativeWindows && !persona.changesFiles
    }

    /// The `--settings` value: the sandbox, and Context Mode's hooks when it
    /// is used. With `mayStartWithoutSandbox`, Claude Code starts even where
    /// its sandbox cannot be applied (see `mayStartWithoutSandbox(_:)`).
    static func settings(with contextMode: ContextMode?, mayStartWithoutSandbox: Bool = false) throws -> String {
        guard contextMode != nil || mayStartWithoutSandbox else { return sandboxSettings }
        var settings = try JSONSerialization.jsonObject(with: Data(sandboxSettings.utf8)) as? [String: Any] ?? [:]
        if mayStartWithoutSandbox, var sandbox = settings["sandbox"] as? [String: Any] {
            sandbox["failIfUnavailable"] = false
            settings["sandbox"] = sandbox
        }
        if let contextMode { settings["hooks"] = contextMode.hooks }
        return String(decoding: try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The `--agents` definition of the one persona the session runs as.
    static func agentJSON(
        for persona: CourtDefinition.Persona, modelOverride: String? = nil, adding added: [String] = []
    ) throws -> String {
        let agent: [String: Any] = [
            "description": persona.summary ?? "\(persona.info.name), \(persona.info.title)",
            "prompt": persona.prompt ?? "",
            "tools": tools(for: persona) + persona.courtTools.map(\.sessionName) + added,
            "model": modelOverride ?? model(for: persona) ?? "",
        ]
        let data = try JSONSerialization.data(
            withJSONObject: [persona.info.id.rawValue: agent], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// The CLI's own tools the persona needs, by bare name.
    static func builtInTools(for persona: CourtDefinition.Persona) -> [String] {
        tools(for: persona)
    }

    /// Tools that would otherwise wait for a person's approval, which a
    /// headless session can never get.
    ///
    /// The read-only tools are safe to approve outright, and so are the
    /// court's own, which only ask this app to do something. `Bash` is
    /// approved because the sandbox, not the approval prompt, is what
    /// confines it: every command runs sandboxed with no way out, so a write
    /// outside the session's folder still fails. Without this, the CLI holds
    /// back ordinary commands such as `python3 -m unittest; echo "exit=$?"`
    /// for approval and SENAPATI cannot check its own work.
    static func preapprovedTools(for persona: CourtDefinition.Persona) -> [String] {
        let approved: Set<String> = ["Read", "Glob", "Grep", "WebSearch", "WebFetch", Host.claudeShellTool]
        return builtInTools(for: persona).filter(approved.contains) + persona.courtTools.map(\.sessionName)
    }
}

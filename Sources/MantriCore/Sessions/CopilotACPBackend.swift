import CourtContract
import Foundation

/// Reaches models through GitHub Copilot's `copilot` program, which the
/// user installed and signed in to, in its Agent Client Protocol mode
/// (`copilot --acp`): JSON-RPC over standard input and output. The shapes
/// used here were read off real runs of Copilot 1.0.128.
///
/// One `copilot --acp` process is started per session, as for the other
/// tools: one for each of MANTRI's turns, one for each task. In it:
///
/// - The persona runs as a custom agent the app writes (see `agentFile`):
///   its instructions and the kinds of tool it may use. `session/new`
///   opens the conversation, `session/load` continues one, `session/prompt`
///   gives it the message, `_session/steering` sends a running task a new
///   instruction, and `session/cancel` and ending the process stop it.
/// - The court's tools reach the app through a relay (`CourtRelay`).
/// - Copilot runs in a `COPILOT_HOME` the app owns (see `CopilotHome`), so
///   the user's own Copilot settings, hooks, tool servers and skills never
///   reach the court.
///
/// What keeps the persona inside its limits, and how far that goes:
///
/// - Commands run in Copilot's own sandbox, which the system enforces: no
///   writes outside the folder (and the temporary folders), no network.
///   The session is started with `--sandbox`, so a Mac that cannot run the
///   sandbox fails every command rather than running it unconfined. The
///   policy Copilot writes into the session's folder is read before the
///   session counts as started; a session whose commands are not confined
///   is reported so, and the core stops it.
/// - File edits are held back only by Copilot's own check of the same
///   policy, "on a best-effort basis" in Copilot's words: the system does
///   not stop them. This is weaker than Codex, whose sandbox the system
///   enforces for edits too. The app adds a check of its own: it answers
///   Copilot's request to edit a file outside the folder with a refusal.
/// - The tools the model was given are read from the session's folder too,
///   and the session counts as unconfined if there is one the persona was
///   not offered. Copilot's extras the court does not offer are left out
///   with `--excluded-tools`; every name there is one Copilot 1.0.128
///   knows (it prints a note for any it does not).
/// - Copilot asks before each command and edit. The app answers: commands
///   are allowed, since the sandbox confines them; nothing is answered at
///   all until the session's confinement has been read.
struct CopilotACPBackend: SessionBackend {
    let id = BackendID.copilot
    let displayName = "GitHub Copilot"
    /// Commands are sandboxed by the system, and the sandbox is read back
    /// from the session's folder at start. Edits are held back by Copilot's
    /// own check only.
    let abilities = BackendAbilities(
        steering: .whileWorking, commandConfinement: .proven, editConfinement: .declared,
        canRemoveBuiltInTools: true, resumes: true, listsModels: true, streamsReplies: true)

    /// The oldest Copilot that takes an instruction in the middle of a
    /// task: 1.0.125 did, 1.0.120 did not.
    static let minimumVersion = "1.0.125"
    /// The model every session runs on unless the King chooses another.
    /// `gpt-6-luna` called the court's `report` tool when told to in live
    /// runs; another (`mai-code-2-flash`) finished without calling it.
    static let defaultModel = "gpt-6-luna"

    var locator: ProgramLocator
    /// Where the app-owned `COPILOT_HOME` of each account is made.
    var homesFolder: URL
    /// Replaces every session's model. For cheap test runs only.
    var modelOverride: String?
    /// How long to wait for Copilot to write the session's confinement.
    var evidenceTimeout: TimeInterval = 90
    /// The program the court's tool server is joined through. Tests point it elsewhere.
    var relayJoiner = CourtRelay.joiner

    init(
        locator: ProgramLocator = ProgramLocator(program: "copilot"), homesFolder: URL, modelOverride: String? = nil
    ) {
        self.locator = locator
        self.homesFolder = homesFolder
        self.modelOverride = modelOverride
    }

    var defaultModel: String? { Self.defaultModel }

    func home(for account: BackendAccount) -> CopilotHome {
        CopilotHome.forAccount(
            account, under: homesFolder, environment: locator.environment, homeDirectory: locator.homeDirectory)
    }

    /// The environment `copilot` runs in: the app-owned home, and none of
    /// the user's Copilot settings by variable: no token that would take the
    /// place of the account's sign-in, no model provider of their own, no
    /// automatic approval, and no switch that would make it run an older
    /// copy than the newest it downloaded.
    func environment(for program: URL, home: CopilotHome) -> [String: String] {
        var environment = locator.environment.filter { !$0.key.hasPrefix("COPILOT_") }
        for name in ["GH_TOKEN", "GITHUB_TOKEN", "GH_HOST"] { environment[name] = nil }
        environment["PATH"] = locator.searchPath(for: program)
        environment["COPILOT_HOME"] = home.folder.path
        return environment
    }

    // MARK: - Readiness, models

    /// What one short-lived `copilot --acp` says of itself and the account.
    struct Probe {
        var version: String
        var steers: Bool
        var signedIn: Bool
        var models: [ModelChoice]
    }

    func checkReadiness(account: BackendAccount) async -> BackendReadiness {
        guard let program = await locator.locate() else {
            if let explicitPath = locator.explicitPath {
                return .badProgramSetting(variable: "MANTRI_COPILOT_PATH", path: explicitPath)
            }
            return .notInstalled
        }
        if let missing = CourtRelay.missingJoiner(at: relayJoiner) {
            return .unusable(reason: missing)
        }
        let home = home(for: account)
        guard home.prepare() else {
            return .unusable(reason: "The app could not make its Copilot folder at \(home.folder.path).")
        }
        guard let probe = await probe(program: program, home: home) else {
            return .unusable(reason: "\(program.path) did not answer when asked who is signed in.")
        }
        if let tooOld = Self.tooOld(version: probe.version, steers: probe.steers) {
            return .unusable(reason: tooOld)
        }
        return probe.signedIn
            ? .ready(version: probe.version, path: program.path) : .notSignedIn(version: probe.version, path: program.path)
    }

    func models(account: BackendAccount) async -> [ModelChoice] {
        guard let program = await locator.locate() else { return [] }
        let home = home(for: account)
        guard home.prepare(), let probe = await probe(program: program, home: home) else { return [] }
        return probe.models
    }

    func signInCommand(folder: String?) -> String {
        (folder.map { "COPILOT_HOME=\(ContextMode.quoted($0)) " } ?? "") + "copilot login"
    }

    /// `COPILOT_HOME` as the app was started with it, or `~/.copilot`.
    func ordinarySignInFolder() -> URL? {
        home(for: .ordinary(id)).signInFolder
    }

    /// Why this Copilot cannot run the court, if it cannot: it is older than
    /// `minimumVersion`, or does not say it takes instructions mid-task.
    static func tooOld(version: String, steers: Bool) -> String? {
        guard isAtLeast(version, minimumVersion), steers else {
            return "GitHub Copilot \(version) is too old for the court: it needs \(minimumVersion) or later, which takes "
                + "new instructions while it works. Run `copilot update`, then Check Again."
        }
        return nil
    }

    /// Whether dotted version `version` is `minimum` or later.
    static func isAtLeast(_ version: String, _ minimum: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            let digits = text.prefix { $0.isNumber || $0 == "." }
            return digits.split(separator: ".").map { Int($0) ?? 0 }
        }
        let (have, need) = (parts(version), parts(minimum))
        guard !have.isEmpty else { return false }
        for index in 0..<max(have.count, need.count) {
            let (a, b) = (index < have.count ? have[index] : 0, index < need.count ? need[index] : 0)
            if a != b { return a > b }
        }
        return true
    }

    /// Asks a short-lived `copilot --acp` its version, and opens a session in
    /// an empty folder: Copilot lists the account's models only when
    /// somebody is signed in. Nothing is sent to a model, so none of the
    /// account's allowance is spent. The session's folder is removed after.
    private func probe(program: URL, home: CopilotHome) async -> Probe? {
        let scratch = home.folder.appendingPathComponent("check")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        guard
            let process = try? LineProcess(
                executable: program, arguments: ["--acp", "--no-custom-instructions", "--disable-builtin-mcps"],
                environment: environment(for: program, home: home), workingDirectory: scratch, input: nil,
                keepInputOpen: true)
        else { return nil }
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            process.stop()
        }
        defer { watchdog.cancel() }
        process.write(CodexRPC.request(id: 1, "initialize", Self.initializeParameters))
        var probe: Probe?
        var sessionID: String?
        for await item in process.output {
            guard case .line(let line) = item, let message = CodexRPC.decode(line) else { continue }
            if message["method"] != nil {
                // A request of Copilot's own: nothing is granted to a check.
                if let id = message["id"] { process.write(CodexRPC.error(id: id, code: -32601, message: "Not granted to a check.")) }
                continue
            }
            switch CodexRPC.id(of: message) {
            case "1":
                guard let result = message["result"] as? [String: Any] else {
                    process.closeInput()
                    process.stop()
                    continue
                }
                let info = result["agentInfo"] as? [String: Any] ?? [:]
                let steering = (result["_meta"] as? [String: Any])?["steering"] as? [String: Any]
                let found = Probe(
                    version: info["version"] as? String ?? "unknown", steers: steering?["supported"] as? Bool == true,
                    signedIn: false, models: [])
                probe = found
                // A Copilot too old for the court is not asked anything more.
                guard Self.tooOld(version: found.version, steers: found.steers) == nil else {
                    process.closeInput()
                    process.stop()
                    continue
                }
                process.write(CodexRPC.request(id: 2, "session/new", ["cwd": scratch.path, "mcpServers": [Any]()]))
            case "2":
                let result = message["result"] as? [String: Any]
                sessionID = result?["sessionId"] as? String
                let models = result?["models"] as? [String: Any]
                probe?.signedIn = models != nil
                probe?.models = Self.modelChoices(models ?? [:])
                process.closeInput()
                process.stop()
            default:
                continue
            }
        }
        if let sessionID { try? FileManager.default.removeItem(at: home.sessionFolder(sessionID)) }
        return probe
    }

    /// The models `session/new` lists, once each, with Copilot's own pick marked.
    static func modelChoices(_ models: [String: Any]) -> [ModelChoice] {
        let current = models["currentModelId"] as? String
        var seen = Set<String>()
        return (models["availableModels"] as? [[String: Any]] ?? []).compactMap { model in
            guard let id = model["modelId"] as? String, seen.insert(id).inserted else { return nil }
            return ModelChoice(id: id, displayName: model["name"] as? String ?? id, isDefault: id == current)
        }
    }

    static var initializeParameters: [String: Any] { [
        "protocolVersion": 1,
        // An automated client: the court, not a person, answers its requests.
        "clientCapabilities": ["_meta": ["github.com/copilot": ["interactive": false]]],
        "clientInfo": ["name": "mantri", "title": "MANTRI AI Army", "version": "1"],
    ] }

    // MARK: - What a persona is given

    /// Copilot's own tools for each of the court's abilities, by every name
    /// Copilot gives them (some depend on the model). The persona's file
    /// asks for the ability; these are the names the safety check accepts.
    static func copilotTools(for ability: CourtDefinition.Ability) -> [String] {
        switch ability {
        case .read: ["view"]
        case .search: ["rg", "glob", "grep"]
        case .edit: ["apply_patch", "edit", "create"]
        case .shell: ["bash", "read_bash", "write_bash", "stop_bash", "list_bash"]
        case .web: ["web_fetch", "web_search"]
        }
    }

    /// Copilot's tools no persona is offered, which Copilot adds even when a
    /// custom agent lists its own.
    static let excludedTools = [
        "skill", "sql", "task", "ask_user", "store_memory", "vote_memory", "update_todo", "fetch_copilot_cli_documentation",
        "run_program", "list_sessions", "create_session", "send_session_message", "close_session",
    ]

    /// The name a court tool has in Copilot: the server's, a dash, the tool's.
    static func courtToolName(_ tool: CourtTool) -> String { "\(CourtTool.server)-\(tool.rawValue)" }

    func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(persona.abilities.flatMap(Self.copilotTools) + persona.courtTools.map(Self.courtToolName))
    }

    func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String> {
        Set(persona.courtTools.map(Self.courtToolName))
    }

    /// The custom agent a persona's sessions run as.
    static func agentName(for persona: CourtDefinition.Persona) -> String { "mantri-court-\(persona.info.id.rawValue)" }

    /// The persona's file: its instructions, and the kinds of tool it may
    /// use. The court's tools are named `court/*`; `court` alone offers none.
    static func agentFile(for persona: CourtDefinition.Persona) -> String {
        let kinds = persona.abilities.map(\.rawValue) + (persona.courtTools.isEmpty ? [] : ["\(CourtTool.server)/*"])
        func quoted(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
            return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
        }
        return """
            ---
            name: \(agentName(for: persona))
            description: \(quoted(persona.summary ?? persona.info.name))
            tools: [\(kinds.map(quoted).joined(separator: ", "))]
            include-custom-instructions: false
            ---
            \(persona.prompt ?? "")

            """
    }

    /// The model a session runs on: the test override, else the King's
    /// choice, else the one the persona's court entry names, else the default.
    func model(for request: SessionRequest) -> String {
        modelOverride ?? request.model ?? request.persona.models[.copilot] ?? Self.defaultModel
    }

    func modelInUse(for request: SessionRequest) -> String? { model(for: request) }

    func arguments(for request: SessionRequest) -> [String] {
        [
            "--acp", "--sandbox", "--agent", Self.agentName(for: request.persona), "--model", model(for: request),
            "--no-custom-instructions", "--disable-builtin-mcps", "--no-ask-user", "--disable-client-telemetry",
            "--excluded-tools",
        ] + Self.excludedTools
    }

    // MARK: - A session

    func run(_ request: SessionRequest) throws -> SessionRun {
        let (events, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        let home = home(for: request.account)
        let locator = self.locator
        let backend = self
        let session = CopilotSession(
            request: request, home: home, model: model(for: request), offered: offeredToolNames(for: request.persona),
            evidenceTimeout: evidenceTimeout, continuation: continuation)
        Task {
            guard let program = await locator.locate() else {
                session.failedToStart("GitHub Copilot was not found on this Mac.")
                return
            }
            guard home.prepare() else {
                session.failedToStart("The app could not make its Copilot folder at \(home.folder.path).")
                return
            }
            let relay: CourtRelay
            do {
                try home.writeAgent(Self.agentFile(for: request.persona), named: Self.agentName(for: request.persona))
                relay = try CourtRelay(folder: home.relayFolder, offering: request.persona.courtTools)
            } catch {
                session.failedToStart("GitHub Copilot could not be set up: \(error)")
                return
            }
            let process: LineProcess
            do {
                process = try LineProcess(
                    executable: program, arguments: backend.arguments(for: request),
                    environment: backend.environment(for: program, home: home), workingDirectory: request.folder,
                    input: nil, keepInputOpen: true)
            } catch {
                relay.close()
                session.failedToStart("GitHub Copilot could not be started: \(error.localizedDescription)")
                return
            }
            continuation.yield(.launched(processID: process.processIdentifier, startTime: process.startTime))
            session.attach(process, relay: relay)
            for await item in process.output {
                switch item {
                case .line(let line):
                    session.receive(line)
                case .exit(let code, let errorOutput):
                    relay.close()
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

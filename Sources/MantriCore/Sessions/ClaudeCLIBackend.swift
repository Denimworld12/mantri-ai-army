import CourtContract
import Foundation

/// Reaches Claude through the `claude` program the user installed and signed
/// in to. The app never sees or stores a token.
///
/// One process is started per order, in headless stream-json mode. The flags
/// were checked against CLI 2.1.346.
struct ClaudeCLIBackend: SessionBackend {
    var locator: ClaudeLocator
    /// Replaces every persona's model. For cheap test runs only.
    var modelOverride: String?

    init(locator: ClaudeLocator = ClaudeLocator(), modelOverride: String? = nil) {
        self.locator = locator
        self.modelOverride = modelOverride
    }

    func checkReadiness() async -> ClaudeReadiness {
        guard let program = await locator.locate() else { return .notInstalled }
        let environment = environment(for: program)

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
        let arguments = try Self.arguments(for: request, modelOverride: modelOverride)
        let input = try Self.input(for: request.orderText)
        let locator = self.locator
        let stopper = Stopper()

        let task = Task {
            guard let program = await locator.locate() else {
                continuation.yield(.ended(exitCode: -1, errorOutput: "Claude Code was not found on this Mac."))
                continuation.finish()
                return
            }
            let leftovers = ClaudeLeftovers(before: request.workspace)
            let process: LineProcess
            do {
                process = try LineProcess(
                    executable: program, arguments: arguments, environment: environment(for: program),
                    workingDirectory: request.workspace, input: input)
            } catch {
                continuation.yield(.ended(exitCode: -1, errorOutput: "Claude Code could not be started: \(error.localizedDescription)"))
                continuation.finish()
                return
            }
            stopper.attach(process)

            var parser = ClaudeStreamParser()
            for await item in process.output {
                switch item {
                case .line(let line):
                    for event in parser.parse(line: line) { continuation.yield(event) }
                case .exit(let code, let errorOutput):
                    // Before `ended`, so the folder is already tidy when the order is settled.
                    leftovers.removeAfterSession()
                    if request.resumeSessionID != nil, errorOutput.contains(Self.lostConversationMarker) {
                        continuation.yield(.conversationLost)
                    }
                    continuation.yield(.ended(exitCode: code, errorOutput: errorOutput))
                }
            }
            continuation.finish()
        }
        _ = task
        return SessionRun(events: events, stop: { stopper.stop() })
    }

    private func environment(for program: URL) -> [String: String] {
        var environment = locator.environment
        environment["PATH"] = locator.searchPath(for: program)
        return environment
    }

    /// Holds a stop request that may arrive before the process exists.
    private final class Stopper: @unchecked Sendable {
        private let lock = NSLock()
        private var process: LineProcess?
        private var stopRequested = false

        func attach(_ process: LineProcess) {
            lock.lock()
            self.process = process
            let stopNow = stopRequested
            lock.unlock()
            if stopNow { process.stop() }
        }

        func stop() {
            lock.lock()
            stopRequested = true
            let process = self.process
            lock.unlock()
            process?.stop()
        }
    }
}

// MARK: - The command line

extension ClaudeCLIBackend {
    /// What the CLI prints when `--resume` names a conversation it no longer has.
    static let lostConversationMarker = "No conversation found"

    /// Names the CLI may report for the delegation tool when the session starts.
    static let delegationToolNames: Set<String> = ["Agent", "Task"]

    /// The full `claude` command line for one order.
    ///
    /// What keeps each persona inside its limits:
    ///
    /// - `--agent <orchestrator>` runs the main session *as* MANTRI, with the
    ///   tool list from its court entry: `Agent(acharya, senapati)`. MANTRI is
    ///   offered nothing but delegation, and only to those two. (`--tools`
    ///   alone cannot do this: it also strips the tools from the delegates.)
    /// - `--tools` is the complete set the session may use at all.
    /// - `--permission-mode acceptEdits` with `--permission-prompts none` lets
    ///   file edits through inside the working folder and refuses anything
    ///   that would need a person to approve it, such as a write outside it.
    /// - The sandbox setting confines commands to the working folder (and the
    ///   system's temporary folder), and `allowUnsandboxedCommands: false`
    ///   removes the way out of it.
    /// - `--setting-sources ''`, `--strict-mcp-config` and
    ///   `--disable-slash-commands` keep the user's own Claude Code settings,
    ///   servers and skills out of the court.
    static func arguments(for request: SessionRequest, modelOverride: String? = nil) throws -> [String] {
        let court = request.court
        var arguments = [
            "-p",
            "--agent", court.orchestrator.info.id.rawValue,
            "--agents", try agentsJSON(for: court, modelOverride: modelOverride),
            "--tools", sessionTools(for: court).joined(separator: ","),
            "--allowedTools", preapprovedTools(for: court).joined(separator: ","),
            "--output-format", "stream-json",
            "--input-format", "stream-json",
            "--verbose",
            "--forward-subagent-text",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--permission-mode", "acceptEdits",
            "--permission-prompts", "none",
            "--settings", sandboxSettings,
        ]
        if let sessionID = request.resumeSessionID {
            arguments += ["--resume", sessionID]
        }
        return arguments
    }

    static let sandboxSettings =
        #"{"sandbox":{"enabled":true,"autoAllowBashIfSandboxed":true,"allowUnsandboxedCommands":false}}"#

    /// The `--agents` definition: every model-backed persona, orchestrator included.
    static func agentsJSON(for court: CourtDefinition, modelOverride: String? = nil) throws -> String {
        var agents: [String: [String: Any]] = [:]
        for persona in court.personas where persona.info.kind != .service {
            agents[persona.info.id.rawValue] = [
                "description": persona.summary ?? "\(persona.info.name), \(persona.info.title)",
                "prompt": persona.prompt ?? "",
                "tools": persona.tools,
                "model": modelOverride ?? persona.model ?? "",
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: agents, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// Every built-in tool any persona needs, by bare name.
    static func sessionTools(for court: CourtDefinition) -> [String] {
        var tools: [String] = []
        for persona in court.personas {
            for tool in persona.tools {
                let name = String(tool.prefix { $0 != "(" })
                if !tools.contains(name) { tools.append(name) }
            }
        }
        return tools
    }

    /// Tools that would otherwise wait for a person's approval, which a
    /// headless session can never get.
    ///
    /// The read-only tools are safe to approve outright. `Bash` is approved
    /// because the sandbox, not the approval prompt, is what confines it:
    /// every command runs sandboxed with no way out, so a write outside the
    /// working folder still fails. Without this, the CLI holds back ordinary
    /// commands such as `python3 -m unittest; echo "exit=$?"` for approval and
    /// SENAPATI cannot check its own work.
    static func preapprovedTools(for court: CourtDefinition) -> [String] {
        let approved: Set<String> = ["Read", "Glob", "Grep", "WebSearch", "WebFetch", "Bash"]
        return sessionTools(for: court).filter(approved.contains)
    }

    /// The order as one stream-json user message.
    static func input(for orderText: String) throws -> Data {
        let message: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": orderText]]],
        ]
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        return data
    }
}

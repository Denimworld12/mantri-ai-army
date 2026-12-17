import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Builds stand-ins for an installed Context Mode and for `node`.
private enum ContextModeFixture {
    @discardableResult
    static func install(at folder: URL, version: String = "2.2.18", name: String = "context-mode") throws -> URL {
        let manifest = folder.appendingPathComponent(".claude-plugin")
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
        try #"{"name":"\#(name)","version":"\#(version)"}"#
            .write(to: manifest.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        for file in ["hook.mjs", "server.mjs", "cli.mjs"] {
            try "".write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// The `context-mode` command in `bin`, linked into `package` as npm links it.
    static func link(in bin: URL, to package: URL) throws {
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: bin.appendingPathComponent("context-mode"), withDestinationURL: package.appendingPathComponent("cli.mjs"))
    }

    /// A folder holding a `node` that says it is `version`.
    static func node(_ version: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let node = folder.appendingPathComponent("node")
        try "#!/bin/sh\necho \(version)\n".write(to: node, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        return node
    }

    static let wired = ContextMode(
        folder: URL(fileURLWithPath: "/opt/context mode"), node: URL(fileURLWithPath: "/opt/it's/node"), version: "2.2.18")
}

@Suite(.removesItsFolders) struct ContextModeLocatorTests {
    /// Where it was found, what runs it, and its version.
    private static func summary(_ found: ContextMode) -> [String] {
        [found.folder.path, found.node.path, found.version]
    }

    @Test func theSettingIsOffOrLeftToTheApp() {
        #expect(ContextModeLocator.Choice(setting: nil) == .automatic)
        #expect(ContextModeLocator.Choice(setting: "  ") == .automatic)
        #expect(ContextModeLocator.Choice(setting: "off") == .off)
        #expect(ContextModeLocator.Choice(setting: "OFF") == .off)
        #expect(ContextModeLocator.Choice(setting: "/opt/context-mode") == .automatic)
    }

    @Test func versionsAreReadAndCompared() {
        #expect(ContextMode.numbers(of: "v24.15.0\n") == [24, 15, 0])
        #expect(ContextMode.numbers(of: "2.2.18-next.3") == [2, 2, 18])
        #expect(ContextMode.numbers(of: "latest") == nil)
        #expect(ContextMode.version([24, 15, 0], isAtLeast: [24, 15, 0]))
        #expect(ContextMode.version([26, 1], isAtLeast: [24, 15, 0]))
        #expect(!ContextMode.version([24, 14, 9], isAtLeast: [24, 15, 0]))
        #expect(!ContextMode.version([24], isAtLeast: [24, 15, 0]))
    }

    @Test func itFindsTheNewestCopyInstalledAsAClaudeCodePlugin() async throws {
        let home = try TestSupport.temporaryFolder()
        let cache = home.appendingPathComponent(".claude/plugins/cache/context-mode/context-mode")
        try ContextModeFixture.install(at: cache.appendingPathComponent("2.2.9"), version: "2.2.9")
        let newest = try ContextModeFixture.install(at: cache.appendingPathComponent("2.10.0"), version: "2.10.0")
        let node = try ContextModeFixture.node("v24.15.0", in: home.appendingPathComponent("bin"))

        let found = await ContextModeLocator(homeDirectory: home).locate(searchPath: "/nowhere:\(node.deletingLastPathComponent().path)")
        #expect(found.map(Self.summary) == [newest.path, node.path, "2.10.0"])
    }

    @Test func itFindsACopyInstalledWithNpmThroughItsCommand() async throws {
        let home = try TestSupport.temporaryFolder()
        let package = try ContextModeFixture.install(at: home.appendingPathComponent("packages/context-mode"))
        let bin = home.appendingPathComponent("bin")
        let node = try ContextModeFixture.node("v26.8.1", in: bin)
        try ContextModeFixture.link(in: bin, to: package)

        let found = await ContextModeLocator(homeDirectory: home).locate(searchPath: bin.path)
        // Following the link gives the package's folder, by whichever of its names the system prefers.
        #expect(found?.folder.resolvingSymlinksInPath().path == package.resolvingSymlinksInPath().path)
        #expect(found?.node.path == node.path)
        #expect(found?.version == "2.2.18")
    }

    @Test func aCopyTheWiringDoesNotFitIsNotUsed() throws {
        let home = try TestSupport.temporaryFolder()
        for (index, (version, name)) in [("1.9.0", "context-mode"), ("2.1.9", "context-mode"), ("3.0.0", "context-mode"), ("2.2.18", "other")]
            .enumerated()
        {
            let bin = home.appendingPathComponent("bin-\(index)")
            let folder = try ContextModeFixture.install(
                at: home.appendingPathComponent("copy-\(index)"), version: version, name: name)
            try ContextModeFixture.link(in: bin, to: folder)
            #expect(ContextModeLocator.version(in: folder) == nil)
            #expect(ContextModeLocator(homeDirectory: home).install(pathFolders: [bin.path]) == nil)
        }
        // A folder that only looks like one: the programs are missing.
        let empty = home.appendingPathComponent("empty")
        try ContextModeFixture.install(at: empty)
        try FileManager.default.removeItem(at: empty.appendingPathComponent("server.mjs"))
        #expect(ContextModeLocator.version(in: empty) == nil)
    }

    @Test func offFindsNothingEvenWhenACopyIsInstalled() async throws {
        let home = try TestSupport.temporaryFolder()
        let cache = home.appendingPathComponent(".claude/plugins/cache/context-mode/context-mode/2.2.18")
        try ContextModeFixture.install(at: cache)
        let node = try ContextModeFixture.node("v24.15.0", in: home.appendingPathComponent("bin"))
        let path = node.deletingLastPathComponent().path

        #expect(await ContextModeLocator(homeDirectory: home).locate(searchPath: path) != nil)
        #expect(await ContextModeLocator(choice: .off, homeDirectory: home).locate(searchPath: path) == nil)
    }

    @Test func aNodeThatIsTooOldIsPassedOverAndWithoutOneNothingIsUsed() async throws {
        let home = try TestSupport.temporaryFolder()
        try ContextModeFixture.install(at: home.appendingPathComponent(".claude/plugins/cache/context-mode/context-mode/2.2.18"))
        let old = try ContextModeFixture.node("v22.11.0", in: home.appendingPathComponent("old"))
        let new = try ContextModeFixture.node("v24.15.0", in: home.appendingPathComponent("new"))
        let locator = ContextModeLocator(homeDirectory: home)

        #expect(await locator.locate(searchPath: old.deletingLastPathComponent().path) == nil)
        let both = "\(old.deletingLastPathComponent().path):\(new.deletingLastPathComponent().path)"
        #expect(await locator.locate(searchPath: both)?.node.path == new.path)
    }
}

@Suite(.removesItsFolders) struct ContextModeCommandLineTests {
    private func request(_ persona: PersonaID) throws -> SessionRequest {
        SessionRequest(
            persona: try #require(TestSupport.court().persona(persona)), message: "Build it",
            folder: URL(fileURLWithPath: "/work"))
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    private func object(_ flag: String, in arguments: [String]) throws -> [String: Any] {
        let json = try #require(value(after: flag, in: arguments))
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test func aCourtMemberIsGivenTheSearchToolAndNoOtherToolOfContextModes() throws {
        for (persona, own) in [(PersonaID.acharya, "Read,Glob,Grep,WebSearch,WebFetch"), (.senapati, "Read,Glob,Grep,Edit,Write,Bash")] {
            let plain = try ClaudeCLIBackend.arguments(for: request(persona))
            let arguments = try ClaudeCLIBackend.arguments(for: request(persona), contextMode: ContextModeFixture.wired)

            // The runtime's own tools are exactly what they were.
            #expect(value(after: "--tools", in: arguments) == own)
            #expect(value(after: "--allowedTools", in: arguments) == value(after: "--allowedTools", in: plain)! + "," + ContextMode.searchTool)
            let agent = try #require(try object("--agents", in: arguments)[persona.rawValue] as? [String: Any])
            let plainAgent = try #require(try object("--agents", in: plain)[persona.rawValue] as? [String: Any])
            #expect(agent["tools"] as? [String] == (plainAgent["tools"] as? [String] ?? []) + [ContextMode.searchTool])
            #expect(agent["prompt"] as? String == plainAgent["prompt"] as? String)

            let servers = try #require(try object("--mcp-config", in: arguments)["mcpServers"] as? [String: [String: Any]])
            #expect(Set(servers.keys) == ["court", ContextMode.server])
            #expect(servers["court"]?["type"] as? String == "sdk")
            #expect(servers[ContextMode.server]?["command"] as? String == "/opt/it's/node")
            #expect(servers[ContextMode.server]?["args"] as? [String] == ["/opt/context mode/server.mjs", "--agent", "claude-code"])
            #expect(value(after: "--append-system-prompt", in: arguments) == ContextMode.note)
            #expect(arguments.contains("--strict-mcp-config"))
            #expect(value(after: "--setting-sources", in: arguments) == "")
        }
    }

    @Test func everySessionAsksClaudeCodeToRefuseToStartWithoutItsSandbox() throws {
        for persona in [PersonaID.mantri, .acharya, .senapati] {
            for contextMode in [nil, ContextModeFixture.wired] {
                let arguments = try ClaudeCLIBackend.arguments(for: request(persona), contextMode: contextMode)
                let sandbox = try #require(try object("--settings", in: arguments)["sandbox"] as? [String: Bool])
                #expect(sandbox["enabled"] == true)
                #expect(sandbox["failIfUnavailable"] == true)
                #expect(sandbox["allowUnsandboxedCommands"] == false)
            }
        }
    }

    @Test func theSandboxIsUntouchedAndNoHookCanRefuseOrRedirectAToolCall() throws {
        let arguments = try ClaudeCLIBackend.arguments(for: request(.senapati), contextMode: ContextModeFixture.wired)
        let settings = try object("--settings", in: arguments)
        #expect(
            settings["sandbox"] as? [String: Bool]
                == ["enabled": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false, "failIfUnavailable": true])
        #expect(Set(settings.keys) == ["sandbox", "hooks"])

        let hooks = try #require(settings["hooks"] as? [String: [[String: Any]]])
        // Only after a tool has run, and when a message is taken in. Never before a tool runs.
        #expect(Set(hooks.keys) == ["PostToolUse", "UserPromptSubmit"])
        #expect(hooks["PostToolUse"]?.first?["matcher"] as? String == "^(Bash|Grep|WebFetch)$")
        #expect(hooks["UserPromptSubmit"]?.first?["matcher"] == nil)
        for entries in hooks.values {
            #expect(entries.count == 1)
            let run = try #require(entries.first?["hooks"] as? [[String: Any]])
            #expect(run.count == 1)
            #expect(run.first?["type"] as? String == "command")
            // Paths with spaces and quotes stay one word each.
            #expect(run.first?["command"] as? String == #"'/opt/it'\''s/node' '/opt/context mode/hook.mjs' --agent claude-code"#)
        }
    }

    @Test func mantriAndASessionWithoutContextModeAreExactlyAsBefore() throws {
        let mantri = try request(.mantri)
        #expect(
            try ClaudeCLIBackend.arguments(for: mantri, contextMode: ContextModeFixture.wired)
                == ClaudeCLIBackend.arguments(for: mantri))

        let plain = try ClaudeCLIBackend.arguments(for: request(.senapati))
        #expect(value(after: "--settings", in: plain) == ClaudeCLIBackend.sandboxSettings)
        #expect(value(after: "--mcp-config", in: plain) == CourtToolBridge.configuration)
        #expect(!plain.contains("--append-system-prompt"))
        #expect(!plain.joined().contains("ctx_"))
    }

    @Test func onlyTheSearchToolCountsAsOneAPersonaMayBeOffered() throws {
        let court = try TestSupport.court()
        for member in court.agents {
            #expect(ClaudeCLIBackend.offeredToolNames(for: member).contains(ContextMode.searchTool))
            for other in ["ctx_execute", "ctx_batch", "ctx_index", "ctx_resume", "ctx_purge", "ctx_upgrade"] {
                #expect(!ClaudeCLIBackend.offeredToolNames(for: member).contains("mcp__\(ContextMode.server)__\(other)"))
            }
        }
        #expect(!ClaudeCLIBackend.offeredToolNames(for: court.orchestrator).contains(ContextMode.searchTool))
        #expect(!ContextMode.applies(to: court.orchestrator))
    }

    @Test func aSearchIsDescribedByWhatIsSearchedFor() {
        let input: [String: Any] = ["queries": ["FAILED", "", "ticket"], "source": "s3"]
        #expect(ClaudeStreamParser.describe(tool: ContextMode.searchTool, input: input) == "FAILED, ticket")
        #expect(ClaudeStreamParser.describe(tool: ContextMode.searchTool, input: [:]) == "")
    }
}

@Suite(.removesItsFolders) struct ContextModeCourtTests {
    let fixture: CourtFixture
    var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    @Test func aMemberSearchingStoredOutputIsShownAndCarriesOn() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read the log"), saying: "My King, at work."))
        backend.script(
            .acharya,
            [
                .started(sessionID: "a-1", tools: CourtFixture.memberTools[.acharya]! + [ContextMode.searchTool], sandboxed: true),
                .toolUsed(.orchestrator, tool: ContextMode.searchTool, detail: "FAILED"),
            ] + fixture.reports("One check failed."))
        backend.script(.mantri, fixture.turn(saying: "My King, one check failed."))
        await core.send(.issueOrder(text: "Read the log"))

        _ = try await log.order(.reported)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.status == .completed)
        #expect(await log.activity.contains { $0.persona == .acharya && $0.kind == .tool && $0.text == "ctx_search: FAILED" })
        #expect(backend.sessions(of: .acharya).first?.stopCount == 0)
        await core.shutdown()
    }

    @Test func anyOtherToolOfContextModesStopsTheSession() async throws {
        let (core, log) = try await fixture.readyCore()
        let execute = "mcp__\(ContextMode.server)__ctx_execute"
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build it") + fixture.delegates("c2", to: "acharya", "Review it"),
                saying: "My King, at work."))
        // Offered the tool that runs code outside the sandbox; and using it without being offered it.
        backend.script(
            .senapati,
            [.started(sessionID: "s-1", tools: CourtFixture.memberTools[.senapati]! + [ContextMode.searchTool, execute], sandboxed: true)])
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolUsed(.orchestrator, tool: execute, detail: "")])
        backend.script(.mantri, fixture.turn(saying: "My King, the court was stopped for safety."))
        backend.script(.mantri, fixture.turn(saying: "My King, the court was stopped for safety."))
        await core.send(.issueOrder(text: "Build and review"))

        _ = try await log.order(.reported)
        let tasks = try #require(try await log.snapshot(from: core).orders.first?.delegations)
        #expect(tasks.map(\.status) == [.failed, .failed])
        #expect(tasks[0].result == "Stopped for safety: SENAPATI was offered tools it should not have (\(execute)).")
        #expect(tasks[1].result == "Stopped for safety: ACHARYA tried to use \(execute), which it was not given.")
        await core.shutdown()
    }

    @Test func mantriOfferedTheSearchToolIsStopped() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [.started(sessionID: "m", tools: CourtFixture.mantriTools + [ContextMode.searchTool], sandboxed: true)])
        await core.send(.issueOrder(text: "Go"))
        let failed = try await log.order(.failed)
        #expect(failed.failure == "Stopped for safety: MANTRI was offered tools it should not have (\(ContextMode.searchTool)).")
        await core.shutdown()
    }
}

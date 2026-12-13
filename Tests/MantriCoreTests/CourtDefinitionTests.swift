import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite struct CourtDefinitionTests {
    @Test func theBundledCourtHasAllFivePersonas() throws {
        let court = try TestSupport.court()
        #expect(court.infos.map(\.id) == [.mantri, .acharya, .senapati, .sarathi, .doot])
        #expect(court.infos.map(\.name) == ["MANTRI", "ACHARYA", "SENAPATI", "SARATHI", "DOOT"])
        #expect(court.orchestrator.info.id == .mantri)
        #expect(court.agents.map(\.info.id) == [.acharya, .senapati])
        #expect(court.persona(.sarathi)?.info.kind == .service)
        #expect(court.persona(.doot)?.info.kind == .service)
    }

    @Test func mantriCanOnlyDelegateAndOnlyToTheCourt() throws {
        let court = try TestSupport.court()
        #expect(court.orchestrator.tools == ["Agent(acharya, senapati)"])
    }

    @Test func acharyaCannotChangeAnything() throws {
        let tools = try #require(TestSupport.court().persona(.acharya)).tools
        for forbidden in ["Write", "Edit", "Bash", "NotebookEdit", "Agent"] {
            #expect(!tools.contains(forbidden))
        }
        #expect(tools.contains("Read"))
    }

    @Test func delegationsResolveToCourtMembersOnly() throws {
        let court = try TestSupport.court()
        #expect(court.agent(named: "acharya") == .acharya)
        #expect(court.agent(named: "Senapati") == .senapati)
        #expect(court.agent(named: "general-purpose") == nil)
        #expect(court.agent(named: "mantri") == nil)
    }

    @Test func aCourtMissingAPersonaIsRejected() throws {
        let folder = try TestSupport.temporaryFolder()
        try #"{"version":1,"personas":[{"id":"sarathi","name":"SARATHI","title":"Charioteer","kind":"service"}]}"#
            .write(to: folder.appendingPathComponent("court.json"), atomically: true, encoding: .utf8)
        #expect(throws: CourtDefinitionError.self) { try CourtDefinition.load(from: folder) }
    }

    @Test func aMissingPromptFileIsRejected() throws {
        let folder = try TestSupport.temporaryFolder()
        let source = CourtDefinition.bundledDirectory().appendingPathComponent("court.json")
        try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent("court.json"))
        #expect(throws: CourtDefinitionError.self) { try CourtDefinition.load(from: folder) }
    }
}

@Suite struct ClaudeCommandLineTests {
    private func request(resume: String? = nil) throws -> SessionRequest {
        SessionRequest(
            orderText: "Build it", workspace: URL(fileURLWithPath: "/work"), resumeSessionID: resume,
            court: try TestSupport.court())
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    @Test func theSessionRunsAsMantriWithTheCourtAsItsAgents() throws {
        let arguments = try ClaudeCLIBackend.arguments(for: request())
        #expect(arguments.first == "-p")
        #expect(value(after: "--agent", in: arguments) == "mantri")
        #expect(value(after: "--output-format", in: arguments) == "stream-json")
        #expect(value(after: "--input-format", in: arguments) == "stream-json")
        #expect(arguments.contains("--verbose"))
        #expect(arguments.contains("--forward-subagent-text"))

        let json = try #require(value(after: "--agents", in: arguments))
        let agents = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        #expect(Set(agents.keys) == ["mantri", "acharya", "senapati"])
        #expect(agents["mantri"]?["tools"] as? [String] == ["Agent(acharya, senapati)"])
        #expect(agents["mantri"]?["model"] as? String == "claude-opus-5-5")
        #expect(agents["senapati"]?["model"] as? String == "claude-sonnet-5-5")
        #expect((agents["mantri"]?["prompt"] as? String)?.contains("My King") == true)
    }

    @Test func theToolListIsExplicitAndTheUsersOwnSetupIsKeptOut() throws {
        let arguments = try ClaudeCLIBackend.arguments(for: request())
        #expect(value(after: "--tools", in: arguments) == "Agent,Read,Glob,Grep,WebSearch,WebFetch,Edit,Write,Bash")
        #expect(value(after: "--allowedTools", in: arguments) == "Read,Glob,Grep,WebSearch,WebFetch,Bash")
        #expect(value(after: "--setting-sources", in: arguments) == "")
        #expect(arguments.contains("--strict-mcp-config"))
        #expect(arguments.contains("--disable-slash-commands"))
    }

    @Test func nothingMayWaitForApprovalOrLeaveTheSandbox() throws {
        let arguments = try ClaudeCLIBackend.arguments(for: request())
        #expect(value(after: "--permission-mode", in: arguments) == "acceptEdits")
        #expect(value(after: "--permission-prompts", in: arguments) == "none")
        #expect(!arguments.contains("--dangerously-skip-permissions"))

        let settings = try #require(value(after: "--settings", in: arguments))
        let object = try #require(JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: [String: Bool]])
        #expect(object["sandbox"] == ["enabled": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false])
    }

    @Test func aSavedConversationIsResumed() throws {
        #expect(!(try ClaudeCLIBackend.arguments(for: request())).contains("--resume"))
        let arguments = try ClaudeCLIBackend.arguments(for: request(resume: "abc-123"))
        #expect(value(after: "--resume", in: arguments) == "abc-123")
    }

    @Test func aModelOverrideAppliesToEveryPersona() throws {
        let json = try ClaudeCLIBackend.agentsJSON(for: TestSupport.court(), modelOverride: "haiku")
        let agents = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        #expect(agents.values.allSatisfy { $0["model"] as? String == "haiku" })
    }

    @Test func theOrderIsSentAsOneStreamJSONLine() throws {
        let data = try ClaudeCLIBackend.input(for: "Line one\nLine \"two\"")
        #expect(data.last == 0x0A)
        #expect(data.dropLast().firstIndex(of: 0x0A) == nil)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let message = try #require(object["message"] as? [String: Any])
        let content = try #require(message["content"] as? [[String: String]])
        #expect(content.first?["text"] == "Line one\nLine \"two\"")
    }
}

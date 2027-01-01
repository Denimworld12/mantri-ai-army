import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite(.removesItsFolders) struct CourtDefinitionTests {
    @Test func theBundledCourtHasAllFivePersonas() throws {
        let court = try TestSupport.court()
        #expect(court.infos.map(\.id) == [.mantri, .acharya, .senapati, .sarathi, .doot])
        #expect(court.infos.map(\.name) == ["MANTRI", "ACHARYA", "SENAPATI", "SARATHI", "DOOT"])
        #expect(court.orchestrator.info.id == .mantri)
        #expect(court.agents.map(\.info.id) == [.acharya, .senapati])
        #expect(court.persona(.sarathi)?.info.kind == .service)
        #expect(court.persona(.doot)?.info.kind == .service)
    }

    @Test func mantriHasOnlyTheCourtsToolsAndNoneOfTheRuntimesOwn() throws {
        let mantri = try TestSupport.court().orchestrator
        #expect(ClaudeCLIBackend.tools(for: mantri).isEmpty)
        #expect(mantri.courtTools == [.delegate, .courtStatus, .steer])
        #expect(ClaudeCLIBackend.offeredToolNames(for: mantri) == ["mcp__court__delegate", "mcp__court__court_status", "mcp__court__steer"])
        #expect(!mantri.worksInOwnCopy)
    }

    /// The captain asked "is that done" and the court stopped to wait for "go", though the King had already
    /// asked for the work and the plan said ACHARYA would review it. The court's instructions now carry an
    /// order through, and ask to confirm only on concrete evidence the target may be wrong, said in one line.
    @Test func theCourtCarriesAnOrderOnWithoutWaitingForGo() throws {
        let court = try TestSupport.court()
        let mantri = try #require(court.orchestrator.prompt)
        #expect(mantri.contains("without waiting for the King to say go"))
        #expect(mantri.contains("answer in your own words and carry on in the same turn with what was already asked for"))
        #expect(mantri.contains("only when there is concrete evidence the target may be wrong"))
        #expect(mantri.contains("say that evidence in one line"))
        // Carrying on never outruns an ask-first: that step still waits for the King.
        #expect(mantri.contains("Carrying on never skips a go-ahead"))
        #expect(mantri.contains("unless the King lets safe steps run by themselves in that folder (Auto for safe steps)"))
        for member in [PersonaID.senapati, .acharya] {
            let prompt = try #require(court.persona(member)?.prompt)
            #expect(prompt.contains("go-ahead on work the brief already asks for"), "\(member)")
            #expect(prompt.contains("concrete evidence the target may be wrong"), "\(member)")
        }
        #expect(CourtTool.ask.summary.contains("Never ask only for a go-ahead on work you were already given"))
        #expect(CourtTool.propose.summary.contains("not for a go-ahead on work the brief already asks for"))
        // Gated steps stay gated: the members are still told what cannot be asked for at all.
        #expect(CourtTool.github.summary.contains("Nothing else can be asked for: no push, merge or delete."))
    }

    @Test func courtMembersHandBackWithReportAndCannotGiveOutWork() throws {
        let court = try TestSupport.court()
        for member in court.agents {
            // `github` only asks the King: the app runs the action on the King's click.
            #expect(member.courtTools == [.report, .ask, .propose, .github])
            // No session may start a helper of the runtime's own.
            #expect(!ClaudeCLIBackend.tools(for: member).contains { $0.hasPrefix("Agent") || $0.hasPrefix("Task") })
        }
        #expect(court.persona(.sarathi)?.courtTools.isEmpty == true)
    }

    /// The owner's report: a go-ahead asked in a report's words has no button to press, so the court is told to ask
    /// for one with `ask` and its options, which become buttons the King picks from and sends.
    @Test func theCourtIsToldToAskForAGoAheadWithOptionsNotInAReport() throws {
        let court = try TestSupport.court()
        for member in court.agents {
            let prompt = try #require(member.prompt)
            #expect(prompt.contains("When you need the King's go-ahead or a choice, ask with the `ask` tool and its options"), "\(member.info.name)")
            // A step MANTRI hands down to be asked about first must wait for the King's go-ahead.
            #expect(prompt.contains("When MANTRI's brief says to ask the King first, call `ask` before you change anything, and if the answer is not a go-ahead, do not do that step: report what you found."), "\(member.info.name)")
        }
        let mantri = try #require(court.orchestrator.prompt)
        #expect(mantri.contains("tell them in the brief to ask the King first with their `ask` tool, with options"))
        #expect(CourtTool.ask.summary.hasPrefix("When you need the King's go-ahead or a choice, ask it here, with options"))
        #expect(CourtTool.report.summary.contains("When you need the King's go-ahead or a choice, ask with the `ask` tool, with options"))
    }

    /// Issue #70: SwiftPM cannot build or test inside SENAPATI's sandbox, on any tool. SENAPATI is told so beside
    /// the sandbox's other limits, and to say in its report that Swift work was not built or tested.
    @Test func senapatiIsToldSwiftWorkCannotBeBuiltOrTestedAndToSaySo() throws {
        let prompt = try #require(try TestSupport.court().persona(.senapati)?.prompt)
        let lines = prompt.split(separator: "\n").map(String.init)
        let sandbox = try #require(lines.firstIndex { $0.hasPrefix("- Commands run in a sandbox with no network") })
        let swift = lines[sandbox]
        #expect(swift.contains("`swift build` and `swift test` fail too, even with `--disable-sandbox`"))
        #expect(swift.contains("SwiftPM must write in folders outside your copy that this sandbox does not open."))
        #expect(swift.contains("Check Swift work as far as you can without building it, and say in your report that it was not built or tested."))
        // Placed with the sandbox's limits, ahead of the checking and hand-back instructions.
        let checking = try #require(lines.firstIndex { $0.hasPrefix("- Check your work before you hand it back") })
        #expect(sandbox < checking)
    }

    @Test func onlyThePersonaThatChangesFilesWorksInItsOwnCopy() throws {
        let court = try TestSupport.court()
        #expect(court.persona(.senapati)?.worksInOwnCopy == true)
        #expect(court.persona(.acharya)?.worksInOwnCopy == false)
        #expect(court.persona(.senapati).map(ClaudeCLIBackend.offeredToolNames)?.contains(Host.claudeShellTool) == true)
    }

    @Test func acharyaCannotChangeAnything() throws {
        let tools = ClaudeCLIBackend.tools(for: try #require(TestSupport.court().persona(.acharya)))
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

    /// The bundled court with one edit made to `court.json`.
    private func court(replacing old: String, with new: String) throws -> CourtDefinition {
        let folder = try TestSupport.temporaryFolder()
        let bundled = CourtDefinition.bundledDirectory()
        for name in try FileManager.default.contentsOfDirectory(atPath: bundled.path) {
            try FileManager.default.copyItem(
                at: bundled.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        let url = folder.appendingPathComponent("court.json")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(old))
        try text.replacingOccurrences(of: old, with: new).write(to: url, atomically: true, encoding: .utf8)
        return try CourtDefinition.load(from: folder)
    }

    @Test func aCourtWhereWorkCannotBeGivenOutOrHandedBackIsRejected() throws {
        #expect(throws: CourtDefinitionError.self) {
            try court(replacing: #""courtTools": ["delegate", "court_status", "steer"]"#, with: #""courtTools": ["court_status"]"#)
        }
        // SENAPATI with no way to hand work back.
        #expect(throws: CourtDefinitionError.self) {
            try court(
                replacing: "\"courtTools\": [\"report\", \"ask\", \"propose\", \"github\"],\n      \"worksInOwnCopy\": true", with: "\"worksInOwnCopy\": true")
        }
        #expect(throws: CourtDefinitionError.self) {
            try court(replacing: #""courtTools": ["report", "ask", "propose", "github"]"#, with: #""courtTools": ["no_such_tool"]"#)
        }
    }
}

@Suite(.removesItsFolders) struct CourtToolBridgeTests {
    private func object(_ line: Data) throws -> [String: Any] {
        #expect(line.last == 0x0A)
        #expect(line.dropLast().firstIndex(of: 0x0A) == nil)
        return try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
    }

    /// The reply's tool message: `response.response.mcp_response`.
    private func reply(to event: [String: Any], offering tools: [CourtTool] = [.delegate, .courtStatus, .steer]) throws -> [String: Any] {
        guard case .reply(let line) = CourtToolBridge.read(event, offering: tools) else {
            Issue.record("expected a reply")
            return [:]
        }
        let response = try #require(try object(line)["response"] as? [String: Any])
        #expect(response["request_id"] as? String == event["request_id"] as? String)
        guard response["subtype"] as? String == "success" else { return response }
        return try #require((response["response"] as? [String: Any])?["mcp_response"] as? [String: Any])
    }

    private func request(_ id: String, _ message: [String: Any]) -> [String: Any] {
        [
            "type": "control_request", "request_id": id,
            "request": ["subtype": "mcp_message", "server_name": "court", "message": message],
        ]
    }

    @Test func theSessionIsToldTheAppAnswersForTheCourtsTools() throws {
        let opening = try object(CourtToolBridge.openingLine())
        #expect(opening["type"] as? String == "control_request")
        let request = try #require(opening["request"] as? [String: Any])
        #expect(request["subtype"] as? String == "initialize")
        #expect(request["sdkMcpServers"] as? [String] == ["court"])

        let configuration = try #require(
            JSONSerialization.jsonObject(with: Data(CourtToolBridge.configuration.utf8)) as? [String: [String: [String: String]]])
        #expect(configuration["mcpServers"]?["court"] == ["type": "sdk", "name": "court"])
    }

    @Test func aMessageIsOneLineWithItsTextIntact() throws {
        let message = try #require(try object(CourtToolBridge.messageLine("Line one\nLine \"two\""))["message"] as? [String: Any])
        let content = try #require(message["content"] as? [[String: String]])
        #expect(content.first?["text"] == "Line one\nLine \"two\"")
    }

    @Test func setUpIsAnsweredWithoutTroublingTheCore() throws {
        let hello = try reply(
            to: request("r1", ["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]]))
        #expect(hello["id"] as? Int == 0)
        #expect((hello["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")

        let ready = try reply(to: request("r2", ["jsonrpc": "2.0", "method": "notifications/initialized"]))
        #expect(ready["result"] != nil)
    }

    @Test func onlyThePersonasOwnToolsAreListed() throws {
        let listing = try reply(to: request("r1", ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]), offering: [.report])
        let tools = try #require((listing["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.map { $0["name"] as? String } == ["report"])
        let schema = try #require(tools.first?["inputSchema"] as? [String: Any])
        #expect(schema["required"] as? [String] == ["result"])
        #expect((schema["properties"] as? [String: Any])?.keys.sorted() == ["result"])
    }

    @Test func aToolCallGoesToTheCoreAndItsAnswerGoesBackUnderTheSameIds() throws {
        let call = request(
            "r7",
            [
                "jsonrpc": "2.0", "id": 4, "method": "tools/call",
                "params": ["name": "delegate", "arguments": ["to": "acharya", "summary": "Plan", "brief": "Plan it", "count": 3]],
            ])
        guard case .call(let read) = CourtToolBridge.read(call, offering: [.delegate]) else {
            Issue.record("expected a call")
            return
        }
        #expect(read.requestID == "r7")
        #expect(read.tool == .delegate)
        // Every argument reaches the core as text.
        #expect(read.arguments == ["to": "acharya", "summary": "Plan", "brief": "Plan it", "count": "3"])

        let line = CourtToolBridge.answer(requestID: read.requestID, messageID: read.messageID, text: "Task t1 is with ACHARYA.", isError: false)
        let response = try #require(try object(line)["response"] as? [String: Any])
        #expect(response["request_id"] as? String == "r7")
        let message = try #require((response["response"] as? [String: Any])?["mcp_response"] as? [String: Any])
        #expect(message["id"] as? Int == 4)
        let result = try #require(message["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        #expect((result["content"] as? [[String: String]])?.first?["text"] == "Task t1 is with ACHARYA.")
    }

    @Test func aToolThePersonaWasNotGivenIsRefusedWithoutReachingTheCore() throws {
        let call = request(
            "r1", ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "delegate", "arguments": [:] as [String: Any]]])
        let refused = try reply(to: call, offering: [.report])
        #expect((refused["result"] as? [String: Any])?["isError"] as? Bool == true)

        let unknown = request("r2", ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "rm_rf"]])
        #expect(((try reply(to: unknown))["result"] as? [String: Any])?["isError"] as? Bool == true)
    }

    @Test func requestsThatAreNotTheCourtsAreTurnedDown() throws {
        let permission: [String: Any] = ["type": "control_request", "request_id": "p1", "request": ["subtype": "can_use_tool"]]
        #expect(try reply(to: permission)["subtype"] as? String == "error")
        let otherServer: [String: Any] = [
            "type": "control_request", "request_id": "p2",
            "request": ["subtype": "mcp_message", "server_name": "elsewhere", "message": ["method": "tools/list"]],
        ]
        #expect(try reply(to: otherServer)["subtype"] as? String == "error")
        #expect(CourtToolBridge.read(["type": "assistant"], offering: []) == nil)
    }
}

@Suite(.removesItsFolders) struct ClaudeCommandLineTests {
    private func request(_ persona: PersonaID = .mantri, resume: String? = nil) throws -> SessionRequest {
        SessionRequest(
            persona: try #require(TestSupport.court().persona(persona)), message: "Build it",
            folder: URL(fileURLWithPath: "/work"), resumeSessionID: resume)
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    private func agents(in arguments: [String]) throws -> [String: [String: Any]] {
        let json = try #require(value(after: "--agents", in: arguments))
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
    }

    @Test func aSessionRunsAsOnePersonaAndKnowsOfNoOther() throws {
        let arguments = try ClaudeCLIBackend.arguments(for: request(.senapati))
        #expect(arguments.first == "-p")
        #expect(value(after: "--agent", in: arguments) == "senapati")
        #expect(value(after: "--output-format", in: arguments) == "stream-json")
        #expect(value(after: "--input-format", in: arguments) == "stream-json")
        #expect(arguments.contains("--verbose"))
        // How the app learns a steered task has taken its new instruction in.
        #expect(arguments.contains("--replay-user-messages"))
        // How the window shows a reply as it is written.
        #expect(arguments.contains("--include-partial-messages"))
        #expect(try ClaudeCLIBackend.arguments(for: request(.mantri)).contains("--include-partial-messages"))

        let agents = try agents(in: arguments)
        #expect(Array(agents.keys) == ["senapati"])
        #expect(
            agents["senapati"]?["tools"] as? [String] == [
                "Read", "Glob", "Grep", "Edit", "Write", Host.claudeShellTool, "mcp__court__report", "mcp__court__ask", "mcp__court__propose",
                "mcp__court__github",
            ])
        #expect(agents["senapati"]?["model"] as? String == "claude-sonnet-5-5")
        #expect((agents["senapati"]?["prompt"] as? String)?.contains("SENAPATI") == true)
    }

    @Test func mantriIsGivenNoneOfTheRuntimesToolsOnlyTheCourts() throws {
        let arguments = try ClaudeCLIBackend.arguments(for: request(.mantri))
        #expect(value(after: "--tools", in: arguments) == "")
        #expect(value(after: "--allowedTools", in: arguments) == "mcp__court__delegate,mcp__court__court_status,mcp__court__steer")
        #expect(value(after: "--mcp-config", in: arguments) == CourtToolBridge.configuration)
        let mantri = try #require(try agents(in: arguments)["mantri"])
        #expect(mantri["tools"] as? [String] == ["mcp__court__delegate", "mcp__court__court_status", "mcp__court__steer"])
        #expect(mantri["model"] as? String == "claude-opus-5-5")
        #expect((mantri["prompt"] as? String)?.contains("My King") == true)
    }

    @Test func theToolListIsExplicitAndTheUsersOwnSetupIsKeptOut() throws {
        let senapati = try ClaudeCLIBackend.arguments(for: request(.senapati))
        #expect(value(after: "--tools", in: senapati) == "Read,Glob,Grep,Edit,Write,\(Host.claudeShellTool)")
        // Edit and Write are not approved outright: the permission mode confines them to the folder.
        #expect(value(after: "--allowedTools", in: senapati) == "Read,Glob,Grep,\(Host.claudeShellTool),mcp__court__report,mcp__court__ask,mcp__court__propose,mcp__court__github")
        let acharya = try ClaudeCLIBackend.arguments(for: request(.acharya))
        #expect(value(after: "--tools", in: acharya) == "Read,Glob,Grep,WebSearch,WebFetch")
        for arguments in [senapati, acharya] {
            #expect(value(after: "--setting-sources", in: arguments) == "")
            #expect(arguments.contains("--strict-mcp-config"))
            #expect(arguments.contains("--disable-slash-commands"))
        }
    }

    @Test func nothingMayWaitForApprovalOrLeaveTheSandbox() throws {
        for persona in [PersonaID.mantri, .acharya, .senapati] {
            let arguments = try ClaudeCLIBackend.arguments(for: request(persona))
            // Only MANTRI and ACHARYA on native Windows may start without the sandbox (see WindowsLaunchTests).
            let refusesWithoutSandbox = try !ClaudeCLIBackend.mayStartWithoutSandbox(#require(TestSupport.court().persona(persona)))
            #expect(value(after: "--permission-mode", in: arguments) == "acceptEdits")
            #expect(value(after: "--permission-prompts", in: arguments) == "none")
            #expect(!arguments.contains("--dangerously-skip-permissions"))

            let settings = try #require(value(after: "--settings", in: arguments))
            let object = try #require(JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: [String: Bool]])
            #expect(
                object["sandbox"]
                    == ["enabled": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false, "failIfUnavailable": refusesWithoutSandbox])
        }
    }

    @Test func aSavedConversationIsResumed() throws {
        #expect(!(try ClaudeCLIBackend.arguments(for: request())).contains("--resume"))
        let arguments = try ClaudeCLIBackend.arguments(for: request(resume: "abc-123"))
        #expect(value(after: "--resume", in: arguments) == "abc-123")
    }

    @Test func theModelRecordedForAStepIsTheOneTheSessionIsGiven() throws {
        func given(_ request: SessionRequest, override: String? = nil) throws -> String? {
            let model = try agents(in: ClaudeCLIBackend.arguments(for: request, modelOverride: override)).values.first?["model"] as? String
            return model?.isEmpty == true ? nil : model
        }
        for persona in [PersonaID.mantri, .acharya, .senapati] {
            var tiered = try request(persona)
            tiered.persona.models[.claude] = nil
            tiered.persona.tier = .fast
            var named = tiered
            named.persona.models[.claude] = "claude-haiku-5-5"
            var untiered = tiered
            untiered.persona.tier = nil
            for request in [try self.request(persona), tiered, named, untiered] {
                #expect(ClaudeCLIBackend().modelInUse(for: request) == (try given(request)))
                #expect(ClaudeCLIBackend(modelOverride: "haiku").modelInUse(for: request) == (try given(request, override: "haiku")))
            }
            #expect(ClaudeCLIBackend().modelInUse(for: tiered) == "claude-sonnet-5-5")
            #expect(ClaudeCLIBackend().modelInUse(for: named) == "claude-haiku-5-5")
        }
    }

    @Test func aModelOverrideAppliesToWhicheverPersonaRuns() throws {
        for persona in [PersonaID.mantri, .acharya, .senapati] {
            let arguments = try ClaudeCLIBackend.arguments(for: request(persona), modelOverride: "haiku")
            #expect(try agents(in: arguments).values.allSatisfy { $0["model"] as? String == "haiku" })
        }
    }
}

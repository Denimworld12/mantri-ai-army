// POSIX processes, signals and pipes throughout: not built on Windows (see
// WindowsEngineTests for Windows' own).
#if !os(Windows)
import CourtContract
import Foundation
import Testing

#if os(Linux)
import Glibc
#endif

@testable import MantriCore

@Suite(.serialized, .removesItsFolders)
struct CopilotBackendTests {
    let folder: URL
    let program: URL
    let signIn: URL
    var backend: CopilotACPBackend

    init() throws {
        folder = try TestSupport.temporaryFolder()
        program = try FakeCopilot.install(in: folder)
        signIn = folder.appendingPathComponent("user-copilot")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        // As Copilot writes it: comment lines first. The token itself is in the keychain.
        let config = """
            // User settings belong in settings.json.
            // This file is managed automatically.
            {
              "loggedInUsers": [{"host": "https://github.com", "login": "king"}],
              "lastLoggedInUser": {"host": "https://github.com", "login": "king"},
              "trustedFolders": ["/somewhere"]
            }
            """
        try Data(config.utf8).write(to: signIn.appendingPathComponent("config.json"))
        backend = CopilotACPBackend(
            locator: ProgramLocator(
                program: "copilot", explicitPath: program.path,
                environment: [
                    "COPILOT_HOME": signIn.path, "GH_TOKEN": "leaked", "COPILOT_AUTO_UPDATE": "false", "PATH": "/usr/bin:/bin",
                ],
                homeDirectory: folder),
            homesFolder: folder.appendingPathComponent("homes"))
        backend.evidenceTimeout = 10
    }

    private func persona(_ id: PersonaID) throws -> CourtDefinition.Persona {
        try #require(TestSupport.court().persona(id))
    }

    private func request(_ id: PersonaID, _ message: String, resuming: String? = nil, model: String? = nil) throws -> SessionRequest {
        SessionRequest(
            persona: try persona(id), message: message, folder: folder, resumeSessionID: resuming, account: .ordinary(.copilot),
            model: model)
    }

    /// Collects a run's events until it ends, doing `onEvent` as each comes.
    private func collect(_ run: SessionRun, onEvent: (SessionEvent) -> Void = { _ in }) async throws -> [SessionEvent] {
        try await withThrowingTaskGroup(of: [SessionEvent].self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(TestSupport.timeout))
                throw TimedOut()
            }
            var events: [SessionEvent] = []
            for await event in run.events {
                events.append(event)
                onEvent(event)
            }
            group.cancelAll()
            return events
        }
    }

    private func started(_ events: [SessionEvent]) -> (id: String, tools: [String], sandboxed: Bool)? {
        events.compactMap { event -> (String, [String], Bool)? in
            if case .started(let id, let tools, let sandboxed) = event { return (id, tools, sandboxed) }
            return nil
        }.first
    }

    /// The permission answers the app gave: `allow_once` or `reject_once`.
    private func permissionAnswers() throws -> [String] {
        try FakeCopilot.received(in: folder).filter { $0["method"] == nil }.compactMap {
            (($0["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
        }
    }

    // MARK: - Readiness

    @Test func aSignedInCopilotIsReadyAndListsItsModels() async throws {
        #expect(await backend.checkReadiness(account: .ordinary(.copilot)) == .ready(version: "1.0.128", path: program.path))
        let models = await backend.models(account: .ordinary(.copilot))
        #expect(models.map(\.id) == ["gpt-6-luna", "claude-sonnet-5.5"])
        // The check opened a session in a scratch folder and left no session folder behind.
        let sessions = folder.appendingPathComponent("homes/copilot_ordinary/session-state")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: sessions.path))?.isEmpty ?? true)
        // Nothing was asked of a model.
        #expect(try !FakeCopilot.received(in: folder).contains { $0["method"] as? String == "session/prompt" })
    }

    @Test func aCopilotNobodyIsSignedInToIsNotReadyAndItsSessionsSaySo() async throws {
        try FakeCopilot.set("signed-out", in: folder)
        #expect(await backend.checkReadiness(account: .ordinary(.copilot)) == .notSignedIn(version: "1.0.128", path: program.path))
        let events = try await collect(backend.run(request(.acharya, "Hello")))
        #expect(events.contains(.signedOut))
        #expect(started(events) == nil)
    }

    @Test func aCopilotOlderThanTheOneThatTakesInstructionsMidTaskIsRefused() async throws {
        try FakeCopilot.set("version", "1.0.120", in: folder)
        guard case .unusable(let reason) = await backend.checkReadiness(account: .ordinary(.copilot)) else {
            Issue.record("not refused")
            return
        }
        #expect(reason.contains("1.0.120") && reason.contains("1.0.125"))
        // The version the session itself reports is checked too.
        let events = try await collect(backend.run(request(.acharya, "Hello")))
        #expect(started(events) == nil)
        guard case .ended(_, let errorOutput) = events.last else {
            Issue.record("did not end")
            return
        }
        #expect(errorOutput.contains("too old"))
        #expect(try !FakeCopilot.received(in: folder).contains { $0["method"] as? String == "session/new" })
    }

    @Test func aSystemWithoutTheProgramThatJoinsTheCourtsToolsIsToldWhatToInstall() async throws {
        // Every Mac has /usr/bin/nc; a Linux may not, and then no session could reach the court.
        var backend = backend
        backend.relayJoiner = folder.appendingPathComponent("no-nc").path
        guard case .unusable(let reason) = await backend.checkReadiness(account: .ordinary(.copilot)) else {
            Issue.record("not refused")
            return
        }
        #expect(reason.contains("no-nc") && reason.contains("netcat-openbsd"))
        #expect(CourtRelay.missingJoiner() == nil)
    }

    // MARK: - A session

    @Test func aSessionStreamsTakesSteeringAndCallsTheCourtsToolsThroughTheRelay() async throws {
        let run = try backend.run(request(.senapati, "Please wait for word"))
        var steered = false
        let events = try await collect(run) { event in
            switch event {
            case .toolStarted where !steered:
                steered = true
                #expect(run.send("Then report."))
            case .toolCalled(let callID, let tool, let arguments):
                #expect(tool == .report)
                #expect(arguments["text"] == "All done.")
                run.answer(callID, "Thank you.", false)
            default:
                break
            }
        }

        // Started confined, with SENAPATI's tools and none of Copilot's extras.
        let begun = try #require(started(events))
        #expect(begun.id == "ses-1")
        #expect(
            Set(begun.tools) == [
                "bash", "read_bash", "write_bash", "stop_bash", "list_bash", "view", "rg", "glob", "apply_patch", "court-report",
                "court-ask", "court-propose", "court-github",
            ])
        #expect(Set(begun.tools).isSubset(of: backend.offeredToolNames(for: try persona(.senapati))))
        #expect(begun.sandboxed)
        // Nothing reached the core before the session was shown to be confined.
        #expect(events.firstIndex { if case .started = $0 { true } else { false } }! < events.firstIndex(of: .inputAcknowledged)!)
        #expect(events.contains(.toolUsed(.orchestrator, tool: "bash", detail: "ls -la")))
        #expect(events.contains(.toolUsed(.orchestrator, tool: "apply_patch", detail: "/etc/mantri-outside")))
        #expect(events.contains(.toolRefused(.orchestrator, reason: "Outside the sandbox's writable paths.")))
        #expect(events.contains(.said(.orchestrator, text: "Heard: Then report.")))
        // Copilot's words come in pieces: each is shown as the message so far, before the whole is said.
        let heard = try #require(events.firstIndex(of: .said(.orchestrator, text: "Heard: Then report.")))
        #expect(events[..<heard].contains(.saying(.orchestrator, text: "Heard:")))
        #expect(events[..<heard].contains(.saying(.orchestrator, text: "Heard: Then report.")))
        #expect(events.filter { $0 == .inputAcknowledged }.count == 2)
        #expect(events.contains(.turnResult(text: "Reported.", isError: false)))
        #expect(events.last == .ended(exitCode: 0, errorOutput: ""))

        let received = try FakeCopilot.received(in: folder)
        #expect(received.compactMap { $0["method"] as? String } == ["initialize", "session/new", "session/prompt", "_session/steering"])
        // The command and the court's tool were allowed; the sandbox, not the answer, confines the command.
        #expect(try permissionAnswers() == ["allow_once", "allow_once"])
        // The court's answer went back through the relay.
        let relayed = try #require(try FakeCopilot.lines("mcp.jsonl", in: folder).first?["result"] as? [String: Any])
        #expect((relayed["content"] as? [[String: Any]])?.first?["text"] as? String == "Thank you.")
        #expect(relayed["isError"] as? Bool == false)

        // Started sandboxed, as SENAPATI's agent, on the pinned model, with Copilot's extras left out.
        let run1 = try #require(try FakeCopilot.runs(in: folder).last)
        let arguments = try #require(run1["args"] as? [String])
        #expect(Array(arguments.prefix(6)) == ["--acp", "--sandbox", "--agent", "mantri-court-senapati", "--model", "gpt-6-luna"])
        #expect(arguments.contains("--excluded-tools") && arguments.contains("skill") && arguments.contains("sql"))
        #expect(!arguments.contains("--no-auto-update") && !arguments.contains("--allow-all-tools"))
        // In an app-owned home, with no token of the user's and no switch to an older copy.
        let home = try #require(run1["COPILOT_HOME"] as? String)
        #expect(home == folder.appendingPathComponent("homes/copilot_ordinary").path)
        #expect(run1["GH_TOKEN"] is NSNull)
        #expect(run1["COPILOT_AUTO_UPDATE"] is NSNull)

        // The persona's file names its kinds of tool, the court's among them.
        let agent = try String(contentsOfFile: home + "/agents/mantri-court-senapati.agent.md", encoding: .utf8)
        #expect(agent.contains(#"tools: ["read", "search", "edit", "shell", "court/*"]"#))
        #expect(agent.contains("include-custom-instructions: false"))
        // Only who is signed in was copied from the user's own Copilot folder.
        let config = try #require(CopilotHome.readConfig(URL(fileURLWithPath: home + "/config.json")))
        #expect(Set(config.keys) == ["loggedInUsers", "lastLoggedInUser"])
        let settings = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: home + "/settings.json"))) as? [String: Any])
        let sandbox = try #require(settings["sandbox"] as? [String: Any])
        #expect(sandbox["enabled"] as? Bool == true)
        #expect(sandbox["sandboxMcpServers"] as? Bool == false)
        #expect(sandbox["allowBypass"] as? Bool == false)
    }

    @Test func theKingsChoiceOfModelIsUsedAndAModelTheAccountLacksIsRefused() async throws {
        let events = try await collect(backend.run(request(.acharya, "Hello", model: "claude-sonnet-5.5")))
        #expect(events.contains(.said(.orchestrator, text: "Hello again: Hello")))
        #expect(try FakeCopilot.runs(in: folder).last?["args"].flatMap { $0 as? [String] }?.contains("claude-sonnet-5.5") == true)

        let refused = try await collect(backend.run(request(.acharya, "Hello", model: "no-such-model")))
        #expect(started(refused) == nil)
        guard case .ended(_, let errorOutput) = refused.last else {
            Issue.record("did not end")
            return
        }
        #expect(errorOutput.contains("no-such-model"))
    }

    @Test func theModelRecordedForAStepIsTheOneCopilotIsStartedOn() throws {
        func started(_ backend: CopilotACPBackend, _ request: SessionRequest) -> String? {
            let arguments = backend.arguments(for: request)
            return arguments.firstIndex(of: "--model").map { arguments[$0 + 1] }
        }
        let plain = try request(.senapati, "Build it")
        var named = plain
        named.persona.models[.copilot] = "claude-sonnet-5.5"
        let chosen = try request(.senapati, "Build it", model: "gpt-5.5")
        let overridden = CopilotACPBackend(homesFolder: folder, modelOverride: "gpt-mini")
        for request in [plain, named, chosen] {
            #expect(backend.modelInUse(for: request) == started(backend, request))
            #expect(overridden.modelInUse(for: request) == started(overridden, request))
        }
        #expect(backend.modelInUse(for: plain) == CopilotACPBackend.defaultModel)
        #expect(backend.modelInUse(for: named) == "claude-sonnet-5.5")
        #expect(backend.modelInUse(for: chosen) == "gpt-5.5")
        #expect(overridden.modelInUse(for: chosen) == "gpt-mini")
    }

    @Test func aSessionContinuesItsConversation() async throws {
        let events = try await collect(backend.run(request(.acharya, "Where were we?", resuming: "ses-7")))
        #expect(started(events)?.id == "ses-7")
        #expect(started(events)?.sandboxed == true)
        #expect(events.contains(.said(.orchestrator, text: "Hello again: Where were we?")))
        // What Copilot replays of the conversation is not said again.
        #expect(!events.contains { if case .said(_, let text) = $0 { text.contains("Words from before") } else { false } })
        let load = try #require(
            FakeCopilot.received(in: folder).first { $0["method"] as? String == "session/load" }?["params"] as? [String: Any])
        #expect(load["sessionId"] as? String == "ses-7")
    }

    @Test func aLostConversationIsReportedAsLost() async throws {
        let events = try await collect(backend.run(request(.acharya, "Hello?", resuming: "gone")))
        #expect(events.contains(.conversationLost))
        #expect(started(events) == nil)
    }

    @Test func aChangeOutsideTheFolderThatCopilotAsksForIsRefusedByTheApp() async throws {
        let events = try await collect(backend.run(request(.senapati, "Please change files")))
        #expect(started(events)?.sandboxed == true)
        // Copilot asked rather than refusing on its own: the change outside is refused, the one inside allowed.
        #expect(try permissionAnswers() == ["reject_once", "allow_once"])
        #expect(
            events.contains {
                if case .toolRefused(_, let reason) = $0 {
                    reason.contains("A change outside the working folder was refused: /etc/mantri-outside")
                } else {
                    false
                }
            })
    }

    @Test func aPersonaThatChangesNoFilesIsRefusedEveryChange() async throws {
        _ = try await collect(backend.run(request(.acharya, "Please change files")))
        #expect(try permissionAnswers() == ["reject_once", "reject_once"])
    }

    @Test func stoppingCancelsTheWorkAndEndsTheSession() async throws {
        let run = try backend.run(request(.senapati, "Please wait"))
        let events = try await collect(run) { event in
            if case .toolStarted = event { run.stop() }
        }
        #expect(events.contains { if case .ended = $0 { true } else { false } })
        #expect(try FakeCopilot.received(in: folder).contains { $0["method"] as? String == "session/cancel" })
    }

    // MARK: - Confinement

    @Test func aSandboxThatLetsCommandsOutIsNotConfinedAndNothingIsAllowed() async throws {
        try FakeCopilot.set("open-policy", in: folder)
        let events = try await collect(backend.run(request(.senapati, "Please wait")))
        #expect(started(events)?.sandboxed == false)
        #expect(try permissionAnswers() == ["reject_once"])
        #expect(!events.contains { if case .toolUsed = $0 { true } else { false } })
    }

    @Test func noSandboxPolicyMeansNotConfined() async throws {
        try FakeCopilot.set("no-policy", in: folder)
        var quick = backend
        quick.evidenceTimeout = 0.5
        let events = try await collect(quick.run(request(.senapati, "Please wait")))
        #expect(started(events)?.sandboxed == false)
        #expect(try !permissionAnswers().contains("allow_once"))
    }

    @Test func aToolTheCourtDidNotOfferIsShownAtStart() async throws {
        try FakeCopilot.set("extra-tool", in: folder)
        let events = try await collect(backend.run(request(.acharya, "Hello")))
        let begun = try #require(started(events))
        // Copilot's own extras were left out with --excluded-tools.
        #expect(!begun.tools.contains("skill") && !begun.tools.contains("sql"))
        // One that was not is shown, and is no tool the court offers, so the core stops the session.
        #expect(begun.tools.contains("mystery_tool"))
        #expect(!backend.offeredToolNames(for: try persona(.acharya)).contains("mystery_tool"))

        // What it asked while its tools were being read, or after, is refused, even inside the folder.
        let asked = try await collect(backend.run(request(.senapati, "Please change files")))
        #expect(started(asked)?.tools.contains("mystery_tool") == true)
        #expect(try permissionAnswers() == ["reject_once", "reject_once"])
    }

    @Test func aToolTheCourtDidNotOfferInALaterStretchStopsTheSession() async throws {
        try FakeCopilot.set("extra-tool-later", in: folder)
        let run = try backend.run(request(.senapati, "Please wait for word"))
        var steered = false
        let events = try await collect(run) { event in
            switch event {
            case .toolStarted where !steered:
                steered = true
                #expect(run.send("Then report."))
            case .toolCalled(let callID, _, _):
                // Arrives after the stretch has ended, so it starts a second one.
                #expect(run.send("And once more."))
                run.answer(callID, "Thank you.", false)
            default:
                break
            }
        }
        // The first stretch was confined and went on.
        let begun = try #require(started(events))
        #expect(!begun.tools.contains("mystery_tool"))
        #expect(events.contains(.turnResult(text: "Reported.", isError: false)))
        // The second was given a tool the court did not offer: only the session's own check can stop it.
        #expect(try FakeCopilot.received(in: folder).filter { $0["method"] as? String == "session/prompt" }.count == 2)
        #expect(!events.contains(.said(.orchestrator, text: "Hello again: And once more.")))
        guard case .ended(_, let errorOutput) = events.last else {
            Issue.record("did not end")
            return
        }
        #expect(errorOutput.contains("Stopped for safety: GitHub Copilot was given tools or a sandbox the court did not ask for."))
    }

    @Test func aToolAddedByAnUpdateIsShownAtStart() async throws {
        try FakeCopilot.set("tool-update", in: folder)
        let events = try await collect(backend.run(request(.acharya, "Hello")))
        #expect(started(events)?.tools.contains("added_later") == true)
    }

    @Test func aContinuedConversationIsJudgedByTheToolsItsEarlierStretchesWereSent() async throws {
        let first = try await collect(backend.run(request(.senapati, "Hello")))
        #expect(started(first)?.sandboxed == true)
        // The same conversation, continued by a new process: Copilot records no new tool list.
        let events = try await collect(backend.run(request(.senapati, "Again", resuming: "ses-1")))
        let begun = try #require(started(events))
        #expect(begun.id == "ses-1")
        #expect(begun.sandboxed)
        #expect(begun.tools.contains("bash") && begun.tools.contains("court-report"))
        #expect(events.contains(.turnResult(text: "Hello again: Again", isError: false)))
        let log = try String(
            contentsOf: folder.appendingPathComponent("homes/copilot_ordinary/session-state/ses-1/events.jsonl"), encoding: .utf8)
        #expect(log.components(separatedBy: "session.tool_baseline").count - 1 == 1)
    }

    @Test func mantriIsGivenOnlyTheCourtsTools() async throws {
        let events = try await collect(backend.run(request(.mantri, "Think")))
        let begun = try #require(started(events))
        #expect(Set(begun.tools) == ["court-delegate", "court-court_status", "court-steer"])
        #expect(Set(begun.tools) == backend.courtToolNames(for: try persona(.mantri)))
        #expect(begun.sandboxed)
    }

    // MARK: - Pieces

    /// MANTRI's conversation in a live run on Copilot 1.0.128 (only the record
    /// types and tool names kept): its first stretch, then a new process
    /// continuing it, which records no tool list of its own.
    @Test func theToolsOfAContinuedConversationAreReadFromALiveRecord() throws {
        let log = folder.appendingPathComponent("live/events.jsonl")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        func write(_ types: [String]) throws {
            let lines = types.map { type -> String in
                type == "session.tool_baseline"
                    ? #"{"type":"session.tool_baseline","data":{"tools":[{"name":"court-court_status"},{"name":"court-delegate"},{"name":"court-steer"}]}}"#
                    : #"{"type":"\#(type)"}"#
            }
            let handle = try FileHandle(forWritingTo: log)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
            try handle.close()
        }
        try Data().write(to: log)
        let folder = CopilotSessionFolder(folder: log.deletingLastPathComponent())
        folder.markStretch()
        try write(["session.start", "subagent.selected", "instruction.update", "user.message", "system.message", "assistant.turn_start"])
        #expect(folder.tools() == nil)
        try write(["session.tool_baseline", "session.usage_record", "assistant.message", "tool.execution_start"])
        #expect(folder.tools() == ["court-court_status", "court-delegate", "court-steer"])
        try write([
            "permission.requested", "permission.completed", "tool.execution_complete", "assistant.turn_end", "assistant.turn_start",
            "session.usage_record", "assistant.message", "assistant.turn_end", "session.usage_checkpoint", "session.shutdown",
        ])

        // A new process continues it.
        let continued = CopilotSessionFolder(folder: log.deletingLastPathComponent())
        try write(["session.resume"])
        continued.markStretch()
        try write(["user.message", "assistant.turn_start"])
        // Not until the stretch's request has gone out.
        #expect(continued.tools() == nil)
        try write(["session.usage_record"])
        #expect(continued.tools() == ["court-court_status", "court-delegate", "court-steer"])
    }

    @Test func versionsAreComparedPartByPart() {
        #expect(CopilotACPBackend.isAtLeast("1.0.128", "1.0.125"))
        #expect(CopilotACPBackend.isAtLeast("1.0.125", "1.0.125"))
        #expect(CopilotACPBackend.isAtLeast("1.1.0", "1.0.125"))
        #expect(!CopilotACPBackend.isAtLeast("1.0.120", "1.0.125"))
        #expect(!CopilotACPBackend.isAtLeast("1.0.10", "1.0.125"))
        #expect(!CopilotACPBackend.isAtLeast("unknown", "1.0.125"))
        #expect(CopilotACPBackend.tooOld(version: "1.0.128", steers: true) == nil)
        #expect(CopilotACPBackend.tooOld(version: "1.0.128", steers: false) != nil)
        // Older than the floor is refused even when it says it steers.
        #expect(CopilotACPBackend.tooOld(version: "1.0.120", steers: true) != nil)
    }

    @Test func aPolicyIsConfinedOnlyWithNoNetworkAndWritesInAllowedFolders() {
        func policy(egress: String = "deny", allow: [String] = [], writable: [String]) -> [String: Any] {
            ["network": ["egress": ["default": egress, "allow": allow]], "filesystem": ["readwritePaths": writable]]
        }
        let allowed: (String) -> Bool = { $0.hasPrefix("/work") }
        #expect(CopilotSessionFolder.isConfined([policy(writable: ["/work", "/work/x"])], allowed: allowed))
        #expect(!CopilotSessionFolder.isConfined([policy(writable: ["/work", "/"])], allowed: allowed))
        #expect(!CopilotSessionFolder.isConfined([policy(egress: "allow", writable: ["/work"])], allowed: allowed))
        #expect(!CopilotSessionFolder.isConfined([policy(allow: ["github.com"], writable: ["/work"])], allowed: allowed))
        #expect(!CopilotSessionFolder.isConfined([], allowed: allowed))
        #expect(!CopilotSessionFolder.isConfined([["network": ["egress": ["default": "deny"]]]], allowed: allowed))
    }

    @Test func aChangeIsInsideTheFolderOnlyWhenItsPathIs() throws {
        let work = try TestSupport.temporaryFolder()
        #expect(CopilotSession.isInside(work.appendingPathComponent("a/b.txt").path, work))
        #expect(CopilotSession.isInside("relative.txt", work))
        #expect(!CopilotSession.isInside(work.appendingPathComponent("../elsewhere.txt").path, work))
        #expect(!CopilotSession.isInside("/etc/hosts", work))
        #expect(!CopilotSession.isInside(work.path, work))
        let call: [String: Any] = ["rawInput": ["fileName": "/a/b"], "locations": [["path": "/a/b"]]]
        #expect(CopilotSession.paths(of: call) == ["/a/b", "/a/b"])
        let patch: [String: Any] = ["rawInput": ["input": "*** Begin Patch\n*** Update File: x.txt\n*** Add File: /etc/y\n"]]
        #expect(CopilotSession.paths(of: patch) == ["x.txt", "/etc/y"])
    }

    @Test func aSymlinkInTheFolderThatLeadsOutsideIsNotInside() throws {
        let work = try TestSupport.temporaryFolder()
        let outside = try TestSupport.temporaryFolder()
        let target = outside.appendingPathComponent("secret.txt")
        try "x".write(to: target, atomically: true, encoding: .utf8)
        let link = work.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let dirLink = work.appendingPathComponent("dir")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: outside)
        #expect(!CopilotSession.isInside(link.path, work))
        #expect(!CopilotSession.isInside("link.txt", work))
        #expect(!CopilotSession.isInside(dirLink.appendingPathComponent("secret.txt").path, work))
        // A link that stays inside is still inside.
        let real = work.appendingPathComponent("real.txt")
        try "y".write(to: real, atomically: true, encoding: .utf8)
        let inner = work.appendingPathComponent("inner.txt")
        try FileManager.default.createSymbolicLink(at: inner, withDestinationURL: real)
        #expect(CopilotSession.isInside(inner.path, work))
    }

    @Test func theRelayTalksOnlyToAProgramThatKnowsItsKey() async throws {
        let relay = try CourtRelay(folder: folder, offering: [.report])
        defer { relay.close() }
        relay.start { _ in }
        func ask(_ firstLine: String) async throws -> String {
            let input = firstLine + "\n" + #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"# + "\n"
            let script = "printf '%s' \"$1\" | /usr/bin/nc -U \"$2\" & sleep 1; kill $! 2>/dev/null; wait"
            let result = try #require(
                await LineProcess.capture(
                    executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "sh", input, relay.socketPath],
                    environment: ["PATH": "/usr/bin:/bin"], timeout: 20))
            return result.output
        }
        #expect(try await ask("not-the-key").isEmpty)
        let listed = try await ask(relay.key)
        #expect(listed.contains(#""name":"report""#))
        #expect(!listed.contains("delegate"))
    }

    #if os(Linux)
    /// The relay's socket, and each connection it takes, are closed in any
    /// program started from here, so none is held open by a program another
    /// thread starts at that moment.
    @Test func theRelaysSocketsAreClosedInProgramsStartedFromHere() async throws {
        let relay = try CourtRelay(folder: folder, offering: [.report])
        defer { relay.close() }
        relay.start { _ in }
        let client = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        try #require(client >= 0)
        defer { _ = Glibc.close(client) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(relay.socketPath.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.enumerated() { buffer[index] = byte }
            buffer[path.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(connected == 0)
        // The relay's ends in this process: its socket, and the connection it took, both known by its path.
        let socketPath = relay.socketPath
        @Sendable func relaysEnds() throws -> [Int32] {
            let table = try String(contentsOfFile: "/proc/net/unix", encoding: .utf8)
            let inodes = Set(table.split(separator: "\n").compactMap { line -> String? in
                let fields = line.split(separator: " ")
                return fields.count >= 8 && fields[7] == socketPath ? "socket:[\(fields[6])]" : nil
            })
            return try FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").compactMap { name in
                guard let descriptor = Int32(name),
                    let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(name)"),
                    inodes.contains(target)
                else { return nil }
                return descriptor
            }
        }
        try await TestSupport.eventually { try relaysEnds().count == 2 }
        for descriptor in try relaysEnds() {
            #expect(fcntl(descriptor, F_GETFD) & FD_CLOEXEC != 0)
        }
    }
    #endif

    @Test func theHomeTakesOnlyTheSignInFromTheUsersFolder() throws {
        let account = BackendAccount(id: "copilot:abc", backend: .copilot, label: "Work", configDirectory: signIn)
        let home = CopilotHome.forAccount(account, under: folder.appendingPathComponent("homes"), environment: [:], homeDirectory: folder)
        #expect(home.folder.lastPathComponent == "copilot_abc")
        #expect(home.prepare())
        let config = try #require(CopilotHome.readConfig(home.configFile))
        #expect((config["lastLoggedInUser"] as? [String: Any])?["login"] as? String == "king")
        #expect(config["trustedFolders"] == nil)
        // No folder is ever trusted there, so no folder's own tool servers are started.
        try Data(#"{"trustedFolders": ["/work"], "banner": "never"}"#.utf8).write(to: home.configFile)
        #expect(home.prepare())
        #expect(CopilotHome.readConfig(home.configFile)?["trustedFolders"] == nil)
        #expect(CopilotHome.readConfig(home.configFile)?["banner"] as? String == "never")
        // Signed out there, signed out here.
        try Data("{}".utf8).write(to: signIn.appendingPathComponent("config.json"))
        #expect(home.prepare())
        #expect(CopilotHome.readConfig(home.configFile)?["lastLoggedInUser"] == nil)

        let ordinary = CopilotHome.forAccount(.ordinary(.copilot), under: folder, environment: [:], homeDirectory: folder)
        #expect(ordinary.signInFolder.path == folder.appendingPathComponent(".copilot").path)
        let set = CopilotHome.forAccount(.ordinary(.copilot), under: folder, environment: ["COPILOT_HOME": "/elsewhere"], homeDirectory: folder)
        #expect(set.signInFolder.path == "/elsewhere")
    }

    @Test func errorsThatEndTheWorkSayWhy() {
        #expect(CopilotSession.errorEvents(["code": -32000, "message": "Authentication required"]).first == .signedOut)
        let limit = CopilotSession.errorEvents(["code": -32603, "message": "You have exceeded your premium request allowance (rate limit)"])
        #expect(limit.first == .roomObserved(AccountRoom(remaining: 0, resetsAt: nil, limitReached: true)))
        #expect(CopilotSession.errorEvents(["code": -32603, "message": "Boom"]) == [.turnResult(text: "Boom", isError: true)])
    }
}

/// The court on the stand-in `copilot`, through the real backend, and the
/// King's choice of its model.
@Suite(.serialized, .removesItsFolders)
struct CopilotCourtTests {
    let fixture: CourtFixture
    let claude = FakeBackend()
    let folder: URL
    let copilot: CopilotACPBackend

    init() throws {
        fixture = try CourtFixture()
        folder = try TestSupport.temporaryFolder()
        let program = try FakeCopilot.install(in: folder)
        let signIn = folder.appendingPathComponent("user-copilot")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        try Data(#"{"lastLoggedInUser": {"host": "https://github.com", "login": "king"}}"#.utf8)
            .write(to: signIn.appendingPathComponent("config.json"))
        copilot = CopilotACPBackend(
            locator: ProgramLocator(
                program: "copilot", explicitPath: program.path,
                environment: ["COPILOT_HOME": signIn.path, "PATH": "/usr/bin:/bin"], homeDirectory: folder),
            homesFolder: folder.appendingPathComponent("homes"))
    }

    private func readyCore() async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(in: fixture.records, registry: BackendRegistry([claude, copilot]))
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        return (core, log)
    }

    @Test func mantriGoesOnOnCopilotWhenClaudeIsSignedOutAndItsSessionPassesTheSafetyCheck() async throws {
        claude.readiness = .notSignedIn(version: "test", path: "/fake/claude")
        let (core, log) = try await readyCore()
        try await TestSupport.eventually { try await log.snapshot(from: core).readiness.isReady }
        await core.send(.issueOrder(text: "Say hello"))
        _ = try await log.order(.reported)
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.report?.text.hasPrefix("Hello again: ") == true)
        #expect(await log.activity.map(\.text).contains { $0.hasPrefix("No Claude Code account is signed in; MANTRI continues on GitHub Copilot.") })
        let snapshot = try await log.snapshot(from: core)
        let status = try #require(snapshot.backends.first { $0.id == .copilot })
        #expect(status.models.map(\.id).contains("gpt-6-luna"))
        #expect(status.defaultModel == "gpt-6-luna")
        #expect(status.chosenModel == nil)
        #expect(await core.shutdown())
    }

    @Test func theKingChoosesCopilotsModelAndItIsKept() async throws {
        let (core, log) = try await readyCore()
        try await TestSupport.eventually {
            try await log.snapshot(from: core).backends.first { $0.id == .copilot }?.models.isEmpty == false
        }
        await core.send(.chooseModel(backend: .copilot, model: "claude-sonnet-5.5"))
        try await TestSupport.eventually {
            try await log.snapshot(from: core).backends.first { $0.id == .copilot }?.chosenModel == "claude-sonnet-5.5"
        }
        // One the account does not offer, and a tool that takes no choice, are refused.
        await core.send(.chooseModel(backend: .copilot, model: "no-such-model"))
        await core.send(.chooseModel(backend: .claude, model: "opus"))
        // As refusals of the setting, said beside it, not as notices behind the settings.
        try await TestSupport.eventually { await log.settingRefusals.count >= 2 }
        let refusals = await log.settingRefusals
        #expect(refusals.contains { $0.contains("no-such-model") })
        #expect(refusals.contains { $0.contains("no model to choose") })
        #expect(try await log.snapshot(from: core).backends.first { $0.id == .copilot }?.chosenModel == "claude-sonnet-5.5")

        // The choice reaches the session, and is kept for the next launch.
        await core.send(.chooseBackend(persona: nil, backend: .copilot))
        await core.send(.issueOrder(text: "Say hello"))
        _ = try await log.order(.reported)
        let arguments = try #require(try FakeCopilot.runs(in: folder).last?["args"] as? [String])
        #expect(arguments.contains("claude-sonnet-5.5"))
        #expect(await core.shutdown())

        let again = try TestSupport.core(in: fixture.records, registry: BackendRegistry([claude, copilot]))
        let againLog = await EventLog(again)
        #expect(try await againLog.snapshot(from: again).backends.first { $0.id == .copilot }?.chosenModel == "claude-sonnet-5.5")
        await again.send(.chooseModel(backend: .copilot, model: nil))
        try await TestSupport.eventually {
            try await againLog.snapshot(from: again).backends.first { $0.id == .copilot }?.chosenModel == nil
        }
        #expect(await again.shutdown())
    }
}
#endif

import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A stand-in for `codex`, written in Python, that speaks the app-server's
/// JSON-RPC over stdin and stdout the way Codex 0.166 does (recorded from
/// live runs), and writes every line it is sent to `received.jsonl`.
///
/// - `codex --version` and `codex login status` answer as a signed-in Codex.
/// - The first `skills/list` reports one enabled skill until it is switched off.
/// - `thread/resume` of `thr-gone` fails as a lost rollout does.
/// - A turn whose text contains "wait" runs a command, asks for an approval,
///   and waits for a `turn/steer`; the steer is answered by calling the
///   court's `report` tool, and the turn ends once the tool is answered.
///   A turn whose text says it is in its own copy of the King's folder, as a
///   SENAPATI task's does, hands back "Built on Codex." with the court's
///   `report` tool and ends once the tool is answered.
///   Any other turn says hello and ends.
/// - `windowsSandbox/readiness` answers with what `windows-sandbox` beside
///   it holds, or `notConfigured`; `windowsSandbox/setupStart` writes
///   `ready` there and says it succeeded, unless `windows-setup-fails` is
///   there too.
enum FakeCodex {
    static let script = #"""
        #!/usr/bin/env python3
        import json, os, signal, sys
        here = os.path.dirname(os.path.abspath(__file__))
        if sys.argv[1:] == ["--version"]:
            print("codex-cli 0.166.0"); sys.exit(0)
        if sys.argv[1:] == ["login", "status"]:
            print("Logged in using ChatGPT"); sys.exit(0)
        assert sys.argv[1:] == ["app-server"], sys.argv
        # Outlives the polite stop long enough to read what was sent before it.
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        log = open(os.path.join(here, "received.jsonl"), "a")
        with open(os.path.join(here, "env.json"), "w") as f:
            json.dump({"CODEX_HOME": os.environ.get("CODEX_HOME"), "cwd": os.getcwd(),
                       "CODEX_API_KEY": os.environ.get("CODEX_API_KEY")}, f)
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
        def note(method, params):
            send({"method": method, "params": params})
        skill_on = True
        thread = None
        turns = 0
        request_id = 1000
        waiting_tool = None
        for raw in sys.stdin:
            log.write(raw); log.flush()
            msg = json.loads(raw)
            method, params, mid = msg.get("method"), msg.get("params") or {}, msg.get("id")
            if method is None:
                if mid == waiting_tool:
                    note("item/completed", {"item": {"type": "agentMessage", "id": "m3", "text": "Reported."}})
                    note("turn/completed", {"turn": {"id": "turn-%d" % turns, "status": "completed"}})
                    waiting_tool = None
                continue
            if method == "initialize":
                send({"id": mid, "result": {"userAgent": "fake", "codexHome": os.environ.get("CODEX_HOME")}})
            elif method == "skills/list":
                skills = [{"path": "/x/SKILL.md", "name": "x", "enabled": skill_on}]
                send({"id": mid, "result": {"data": [{"cwd": params["cwds"][0], "skills": skills}]}})
            elif method == "skills/config/write":
                skill_on = False
                send({"id": mid, "result": {"effectiveEnabled": False}})
            elif method in ("thread/start", "thread/resume"):
                if method == "thread/resume" and params["threadId"] == "thr-gone":
                    send({"id": mid, "error": {"code": -32600, "message": "no rollout found for thread id thr-gone"}}); continue
                thread = params.get("threadId", "thr-1")
                kind = "workspaceWrite" if params["sandbox"] == "workspace-write" else "readOnly"
                send({"id": mid, "result": {"thread": {"id": thread}, "approvalPolicy": params["approvalPolicy"],
                      "sandbox": {"type": kind, "writableRoots": [], "networkAccess": False}}})
            elif method == "turn/start":
                turns += 1
                turn = "turn-%d" % turns
                send({"id": mid, "result": {"turn": {"id": turn, "status": "inProgress"}}})
                note("turn/started", {"threadId": thread, "turn": {"id": turn}})
                text = params["input"][0]["text"]
                if "your own copy of the King's working folder" in text:
                    request_id += 1
                    waiting_tool = request_id
                    send({"id": request_id, "method": "item/tool/call",
                          "params": {"threadId": thread, "callId": "call-r", "tool": "report", "arguments": {"result": "Built on Codex."}}})
                elif "wait" in text:
                    item = {"type": "commandExecution", "id": "c1", "command": "/bin/zsh -lc 'ls -la'", "status": "inProgress"}
                    note("item/started", {"item": item})
                    note("item/completed", {"item": dict(item, status="completed", exitCode=0)})
                    note("account/rateLimits/updated", {"rateLimits": {"primary": {"usedPercent": 30}, "secondary": {"usedPercent": 70}}})
                    request_id += 1
                    send({"id": request_id, "method": "item/commandExecution/requestApproval", "params": {"itemId": "c2"}})
                else:
                    note("item/completed", {"item": {"type": "agentMessage", "id": "m1", "text": "Hello again: " + text}})
                    note("turn/completed", {"turn": {"id": turn, "status": "completed"}})
            elif method == "turn/steer":
                send({"id": mid, "result": {"turnId": params["expectedTurnId"]}})
                text = params["input"][0]["text"]
                note("item/completed", {"item": {"type": "agentMessage", "id": "m2", "text": "Heard: " + text}})
                request_id += 1
                waiting_tool = request_id
                send({"id": request_id, "method": "item/tool/call",
                      "params": {"threadId": thread, "callId": "call-1", "tool": "report", "arguments": {"text": "All done."}}})
            elif method == "windowsSandbox/readiness":
                state = os.path.join(here, "windows-sandbox")
                status = open(state).read().strip() if os.path.exists(state) else "notConfigured"
                send({"id": mid, "result": {"status": status}})
            elif method == "windowsSandbox/setupStart":
                send({"id": mid, "result": {"started": True}})
                if os.path.exists(os.path.join(here, "windows-setup-fails")):
                    note("windowsSandbox/setupCompleted",
                         {"mode": params["mode"], "success": False, "error": "The Windows prompt was declined."})
                else:
                    with open(os.path.join(here, "windows-sandbox"), "w") as f:
                        f.write("ready")
                    note("windowsSandbox/setupCompleted", {"mode": params["mode"], "success": True, "error": None})
            elif method == "turn/interrupt":
                send({"id": mid, "result": {}})
                note("turn/completed", {"turn": {"id": "turn-%d" % turns, "status": "interrupted"}})
                sys.exit(0)
            else:
                send({"id": mid, "error": {"code": -32601, "message": "unknown " + method}})
        """#

    /// Writes the stand-in into a new folder and returns the program's path.
    static func install(in folder: URL) throws -> URL {
        let program = folder.appendingPathComponent("codex")
        try TestSupport.writeProgram(script, to: program)
        return program
    }

    /// Every message the stand-in was sent, in order.
    static func received(in folder: URL) throws -> [[String: Any]] {
        let url = folder.appendingPathComponent("received.jsonl")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }
}

@Suite(.serialized, .removesItsFolders)
struct CodexBackendTests {
    let folder: URL
    let program: URL
    let backend: CodexAppServerBackend

    init() throws {
        folder = try TestSupport.temporaryFolder()
        program = try FakeCodex.install(in: folder)
        let signIn = folder.appendingPathComponent("user-codex")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        try Data("{\"tokens\":\"secret\"}".utf8).write(to: signIn.appendingPathComponent("auth.json"))
        backend = CodexAppServerBackend(
            locator: ProgramLocator(
                program: "codex", explicitPath: program.path,
                environment: ["CODEX_HOME": signIn.path, "CODEX_API_KEY": "leaked", "PATH": "/usr/bin:/bin"],
                homeDirectory: folder),
            homesFolder: folder.appendingPathComponent("homes"))
    }

    private func persona(_ id: PersonaID) throws -> CourtDefinition.Persona {
        try #require(TestSupport.court().persona(id))
    }

    private func request(_ id: PersonaID, _ message: String, resuming: String? = nil) throws -> SessionRequest {
        SessionRequest(persona: try persona(id), message: message, folder: folder, resumeSessionID: resuming, account: .ordinary(.codex))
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

    @Test func aSignedInCodexIsReady() async throws {
        let readiness = await backend.checkReadiness(account: .ordinary(.codex))
        #expect(readiness == .ready(version: "0.166.0", path: program.path))
    }

    @Test func aSessionStreamsTakesSteeringAndCallsTheCourtsTools() async throws {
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

        // Started in a confined sandbox, with SENAPATI's tools and no others.
        let started = try #require(events.compactMap { event -> (String, [String], Bool)? in
            if case .started(let id, let tools, let sandboxed) = event { return (id, tools, sandboxed) }
            return nil
        }.first)
        #expect(started.0 == "thr-1")
        #expect(Set(started.1) == ["shell", "apply_patch", "report", "ask", "propose", "github"])
        #expect(started.2)
        #expect(events.contains(.toolUsed(.orchestrator, tool: "shell", detail: "ls -la")))
        #expect(events.contains(.said(.orchestrator, text: "Heard: Then report.")))
        #expect(events.contains { if case .roomObserved(let room) = $0 { abs(room.remaining - 0.3) < 0.0001 } else { false } })
        #expect(events.contains { if case .toolRefused = $0 { true } else { false } })
        #expect(events.filter { $0 == .inputAcknowledged }.count == 2)
        #expect(events.contains(.turnResult(text: "Reported.", isError: false)))
        #expect(events.last == .ended(exitCode: 0, errorOutput: ""))

        let received = try FakeCodex.received(in: folder)
        let methods = received.compactMap { $0["method"] as? String }
        #expect(
            methods == [
                "initialize", "initialized", "skills/list", "skills/config/write", "skills/list", "thread/start",
                "turn/start", "turn/steer",
            ])
        // The approval was declined and the tool call answered.
        let answers = received.filter { $0["method"] == nil }
        #expect(answers.contains { ($0["result"] as? [String: Any])?["decision"] as? String == "decline" })
        #expect(answers.contains { ($0["result"] as? [String: Any])?["success"] as? Bool == true })

        // The persona's instructions and the court's tools go in thread/start.
        let start = try #require(received.first { $0["method"] as? String == "thread/start" }?["params"] as? [String: Any])
        #expect(start["sandbox"] as? String == "workspace-write")
        #expect(start["approvalPolicy"] as? String == "never")
        #expect((start["developerInstructions"] as? String)?.isEmpty == false)
        #expect((start["dynamicTools"] as? [[String: Any]])?.map { $0["name"] as? String } == ["report", "ask", "propose", "github"])

        // Run in an app-owned CODEX_HOME linked to the user's sign-in, with no API key.
        let environment = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("env.json"))) as? [String: Any])
        let home = try #require(environment["CODEX_HOME"] as? String)
        #expect(home.hasPrefix(folder.appendingPathComponent("homes").path))
        #expect(environment["CODEX_API_KEY"] is NSNull)
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: home + "/auth.json")
        #expect(link == folder.appendingPathComponent("user-codex/auth.json").path)
    }

    @Test func aSessionResumesItsThread() async throws {
        let events = try await collect(backend.run(request(.acharya, "Where were we?", resuming: "thr-7")))
        #expect(events.contains { if case .started("thr-7", _, true) = $0 { true } else { false } })
        #expect(events.contains(.said(.orchestrator, text: "Hello again: Where were we?")))
        let resume = try #require(
            FakeCodex.received(in: folder).first { $0["method"] as? String == "thread/resume" }?["params"] as? [String: Any])
        #expect(resume["threadId"] as? String == "thr-7")
        #expect(resume["sandbox"] as? String == "read-only")
        #expect(resume["dynamicTools"] == nil)
    }

    @Test func aLostThreadIsReportedAsALostConversation() async throws {
        let events = try await collect(backend.run(request(.acharya, "Hello?", resuming: "thr-gone")))
        #expect(events.contains(.conversationLost))
        #expect(!events.contains { if case .started = $0 { true } else { false } })
    }

    @Test func stoppingInterruptsTheTurnAndEndsTheSession() async throws {
        let run = try backend.run(request(.senapati, "Please wait"))
        let events = try await collect(run) { event in
            if case .toolStarted = event { run.stop() }
        }
        #expect(events.contains { if case .ended = $0 { true } else { false } })
        #expect(try FakeCodex.received(in: folder).contains { $0["method"] as? String == "turn/interrupt" })
    }

    // MARK: - What each persona is given

    @Test func eachPersonaGetsOnlyTheToolsAndSandboxItsAbilitiesNeed() throws {
        let mantri = try persona(.mantri), acharya = try persona(.acharya), senapati = try persona(.senapati)
        #expect(CodexAppServerBackend.codexTools(for: mantri).isEmpty)
        #expect(CodexAppServerBackend.codexTools(for: acharya) == ["shell", "web_search"])
        #expect(CodexAppServerBackend.codexTools(for: senapati) == ["shell", "apply_patch"])

        let none = CodexAppServerBackend.configuration(for: mantri)
        #expect((none["features"] as? [String: Bool]) == ["shell_tool": false, "unified_exec": false])
        #expect(none["include_apply_patch_tool"] as? Bool == false)
        #expect(none["web_search"] as? String == "disabled")
        #expect(CodexAppServerBackend.configuration(for: acharya)["web_search"] as? String == "live")

        #expect(CodexAppServerBackend.sandbox(for: mantri).asked == "read-only")
        #expect(CodexAppServerBackend.sandbox(for: acharya).asked == "read-only")
        #expect(CodexAppServerBackend.sandbox(for: senapati).asked == "workspace-write")
    }

    @Test func theModelRecordedForAStepIsTheOneTheThreadStartsOn() throws {
        var named = try request(.senapati, "Build it")
        named.persona.models[.codex] = "gpt-5.5"
        var unnamed = named
        unnamed.persona.models[.codex] = nil
        let overridden = CodexAppServerBackend(locator: ProgramLocator(program: "codex"), homesFolder: folder, modelOverride: "gpt-mini")
        for request in [named, unnamed] {
            #expect(
                backend.modelInUse(for: request) == CodexAppServerBackend.threadParameters(for: request)["model"] as? String)
            #expect(
                overridden.modelInUse(for: request)
                    == CodexAppServerBackend.threadParameters(for: request, modelOverride: "gpt-mini")["model"] as? String)
        }
        #expect(backend.modelInUse(for: named) == "gpt-5.5")
        // No model named: Codex chooses the account's default, which the court learns from Codex.
        #expect(backend.modelInUse(for: unnamed) == nil)
        #expect(overridden.modelInUse(for: unnamed) == "gpt-mini")
    }

    @Test func aSandboxThatReachesBeyondTheFolderIsNotConfined() throws {
        let senapati = try persona(.senapati)
        func result(_ sandbox: [String: Any], policy: String = "never") -> [String: Any] {
            ["approvalPolicy": policy, "sandbox": sandbox]
        }
        let good: [String: Any] = ["type": "workspaceWrite", "writableRoots": [], "networkAccess": false]
        #expect(CodexAppServerBackend.isConfined(result(good), for: senapati))
        #expect(!CodexAppServerBackend.isConfined(result(good, policy: "onRequest"), for: senapati))
        #expect(!CodexAppServerBackend.isConfined(result(["type": "dangerFullAccess"]), for: senapati))
        #expect(!CodexAppServerBackend.isConfined(result(good.merging(["writableRoots": ["/"]]) { $1 }), for: senapati))
        #expect(!CodexAppServerBackend.isConfined(result(good.merging(["networkAccess": true]) { $1 }), for: senapati))
        #expect(!CodexAppServerBackend.isConfined(result(good), for: try persona(.acharya)))
    }
}

/// The app-owned Codex folder for an account.
@Suite(.removesItsFolders) struct CodexHomeTests {
    @Test func theHomeLinksToTheSignInAndTakesBackARefreshedCopy() throws {
        let folder = try TestSupport.temporaryFolder()
        let signIn = folder.appendingPathComponent("sign-in")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        let source = signIn.appendingPathComponent("auth.json")
        try Data("old".utf8).write(to: source)
        let account = BackendAccount(id: "codex:abc", backend: .codex, label: "Work", configDirectory: signIn)
        let home = CodexHome.forAccount(account, under: folder.appendingPathComponent("homes"), environment: [:], homeDirectory: folder)
        #expect(home.prepare())
        let auth = home.folder.appendingPathComponent("auth.json")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: auth.path) == source.path)
        let config = try String(contentsOf: home.folder.appendingPathComponent("config.toml"), encoding: .utf8)
        #expect(config.contains("project_doc_max_bytes = 0"))
        #expect(config.contains("[skills.bundled]"))
        // Codex's newer models start helpers unless agents are off too; the `multi_agent` feature does not stop them.
        #expect(config.contains("\n[agents]\nenabled = false\n"))

        // A refresh that wrote a file in place of the link is copied back to the sign-in.
        try FileManager.default.removeItem(at: auth)
        try Data("refreshed".utf8).write(to: auth)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: auth.path)
        home.relink()
        #expect(try String(contentsOf: source, encoding: .utf8) == "refreshed")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: auth.path) == source.path)
    }

    @Test func theOrdinaryAccountUsesTheUsersCodexFolder() throws {
        let folder = try TestSupport.temporaryFolder()
        let home = CodexHome.forAccount(.ordinary(.codex), under: folder, environment: [:], homeDirectory: folder)
        #expect(home.signInFolder.path == folder.appendingPathComponent(".codex").path)
        let set = CodexHome.forAccount(.ordinary(.codex), under: folder, environment: ["CODEX_HOME": "/elsewhere"], homeDirectory: folder)
        #expect(set.signInFolder.path == "/elsewhere")
    }
}

/// Codex's notifications, as recorded from live runs, turned into session events.
@Suite(.removesItsFolders) struct CodexEventParserTests {
    @Test func commandsEditsAndMessagesBecomeSessionEvents() {
        var parser = CodexEventParser()
        let command: [String: Any] = ["type": "commandExecution", "id": "c", "command": "/bin/zsh -lc 'echo hi > /etc/x'"]
        #expect(parser.parse(method: "item/started", params: ["item": command]).first == .toolUsed(.orchestrator, tool: "shell", detail: "echo hi > /etc/x"))
        let refused = parser.parse(method: "item/completed", params: ["item": command.merging(["status": "failed", "exitCode": 1]) { $1 }])
        #expect(refused.contains { if case .toolRefused = $0 { true } else { false } })
        let patch: [String: Any] = ["type": "fileChange", "id": "f", "changes": [["path": "/work/a.txt"]]]
        #expect(parser.parse(method: "item/started", params: ["item": patch]).contains { if case .toolUsed(_, "apply_patch", _) = $0 { true } else { false } })
        #expect(parser.parse(method: "item/completed", params: ["item": ["type": "agentMessage", "text": "Done."]]) == [.said(.orchestrator, text: "Done.")])
        #expect(parser.parse(method: "turn/completed", params: ["turn": ["status": "completed"]]) == [.turnResult(text: "Done.", isError: false)])
    }

    @Test func aMessageIsSeenAsItIsWrittenAndThenWhole() {
        var parser = CodexEventParser()
        func delta(_ item: String, _ piece: String) -> [SessionEvent] {
            parser.parse(method: "item/agentMessage/delta", params: ["itemId": item, "delta": piece, "threadId": "t", "turnId": "u"])
        }
        #expect(delta("m1", "\n") == [.heartbeat])
        #expect(delta("m1", "Looking") == [.saying(.orchestrator, text: "Looking")])
        #expect(delta("m1", " at it") == [.saying(.orchestrator, text: "Looking at it")])
        #expect(
            parser.parse(method: "item/completed", params: ["item": ["type": "agentMessage", "id": "m1", "text": "Looking at it."]])
                == [.said(.orchestrator, text: "Looking at it.")])
        // The next message is its own.
        #expect(delta("m2", "Done") == [.saying(.orchestrator, text: "Done")])
        // A turn that ends part-way through a message leaves nothing to add to.
        _ = parser.parse(method: "turn/completed", params: ["turn": ["status": "interrupted"]])
        #expect(delta("m2", " now") == [.saying(.orchestrator, text: "now")])
    }

    @Test func theShellCodexWrapsACommandInIsTakenOff() {
        #expect(CodexEventParser.command("/bin/zsh -lc 'ls -la'") == "ls -la")
        #expect(CodexEventParser.command("/bin/zsh -lc \"sed -n '1,160p' calc.py\"") == "sed -n '1,160p' calc.py")
        #expect(CodexEventParser.command("/bin/zsh -lc \"echo \\\"hi\\\"\"") == "echo \"hi\"")
        #expect(CodexEventParser.command("git status") == "git status")
    }

    @Test func aCommandIsKeptWhole() {
        let script = "cat > a.sh <<EOF\necho " + String(repeating: "word ", count: 100) + "end\nEOF"
        #expect(CodexEventParser.command("/bin/zsh -lc '\(script)'") == script)
        #expect(CodexEventParser.command("/bin/zsh -lc \"\(script)\"") == script)
        #expect(CodexEventParser.command(script) == script)
    }

    @Test func aFailedTurnCarriesCodexsError() {
        var parser = CodexEventParser()
        _ = parser.parse(method: "error", params: ["error": ["message": "usage limit reached"], "willRetry": false])
        let events = parser.parse(method: "turn/completed", params: ["turn": ["status": "failed", "error": ["message": "usage limit reached"]]])
        #expect(events.count == 1)
        guard case .turnResult(let text, true) = events[0] else { Issue.record("not an error"); return }
        #expect(text.contains("usage limit reached"))
    }

    @Test func rateLimitsBecomeAnAccountsRoom() {
        let room = CodexEventParser.room(from: ["primary": ["usedPercent": 42, "resetsAt": 1_800_000_000], "secondary": ["usedPercent": 9]])
        #expect(abs((room?.remaining ?? 0) - 0.58) < 0.0001)
        #expect(room?.resetsAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(room?.limitReached == false)
        let reached = CodexEventParser.room(from: ["primary": ["usedPercent": 100], "rateLimitReachedType": "primary"])
        #expect(reached?.limitReached == true)
    }
}

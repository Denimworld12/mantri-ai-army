import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A stand-in for `claude`, written in Python, that speaks stream-json the
/// way CLI 2.1.348 does. Each session started as a persona plays the next
/// step planned for it, and writes what it was started with to `calls.jsonl`.
///
/// An account named in the `signed-out` folder answers as the real CLI does
/// with nobody signed in, whatever was planned; the plan is kept for later.
/// A step with `limited` reports the account's limit reached until that
/// time, as the CLI's `rate_limit_event` does, and fails as the refusal does.
/// With an `unconfined` file beside it, every session says its sandbox is
/// off, as the real CLI does on Linux without bubblewrap and socat. A step
/// with `wait` writes the session's process id to `waiting-<agent>` and
/// then waits that many seconds, as a long command would.
/// A step with `linger` starts `sleep 61` under the session, and a shell in
/// a group of its own that leaves `sleep 62` running in the background once
/// a file named `released` is in its folder; then waits until it is stopped.
///
/// A persona named in the `no-sandbox` folder runs where the sandbox cannot
/// be applied: asked to fail without it, it refuses to start, as the real
/// CLI does, saying so on standard error or, with `stdout` in the file, as
/// an error result; otherwise it starts with its commands unconfined. With
/// `after-start` in the file, the sandbox is there when the session starts
/// and gone just after, and the session ends saying so.
///
/// A step with `hold` stays at work until it is stopped, whatever its input
/// does, for up to a minute, and leaves `held-<process id>` behind.
struct FakeClaude {
    let folder: URL
    let backend: ClaudeCLIBackend

    static let script = #"""
        #!/usr/bin/env python3
        import json, os, sys, time, uuid
        here = os.path.dirname(os.path.abspath(__file__))
        args = sys.argv[1:]
        account = os.path.basename(os.environ.get("CLAUDE_CONFIG_DIR", "ordinary"))
        signed_out = os.path.exists(os.path.join(here, "signed-out", account))
        if args == ["--version"]:
            print("2.1.348 (Claude Code)"); sys.exit(0)
        if args[:2] == ["auth", "status"]:
            print(json.dumps({"loggedIn": not signed_out})); sys.exit(1 if signed_out else 0)
        def option(name):
            return args[args.index(name) + 1] if name in args else None
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
        def read(kind):
            for raw in sys.stdin:
                msg = json.loads(raw)
                if msg.get("type") == kind: return msg
            sys.exit(0)
        agent, resumed = option("--agent"), option("--resume")
        session = resumed or str(uuid.uuid4())
        mark = os.path.join(here, "no-sandbox", agent)
        mode = open(mark).read().strip() if os.path.exists(mark) else None
        no_sandbox = mode is not None and mode != "after-start"
        if no_sandbox and json.loads(option("--settings"))["sandbox"].get("failIfUnavailable"):
            with open(os.path.join(here, "calls.jsonl"), "a") as f:
                f.write(json.dumps({"agent": agent, "resume": resumed, "session": session, "account": account,
                                    "message": "", "refused": True}) + "\n")
            refusal = "Refusing to start without a working sandbox (see sandbox.failIfUnavailable)."
            if mode == "stdout":
                send({"type": "result", "subtype": "error_during_execution", "is_error": True, "result": refusal})
            else:
                sys.stderr.write("Warning: something else first.\n" + refusal + "\n")
            sys.exit(1)
        message = read("user")["message"]
        with open(os.path.join(here, "calls.jsonl"), "a") as f:
            f.write(json.dumps({"agent": agent, "resume": resumed, "session": session, "account": account,
                                "message": message["content"][0]["text"]}) + "\n")
        sandboxed = not no_sandbox and not os.path.exists(os.path.join(here, "unconfined"))
        send({"type": "system", "subtype": "init", "session_id": session, "sandbox_enabled": sandboxed,
              "tools": [t for t in option("--allowedTools").split(",") if t]})
        send({"type": "user", "message": message, "isReplay": True})
        if mode == "after-start":
            sys.stderr.write("Sandbox is required (sandbox.failIfUnavailable) and stopped being available in this session.\n")
            sys.exit(1)
        def fail(text, error="server_error", api_error=None, status=None):
            send({"type": "assistant", "message": {"role": "assistant", "model": "<synthetic>", "content": [{"type": "text", "text": text}]},
                  "error": error, "is_api_error_message": True, "api_error": api_error})
            send({"type": "result", "subtype": "success", "is_error": True, "result": text, "api_error": api_error,
                  "api_error_status": status, "terminal_reason": "api_error"})
            sys.exit(1)
        if signed_out:
            fail("Not logged in · Please run /login", "authentication_failed", "no_credential")
        plan = os.path.join(here, "plan-" + agent)
        steps = open(plan).read().splitlines() if os.path.exists(plan) else []
        step = json.loads(steps[0]) if steps else {"say": "Nothing was planned."}
        with open(plan, "w") as f: f.write("\n".join(steps[1:]))
        if "wait" in step:
            with open(os.path.join(here, "waiting-" + agent), "w") as f: f.write(str(os.getpid()))
            import time; time.sleep(step["wait"])
        def call(tool, arguments):
            rid = str(uuid.uuid4())
            send({"type": "control_request", "request_id": rid, "request": {"subtype": "mcp_message", "server_name": "court",
                  "message": {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments}}}})
            while read("control_response")["response"]["request_id"] != rid: pass
        if "linger" in step:
            # A command left at work, and a shell in a group of its own that starts `sleep 62` in the
            # background and ends once a file named `released` is in its folder, leaving it running.
            import subprocess
            null = open(os.devnull, "r+")
            subprocess.Popen(["/bin/sleep", "61"], stdin=null, stdout=null, stderr=null)
            subprocess.Popen(
                ["/bin/sh", "-c", "/bin/sleep 62 & while [ ! -e released ]; do /bin/sleep 0.1; done"],
                stdin=null, stdout=null, stderr=null, start_new_session=True)
            for raw in sys.stdin: pass
            sys.exit(0)
        for member in step.get("delegate", []):
            call("delegate", {"to": member, "summary": "Work for " + member, "brief": "Do the work."})
        if "ask" in step:
            call("ask", {"title": step["ask"], "questions": [{"question": "Which?", "options": ["A", "B"]}]})
        if "report" in step: call("report", {"result": step["report"]})
        if "limited" in step:
            reset = step["limited"]
            send({"type": "rate_limit_event", "rate_limit_info": {"status": "rejected", "resetsAt": reset,
                  "unifiedWindows": {"five_hour": {"utilization": 1.0, "resetsAt": reset}}}})
            fail("Claude AI usage limit reached", "rate_limit")
        if step.get("hold"):
            open(os.path.join(here, "held-%d" % os.getpid()), "w").close()
            end = time.time() + 60
            while time.time() < end: time.sleep(0.1)
            sys.exit(0)
        if "error" in step: fail(step["error"], *step.get("as", []))
        text = step.get("say", "Handed back.")
        send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}})
        send({"type": "result", "subtype": "success", "is_error": False, "result": text})
        """#

    init() throws {
        folder = try TestSupport.temporaryFolder()
        let program = folder.appendingPathComponent("claude")
        try TestSupport.writeProgram(Self.script, to: program)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("signed-out"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("no-sandbox"), withIntermediateDirectories: true)
        backend = ClaudeCLIBackend(
            locator: ClaudeLocator(explicitPath: program.path, environment: ["PATH": "/usr/bin:/bin"], homeDirectory: folder))
    }

    /// What the sessions started as `persona` do, one after another.
    func plan(_ persona: PersonaID, _ steps: [[String: Any]]) throws {
        let lines = try steps.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try lines.joined(separator: "\n").write(
            to: folder.appendingPathComponent("plan-\(persona.rawValue)"), atomically: true, encoding: .utf8)
    }

    /// Signs an account in or out: the ordinary one, or an added one by its folder's name.
    func setSignedIn(_ signedIn: Bool, account: String = "ordinary") {
        let mark = folder.appendingPathComponent("signed-out/\(account)")
        if signedIn {
            try? FileManager.default.removeItem(at: mark)
        } else {
            FileManager.default.createFile(atPath: mark.path, contents: nil)
        }
    }

    /// Makes the persona's sessions run where the sandbox cannot be applied.
    /// `mode` is "" (refused on standard error), "stdout" or "after-start": see the script.
    func withoutSandbox(_ persona: PersonaID, _ mode: String = "") {
        FileManager.default.createFile(
            atPath: folder.appendingPathComponent("no-sandbox/\(persona.rawValue)").path, contents: Data(mode.utf8))
    }

    struct Call: Decodable {
        var agent: String
        var resume: String?
        var session: String
        var account: String
        var message: String
        /// Refused to start for want of the sandbox.
        var refused: Bool?
    }

    /// Every session started so far, or those of one persona, in order.
    func calls(of persona: PersonaID? = nil) throws -> [Call] {
        let url = folder.appendingPathComponent("calls.jsonl")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(Call.self, from: Data($0.utf8)) }
            .filter { persona == nil || $0.agent == persona?.rawValue }
    }
}

/// Four ways work goes wrong, reproduced against the stand-in `claude`.
@Suite(.removesItsFolders) struct FailureReproductionTests {
    let fixture: CourtFixture
    let claude: FakeClaude

    static let unreachable = "API Error: Unable to connect to API (ConnectionRefused)"

    init() throws {
        fixture = try CourtFixture()
        claude = try FakeClaude()
    }

    private func readyCore(retries: [TimeInterval] = [0.05, 0.05, 0.05]) async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(
            in: fixture.records, backend: claude.backend, notifier: fixture.notifier, turnRetryDelays: retries)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        return (core, log)
    }

    /// Waits for the order with this text to end, however it does.
    private func ended(_ text: String, _ log: EventLog) async throws -> Order {
        try await log.first { event in
            if case .orderChanged(let order) = event, order.text == text, order.status != .running { return order }
            return nil
        }
    }

    // MARK: #50

    @Test func aMembersPassingErrorIsTriedAgainInItsOwnConversation() async throws {
        let (core, log) = try await readyCore()
        try claude.plan(.mantri, [["delegate": ["acharya", "senapati"], "say": "At work."], ["say": "Heard one."], ["say": "Heard both."]])
        try claude.plan(.acharya, [["error": Self.unreachable], ["report": "The plan."]])
        try claude.plan(.senapati, [["error": Self.unreachable], ["error": "API Error: Connection error."], ["report": "Built."]])
        await core.send(.issueOrder(text: "Plan and build"))

        #expect(try await ended("Plan and build", log).status == .reported)
        let tasks = try #require(try await log.snapshot(from: core).orders.first?.delegations)
        #expect(tasks.map(\.status) == [.completed, .completed])
        #expect(Set(tasks.map(\.result)) == ["The plan.", "Built."])
        let acharya = try claude.calls(of: .acharya)
        #expect(acharya.map(\.resume) == [nil, acharya[0].session])
        let senapati = try claude.calls(of: .senapati)
        #expect(senapati.map(\.resume) == [nil, senapati[0].session, senapati[0].session])
        // MANTRI never hears of an error that passed.
        #expect(try claude.calls(of: .mantri).allSatisfy { !$0.message.contains("did not finish") })
    }

    @Test func aMemberWhoseErrorDoesNotPassIsHeldOnceTheTriesRunOut() async throws {
        let (core, log) = try await readyCore(retries: [0.05, 0.05])
        try claude.plan(.mantri, [["delegate": ["acharya"], "say": "At work."], ["say": "It failed."]])
        try claude.plan(.acharya, [["error": "API Error: 1"], ["error": "API Error: 2"], ["error": "API Error: 3"], ["report": "Too late."]])
        await core.send(.issueOrder(text: "Plan"))

        // Held for the King once the tries are used, naming what the real CLI said last.
        let stuck = try await log.first { event -> StuckTask? in
            if case .stuckTasksChanged(let stuck) = event { return stuck.first }
            return nil
        }
        #expect(stuck.why == .refused)
        #expect(stuck.tries == 3)
        #expect(stuck.lastError == "API Error: 3")
        await core.send(.stopTask(delegationID: stuck.delegationID))
        #expect(try await ended("Plan", log).status == .reported)
        #expect(try claude.calls(of: .acharya).count == 3)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.status == .stopped)
        #expect(task.result?.hasSuffix("answered every try with an error: API Error: 3.") == true)
        #expect(try claude.calls(of: .mantri).last?.message.contains("did not finish") == true)
    }

    // MARK: #52

    @Test func anOrderAfterTheSignInEndsIsNotTriedAgainAndCheckAgainRecovers() async throws {
        let (core, log) = try await readyCore()
        claude.setSignedIn(false)
        await core.send(.issueOrder(text: "First"))

        let failed = try await ended("First", log)
        #expect(failed.status == .failed)
        #expect(failed.failure?.contains("claude auth login") == true)
        #expect(failed.failure?.contains("/login") == false)
        #expect(try claude.calls().count == 1)
        let snapshot = try await log.snapshot(from: core)
        guard case .notSignedIn = snapshot.readiness else { Issue.record("still \(snapshot.readiness)"); return }
        guard case .notSignedIn = snapshot.backends.first?.accounts.first?.readiness else { Issue.record("the account is still ready"); return }

        claude.setSignedIn(true)
        try claude.plan(.mantri, [["say": "My King, done."]])
        await core.send(.checkBackendsAgain)
        await core.send(.issueOrder(text: "Second"))
        #expect(try await ended("Second", log).status == .reported)
    }

    @Test func theOrderCommandEndsWhenTheSignInEndsJustAfterATaskHandsBack() async throws {
        try claude.plan(.mantri, [["delegate": ["senapati"], "say": "At work."]])
        try claude.plan(
            .senapati,
            [["report": "Built.", "error": "Not logged in · Please run /login", "as": ["authentication_failed", "no_credential"]]])

        let errors = claude.folder.appendingPathComponent("errors.txt")
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        let process = Process()
        process.executableURL = TestSupport.courtCommand
        process.arguments = ["order", "--workspace", fixture.workspace.path, "Build"]
        process.environment = [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
            "HOME": claude.folder.path,
            "MANTRI_DATA_DIR": fixture.records.path,
            "MANTRI_CLAUDE_PATH": claude.folder.appendingPathComponent("claude").path,
            "MANTRI_CODEX_PATH": claude.folder.appendingPathComponent("no-codex").path,
            "MANTRI_CONTEXT_MODE": "off",
            // The task is SENAPATI's: on a busy machine (a CI runner) it would wait for room and never end.
            "MANTRI_WAIT_FOR_ROOM": "off",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: errors)
        try Spawning.run(process)
        defer { if process.isRunning { process.terminate() } }
        try await TestSupport.eventually { !process.isRunning }

        #expect(process.terminationStatus == 2)
        #expect(try String(contentsOf: errors, encoding: .utf8).contains("The order is on record and is taken up once you have signed in."))
        let order = try #require(try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).loadRecords().first)
        #expect(order.order.status == .running)
        #expect(order.delegations.map(\.status) == [.completed])
    }

    // MARK: Claude Code refuses to start without its sandbox

    static let refusal = "Refusing to start without a working sandbox (see sandbox.failIfUnavailable)."
    static let refusedFailure = "\(CourtCore.unconfinedFailure) Claude Code said: \(refusal)"

    /// Claude Code may say it refuses on standard error or as an error result.
    @Test(arguments: ["", "stdout"])
    func mantriRefusedForWantOfTheSandboxStopsTheOrderForSafetyWithoutTryingAgain(_ mode: String) async throws {
        let (core, log) = try await readyCore()
        claude.withoutSandbox(.mantri, mode)
        try claude.plan(.mantri, [["say": "Unconfined."]])
        await core.send(.issueOrder(text: "Think"))

        let failed = try await ended("Think", log)
        #expect(failed.status == .failed)
        #expect(failed.failure == Self.refusedFailure)
        #expect(try claude.calls(of: .mantri).map(\.refused) == [true])
    }

    /// Only a session that never started is taken to have been refused.
    @Test func aSandboxLostAfterTheSessionStartedIsNotTakenForARefusal() async throws {
        let (core, log) = try await readyCore(retries: [0.05])
        claude.withoutSandbox(.mantri, "after-start")
        try claude.plan(.mantri, [["say": "Unconfined."], ["say": "Unconfined."]])
        await core.send(.issueOrder(text: "Think"))

        let failed = try await ended("Think", log)
        #expect(failed.status == .failed)
        #expect(failed.failure?.contains("stopped being available in this session") == true)
        #expect(failed.failure?.hasPrefix(CourtCore.unconfinedFailure) == false)
        #expect(try claude.calls(of: .mantri).count == 2)
    }

    @Test func aMemberRefusedForWantOfTheSandboxFailsForSafetyAndMantriIsTold() async throws {
        let (core, log) = try await readyCore()
        claude.withoutSandbox(.senapati)
        try claude.plan(.mantri, [["delegate": ["senapati"], "say": "At work."], ["say": "It was stopped."]])
        try claude.plan(.senapati, [["report": "Built unconfined."]])
        await core.send(.issueOrder(text: "Build"))

        #expect(try await ended("Build", log).status == .reported)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.status == .failed)
        #expect(task.result == Self.refusedFailure)
        #expect(try claude.calls(of: .senapati).map(\.refused) == [true])
        #expect(try claude.calls(of: .mantri).last?.message.contains(CourtCore.unconfinedFailure) == true)
    }

    // MARK: #57

    @Test func anOrderInAFolderThatWasMovedIsRefusedAtOnce() async throws {
        let (core, log) = try await readyCore()
        try FileManager.default.moveItem(at: fixture.workspace, to: fixture.records.appendingPathComponent("moved"))
        await core.send(.issueOrder(text: "Think"))

        let refusal = try await log.first { event -> [String]? in
            if case .orderRefused(let text, let reason) = event { return [text, reason] }
            return nil
        }
        #expect(refusal == ["Think", "The working folder is no longer at \(fixture.workspace.path). Choose it again."])
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.isEmpty)
        #expect(snapshot.workspacePath == nil)
        #expect(try claude.calls().isEmpty)
    }

    // MARK: #58

    @Test func aFailedOrderPostsOneNotificationAndAStoppedOneNone() async throws {
        let (core, log) = try await readyCore(retries: [0.05])
        try claude.plan(.mantri, [["error": Self.unreachable], ["error": Self.unreachable]])
        await core.send(.issueOrder(text: "Think hard"))
        #expect(try await ended("Think hard", log).status == .failed)

        try await TestSupport.eventually { !fixture.notifier.posted.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.notifier.posted.count == 1)
        let posted = try #require(fixture.notifier.posted.first)
        #expect(posted.body.contains("Think hard"))
        #expect(posted.body.contains(Self.unreachable))
        // DOOT notes the post after the notifier has it: wait for the note, not a fixed time.
        try await TestSupport.eventually { await log.activity.contains { $0.persona == .doot } }

        try claude.plan(.mantri, [["error": Self.unreachable], ["error": Self.unreachable]])
        await core.send(.issueOrder(text: "Stop this"))
        let order = try await log.first { event -> Order? in
            if case .orderChanged(let order) = event, order.text == "Stop this" { return order }
            return nil
        }
        await core.send(.stopOrder(orderID: order.id))
        #expect(try await ended("Stop this", log).status == .stopped)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fixture.notifier.posted.count == 1)
    }
}

/// The same rules over scripted sessions: what happens during a wait, with
/// more than one account or tool, and at the edges of each.
@Suite(.removesItsFolders) struct FailureHandlingTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    /// How a session ends on an error that may pass.
    private let dropped: [SessionEvent] = [
        .turnResult(text: "API Error: Connection error.", isError: true), .ended(exitCode: 1, errorOutput: ""),
    ]
    /// How a session ends with nobody signed in.
    private let signedOut: [SessionEvent] = [
        .signedOut, .turnResult(text: "Not logged in · Please run /login", isError: true), .ended(exitCode: 1, errorOutput: ""),
    ]

    /// An order whose ACHARYA task has just failed and waits to be tried again.
    private func orderBetweenTries(_ core: CourtCore, _ log: EventLog) async throws -> (Order, Delegation) {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")] + dropped)
        await core.send(.issueOrder(text: "Plan"))
        let task = try await log.delegation(.running, persona: .acharya)
        try await TestSupport.eventually { await log.activity.contains { $0.text.hasPrefix("The session ended with an error") } }
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
        return (try await log.order(.running), task)
    }

    // MARK: - A member's passing error

    @Test func aTaskBetweenTriesIsShownAndCountedAsAtWork() async throws {
        let (core, log) = try await fixture.readyCore(
            turnRetryDelays: [1], taskLimits: CourtCore.TaskLimits(perOrder: 30, atOnce: 1))
        let (order, task) = try await orderBetweenTries(core, log)
        #expect(
            await log.activity.contains {
                $0.delegationID == task.id
                    && $0.text == "The session ended with an error: API Error: Connection error. Trying again in 1 seconds (1 of 1)."
                    // On its timeline the task waits in line from here, until it is tried again.
                    && $0.lane == .queued
            })
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.runningOrderIDs == [order.id])
        #expect(snapshot.personas.first { $0.persona == .acharya }?.status == .waiting)
        #expect(snapshot.personas.first { $0.persona == .mantri }?.detail == "Waiting for ACHARYA")

        // A turn of MANTRI's during the wait sees the task, and cannot start another past the limit.
        backend.script(
            .mantri,
            [
                fixture.mantriStarts, .toolCalled(callID: "s", tool: .courtStatus, arguments: [:]),
                .toolCalled(callID: "t", tool: .steer, arguments: ["task": task.id, "instruction": "Hurry."]),
            ] + fixture.delegates("d", to: "acharya", "More"))
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        await core.send(.issueOrder(text: "How goes it?"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).last?.answer(to: "d") != nil }
        let asked = try #require(backend.sessions(of: .mantri).last)
        let key = try #require(task.key)
        #expect(asked.answer(to: "s")?.text.contains("task \(task.id) (known to the King as \(key)): ACHARYA, \"Plan it\", about to be tried again after an error") == true)
        #expect(asked.answer(to: "t")?.isError == true)
        #expect(asked.answer(to: "t")?.text.contains("about to be tried again") == true)
        #expect(asked.answer(to: "d")?.text.contains("1 tasks are already at work") == true)

        // The second try goes on in the same conversation and is told why.
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 2 }
        let retried = try #require(backend.sessions(of: .acharya).last).request
        #expect(retried.resumeSessionID == "a-1")
        #expect(retried.message == CourtCore.retryMessage)
        _ = try await log.delegation(.completed, persona: .acharya)
        #expect(await log.activity.contains { $0.delegationID == task.id && $0.text == "Trying the task again." && $0.lane == .working })
    }

    @Test func stoppingTheTaskTheOrderOrTheCourtDuringAWaitTakesEffectAtOnce() async throws {
        // Each wait is far longer than the test may take.
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        let (order, task) = try await orderBetweenTries(core, log)
        backend.script(.mantri, fixture.turn(saying: "It was stopped."))
        await core.send(.stopTask(delegationID: task.id))
        #expect(try await log.delegation(.stopped).id == task.id)
        #expect(try await log.order(.reported).id == order.id)

        let second = try CourtFixture()
        let (other, otherLog) = try await second.readyCore(turnRetryDelays: [600])
        second.backend.script(.mantri, second.turn(second.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        second.backend.script(.acharya, [second.starts(.acharya, session: "a-1")] + dropped)
        await other.send(.issueOrder(text: "Plan"))
        let running = try await otherLog.order(.running)
        try await TestSupport.eventually { await otherLog.activity.contains { $0.text.hasPrefix("The session ended with an error") } }
        await other.send(.stopOrder(orderID: running.id))
        _ = try await otherLog.order(.stopped)
        #expect(second.backend.sessions(of: .acharya).count == 1)
        #expect(await other.taskRetryWaits.isEmpty)
        #expect(second.notifier.posted.isEmpty)
    }

    @Test func interruptingATaskBetweenTriesCallsOffTheNextTryUntilTheKingSaysSo() async throws {
        // The wait is far longer than the test may take.
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        let (order, task) = try await orderBetweenTries(core, log)
        await core.send(.interruptTask(delegationID: task.id))
        _ = try await log.first { event -> Delegation? in
            if case .delegationChanged(let changed) = event, changed.id == task.id, changed.interruptedAt != nil { return changed }
            return nil
        }
        #expect(await core.taskRetryWaits.isEmpty)
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])

        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.carryOnTask(delegationID: task.id))
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).map(\.request.resumeSessionID) == [nil, "a-1"])
        #expect(backend.sessions(of: .acharya).last?.request.message == CourtCore.carryOnMessage)
    }

    @Test func aTaskBetweenTriesWhenTheAppQuitsIsTakenUpAgainAtTheNextLaunch() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        _ = try await orderBetweenTries(core, log)
        let began = Date()
        #expect(await core.shutdown())
        #expect(Date().timeIntervalSince(began) < 5)

        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        let (_, reopened) = try await fixture.readyCore(turnRetryDelays: [600])
        _ = try await reopened.order(.reported)
        #expect(backend.sessions(of: .acharya).map(\.request.resumeSessionID) == [nil, "a-1"])
    }

    @Test func workThatWasHandedBackIsNeverDoneAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.02, 0.02])
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        // The connection drops just after the report was taken.
        backend.script(
            .acharya,
            [fixture.starts(.acharya, session: "a-1"), .toolCalled(callID: "r", tool: .report, arguments: ["result": "The plan."])] + dropped)
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.issueOrder(text: "Plan"))
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).count == 1)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.status) == [.completed])
    }

    @Test func aMemberThatEndsWellWithoutHandingBackOrReachesItsLimitIsNotTriedAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.02, 0.02])
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Forget") + fixture.delegates("c2", to: "acharya", "Run out"), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .turnResult(text: "Done.", isError: false), fixture.ends])
        backend.script(
            .acharya,
            [
                fixture.starts(.acharya, session: "a-2"),
                .roomObserved(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3600), limitReached: true)),
                .turnResult(text: "Claude AI usage limit reached", isError: true), .ended(exitCode: 1, errorOutput: ""),
            ])
        for _ in 1...2 { backend.script(.mantri, fixture.turn(saying: "My King, it failed.")) }
        await core.send(.issueOrder(text: "Plan"))
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).count == 2)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.status) == [.failed, .failed])
    }

    // MARK: - The sign-in ends

    /// A core with a second Claude Code account, `claude:...`, signed in or not.
    private func withSecondAccount(_ core: CourtCore) async throws -> String {
        let folder = fixture.records.appendingPathComponent("second")
        await core.send(.addAccount(backend: .claude, label: "Second", configPath: folder.path))
        let id = try #require(CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).addedAccounts().first?.id)
        // Work goes to the ordinary account first.
        backend.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        backend.setRoom(AccountRoom(remaining: 0.4, resetsAt: nil, limitReached: false), of: id)
        await core.send(.checkBackends)
        return id
    }

    @Test func anOrderAndATaskMoveToAnotherAccountWhenTheirSignInEnds() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        let second = try await withSecondAccount(core)
        // MANTRI gives out work, then its sign-in is found to have ended.
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing.") + signedOut)
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.mantri, fixture.turn(saying: "At work."))
        await core.send(.issueOrder(text: "Plan"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 && backend.sessions(of: .mantri)[1].hasEnded }
        let turns = backend.sessions(of: .mantri).map(\.request)
        #expect(turns.map(\.account.id) == ["claude:ordinary", second])
        #expect(turns[1].message.hasPrefix(HandoffBrief.marker))
        #expect(turns[1].message.contains("Any work you gave out in it still stands"))
        // One account is enough for the court to stay ready.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.readiness.isReady)
        guard case .notSignedIn = snapshot.backends[0].accounts[0].readiness else { Issue.record("not marked signed out"); return }

        // The task at work finds the same, and moves with a brief of its own.
        backend.script(.acharya, fixture.work(.acharya, session: "a-2", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        backend.sessions(of: .acharya)[0].push(signedOut)
        _ = try await log.order(.reported)
        let sessions = backend.sessions(of: .acharya).map(\.request)
        #expect(sessions.map(\.account.id) == ["claude:ordinary", second])
        #expect(sessions[1].message.hasPrefix(HandoffBrief.marker))
        #expect(sessions[1].message.hasSuffix("Plan the thing."))
        // DOOT notes the delivery once the notification is posted.
        try await fixture.delivered(log)
        #expect(fixture.notifier.posted.map(\.title) == ["Report to read · \(fixture.workspace.lastPathComponent)"])
    }

    @Test func aTaskWhoseSignInEndsWithNoOtherAccountFailsItsOrderWithTheWayToSignIn() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")] + signedOut)
        await core.send(.issueOrder(text: "Plan"))
        let failed = try await log.order(.failed)
        #expect(failed.failure?.hasPrefix("No Claude Code account is signed in. To sign in, run “") == true)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.failed])
        guard case .notSignedIn = snapshot.readiness else { Issue.record("still \(snapshot.readiness)"); return }
        try await TestSupport.eventually { !fixture.notifier.posted.isEmpty }
        #expect(fixture.notifier.posted.count == 1)
    }

    @Test func anOrderWaitingBehindOneThatFindsTheSignInGoneIsTakenUpAfterCheckAgain() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "First"))
        await core.send(.issueOrder(text: "Second"))
        backend.sessions(of: .mantri)[0].push(signedOut)
        #expect(try await log.order(.failed).text == "First")
        #expect(backend.sessions(of: .mantri).count == 1)

        backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.checkBackendsAgain)
        #expect(try await log.order(.reported).text == "Second")
    }

    @Test func aTaskOnAnotherToolThatIsSignedOutWaitsForTheKingToSignIn() async throws {
        let codex = FakeBackend(id: .codex, displayName: "Codex")
        let core = try TestSupport.core(in: fixture.records, registry: BackendRegistry([backend, codex]))
        let log = await EventLog(core)
        // Kept on its tool, so the sign-in is what it waits on.
        await core.send(.allowToolSwitching(allowed: false))
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        await core.send(.chooseBackend(persona: .acharya, backend: .codex))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        codex.script(.acharya, [fixture.starts(.acharya, session: "a-1")] + signedOut)
        await core.send(.issueOrder(text: "Plan"))
        let wait = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
        #expect(wait.backend == .codex)
        #expect(wait.persona == .acharya)
        // MANTRI is not told of a failure, and the court stays ready.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.readiness.isReady)
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running])
        #expect(backend.sessions(of: .mantri).count == 1)
    }

    /// A court on an added Claude Code account only, with Codex signed out.
    private func coreOnAnAddedAccount() async throws -> (CourtCore, EventLog) {
        let codex = FakeBackend(id: .codex, displayName: "Codex")
        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        let core = try TestSupport.core(in: fixture.records, registry: BackendRegistry([backend, codex]), turnRetryDelays: [1])
        let log = await EventLog(core)
        backend.setReadiness(.notSignedIn(version: "test", path: "/fake/claude"), of: "claude:ordinary")
        _ = try await withSecondAccount(core)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        return (core, log)
    }

    @Test func aTaskMovedToASignedOutToolDuringAWaitWaitsForThatToolsOwnSignIn() async throws {
        let (core, log) = try await coreOnAnAddedAccount()
        // Kept on the tool it was moved to, so that tool's sign-in is what it waits on.
        await core.send(.allowToolSwitching(allowed: false))
        let (_, task) = try await orderBetweenTries(core, log)
        await core.send(.chooseBackend(persona: .acharya, backend: .codex))
        let wait = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
        #expect(wait.delegationID == task.id)
        #expect(wait.backend == .codex)
        #expect(wait.accountID == "codex:ordinary")
    }

    @Test(arguments: [false, true])
    func anOrderWhoseSignInEndsNamesTheFolderOnlyOfTheToolToSignInTo(moved: Bool) async throws {
        let (core, log) = try await coreOnAnAddedAccount()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Think"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 1 }
        if moved { await core.send(.chooseBackend(persona: .mantri, backend: .codex)) }
        backend.sessions(of: .mantri)[0].push(signedOut)
        let failure = try #require(try await log.order(.failed).failure)
        #expect(failure.contains(moved ? "run “codex login”" : "run “CONFIG='"))
        #expect(failure.contains("/second' claude login”") == !moved)
    }

    /// Read off CLI 2.1.348: nobody signed in, a sign-in that ran out, one
    /// the service refuses, a wrong API key, and no network. The 403 and the
    /// last line are made up, to be near misses.
    @Test(arguments: [
        ("Not logged in · Please run /login", "authentication_failed", #""no_credential""#, "null", true),
        ("Failed to authenticate: OAuth session expired and could not be refreshed", "authentication_failed", "null", "null", true),
        ("Failed to authenticate. API Error: 401 OAuth access token is invalid.", "authentication_failed", "null", "401", true),
        ("Invalid API key · Fix external API key", "authentication_failed", "null", "401", false),
        ("Failed to authenticate. API Error: 403 Request not allowed", "authentication_failed", "null", "403", false),
        ("API Error: Connection refused (ECONNREFUSED)", "server_error", #""connection_failed""#, "null", false),
        ("The page says: Please run /login", "unknown", "null", "null", false),
    ])
    func onlyClaudesOwnWordsForAnEndedSignInAreTakenForOne(
        text: String, error: String, apiError: String, status: String, isSignedOut: Bool
    ) {
        var parser = ClaudeStreamParser()
        let said = parser.parse(
            line: Data(#"{"type":"assistant","error":"\#(error)","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#.utf8))
        // The CLI's own words about its sign-in are not put in the persona's mouth.
        #expect(said == (error == "authentication_failed" ? [.heartbeat] : [.said(.orchestrator, text: text)]))
        let ended = parser.parse(
            line: Data(#"{"type":"result","is_error":true,"result":"\#(text)","api_error":\#(apiError),"api_error_status":\#(status)}"#.utf8))
        #expect(ended == (isSignedOut ? [.signedOut] : []) + [.turnResult(text: text, isError: true)])
    }

    @Test func aPersonaThatWritesTheWordsIsNotSignedOut() {
        var parser = ClaudeStreamParser()
        let text = "Not logged in · Please run /login"
        _ = parser.parse(line: Data(#"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#.utf8))
        #expect(parser.parse(line: Data(#"{"type":"result","is_error":true,"result":"\#(text)"}"#.utf8)) == [.turnResult(text: text, isError: true)])
    }

    /// The kinds were read off Codex 0.166.0 with an empty `CODEX_HOME`.
    @Test func onlyCodexsOwnKindForARefusedSignInIsTakenForOne() {
        func ended(_ kind: Any) -> [SessionEvent] {
            var parser = CodexEventParser()
            let error: [String: Any] = ["message": "unexpected status 401 Unauthorized", "codexErrorInfo": kind]
            return parser.parse(method: "turn/completed", params: ["turn": ["status": "failed", "error": error]])
        }
        #expect(ended(["httpConnectionFailed": ["httpStatusCode": 401]]).first == .signedOut)
        #expect(ended("unauthorized").first == .signedOut)
        #expect(ended(["httpConnectionFailed": ["httpStatusCode": 503]]).count == 1)
        #expect(ended("serverOverloaded").count == 1)
        #expect(ended(NSNull()).count == 1)
    }

    // MARK: - The working folder is gone

    @Test func aFolderDeletedUnderAnOrderEndsItWithoutAnotherTry() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Think"))
        _ = try await log.order(.running)
        try FileManager.default.removeItem(at: fixture.workspace)
        // A second order is refused, and says when the folder can be chosen.
        await core.send(.issueOrder(text: "Again"))
        try await TestSupport.eventually {
            await log.notices == [
                "The working folder is no longer at \(fixture.workspace.path). Choose it again once the orders at work have ended."
            ]
        }

        backend.sessions(of: .mantri)[0].push(dropped)
        let failed = try await log.order(.failed)
        #expect(
            failed.failure
                == "The working folder is no longer at \(fixture.workspace.path). Choose it again, then give the order again.")
        #expect(backend.sessions(of: .mantri).count == 1)
    }

    @Test func aFolderDeletedWhileAFailedTurnOrTaskWaitsIsNotTriedAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [0.4])
        let (_, task) = try await orderBetweenTries(core, log)
        try FileManager.default.removeItem(at: fixture.workspace)
        #expect(try await log.delegation(.failed).id == task.id)
        #expect(try await log.order(.failed).failure?.hasPrefix("The working folder is no longer at") == true)
        #expect(backend.sessions(of: .acharya).count == 1)
        #expect(backend.sessions(of: .mantri).count == 1)
    }

    @Test func aFolderDeletedWhileTheAppWasClosedEndsTheOrderAndStartsNoneOfItsTasks() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Plan it") + fixture.delegates("c2", to: "senapati", "Build it"),
                saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Plan and build"))
        _ = try await log.delegation(.running, persona: .acharya)
        let building = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        #expect(await core.shutdown())
        try FileManager.default.removeItem(at: fixture.workspace)
        #expect(FileManager.default.fileExists(atPath: try #require(building.folder)))

        let (reopened, reopenedLog) = try await fixture.core()
        await reopened.send(.checkBackends)
        let failed = try await reopenedLog.order(.failed)
        #expect(
            failed.failure
                == "The working folder is no longer at \(fixture.workspace.path). Choose it again, then give the order again.")
        let tasks = try #require(try await reopenedLog.snapshot(from: reopened).orders.first?.delegations)
        #expect(tasks.first { $0.persona == .acharya }?.status == .failed)
        #expect(tasks.first { $0.persona == .senapati }?.status == .stopped)
        #expect(backend.sessions(of: .acharya).count == 1)
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(backend.sessions(of: .mantri).count == 1)
    }
}

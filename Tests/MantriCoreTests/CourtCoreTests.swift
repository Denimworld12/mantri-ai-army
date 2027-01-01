import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What every core test starts from: records, a working folder, a scripted
/// backend, and the fragments scripts are built from.
struct CourtFixture {
    let records: URL
    let workspace: URL
    let backend = FakeBackend()
    let notifier = FakeNotifier()

    init() throws {
        records = try TestSupport.temporaryFolder()
        workspace = try TestSupport.temporaryFolder()
    }

    var worktrees: URL { records.appendingPathComponent("worktrees") }

    /// A core over the fixture's records. A second call stands in for quitting and reopening the app.
    func core(
        stallAfter: TimeInterval = 60, shutdownTimeout: TimeInterval = 120, gitShutdownTimeout: TimeInterval = 120, git: Git = Git(),
        turnRetryDelays: [TimeInterval] = [], taskLimits: CourtCore.TaskLimits = .standard,
        newFoldersAskBeforeMerging: Bool = false,
        windowsPrograms: WindowsPrograms.Finding = .notOnWSL,
        awake: @escaping @Sendable () -> TimeInterval = CourtCore.awakeTime
    ) async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(
            in: records, backend: backend, notifier: notifier, stallAfter: stallAfter, shutdownTimeout: shutdownTimeout, gitShutdownTimeout: gitShutdownTimeout,
            git: git, turnRetryDelays: turnRetryDelays, taskLimits: taskLimits, newFoldersAskBeforeMerging: newFoldersAskBeforeMerging,
            windowsPrograms: windowsPrograms, awake: awake)
        return (core, await EventLog(core))
    }

    /// A core that has passed the first-run check and has a working folder.
    func readyCore(
        stallAfter: TimeInterval = 60, shutdownTimeout: TimeInterval = 120, gitShutdownTimeout: TimeInterval = 120, git: Git = Git(),
        turnRetryDelays: [TimeInterval] = [], taskLimits: CourtCore.TaskLimits = .standard,
        newFoldersAskBeforeMerging: Bool = false,
        windowsPrograms: WindowsPrograms.Finding = .notOnWSL,
        awake: @escaping @Sendable () -> TimeInterval = CourtCore.awakeTime
    ) async throws -> (CourtCore, EventLog) {
        let (core, log) = try await core(
            stallAfter: stallAfter, shutdownTimeout: shutdownTimeout, gitShutdownTimeout: gitShutdownTimeout, git: git,
            turnRetryDelays: turnRetryDelays, taskLimits: taskLimits, newFoldersAskBeforeMerging: newFoldersAskBeforeMerging,
            windowsPrograms: windowsPrograms, awake: awake)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: workspace.path))
        return (core, log)
    }

    // MARK: Script fragments

    static let mantriTools = ["mcp__court__delegate", "mcp__court__court_status", "mcp__court__steer"]
    static let memberTools: [PersonaID: [String]] = [
        .acharya: ["Read", "Glob", "Grep", "WebSearch", "WebFetch", "mcp__court__report"],
        .senapati: ["Read", "Glob", "Grep", "Edit", "Write", Host.claudeShellTool, "mcp__court__report"],
    ]

    let mantriStarts = SessionEvent.started(sessionID: "mantri-1", tools: CourtFixture.mantriTools, sandboxed: true)
    let ends = SessionEvent.ended(exitCode: 0, errorOutput: "")

    func starts(_ persona: PersonaID, session: String) -> SessionEvent {
        .started(sessionID: session, tools: Self.memberTools[persona] ?? [], sandboxed: true)
    }

    /// MANTRI calling `delegate`, as the stream shows it: the tool use, then the call the app answers.
    func delegates(_ callID: String, to member: String, _ summary: String, brief: String = "Do it.") -> [SessionEvent] {
        [
            .toolUsed(.orchestrator, tool: "mcp__court__delegate", detail: ""),
            .toolCalled(callID: callID, tool: .delegate, arguments: ["to": member, "summary": summary, "brief": brief]),
        ]
    }

    /// One whole turn of MANTRI's: what it does, then what it says, then the end.
    func turn(_ events: [SessionEvent] = [], saying text: String) -> [SessionEvent] {
        [mantriStarts] + events + [.said(.orchestrator, text: text), .turnResult(text: text, isError: false), ends]
    }

    /// How a court member finishes: it hands back `result`, says a last word, and its session ends.
    func reports(_ result: String, callID: String = "report") -> [SessionEvent] {
        [
            .toolCalled(callID: callID, tool: .report, arguments: ["result": result]),
            .turnResult(text: "Handed back.", isError: false),
            ends,
        ]
    }

    /// One whole task of a court member's.
    func work(_ persona: PersonaID, session: String, _ events: [SessionEvent] = [], reporting result: String) -> [SessionEvent] {
        [starts(persona, session: session)] + events + reports(result)
    }

    func write(_ text: String, to name: String, in folder: URL) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func read(_ name: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    /// Waits for DOOT's delivery note, the last thing that happens for an order.
    func delivered(_ log: EventLog) async throws {
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.persona == .doot { return true }
            return nil
        }
    }
}

@Suite(.removesItsFolders) struct CourtCoreTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
    }

    @Test func anOrderIsPlannedBuiltBroughtInReportedAndNotified() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Plan the app", brief: "Plan a to-do app."),
                saying: "My King, ACHARYA is drawing up the plan."))
        backend.script(
            .acharya,
            fixture.work(
                .acharya, session: "acharya-1",
                [.toolUsed(.orchestrator, tool: "Glob", detail: "*"), .said(.orchestrator, text: "One file will do.")],
                reporting: "The plan: one file, todo.py."))
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c2", to: "senapati", "Build the app", brief: "Build todo.py."),
                saying: "My King, SENAPATI is building it."))
        // Left open, so the test can do SENAPATI's work in the folder it was given.
        backend.script(.senapati, [fixture.starts(.senapati, session: "senapati-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, the to-do app is built."))

        await core.send(.issueOrder(text: "  Plan then build a to-do app  "))

        let building = try await log.delegation(.running, persona: .senapati)
        let folder = URL(fileURLWithPath: try #require(building.folder))
        // SENAPATI works in a copy of its own, not in the King's folder.
        #expect(folder.path == fixture.worktrees.appendingPathComponent(building.id).path)
        #expect(building.branch == "mantri/task-\(building.id)")
        try fixture.write("print('todo')", to: "todo.py", in: folder)
        #expect(fixture.read("todo.py", in: workspace) == nil)

        try await TestSupport.eventually { backend.sessions(of: .senapati).first != nil }
        let senapati = try #require(backend.sessions(of: .senapati).first)
        senapati.push(
            [
                .toolUsed(.orchestrator, tool: "Write", detail: "\(folder.path)/todo.py"),
                .toolUsed(.orchestrator, tool: "Bash", detail: "python3 /elsewhere/todo.py list"),
                .toolRefused(.orchestrator, reason: "Permission denied"),
            ] + fixture.reports("Built todo.py and ran it."))

        let order = try await log.order(.reported)
        #expect(order.text == "Plan then build a to-do app")
        #expect(order.workspacePath == workspace.path)
        try await fixture.delivered(log)

        let record = try await log.record(of: order.id, from: core)
        #expect(record.report?.text == "My King, the to-do app is built.")
        #expect(record.delegations.map(\.persona) == [.acharya, .senapati])
        #expect(record.delegations.map(\.status) == [.completed, .completed])
        // Each member's result is what it handed back, not MANTRI's retelling.
        #expect(record.delegations.map(\.result) == ["The plan: one file, todo.py.", "Built todo.py and ran it."])
        #expect(record.delegations.map(\.summary) == ["Plan the app", "Build the app"])
        #expect(record.delegations.first?.brief == "Plan a to-do app.")
        // ACHARYA reads the King's folder itself and has nothing to bring in.
        #expect(record.delegations.first?.folder == workspace.path)
        #expect(record.delegations.first?.outcome == nil)

        // The app, not SENAPATI, committed the work and brought it into the King's folder.
        #expect(record.delegations.last?.outcome?.contains("is now in the King's working folder") == true)
        #expect(fixture.read("todo.py", in: workspace) == "print('todo')")
        #expect(try Git().run(["log", "-1", "--format=%s"], in: workspace) == "Build the app")
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        func lines(_ persona: PersonaID, _ kind: ActivityKind) -> [String] {
            record.activity.filter { $0.persona == persona && $0.kind == kind }.map(\.text)
        }
        #expect(lines(.acharya, .tool) == ["Glob: *"])
        #expect(lines(.acharya, .said) == ["One file will do."])
        #expect(lines(.acharya, .assigned) == ["Plan the app"])
        // A path inside the task's folder is shown relative to it; any other path in full.
        #expect(lines(.senapati, .tool) == ["Write: todo.py", "Bash: python3 /elsewhere/todo.py list"])
        #expect(lines(.senapati, .refused) == ["Permission denied"])
        #expect(lines(.mantri, .said).last == "My King, the to-do app is built.")
        // MANTRI's own tool calls are not shown as if it had touched something.
        #expect(lines(.mantri, .tool).isEmpty)
        // Every line of a member's work says which task it belongs to.
        #expect(record.activity.filter { $0.persona == .senapati }.allSatisfy { $0.delegationID == building.id })

        #expect(
            fixture.notifier.posted == [
                .init(title: "Report to read · \(fixture.workspace.lastPathComponent)", body: "MANTRI: My King, the to-do app is built.")
            ])
        // A click on it opens this order.
        #expect(fixture.notifier.orderIDs == [order.id])

        // What each session was started with.
        let turns = backend.sessions(of: .mantri)
        #expect(turns.count == 3)
        #expect(turns[0].request.message == "Plan then build a to-do app")
        #expect(turns[0].request.folder.path == workspace.path)
        #expect(turns[0].request.resumeSessionID == nil)
        #expect(turns[0].answer(to: "c1")?.isError == false)
        #expect(turns[0].answer(to: "c1")?.text.contains("is with ACHARYA") == true)
        // Each later turn continues the same conversation and is told what came back.
        #expect(turns[1].request.resumeSessionID == "mantri-1")
        #expect(turns[1].request.message.contains("ACHARYA has handed back task \(record.delegations[0].id) (\"Plan the app\")"))
        #expect(turns[1].request.message.contains("The plan: one file, todo.py."))
        #expect(turns[1].request.message.contains("the King's order \"Plan then build a to-do app\""))
        #expect(turns[2].request.message.contains("Built todo.py and ran it."))
        #expect(turns[2].request.message.contains("is now in the King's working folder"))

        let acharya = try #require(backend.sessions(of: .acharya).first)
        #expect(acharya.request.message == "Plan a to-do app.")
        #expect(acharya.request.folder.path == workspace.path)
        #expect(acharya.request.resumeSessionID == nil)
        #expect(acharya.answer(to: "report")?.isError == false)
        // SENAPATI is told where it is, so the paths in its brief and its answer make sense.
        #expect(senapati.request.message.hasPrefix("[Court note] You are working in \(folder.path). It is your own copy of the King's working folder, \(workspace.path),"))
        #expect(senapati.request.message.hasSuffix("\n\nBuild todo.py."))
        #expect(senapati.request.folder.path == folder.path)
        // And MANTRI is told the copy is gone, in case SENAPATI's words still name it.
        #expect(turns[2].request.message.contains("at \(folder.path), which the court has now removed."))
        #expect(turns[2].request.message.contains("is the same path under \(workspace.path)."))
        #expect(!turns[1].request.message.contains("has now removed"))
    }

    @Test func anOrderMantriAnswersAloneIsReportedAtOnce() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, it is Tuesday."))
        await core.send(.issueOrder(text: "What day is it?"))

        _ = try await log.order(.reported)
        let record = try #require(try await log.snapshot(from: core).orders.first)
        #expect(record.report?.text == "My King, it is Tuesday.")
        #expect(record.delegations.isEmpty)
        #expect(backend.sessions.count == 1)
    }

    @Test func mantrisLineMovesToAnotherOrderEvenWhenItsWordsAreTheSame() async throws {
        let (core, log) = try await fixture.readyCore()
        // A turn on the next order may start with the same words as the last one:
        // the page still has to hear that the line is now on that order.
        await core.set(.mantri, .working, "Considering the order", orderID: "first")
        await core.set(.mantri, .working, "Considering the order", orderID: "second")
        await core.set(.mantri, .working, "Considering the order", orderID: "second")

        // The snapshot comes after the three calls' events, so they have all been heard by then.
        let snapshot = try await log.snapshot(from: core)
        let lines = await log.events.compactMap { event -> PersonaState? in
            if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .working { state } else { nil }
        }
        #expect(lines.map(\.orderID) == ["first", "second"])
        #expect(snapshot.personas.first { $0.persona == .mantri }?.orderID == "second")
    }

    @Test func twoTasksRunAtOnceEachInItsOwnFolderAndBothAreBroughtIn() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build the server") + fixture.delegates("c2", to: "senapati", "Build the client"),
                saying: "My King, both are under way."))
        // The second turn is left open, to be in the middle of hearing one result when the other arrives.
        backend.script(.mantri, [fixture.mantriStarts])
        backend.script(.mantri, fixture.turn(saying: "My King, the server and the client are built."))

        await core.send(.issueOrder(text: "Build both halves"))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        try await TestSupport.eventually { await log.tasksGivenOut.count == 2 }
        // Each task starts when its own folder is ready, so either may start first:
        // tell them apart by what they were given, not by order.
        let tasks = await log.tasksGivenOut
        let serverTask = try #require(tasks.first { $0.summary == "Build the server" })
        let clientTask = try #require(tasks.first { $0.summary == "Build the client" })
        let server = try #require(backend.sessions(of: .senapati).first { $0.request.folder.path == serverTask.folder })
        let client = try #require(backend.sessions(of: .senapati).first { $0.request.folder.path == clientTask.folder })

        // Two sessions alive together, confined to different folders.
        #expect(!server.hasEnded && !client.hasEnded)
        #expect(server.request.folder != client.request.folder)
        try fixture.write("server", to: "server.js", in: server.request.folder)
        try fixture.write("client", to: "client.js", in: client.request.folder)
        #expect(fixture.read("server.js", in: client.request.folder) == nil)

        // The core hears the two sessions independently, so the client's tool use is
        // sent only once the server's has been heard: it is then the latest for good.
        server.push([fixture.starts(.senapati, session: "s-server"), .toolUsed(.orchestrator, tool: "Write", detail: "server.js")])
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.text == "Write: server.js" { return true }
            return nil
        }
        client.push([fixture.starts(.senapati, session: "s-client"), .toolUsed(.orchestrator, tool: "Write", detail: "client.js")])
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .senapati,
                state.detail == "2 tasks at work. Latest: Write: client.js"
            {
                return true
            }
            return nil
        }
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .waiting { return true }
            return nil
        }

        var snapshot = try await log.snapshot(from: core)
        func state(_ persona: PersonaID) -> PersonaState? { snapshot.personas.first { $0.persona == persona } }
        #expect(state(.senapati)?.status == .working)
        #expect(state(.senapati)?.detail == "2 tasks at work. Latest: Write: client.js")
        // SARATHI watches every session, not one.
        #expect(state(.sarathi)?.detail == "Watching: SENAPATI ×2 at work")
        #expect(state(.mantri)?.detail == "Waiting for SENAPATI")
        #expect(snapshot.runningOrderIDs.count == 1)
        // MANTRI's line names the order its turn is on, and no order between turns.
        #expect(state(.mantri)?.orderID == nil)
        let turnLines = await log.events.compactMap { event -> PersonaState? in
            if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .working { state } else { nil }
        }
        #expect(!turnLines.isEmpty && turnLines.allSatisfy { $0.orderID == snapshot.runningOrderIDs.first })

        // The client finishes first. MANTRI starts hearing of it while the server is still at work.
        client.push(fixture.reports("The client is built."))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        let hearing = backend.sessions(of: .mantri)[1]
        #expect(hearing.request.message.contains("The client is built."))
        #expect(!hearing.request.message.contains("The server is built."))
        server.push(fixture.reports("The server is built."))
        _ = try await log.delegation(.completed, persona: .senapati, after: 0)
        try await TestSupport.eventually { await log.tasksGivenOut.count == 2 && fixture.read("server.js", in: workspace) != nil }
        // MANTRI's turn ends with a result still unheard, so the order is not reported yet.
        hearing.push([.said(.orchestrator, text: "My King, the client is in."), .turnResult(text: "My King, the client is in.", isError: false), fixture.ends])

        _ = try await log.order(.reported)
        let last = backend.sessions(of: .mantri)[2]
        #expect(last.request.message.contains("The server is built."))
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.report?.text == "My King, the server and the client are built.")
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.completed, .completed])
        #expect(fixture.read("server.js", in: workspace) == "server")
        #expect(fixture.read("client.js", in: workspace) == "client")
        #expect(snapshot.runningOrderIDs.isEmpty)
    }

    @Test func aCommandIsStoredWholeWhileTheStatusLineStaysShort() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, it is being built."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build it"))
        _ = try await log.delegation(.running, persona: .senapati)
        // The task is running a moment before its session is started.
        try await TestSupport.eventually { !backend.sessions(of: .senapati).isEmpty }

        // As `claude` reports them.
        let script = "cat > deploy.sh <<'EOF'\necho one\necho two\nEOF"
        let long = "echo " + String(repeating: "word ", count: 100) + "end"
        var parser = ClaudeStreamParser()
        let used = [script, long].flatMap { command in
            parser.parse(event: [
                "type": "assistant",
                "message": ["content": [["type": "tool_use", "id": "t", "name": "Bash", "input": ["command": command]]]],
            ])
        }
        // The task is said to be at work in the same step as its session starts, which may still be under way.
        try await TestSupport.eventually { backend.sessions(of: .senapati).first != nil }
        try #require(backend.sessions(of: .senapati).first).push(used + fixture.reports("Built."))

        let order = try await log.order(.reported)
        let record = try await log.record(of: order.id, from: core)
        #expect(record.activity.filter { $0.kind == .tool }.map(\.text) == ["Bash: \(script)", "Bash: \(long)"])
        let details = await log.events.compactMap { event -> String? in
            if case .personaChanged(let state) = event, state.persona == .senapati { state.detail } else { nil }
        }
        #expect(details.contains("Bash: cat > deploy.sh <<'EOF'"))
        #expect(details.contains { $0.hasPrefix("Bash: echo word") && $0.hasSuffix("…") })
        #expect(details.allSatisfy { $0.count <= 200 && !$0.contains("\n") })
    }

    @Test func personasGoIdleWhenTheWorkIsDone() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, a plan is coming."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolUsed(.orchestrator, tool: "Read", detail: "notes.md")])
        backend.script(.mantri, fixture.turn(saying: "My King, here is the plan."))
        await core.send(.issueOrder(text: "Plan it"))

        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .mantri, state.detail == "Waiting for ACHARYA" { return true }
            return nil
        }
        var snapshot = try await log.snapshot(from: core)
        func state(_ persona: PersonaID) -> PersonaState? { snapshot.personas.first { $0.persona == persona } }
        #expect(state(.acharya)?.status == .working)
        #expect(state(.acharya)?.detail == "Read: notes.md")
        #expect(state(.senapati)?.status == .idle)
        #expect(state(.sarathi)?.detail == "Watching: ACHARYA at work")

        try #require(backend.sessions(of: .acharya).first).push(fixture.reports("The plan."))
        _ = try await log.order(.reported)
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .doot, state.status == .idle { return true }
            return nil
        }
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.personas.allSatisfy { $0.status == .idle })
        #expect(snapshot.runningOrderIDs.isEmpty)
    }

    @Test func aMemberThatEndsWithoutTheReportToolHasFailedAndItsWorkIsNotBroughtIn() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, asking."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, SENAPATI did not finish."))
        await core.send(.issueOrder(text: "Build it"))

        let building = try await log.delegation(.running, persona: .senapati)
        let folder = URL(fileURLWithPath: try #require(building.folder))
        try fixture.write("half", to: "app.py", in: folder)
        // The task is announced just before its session is started.
        try await TestSupport.eventually { !backend.sessions(of: .senapati).isEmpty }
        let senapati = try #require(backend.sessions(of: .senapati).first)
        senapati.push(
            [
                .said(.orchestrator, text: "I'll continue with step 2."),
                .turnResult(text: "I'll continue with step 2.", isError: false), fixture.ends,
            ])

        _ = try await log.order(.reported)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.status == .failed)
        #expect(task.result == "The session ended without handing its work back with the report tool (exit code 0).")
        // Nothing was committed or merged: the files are where the task left them.
        #expect(fixture.read("app.py", in: workspace) == nil)
        #expect(fixture.read("app.py", in: folder) == "half")
        #expect(task.outcome == "Whatever was written is kept in \(folder.path), on branch mantri/task-\(task.id).")
        let told = try #require(backend.sessions(of: .mantri).last?.request.message)
        #expect(told.contains("SENAPATI did not finish task \(task.id) (\"Build it\")"))
    }

    // MARK: Steering and status

    @Test func mantriCanSteerARunningTaskWithoutRestartingIt() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        // The King's second order is heard in a turn of its own, played by hand below.
        backend.script(.mantri, [fixture.mantriStarts])
        backend.script(.mantri, fixture.turn(saying: "My King, it is built in Python 3."))

        await core.send(.issueOrder(text: "Build it"))
        let task = try await log.delegation(.running, persona: .senapati)
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
        // An order can be given while the first is still being worked on.
        await core.send(.issueOrder(text: "Tell Senapati to use Python 3"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        let steering = backend.sessions(of: .mantri)[1]
        #expect(steering.request.message == "Tell Senapati to use Python 3")
        #expect(try await log.snapshot(from: core).runningOrderIDs.count == 2)

        steering.push([.toolCalled(callID: "status", tool: .courtStatus, arguments: [:])])
        try await TestSupport.eventually { steering.answer(to: "status") != nil }
        let status = try #require(steering.answer(to: "status"))
        #expect(!status.isError)
        let key = try #require(task.key)
        #expect(status.text.contains("task \(task.id) (known to the King as \(key)): SENAPATI, \"Build it\""))
        #expect(status.text.contains("for the order \"Build it\""))

        steering.push([.toolCalled(callID: "steer", tool: .steer, arguments: ["task": task.id, "instruction": " Use Python 3. "])])
        try await TestSupport.eventually { steering.answer(to: "steer") != nil }
        #expect(steering.answer(to: "steer")?.isError == false)

        // The instruction reached the session that was already running. Nothing was stopped or started.
        let senapati = try #require(backend.sessions(of: .senapati).first)
        #expect(senapati.sent == ["A new instruction from MANTRI, while you work:\n\nUse Python 3."])
        #expect(senapati.stopCount == 0)
        #expect(backend.sessions(of: .senapati).count == 1)
        let steered = await log.activity.filter { $0.kind == .steered }
        #expect(steered.map(\.text) == ["Use Python 3."])
        #expect(steered.first?.persona == .senapati)
        #expect(steered.first?.delegationID == task.id)
        #expect(steered.first?.orderID == task.orderID)

        // A task id that is not running is refused, with what is running.
        steering.push([.toolCalled(callID: "wrong", tool: .steer, arguments: ["task": "nope", "instruction": "Stop."])])
        try await TestSupport.eventually { steering.answer(to: "wrong") != nil }
        #expect(steering.answer(to: "wrong")?.isError == true)
        #expect(steering.answer(to: "wrong")?.text.contains("No running task has the id \"nope\"") == true)
        #expect(steering.answer(to: "wrong")?.text.contains(task.id) == true)
        steering.push([.toolCalled(callID: "empty", tool: .steer, arguments: ["task": task.id, "instruction": "  "])])
        try await TestSupport.eventually { steering.answer(to: "empty") != nil }
        #expect(steering.answer(to: "empty")?.isError == true)
        // A task whose work is already done cannot take another instruction.
        senapati.takesMessages = false
        steering.push([.toolCalled(callID: "late", tool: .steer, arguments: ["task": task.id, "instruction": "One more thing."])])
        try await TestSupport.eventually { steering.answer(to: "late") != nil }
        #expect(steering.answer(to: "late")?.isError == true)
        #expect(steering.answer(to: "late")?.text.contains("already finished") == true)
        #expect(await log.activity.filter { $0.kind == .steered }.count == 1)

        // The steering order is done as soon as MANTRI says so; the first order goes on.
        steering.push([.turnResult(text: "My King, SENAPATI has been told.", isError: false), fixture.ends])
        let told = try await log.order(.reported)
        #expect(told.text == "Tell Senapati to use Python 3")
        #expect(try await log.snapshot(from: core).runningOrderIDs == [task.orderID])

        senapati.push(fixture.reports("Built in Python 3."))
        try await TestSupport.eventually { try await log.snapshot(from: core).runningOrderIDs.isEmpty }
        let records = try await log.snapshot(from: core).orders
        #expect(records.map(\.report?.text) == ["My King, it is built in Python 3.", "My King, SENAPATI has been told."])
    }

    @Test func workGivenToNobodyOrWithNoBriefIsRefusedAndNeverRecorded() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "vizier", "Scheme") + fixture.delegates("c2", to: "mantri", "Myself")
                    + fixture.delegates("c3", to: "acharya", "Think", brief: "   ")
                    + [.toolCalled(callID: "c4", tool: .report, arguments: ["result": "Done."])],
                saying: "My King, there is no such member of the court."))
        await core.send(.issueOrder(text: "Have the vizier scheme"))

        _ = try await log.order(.reported)
        let turn = try #require(backend.sessions(of: .mantri).first)
        #expect(turn.answer(to: "c1")?.isError == true)
        #expect(turn.answer(to: "c1")?.text.contains("no court member \"vizier\"") == true)
        #expect(turn.answer(to: "c1")?.text.contains("acharya, senapati") == true)
        // MANTRI cannot give work to itself.
        #expect(turn.answer(to: "c2")?.isError == true)
        #expect(turn.answer(to: "c3")?.text.contains("The brief is empty") == true)
        // `report` is the members' tool.
        #expect(turn.answer(to: "c4")?.isError == true)
        #expect(backend.sessions.count == 1)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.isEmpty == true)
    }

    @Test func aMemberWhoseSessionCannotStartIsToldToMantriAtOnce() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.refuses = [.acharya]
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, ACHARYA could not begin."))
        await core.send(.issueOrder(text: "Plan it"))

        _ = try await log.order(.reported)
        let turn = try #require(backend.sessions(of: .mantri).first)
        #expect(turn.answer(to: "c1")?.isError == true)
        #expect(turn.answer(to: "c1")?.text.contains("could not be started") == true)
        // The attempt is on the record as a failed task, and MANTRI is not told of it a second time.
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.status) == [.failed])
        #expect(backend.sessions(of: .mantri).count == 1)
    }

    @Test func aMemberCannotUseMantrisToolsOrHandBackNothing() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, asking."))
        backend.script(
            .acharya,
            [
                fixture.starts(.acharya, session: "a-1"),
                .toolCalled(callID: "sneaky", tool: .delegate, arguments: ["to": "senapati", "summary": "x", "brief": "y"]),
                .toolCalled(callID: "empty", tool: .report, arguments: ["result": "  "]),
            ] + fixture.reports("The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.issueOrder(text: "Plan it"))

        _ = try await log.order(.reported)
        let acharya = try #require(backend.sessions(of: .acharya).first)
        #expect(acharya.answer(to: "sneaky")?.isError == true)
        #expect(acharya.answer(to: "empty")?.isError == true)
        #expect(backend.sessions(of: .senapati).isEmpty)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.result) == ["The plan."])
    }

    // MARK: Bringing work in

    @Test func workThatClashesWithTheKingsOwnIsKeptAndMantriIsToldSo() async throws {
        let git = Git()
        try fixture.write("original", to: "a.txt", in: workspace)
        try git.run(["init"], in: workspace)
        try git.run(["add", "-A"], in: workspace)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", "First"], in: workspace)

        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Edit a.txt"), saying: "My King, editing."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, the edit is kept aside: it clashes with yours."))
        await core.send(.issueOrder(text: "Edit a.txt"))

        let task = try await log.delegation(.running, persona: .senapati)
        let folder = URL(fileURLWithPath: try #require(task.folder))
        try fixture.write("the task's version", to: "a.txt", in: folder)
        // Meanwhile the King changes the same file.
        try fixture.write("the King's version", to: "a.txt", in: workspace)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-am", "Mine"], in: workspace)
        try await TestSupport.eventually { backend.sessions(of: .senapati).first != nil }
        try #require(backend.sessions(of: .senapati).first).push(fixture.reports("Edited a.txt."))

        _ = try await log.order(.reported)
        let done = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(done.status == .completed)
        #expect(done.outcome?.contains("could not be brought into the King's working folder") == true)
        #expect(done.outcome?.contains("on branch mantri/task-\(task.id)") == true)
        #expect(done.outcome?.contains(folder.path) == true)
        // The King's folder is as the King left it, and the task's work is still there to look at.
        #expect(fixture.read("a.txt", in: workspace) == "the King's version")
        #expect(try git.run(["status", "--porcelain"], in: workspace).isEmpty)
        #expect(fixture.read("a.txt", in: folder) == "the task's version")
        #expect(backend.sessions(of: .mantri).last?.request.message.contains("could not be brought into the King's working folder") == true)
    }

    @Test func mantriIsWarnedWhenTheKingsUncommittedChangesAreLeftBehind() async throws {
        let git = Git()
        try fixture.write("x", to: "a.txt", in: workspace)
        try git.run(["init"], in: workspace)
        try git.run(["add", "-A"], in: workspace)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", "First"], in: workspace)
        try fixture.write("draft", to: "draft.txt", in: workspace)

        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Nothing needed doing."))
        backend.script(.mantri, fixture.turn(saying: "My King, nothing needed doing."))
        await core.send(.issueOrder(text: "Build it"))

        _ = try await log.order(.reported)
        let answer = try #require(backend.sessions(of: .mantri).first?.answer(to: "c1"))
        #expect(!answer.isError)
        #expect(answer.text.contains("Tell the King: The working folder has changes that are not committed."))
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.outcome == "No files were changed.")
        // The King's draft was neither committed nor lost.
        #expect(fixture.read("draft.txt", in: workspace) == "draft")
        #expect(try git.run(["status", "--porcelain"], in: workspace) == "?? draft.txt")
    }

    @Test func workWrittenInARepositoryInsideIsKeptShownAndReported() async throws {
        let git = Git()
        let king = ["-c", "user.name=King", "-c", "user.email=king@example.com"]
        let inside = workspace.appendingPathComponent("alpha")
        for folder in [inside, workspace] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try fixture.write("x", to: "a.txt", in: folder)
            try git.run(["init"], in: folder)
            try git.run(["add", "-A"], in: folder)
            try git.run(king + ["commit", "-m", "First"], in: folder)
        }

        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Change alpha"), saying: "My King, at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, some of it is kept aside."))
        await core.send(.issueOrder(text: "Change alpha"))

        let task = try await log.delegation(.running, persona: .senapati)
        let folder = URL(fileURLWithPath: try #require(task.folder))
        // SENAPATI, MANTRI and the King are all told before any work is done.
        // The task is on record a moment before its session starts.
        try await TestSupport.eventually { !backend.sessions(of: .senapati).isEmpty }
        let senapati = try #require(backend.sessions(of: .senapati).first)
        #expect(senapati.request.message.contains("their files are not in your copy: alpha."))
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.answer(to: "c1") != nil }
        let answer = try #require(backend.sessions(of: .mantri).first?.answer(to: "c1"))
        #expect(answer.text.contains("Tell the King: The working folder holds git repositories of their own (alpha)."))
        try await TestSupport.eventually { await log.activity.contains { $0.text.hasPrefix("The working folder holds git repositories of their own (alpha).") } }

        try fixture.write("the task's", to: "alpha/new.txt", in: folder)
        try fixture.write("the task's", to: "b.txt", in: folder)
        senapati.push(fixture.reports("Changed alpha."))

        _ = try await log.order(.reported)
        let snapshot = try await log.snapshot(from: core)
        let outcome = try #require(snapshot.orders.first?.delegations.first?.outcome)
        #expect(outcome.contains("is now in the King's working folder, on branch "))
        #expect(outcome.contains(". But not all of it: Changes were made in alpha,"))
        #expect(outcome.contains(folder.path))
        #expect(backend.sessions(of: .mantri).last?.request.message.contains(outcome) == true)
        #expect(snapshot.keptWorktrees.map(\.delegationID) == [task.id])
        #expect(fixture.read("b.txt", in: workspace) == "the task's")
        #expect(fixture.read("alpha/new.txt", in: folder) == "the task's")
    }

    @Test func aFolderOfRepositoriesIsRefusedWhenItIsChosen() async throws {
        let inside = workspace.appendingPathComponent("alpha")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Git().run(["init"], in: inside)

        let (core, log) = try await fixture.readyCore()

        try await TestSupport.eventually { await !log.folderRefusals.isEmpty }
        let refusal = try #require(await log.folderRefusals.first)
        #expect(refusal.hasPrefix("Cannot use \(workspace.path) as the working folder: it is a folder of git repositories (alpha)"))
        #expect(refusal.hasSuffix("Choose one of them instead."))
        #expect(try await log.snapshot(from: core).workspacePath == nil)
        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".git").path))
        // The repository inside is taken.
        await core.send(.chooseWorkspace(path: inside.path))
        #expect(try await log.snapshot(from: core).workspacePath == inside.path)
    }

    // MARK: Orders in turn

    @Test func ordersAreHeardOneTurnAtATimeOldestFirst() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        backend.script(.mantri, fixture.turn(saying: "My King, second answer."))
        await core.send(.issueOrder(text: "First"))
        try await TestSupport.eventually { backend.sessions.count == 1 }
        await core.send(.issueOrder(text: "Second"))
        await core.send(.chooseWorkspace(path: fixture.records.path))

        // MANTRI is one voice: the second order waits for the first turn to end.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.map(\.order.text) == ["First", "Second"])
        #expect(snapshot.runningOrderIDs == snapshot.orders.map(\.id))
        #expect(backend.sessions.count == 1)
        // And it is told as waiting, while the first, which MANTRI took up at once, never was.
        let (first, second) = (snapshot.orders[0].id, snapshot.orders[1].id)
        #expect(snapshot.waitingOrderIDs == [second])
        #expect(await log.events.contains(.waitingOrdersChanged([second])))
        #expect(!(await log.events.contains { if case .waitingOrdersChanged(let ids) = $0 { ids.contains(first) } else { false } }))
        // The working folder is locked while anything is running.
        #expect(await log.folderRefusals == ["The working folder cannot change while an order is running."])
        #expect(snapshot.workspacePath == workspace.path)
        // Choosing the folder it already has changes nothing, so it is accepted.
        await core.send(.chooseWorkspace(path: workspace.path))
        try await TestSupport.eventually {
            await log.events.filter { $0 == .workspaceChanged(path: workspace.path) }.count == 2
        }
        #expect(await log.folderRefusals.count == 1)

        backend.sessions[0].push([.turnResult(text: "My King, first answer.", isError: false), fixture.ends])
        // Taken up once the first turn ends.
        try await TestSupport.eventually { await log.events.last { if case .waitingOrdersChanged = $0 { true } else { false } } == .waitingOrdersChanged([]) }
        try await TestSupport.eventually { try await log.snapshot(from: core).runningOrderIDs.isEmpty }
        #expect(try await log.snapshot(from: core).waitingOrderIDs.isEmpty)
        #expect(backend.sessions.map(\.request.message) == ["First", "Second"])
        #expect(try await log.snapshot(from: core).orders.map(\.report?.text) == ["My King, first answer.", "My King, second answer."])
    }

    @Test func ordersAreRefusedUntilClaudeIsReadyAndAFolderIsChosen() async throws {
        backend.readiness = .notSignedIn(version: "1", path: "/fake/claude")
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        await core.send(.issueOrder(text: "Too early"))
        try await TestSupport.eventually {
            await log.notices == ["Claude Code is not ready yet, so MANTRI cannot take an order."]
        }

        backend.readiness = .ready(version: "1", path: "/fake/claude")
        await core.send(.checkBackends)
        await core.send(.issueOrder(text: "No folder yet"))
        try await TestSupport.eventually { await log.notices.last == "Choose a working folder before giving an order." }

        await core.send(.chooseWorkspace(path: "/no/such/folder"))
        try await TestSupport.eventually { await log.folderRefusals == ["Cannot use /no/such/folder as the working folder: it does not exist."] }
        await core.send(.issueOrder(text: "   "))
        #expect(backend.sessions.isEmpty)
        #expect(try await log.snapshot(from: core).orders.isEmpty)
    }

    @Test func theCourtsOwnFoldersCannotBeTheWorkingFolder() async throws {
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        let records = fixture.records.path
        try FileManager.default.createDirectory(at: fixture.worktrees.appendingPathComponent("abc"), withIntermediateDirectories: true)

        // The records folder itself, a task's folder inside it, and a folder that holds it.
        await core.send(.chooseWorkspace(path: records))
        await core.send(.chooseWorkspace(path: fixture.worktrees.appendingPathComponent("abc").path))
        await core.send(.chooseWorkspace(path: fixture.records.deletingLastPathComponent().path))
        try await TestSupport.eventually { await log.folderRefusals.count == 3 }
        let refusals = await log.folderRefusals
        // Each names the chosen folder once, then why it cannot be used.
        #expect(refusals[0] == "Cannot use \(records) as the working folder: it is the court's own records folder.")
        #expect(refusals[1].hasPrefix("Cannot use \(fixture.worktrees.path)/abc as the working folder: it is inside the court's own records, in "))
        #expect(refusals[2].hasPrefix("Cannot use \(fixture.records.deletingLastPathComponent().path) as the working folder: it holds the court's own records"))
        #expect(try await log.snapshot(from: core).workspacePath == nil)
        // Nothing was made a repository, so the records were not committed anywhere.
        #expect(!FileManager.default.fileExists(atPath: fixture.records.appendingPathComponent(".git").path))

        // A folder beside them is accepted.
        await core.send(.chooseWorkspace(path: workspace.path))
        try await TestSupport.eventually { try await log.snapshot(from: core).workspacePath == workspace.path }
    }

    @Test func aSavedWorkingFolderThatHoldsTheRecordsIsNotTakenUpAgain() async throws {
        // As a launch before such folders were refused may have left it.
        try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).setWorkspacePath(fixture.records.path)
        let (core, log) = try await fixture.core()
        #expect(try await log.snapshot(from: core).workspacePath == nil)
    }

    @Test func recordsSurviveARelaunchAndTheNextOrderResumesTheConversation() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(saying: "My King, done."))
            await core.send(.issueOrder(text: "Do it"))
            _ = try await log.order(.reported)
        }
        let (core, log) = try await fixture.readyCore()
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.workspacePath == workspace.path)
        #expect(snapshot.orders.map(\.report?.text) == ["My King, done."])

        backend.script(.mantri, fixture.turn(saying: "My King, as before."))
        await core.send(.issueOrder(text: "And then?"))
        _ = try await log.order(.reported)
        #expect(backend.sessions.last?.request.resumeSessionID == "mantri-1")
        #expect(try await log.snapshot(from: core).orders.count == 2)
    }

    @Test func aDifferentWorkingFolderStartsItsOwnConversation() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Here"))
        _ = try await log.order(.reported)

        let other = try TestSupport.temporaryFolder()
        await core.send(.chooseWorkspace(path: other.path))
        backend.script(.mantri, fixture.turn(saying: "My King, done there."))
        await core.send(.issueOrder(text: "There"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        #expect(backend.sessions.last?.request.resumeSessionID == nil)
        #expect(backend.sessions.last?.request.folder.path == other.path)
    }

    @Test func aLostConversationIsReplacedByAFreshOneOnce() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "First"))
        _ = try await log.order(.reported)

        backend.script(.mantri, [.conversationLost, .ended(exitCode: 1, errorOutput: "No conversation found with session ID: mantri-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, afresh."))
        await core.send(.issueOrder(text: "Second"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }

        #expect(backend.sessions.map(\.request.resumeSessionID) == [nil, "mantri-1", nil])
        // The new conversation is told what came before it, from the records, and then the order.
        let message = try #require(backend.sessions.last?.request.message)
        #expect(message.hasPrefix(HandoffBrief.marker))
        #expect(message.contains("the earlier conversation could not be found"))
        #expect(message.contains("First"))
        #expect(message.hasSuffix("\n\nSecond"))
        #expect(try await log.snapshot(from: core).orders.last?.report?.text == "My King, afresh.")
        #expect(await log.activity.contains { $0.text.contains("could not be continued") })
    }
}

/// Stopping, failing, safety stops and SARATHI's flags.
@Suite(.removesItsFolders) struct CourtCoreSupervisionTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    /// An order with ACHARYA and SENAPATI both at work and MANTRI's turn over.
    /// `senapatiBegins` is what SENAPATI does as soon as its session starts. A command that must be running before
    /// SARATHI first looks belongs here: pushed in later, it can come after the session has already been flagged.
    private func orderWithTwoAtWork(_ core: CourtCore, _ log: EventLog, senapatiBegins: [SessionEvent] = []) async throws -> Order {
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Plan it") + fixture.delegates("c2", to: "senapati", "Build it"),
                saying: "My King, both are at work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")] + senapatiBegins)
        await core.send(.issueOrder(text: "Plan and build"))
        try await TestSupport.eventually { backend.sessions.count == 3 && backend.sessions[0].hasEnded }
        // The log hears of things a moment after they happen.
        try await TestSupport.eventually { await log.tasksGivenOut.count == 2 }
        return try await log.order(.running)
    }

    /// Waits until the court has heard `task`'s session do what `text` says.
    /// A session's events are heard in order, so everything it did before is heard too.
    private func heard(_ task: Delegation, _ text: String, in log: EventLog) async throws {
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.delegationID == task.id, activity.text == text { return true }
            return nil
        }
    }

    @Test func theKingCanStopAnOrderAndEverySessionWorkingOnIt() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        let senapatiFolder = backend.sessions(of: .senapati)[0].request.folder
        try fixture.write("half", to: "half.txt", in: senapatiFolder)

        await core.send(.stopOrder(orderID: order.id))
        let stopped = try await log.order(.stopped)
        #expect(stopped.failure == "Stopped before it finished.")
        #expect(stopped.endedAt != nil)
        #expect(backend.sessions(of: .acharya)[0].stopCount == 1)
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)

        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.stopped, .stopped])
        #expect(snapshot.orders.first?.report == nil)
        #expect(snapshot.runningOrderIDs.isEmpty)
        #expect(snapshot.personas.allSatisfy { $0.status == .idle })
        // Half-done work is not brought into the King's folder, and not thrown away either.
        #expect(fixture.read("half.txt", in: fixture.workspace) == nil)
        #expect(fixture.read("half.txt", in: senapatiFolder) == "half")
        #expect(snapshot.orders.first?.delegations.last?.outcome?.contains("is kept in") == true)
        // MANTRI is not woken to hear about work the King stopped.
        #expect(backend.sessions(of: .mantri).count == 1)
        #expect(fixture.notifier.posted.isEmpty)

        // Stopping again, or stopping something unknown, does nothing.
        await core.send(.stopOrder(orderID: order.id))
        await core.send(.stopOrder(orderID: "nothing"))
        #expect(await log.activity.filter { $0.text == "Stopping the order." }.count == 1)
        // Each task's own line says which task it was that stopped.
        let stopLines = await log.activity.filter { $0.text.hasPrefix("Stopped before finishing") }
        let tasks = await log.tasksGivenOut
        #expect(stopLines.count == 2)
        for task in tasks {
            #expect(stopLines.contains { $0.delegationID == task.id && $0.persona == task.persona && $0.text.hasSuffix(": \(task.summary)") })
        }

        // The court is free for the next order.
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        // MANTRI hears with it that the King stopped the earlier order, so it does not report its work as still at work.
        let told = try #require(backend.sessions(of: .mantri).last?.request.message)
        #expect(told.hasPrefix("Next\n\n[Court news] "))
        #expect(told.contains("- The King stopped the order \"Plan and build\" before it finished. It is over"))
        #expect(told.contains("Its tasks still at work were stopped, and nothing they wrote was merged"))
        for task in tasks { #expect(told.contains("task \(task.id) (\"\(task.summary)\")")) }
    }

    @Test func mantriHearsOfAnOrderStoppedWhileItsTurnWaitsToBeTriedAgain() async throws {
        // The wait is far longer than the test may take.
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [600])
        backend.script(
            .mantri, [fixture.mantriStarts, .turnResult(text: "API Error: overloaded", isError: true), .ended(exitCode: 1, errorOutput: "")])
        await core.send(.issueOrder(text: "Think it over"))
        let order = try await log.order(.running)
        try await TestSupport.eventually { await log.activity.contains { $0.text.hasPrefix("This turn ended with an error") } }

        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        #expect(
            backend.sessions(of: .mantri)[1].request.message.contains(
                "- The King stopped the order \"Think it over\" before it finished. It is over"))
    }

    @Test func mantriHearsOfAStoppedOrderOnlyIfItHadTakenItUp() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Think for a long time"))
        try await TestSupport.eventually { backend.sessions.count == 1 }
        // The second order waits for MANTRI, and the King stops it before MANTRI hears it.
        await core.send(.issueOrder(text: "Never heard"))
        let waiting = try await log.first { event -> Order? in
            if case .orderChanged(let order) = event, order.text == "Never heard" { return order }
            return nil
        }
        await core.send(.stopOrder(orderID: waiting.id))
        _ = try await log.first { event -> Bool? in
            if case .orderChanged(let order) = event, order.id == waiting.id, order.status == .stopped { return true }
            return nil
        }
        let thinking = try #require(try await log.snapshot(from: core).orders.first { $0.order.text == "Think for a long time" }?.order)
        await core.send(.stopOrder(orderID: thinking.id))
        _ = try await log.first { event -> Bool? in
            if case .orderChanged(let order) = event, order.id == thinking.id, order.status == .stopped { return true }
            return nil
        }

        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { backend.sessions.count == 2 }
        let told = backend.sessions[1].request.message
        #expect(told.contains("The King stopped the order \"Think for a long time\" before it finished."))
        #expect(!told.contains("Never heard"))
        #expect(!told.contains("Its tasks still at work"))
    }

    @Test func stoppingAnOrderInTheMiddleOfMantrisTurnStopsThatTurn() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Think for a long time"))
        let order = try await log.order(.running)
        try await TestSupport.eventually { backend.sessions.count == 1 }

        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        #expect(backend.sessions[0].stopCount == 1)
        // What it was about to be told is not told to a later turn: only that the King stopped it.
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        #expect(
            backend.sessions.last?.request.message
                == "Next\n\n" + CourtCore.newsWords([
                    CourtStore.FolderNews(
                        id: "", workspacePath: "",
                        text: "The King stopped the order \"Think for a long time\" before it finished. "
                            + "It is over, and nothing more will come of it.", createdAt: Date())
                ]))
    }

    @Test func aStoppedOrderIsOnlyRecordedOnceItsSessionsAreGone() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.stopDelay = 0.3
        let order = try await orderWithTwoAtWork(core, log)

        await core.send(.stopOrder(orderID: order.id))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await log.snapshot(from: core).runningOrderIDs == [order.id])
        _ = try await log.order(.stopped)
        #expect(backend.sessions.allSatisfy { $0.hasEnded })
    }

    @Test func sarathiFlagsEachQuietSessionAndClearsTheFlagWhenItMoves() async throws {
        // Silence is measured on a clock that only moves when this test moves it.
        let clock = StillClock()
        let (core, log) = try await fixture.readyCore(stallAfter: 0.2, awake: { clock.read() })
        let order = try await orderWithTwoAtWork(core, log)
        let tasks = await log.tasksGivenOut
        // Both tasks are watched and MANTRI's first turn no longer is.
        try await TestSupport.eventually {
            let personas = try await log.snapshot(from: core).personas
            let detail = personas.first(where: { $0.persona == .sarathi })?.detail ?? ""
            return detail.contains("ACHARYA") && detail.contains("SENAPATI") && !detail.contains("MANTRI")
        }

        // Both go quiet. Each is flagged in its own right.
        clock.advance(by: 1)
        let ids = Set(tasks.map(\.id))
        let flags = try await log.first { event -> [StallFlag]? in
            if case .stallsChanged(let flags) = event, Set(flags.compactMap(\.delegationID)) == ids, flags.count == 2 { return flags }
            return nil
        }
        #expect(Set(flags.map(\.persona)) == [.acharya, .senapati])
        #expect(flags.allSatisfy { $0.orderID == order.id })
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.stalls == flags)
        #expect(snapshot.personas.first { $0.persona == .sarathi }?.status == .flagged)
        #expect(snapshot.personas.first { $0.persona == .sarathi }?.detail == "2 sessions have gone quiet")
        let flagNotes = await log.activity.filter { $0.persona == .sarathi && $0.delegationID != nil && $0.text.hasPrefix("Flagged: no word from") }
        #expect(Set(flagNotes.compactMap(\.delegationID)) == ids)

        // MANTRI is told when it asks.
        backend.script(.mantri, [fixture.mantriStarts, .toolCalled(callID: "status", tool: .courtStatus, arguments: [:])])
        await core.send(.issueOrder(text: "How goes it?"))
        try await TestSupport.eventually { backend.sessions(of: .mantri).last?.answer(to: "status") != nil }
        #expect(backend.sessions(of: .mantri).last?.answer(to: "status")?.text.contains("SARATHI has flagged it") == true)

        // One of them moves: only its flag goes.
        backend.sessions(of: .acharya)[0].push([.heartbeat])
        let left = try await log.first { event -> [StallFlag]? in
            if case .stallsChanged(let flags) = event, flags.count == 1, flags[0].persona == .senapati { return flags }
            return nil
        }
        #expect(left.first?.delegationID == tasks.first { $0.persona == .senapati }?.id)
        // The note comes after the flags, in the same step; the snapshot comes after both.
        snapshot = try await log.snapshot(from: core)
        #expect(await log.activity.contains { $0.persona == .sarathi && $0.text == "ACHARYA is moving again." })
        #expect(snapshot.personas.first { $0.persona == .sarathi }?.detail.hasPrefix("No word from SENAPATI for") == true)

        // A flagged session that ends takes its flag with it.
        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        try await TestSupport.eventually { try await log.snapshot(from: core).stalls.allSatisfy { $0.orderID != order.id } }
        await core.shutdown()
    }

    @Test func sarathiLetsALongCommandRunButStillFlagsASessionThatIsSilent() async throws {
        // A stall after 0.2 seconds; a command may run for longer than this test ever takes.
        // Silence is measured on a clock that only moves when this test moves it.
        let clock = StillClock()
        let core = try CourtCore(
            court: TestSupport.court(), store: CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: nil, stallAfter: 0.2, toolStallAfter: 600, worktreesFolder: fixture.worktrees,
            awake: { clock.read() })
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        // SENAPATI starts a long build, and reads a file while it runs. ACHARYA says nothing at all.
        let order = try await orderWithTwoAtWork(
            core, log,
            senapatiBegins: [
                .toolUsed(.orchestrator, tool: "Bash", detail: "swift build"), .toolStarted(callID: "build"),
                .toolUsed(.orchestrator, tool: "Read", detail: "Package.swift"),
            ])
        let senapati = backend.sessions(of: .senapati)[0]
        let senapatiTask = try #require(await log.tasksGivenOut.first { $0.persona == .senapati })
        // Heard reading, so the court has also heard the build start.
        try await heard(senapatiTask, "Read: Package.swift", in: log)

        // Many times the ordinary limit, and SENAPATI's build is not flagged.
        clock.advance(by: 1.5)
        _ = try await log.first { event -> StallFlag? in
            if case .stallsChanged(let flags) = event { return flags.first { $0.persona == .acharya } }
            return nil
        }
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.stalls.map(\.persona) == [.acharya])
        #expect(!(await log.activity.contains { $0.persona == .sarathi && $0.delegationID == senapatiTask.id }))

        // The build returns. Silence after it is flagged at the ordinary limit.
        senapati.push([.toolReturned(callID: "build"), .toolUsed(.orchestrator, tool: "Read", detail: "build.log")])
        try await heard(senapatiTask, "Read: build.log", in: log)
        clock.advance(by: 0.3)
        let flag = try await log.first { event -> StallFlag? in
            if case .stallsChanged(let flags) = event { return flags.first { $0.persona == .senapati } }
            return nil
        }
        #expect(flag.delegationID == senapatiTask.id)
        #expect(flag.quietSeconds < 2)
        snapshot = try await log.snapshot(from: core)
        #expect(Set(snapshot.stalls.map(\.persona)) == [.acharya, .senapati])

        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
        await core.shutdown()
    }

    @Test func aCommandThatRunsPastItsOwnLimitIsFlaggedAsSuch() async throws {
        // Silence is measured on a clock that only moves when this test moves
        // it, so SARATHI cannot look before SENAPATI's command is under way.
        let clock = StillClock()
        let core = try CourtCore(
            court: TestSupport.court(), store: CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: nil, stallAfter: 0.1, toolStallAfter: 0.5, worktreesFolder: fixture.worktrees,
            awake: { clock.read() })
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        // The install runs on while SENAPATI reads a file. That it was heard
        // reading shows the court has also heard the install start.
        _ = try await orderWithTwoAtWork(
            core, log,
            senapatiBegins: [
                .toolUsed(.orchestrator, tool: "Bash", detail: "npm install"), .toolStarted(callID: "install"),
                .toolUsed(.orchestrator, tool: "Read", detail: "package.json"),
            ])
        let senapatiTask = try #require(await log.tasksGivenOut.first { $0.persona == .senapati })
        try await heard(senapatiTask, "Read: package.json", in: log)
        let sarathiOnSenapati = { @Sendable (event: CourtEvent) -> Activity? in
            if case .activity(let activity) = event, activity.persona == .sarathi, activity.delegationID == senapatiTask.id {
                return activity
            }
            return nil
        }

        // Past the ordinary limit but not the command's: ACHARYA, silent, is
        // flagged, and SENAPATI is not. Both were looked at in the same check.
        clock.advance(by: 0.3)
        _ = try await log.first { event -> StallFlag? in
            if case .stallsChanged(let flags) = event { return flags.first { $0.persona == .acharya } }
            return nil
        }
        #expect(await log.events.compactMap(sarathiOnSenapati).isEmpty)

        // Past the command's own limit too.
        clock.advance(by: 0.5)
        let note = try await log.first(sarathiOnSenapati)
        #expect(note.text.hasPrefix("Flagged: no word from SENAPATI for "))
        #expect(note.text.hasSuffix(", while one command ran."))
        await core.shutdown()
    }

    @Test func aSessionThatOffersMantriOtherToolsIsStoppedAndFails() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [.started(sessionID: "m", tools: CourtFixture.mantriTools + ["Bash", "Agent"], sandboxed: true)])
        await core.send(.issueOrder(text: "Go"))

        let failed = try await log.order(.failed)
        #expect(failed.failure == "Stopped for safety: MANTRI was offered tools it should not have (Agent, Bash).")
        #expect(backend.sessions[0].stopCount == 1)
        // A conversation that was not safe to hold is not one to continue.
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Next"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        #expect(backend.sessions.last?.request.resumeSessionID == nil)
    }

    @Test func aSessionWithoutTheSandboxIsStoppedAndFails() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [.started(sessionID: "m", tools: CourtFixture.mantriTools, sandboxed: false)])
        await core.send(.issueOrder(text: "Go"))
        let failed = try await log.order(.failed)
        #expect(failed.failure == "Stopped for safety: commands could not be confined to the working folder.")
    }

    @Test func mantriUsingAToolOfTheRuntimesOwnStopsTheOrder() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts, .toolUsed(.orchestrator, tool: "Bash", detail: "ls")])
        await core.send(.issueOrder(text: "Go"))
        #expect(try await log.order(.failed).failure == "Stopped for safety: MANTRI tried to use Bash directly.")

        backend.script(.mantri, [fixture.mantriStarts, .delegated(id: "x", agentType: "general-purpose", summary: "s", brief: "b")])
        await core.send(.issueOrder(text: "Again"))
        try await TestSupport.eventually {
            try await log.snapshot(from: core).orders.last?.order.failure == "Stopped for safety: MANTRI started a helper the court does not know."
        }
    }

    @Test func aMemberOutsideItsLimitsIsStoppedAndMantriIsTold() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Plan it") + fixture.delegates("c2", to: "senapati", "Build it")
                    + fixture.delegates("c3", to: "acharya", "Review it"),
                saying: "My King, at work."))
        // ACHARYA offered a tool that changes files; SENAPATI with no sandbox; ACHARYA using a tool it was not given.
        backend.script(.acharya, [.started(sessionID: "a-1", tools: CourtFixture.memberTools[.acharya]! + ["Write"], sandboxed: true)])
        backend.script(.senapati, [.started(sessionID: "s-1", tools: CourtFixture.memberTools[.senapati]!, sandboxed: false)])
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-2"), .toolUsed(.orchestrator, tool: "Bash", detail: "rm -rf /")])
        backend.script(.mantri, fixture.turn(saying: "My King, the court was stopped for safety."))
        backend.script(.mantri, fixture.turn(saying: "My King, the court was stopped for safety."))
        backend.script(.mantri, fixture.turn(saying: "My King, the court was stopped for safety."))
        await core.send(.issueOrder(text: "Plan, build, review"))

        // The order does not fail with them: MANTRI hears what happened and reports it.
        _ = try await log.order(.reported)
        let tasks = try #require(try await log.snapshot(from: core).orders.first?.delegations)
        #expect(tasks.map(\.status) == [.failed, .failed, .failed])
        #expect(tasks[0].result == "Stopped for safety: ACHARYA was offered tools it should not have (Write).")
        #expect(tasks[1].result == "Stopped for safety: commands could not be confined to the working folder.")
        #expect(tasks[2].result == "Stopped for safety: ACHARYA tried to use Bash, which it was not given.")
        #expect(backend.sessions.filter { $0.persona != .mantri }.allSatisfy { $0.stopCount == 1 })
        let told = backend.sessions(of: .mantri).dropFirst().map(\.request.message).joined()
        #expect(told.contains("ACHARYA did not finish task \(tasks[0].id)"))
        #expect(told.contains("Stopped for safety: commands could not be confined"))
    }

    @Test func aMemberWhoseSessionDiesIsHeldAndStoppingItTellsMantriTheReason() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, asking."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .said(.orchestrator, text: "Starting."), .ended(exitCode: 1, errorOutput: "boom")])
        backend.script(.mantri, fixture.turn(saying: "My King, ACHARYA failed: boom."))
        await core.send(.issueOrder(text: "Plan it"))

        // With no tries to spare it is held for the King, not failed (see StuckTaskTests).
        let stuck = try await log.first { event -> StuckTask? in
            if case .stuckTasksChanged(let stuck) = event { return stuck.first }
            return nil
        }
        #expect(stuck.why == .crashing)
        #expect(stuck.lastError == "boom")
        await core.send(.stopTask(delegationID: stuck.delegationID))
        _ = try await log.order(.reported)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.status == .stopped)
        #expect(task.result?.hasSuffix("its session on Claude Code ended abruptly on its last try: boom.") == true)
        let told = try #require(backend.sessions(of: .mantri).last?.request.message)
        #expect(told.contains("ACHARYA did not finish task \(task.id) (\"Plan it\")"))
        #expect(told.contains("boom"))
    }

    @Test func whenMantrisTurnFailsTheOrderFailsAndItsTasksAreStopped() async throws {
        let (core, log) = try await fixture.readyCore()
        let order = try await orderWithTwoAtWork(core, log)
        backend.script(.mantri, [fixture.mantriStarts, .turnResult(text: "API Error: overloaded", isError: true), .ended(exitCode: 1, errorOutput: "")])
        backend.sessions(of: .acharya)[0].push(fixture.reports("The plan."))

        let failed = try await log.order(.failed)
        #expect(failed.id == order.id)
        #expect(failed.failure == "API Error: overloaded")
        // The task still at work is not left running under an order nobody will report.
        #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.status) == [.completed, .stopped])
        try await TestSupport.eventually { !fixture.notifier.posted.isEmpty }
        #expect(
            fixture.notifier.posted == [
                .init(title: "Order failed · \(fixture.workspace.lastPathComponent)", body: "“Plan and build”: API Error: overloaded")
            ])
        #expect(fixture.notifier.orderIDs == [order.id])
    }

    @Test func aTurnThatEndsWithoutAWordFailsWithItsReason() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts, .ended(exitCode: 2, errorOutput: "stderr text")])
        await core.send(.issueOrder(text: "One"))
        #expect(try await log.order(.failed).failure == "stderr text")

        backend.script(.mantri, [fixture.mantriStarts, .ended(exitCode: 7, errorOutput: "")])
        await core.send(.issueOrder(text: "Two"))
        try await TestSupport.eventually {
            try await log.snapshot(from: core).orders.last?.order.failure == "Claude Code ended without a report (exit code 7)."
        }
    }

    @Test func aTurnThatGivesOutWorkAndSaysNothingLeavesTheWorkRunning() async throws {
        let (core, log) = try await fixture.readyCore()
        // MANTRI delegates and ends the turn cleanly, without a word.
        backend.script(
            .mantri,
            [fixture.mantriStarts] + fixture.delegates("c1", to: "acharya", "Plan it")
                + [.turnResult(text: "", isError: false), fixture.ends])
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.mantri, fixture.turn(saying: "My King, the plan is ready."))
        await core.send(.issueOrder(text: "Plan it"))

        let task = try await log.delegation(.running, persona: .acharya)
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
        try await Task.sleep(for: .milliseconds(100))
        // The order goes on, and the task it gave out is not stopped.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.runningOrderIDs.count == 1)
        #expect(snapshot.orders.first?.order.status == .running)
        let member = try #require(backend.sessions(of: .acharya).first)
        #expect(member.stopCount == 0)

        member.push(fixture.reports("The plan."))
        #expect(try await log.order(.reported).failure == nil)
        let record = try #require(try await log.snapshot(from: core).orders.first)
        #expect(record.report?.text == "My King, the plan is ready.")
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.id == task.id)
    }

    @Test func aTurnThatSaysNothingWithNothingLeftToWaitForStillFails() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts, .turnResult(text: "", isError: false), fixture.ends])
        await core.send(.issueOrder(text: "Say something"))
        #expect(try await log.order(.failed).failure == "Claude Code ended without a report (exit code 0).")
        #expect(try await log.snapshot(from: core).runningOrderIDs.isEmpty)
    }

    @Test func anOrderThatCannotBeSentFailsAndTheNextStillRuns() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.refuses = [.mantri]
        await core.send(.issueOrder(text: "One"))
        #expect(try await log.order(.failed).failure?.hasPrefix("The order could not be sent:") == true)

        backend.refuses = []
        backend.script(.mantri, fixture.turn(saying: "My King, yes."))
        await core.send(.issueOrder(text: "Two"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
    }
}

/// Quitting and reopening: nothing is left running, and nothing is lost.
@Suite(.removesItsFolders) struct CourtCoreLifecycleTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    @Test func aTaskAtWorkWhenTheAppQuitsIsTakenUpAgainAndItsResultReachesTheKing() async throws {
        var folder = URL(fileURLWithPath: "/")
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it", brief: "Build app.py."), saying: "My King, building."))
            backend.script(.senapati, [fixture.starts(.senapati, session: "senapati-1"), .toolUsed(.orchestrator, tool: "Write", detail: "app.py")])
            await core.send(.issueOrder(text: "Build it"))
            _ = try await log.first { event -> Bool? in
                if case .activity(let activity) = event, activity.text == "Write: app.py" { return true }
                return nil
            }
            _ = try await log.first { event -> Bool? in
                if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .waiting { return true }
                return nil
            }
            folder = backend.sessions(of: .senapati)[0].request.folder
            try fixture.write("half", to: "app.py", in: folder)

            // Quit. The session is stopped, so nothing is left running with nobody watching.
            #expect(await core.shutdown())
            #expect(backend.sessions(of: .senapati)[0].stopCount == 1)
            #expect(backend.sessions(of: .senapati)[0].hasEnded)
            #expect(fixture.notifier.posted.isEmpty)
        }

        // Reopen. Before anything else, the records show the order still running.
        let (core, log) = try await fixture.core()
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.order.status == .running)
        #expect(snapshot.orders.first?.delegations.first?.status == .running)
        #expect(snapshot.runningOrderIDs == snapshot.orders.map(\.id))
        #expect(backend.sessions.count == 2)

        backend.script(.senapati, fixture.work(.senapati, session: "senapati-1", reporting: "Built app.py after the pause."))
        backend.script(.mantri, fixture.turn(saying: "My King, app.py is built."))
        await core.send(.checkBackends)

        _ = try await log.order(.reported)
        try await fixture.delivered(log)
        // The task carried on in the conversation it was in, in the folder it was in.
        let resumed = backend.sessions(of: .senapati)[1]
        #expect(resumed.request.resumeSessionID == "senapati-1")
        #expect(resumed.request.message == CourtCore.resumeMessage)
        #expect(resumed.request.folder == folder)
        #expect(backend.sessions(of: .senapati).count == 2)

        snapshot = try await log.snapshot(from: core)
        let record = try await log.record(of: try #require(snapshot.orders.first).id, from: core)
        #expect(record.report?.text == "My King, app.py is built.")
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.result == "Built app.py after the pause.")
        #expect(record.activity.contains { $0.text == "Taking the task up again after the app was closed." })
        // What it had written before the quit was still there, and was brought in with the rest.
        #expect(fixture.read("app.py", in: fixture.workspace) == "half")
        #expect(backend.sessions(of: .mantri).last?.request.message.contains("Built app.py after the pause.") == true)
        #expect(
            fixture.notifier.posted == [
                .init(title: "Report to read · \(fixture.workspace.lastPathComponent)", body: "MANTRI: My King, app.py is built.")
            ])
    }

    @Test func theBranchATaskStartedFromIsRememberedAcrossARelaunch() async throws {
        let (git, workspace) = (Git(), fixture.workspace)
        try fixture.write("x", to: "a.txt", in: workspace)
        try git.run(["init"], in: workspace)
        try git.run(["add", "-A"], in: workspace)
        try git.run(["-c", "user.name=King", "-c", "user.email=king@example.com", "commit", "-m", "First"], in: workspace)
        let started = try git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: workspace)
        var folder = URL(fileURLWithPath: "/")
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
            backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
            await core.send(.issueOrder(text: "Build it"))
            folder = URL(fileURLWithPath: try #require(try await log.delegation(.running, persona: .senapati).folder))
            // Until the court itself has seen the turn end: what a turn cut short was told is told again.
            try await TestSupport.eventually {
                try await log.snapshot(from: core).personas.contains { $0.persona == .mantri && $0.status == .waiting }
            }
            try fixture.write("built", to: "app.py", in: folder)
            #expect(await core.shutdown())
        }
        // The King switches branch while the app is closed.
        try git.run(["checkout", "-b", "release"], in: workspace)

        let (core, log) = try await fixture.core()
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built app.py."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is kept aside."))
        await core.send(.checkBackends)

        _ = try await log.order(.reported)
        let outcome = try #require(try await log.snapshot(from: core).orders.first?.delegations.first?.outcome)
        #expect(outcome.contains("the task started from branch \(started), and branch release is checked out there now"))
        #expect(fixture.read("app.py", in: workspace) == nil)
        #expect(fixture.read("app.py", in: folder) == "built")
    }

    @Test func aResultMantriHadNotHeardWhenTheAppQuitIsToldAfterReopening() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Work it out"), saying: "My King, asking."))
            backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The answer is 42."))
            // MANTRI is in the middle of hearing the result when the app quits.
            backend.script(.mantri, [fixture.mantriStarts])
            await core.send(.issueOrder(text: "Work it out"))
            _ = try await log.delegation(.completed)
            try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
            #expect(await core.shutdown())
            #expect(backend.sessions(of: .mantri)[1].stopCount == 1)
        }

        backend.script(.mantri, fixture.turn(saying: "My King, the answer is 42."))
        let (core, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)

        // The finished task is not run again; MANTRI is simply told once more.
        #expect(backend.sessions(of: .acharya).count == 1)
        let retold = try #require(backend.sessions(of: .mantri).last)
        #expect(retold.request.message.contains("The answer is 42."))
        #expect(!retold.request.message.contains("[Court note]"))
        #expect(retold.request.resumeSessionID == "mantri-1")
        #expect(try await log.snapshot(from: core).orders.first?.report?.text == "My King, the answer is 42.")
    }

    @Test func aResultHandedBackJustAsTheAppQuitsIsKept() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.stopDelay = 0.2
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Work it out"), saying: "My King, asking."))
            // It has handed its work back, but its session has not ended yet.
            backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolCalled(callID: "r", tool: .report, arguments: ["result": "42."])])
            await core.send(.issueOrder(text: "Work it out"))
            try await TestSupport.eventually { backend.sessions(of: .acharya).first?.answer(to: "r") != nil }
            #expect(await core.shutdown())
            _ = try await log.delegation(.completed)
        }

        backend.script(.mantri, fixture.turn(saying: "My King, 42."))
        let (_, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).count == 1)
        #expect(backend.sessions(of: .mantri).last?.request.message.contains("42.") == true)
    }

    @Test func anOrderCutShortInMantrisFirstTurnIsToldAgainWithoutGivingItsWorkOutTwice() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            // MANTRI has given out the work but not finished its turn; ACHARYA's session has not even started.
            backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."))
            await core.send(.issueOrder(text: "Plan the thing"))
            _ = try await log.delegation(.running)
            #expect(await core.shutdown())
        }

        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, I have asked for the plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, here is the plan."))
        let (core, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)

        // The task had no conversation to continue, so it starts from its brief.
        let again = backend.sessions(of: .acharya)[1]
        #expect(again.request.resumeSessionID == nil)
        #expect(again.request.message == "Plan the thing.")
        #expect(await log.activity.contains { $0.text == "Starting the task again after the app was closed." })
        // MANTRI hears the order again, with a note not to give the work out twice.
        let retold = try #require(backend.sessions(of: .mantri).first { $0.request.message.contains("Plan the thing") && $0 !== backend.sessions(of: .mantri)[0] })
        #expect(retold.request.message.hasPrefix("[Court note] The court was closed while you were handling this order."))
        #expect(retold.request.message.hasSuffix("Plan the thing"))
        #expect(try await log.snapshot(from: core).orders.first?.delegations.count == 1)
        #expect(try await log.snapshot(from: core).orders.first?.report != nil)
    }

    @Test func anOrderCutShortBeforeAnyWorkWasGivenOutIsSimplyToldAgain() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, [fixture.mantriStarts])
            await core.send(.issueOrder(text: "What day is it?"))
            _ = try await log.order(.running)
            try await TestSupport.eventually { backend.sessions.count == 1 }
            #expect(await core.shutdown())
        }
        backend.script(.mantri, fixture.turn(saying: "My King, Tuesday."))
        let (_, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)
        #expect(backend.sessions.last?.request.message == "What day is it?")
    }

    @Test func aTaskWhoseConversationIsGoneStartsAgainFromItsBrief() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."), saying: "My King, asking."))
            backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolUsed(.orchestrator, tool: "Read", detail: "x")])
            await core.send(.issueOrder(text: "Plan the thing"))
            _ = try await log.first { event -> Bool? in
                if case .activity(let activity) = event, activity.text == "Read: x" { return true }
                return nil
            }
            #expect(await core.shutdown())
        }
        backend.script(.acharya, [.conversationLost, .ended(exitCode: 1, errorOutput: "No conversation found with session ID: a-1")])
        backend.script(.acharya, fixture.work(.acharya, session: "a-2", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        let (core, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)

        let sessions = backend.sessions(of: .acharya)
        #expect(sessions.map(\.request.resumeSessionID) == [nil, "a-1", nil])
        // The fresh session is given what the lost one did, then its brief.
        #expect(sessions[2].request.message.hasPrefix(HandoffBrief.marker))
        #expect(sessions[2].request.message.contains("Read: x"))
        #expect(sessions[2].request.message.hasSuffix("\n\nPlan the thing."))
        #expect(try await log.snapshot(from: core).orders.first?.delegations.map(\.result) == ["The plan."])
    }

    @Test func aTaskWhoseFolderIsGoneFailsAndMantriIsTold() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
            await core.send(.issueOrder(text: "Build it"))
            let task = try await log.delegation(.running)
            try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
            #expect(await core.shutdown())
            try FileManager.default.removeItem(atPath: try #require(task.folder))
        }
        backend.script(.mantri, fixture.turn(saying: "My King, the work was lost."))
        let (core, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)
        let task = try #require(try await log.snapshot(from: core).orders.first?.delegations.first)
        #expect(task.status == .failed)
        #expect(task.result == "The folder this task was working in is gone.")
        #expect(backend.sessions(of: .senapati).count == 1)
    }

    @Test func anOrderWithNothingLeftToWaitForIsClosedOnReopening() async throws {
        do {
            // As the records would be if the app had been killed between two writes.
            let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
            try store.save(Order(id: "stranded", text: "Lost", workspacePath: fixture.workspace.path, status: .running, createdAt: Date()))
        }
        let (core, log) = try await fixture.readyCore()
        let failed = try await log.order(.failed)
        #expect(failed.id == "stranded")
        #expect(failed.failure == "The app closed while this order was running.")
        #expect(try await log.snapshot(from: core).runningOrderIDs.isEmpty)
        #expect(backend.sessions.isEmpty)
    }

    @Test func aCourtThatOnlyLooksLeavesUnfinishedWorkAsItFoundIt() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, planning."))
            backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
            await core.send(.issueOrder(text: "Plan it"))
            _ = try await log.delegation(.running, persona: .acharya)
            try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }
            #expect(await core.shutdown())
            // And an order with nothing left to wait for, which a court at work would close.
            let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
            try store.save(Order(id: "stranded", text: "Lost", workspacePath: fixture.workspace.path, status: .running, createdAt: Date()))
        }
        let started = backend.sessions.count

        // As `mantri-court check` and `mantri-court show` open the court.
        let looking = try TestSupport.core(in: fixture.records, backend: backend, takesUpWork: false)
        let log = await EventLog(looking)
        await looking.send(.checkBackends)
        _ = try await log.first { event -> Bool? in
            if case .readinessChanged(let readiness) = event, readiness.isReady { return true }
            return nil
        }
        await looking.send(.issueOrder(text: "Another"))
        await looking.send(.stopOrder(orderID: "stranded"))
        try await Task.sleep(for: .milliseconds(100))

        // No session was started, and every order is as it was.
        #expect(backend.sessions.count == started)
        let snapshot = try await log.snapshot(from: looking)
        #expect(snapshot.orders.map(\.order.status) == [.running, .running])
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running])
        #expect(await log.notices == ["This court is only looking at the records, so it cannot take an order."])

        // The app, opening afterwards, still finds the task to take up.
        let (core, appLog) = try await fixture.readyCore()
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 2 }
        #expect(backend.sessions(of: .acharya).last?.request.resumeSessionID == "a-1")
        #expect(try await appLog.order(.failed).id == "stranded")
        _ = core
    }

    @Test func workLeftUnfinishedWaitsUntilClaudeIsReady() async throws {
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, [fixture.mantriStarts])
            await core.send(.issueOrder(text: "Wait for me"))
            _ = try await log.order(.running)
            try await TestSupport.eventually { backend.sessions.count == 1 }
            #expect(await core.shutdown())
        }
        backend.readiness = .notSignedIn(version: "1", path: "/fake/claude")
        let (core, log) = try await fixture.readyCore()
        try await Task.sleep(for: .milliseconds(100))
        #expect(backend.sessions.count == 1)
        #expect(try await log.snapshot(from: core).runningOrderIDs.count == 1)

        backend.readiness = .ready(version: "1", path: "/fake/claude")
        backend.script(.mantri, fixture.turn(saying: "My King, here."))
        await core.send(.checkBackends)
        _ = try await log.order(.reported)
    }

    // MARK: Shutdown itself

    @Test func shutdownWaitsUntilEverySessionHasEndedAndLeavesTheOrderRunning() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.stopDelay = 0.4
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "acharya", "Plan it"))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        await core.send(.issueOrder(text: "Cut short by quitting"))
        _ = try await log.delegation(.running)

        let started = Date()
        #expect(await core.shutdown())
        #expect(Date().timeIntervalSince(started) >= 0.4)
        #expect(backend.sessions.map(\.stopCount) == [1, 1])
        #expect(backend.sessions.allSatisfy { $0.hasEnded })

        // On disk the order is still the court's to finish.
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        let record = try #require(try store.loadRecords().first)
        #expect(record.order.status == .running)
        #expect(record.delegations.first?.status == .running)
        #expect(try store.waitingInbox().map(\.text) == ["Cut short by quitting"])
        #expect(try store.tasksOfRunningOrders().first?.sessionID == "a-1")
        // A court that is closing takes no more orders.
        await core.send(.issueOrder(text: "Too late"))
        #expect(try store.loadRecords().count == 1)
    }

    @Test func shutdownGivesUpOnASessionThatNeverEnds() async throws {
        let (core, log) = try await fixture.core(shutdownTimeout: 0.3)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        backend.stopDelay = nil
        backend.script(.mantri, [fixture.mantriStarts])
        await core.send(.issueOrder(text: "Never ends"))
        _ = try await log.order(.running)
        try await TestSupport.eventually { backend.sessions.count == 1 }

        let started = Date()
        #expect(!(await core.shutdown()))
        #expect(Date().timeIntervalSince(started) >= 0.3)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func shutdownWithNothingRunningReturnsAtOnce() async throws {
        let (core, _) = try await fixture.readyCore()
        #expect(await core.shutdown())
        #expect(backend.sessions.isEmpty)
    }

    /// Gives SENAPATI's sessions to `real`, a real process, and every
    /// other persona's to the fixture's scripted backend.
    private struct SplitBackend: SessionBackend {
        var fake: FakeBackend
        var real: ProcessBackend
        var id: BackendID { fake.id }
        var displayName: String { fake.displayName }
        var abilities: BackendAbilities { fake.abilities }
        func checkReadiness(account: BackendAccount) async -> BackendReadiness { await fake.checkReadiness(account: account) }
        func offeredToolNames(for persona: CourtDefinition.Persona) -> Set<String> { fake.offeredToolNames(for: persona) }
        func courtToolNames(for persona: CourtDefinition.Persona) -> Set<String> { fake.courtToolNames(for: persona) }
        func run(_ request: SessionRequest) throws -> SessionRun {
            request.persona.info.id == .senapati ? try real.run(request) : try fake.run(request)
        }
    }

    private func storedProcesses() throws -> [CourtStore.SessionProcess] {
        try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).sessionProcesses()
    }

    /// The app is killed while SENAPATI's session, and a command it started,
    /// are running. At the next launch that session is ended, command and
    /// all, before the task is taken up again, so it never runs twice.
    @Test func aSessionLeftRunningByACrashIsEndedBeforeItsTaskIsTakenUpAgain() async throws {
        // SENAPATI's session starts a build in the background and waits on it.
        let real = ProcessBackend(script: "sleep 300 & echo started; wait")
        do {
            let core = try TestSupport.core(in: fixture.records, backend: SplitBackend(fake: backend, real: real))
            let log = await EventLog(core)
            await core.send(.checkBackends)
            await core.send(.chooseWorkspace(path: fixture.workspace.path))
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "At work."))
            await core.send(.issueOrder(text: "Build it"))
            _ = try await log.delegation(.running, persona: .senapati)
            try await TestSupport.eventually { try self.storedProcesses().contains { $0.pid == real.pid } }
            // The session is up, and its conversation is recorded for taking the task up again.
            try await TestSupport.eventually {
                try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).tasksOfRunningOrders()
                    .contains { $0.sessionID == "process" }
            }
            // The app is killed: nothing it would have done from here on happens.
            real.abandon()
        }
        let pid = try #require(real.pid)
        let leftover = try #require(try storedProcesses().first { $0.pid == pid })
        #expect(leftover.delegationID != nil)
        try await TestSupport.eventually { !ProcessTree.descendants(of: pid).isEmpty }
        let build = try #require(ProcessTree.descendants(of: pid).first)
        #expect(ProcessTree.isAlive(pid, startedAt: leftover.startTime), "the session is still running after the crash")

        // The next launch.
        let aliveWhenTakenUp = LockedFlag()
        backend.onRun = { request in
            if request.persona.info.id == .senapati {
                aliveWhenTakenUp.set(
                    ProcessTree.isAlive(pid, startedAt: leftover.startTime)
                        || ProcessTree.isAlive(build.pid, startedAt: build.startTime))
            }
        }
        backend.script(.senapati, fixture.work(.senapati, session: "process", reporting: "Built it after the crash."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        _ = try await log.order(.reported)

        #expect(!ProcessTree.isAlive(pid, startedAt: leftover.startTime))
        #expect(!ProcessTree.isAlive(build.pid, startedAt: build.startTime), "the command the session started is ended too")
        #expect(aliveWhenTakenUp.value == false, "the old session was ended before the task was taken up again")
        let resumed = try #require(backend.sessions(of: .senapati).first)
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(resumed.request.resumeSessionID == "process")
        #expect(
            await log.activity.contains {
                $0.persona == .sarathi && $0.delegationID == leftover.delegationID && $0.text.hasPrefix("Ended a session the last launch left running")
            })
        #expect(try storedProcesses().isEmpty)
        await core.shutdown()
    }

    /// A record of a session whose process is gone, or whose id now belongs
    /// to another program, is cleared away; nothing is signalled, and the
    /// task is taken up once.
    @Test func aStaleSessionRecordIsClearedAndTheTaskTakenUpOnce() async throws {
        let taskID: String
        let orderID: String
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "At work."))
            backend.script(.senapati, [fixture.starts(.senapati, session: "senapati-1")])
            await core.send(.issueOrder(text: "Build it"))
            let task = try await log.delegation(.running, persona: .senapati)
            (taskID, orderID) = (task.id, task.orderID)
            // Wait until the core has heard MANTRI's turn end, not only until the session has
            // sent its end. A quit in between leaves the order unheard, so the next launch
            // rightly tells MANTRI of it again, in a turn this test has no script for.
            _ = try await log.first { event -> Bool? in
                if case .personaChanged(let state) = event, state.persona == .mantri, state.status == .waiting { return true }
                return nil
            }
            #expect(await core.shutdown())
        }

        // A session that has exited...
        let gone = try LineProcess(
            executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], environment: [:], workingDirectory: nil,
            input: nil)
        for await _ in gone.output {}
        // ...and one whose process id has since been given to an unrelated program.
        let unrelated = try LineProcess(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["60"], environment: [:], workingDirectory: nil,
            input: nil)
        defer { unrelated.stop() }
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        try store.save(
            CourtStore.SessionProcess(
                id: "exited", pid: gone.processIdentifier, startTime: gone.startTime, orderID: orderID, delegationID: taskID))
        try store.save(
            CourtStore.SessionProcess(
                id: "reused", pid: unrelated.processIdentifier, startTime: unrelated.startTime - 3600, orderID: orderID,
                delegationID: taskID))

        backend.script(.senapati, fixture.work(.senapati, session: "senapati-1", reporting: "Built it."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        _ = try await log.order(.reported)

        #expect(ProcessTree.isAlive(unrelated.processIdentifier, startedAt: unrelated.startTime), "an unrelated program is left alone")
        #expect(backend.sessions(of: .senapati).count == 2, "one session before the quit, and one that took the task up")
        #expect(backend.sessions(of: .senapati).last?.request.resumeSessionID == "senapati-1")
        #expect(!(await log.activity.contains { $0.text.hasPrefix("Ended a session the last launch left running") }))
        #expect(try storedProcesses().isEmpty)
        await core.shutdown()
    }

    #if !os(Windows)
    /// The case the wait exists for: a session that ignores the polite stop
    /// is killed by this process a few seconds later. Shutdown must still be
    /// waiting then, and must not return while the process is alive.
    /// Windows has no polite stop to ignore.
    @Test func shutdownOutlastsAProcessThatIgnoresThePoliteStop() async throws {
        let stubborn = ProcessBackend(script: "trap '' TERM; echo started; while :; do sleep 1; done")
        let core = try TestSupport.core(in: fixture.records, backend: stubborn)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        await core.send(.issueOrder(text: "Runs a process that will not stop when asked"))
        _ = try await log.order(.running)
        // Wait for the script's first line, which means the TERM trap is in place. A fixed wait was
        // sometimes too short on a loaded machine: the polite stop then came before the trap and ended it at once.
        try await TestSupport.eventually { stubborn.hasSpoken }
        let pid = try #require(stubborn.pid)
        #expect(kill(pid, 0) == 0, "the process should be running before shutdown")

        let started = Date()
        let ended = await core.shutdown()
        let took = Date().timeIntervalSince(started)

        #expect(ended)
        #expect(took >= LineProcess.killGrace, "the polite stop was ignored, so only the forced kill can have ended it")
        #expect(kill(pid, 0) == -1, "the process must be gone when shutdown returns")
    }
    #endif
}

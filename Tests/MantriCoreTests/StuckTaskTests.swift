import CourtContract
import Darwin
import Foundation
import Testing

@testable import MantriCore

/// A task the court stops trying, said plainly: a tool that keeps refusing,
/// a reply cut off at a length limit, a member that keeps crashing. Played
/// on scripted stub tools, so each session's end can be chosen.
@Suite(.removesItsFolders) struct StuckTaskTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    static let overloaded = "API Error: 529 Overloaded. The service is busy."
    static let cutOff =
        "API Error: Claude's response exceeded the 32000 output token maximum. To configure this behavior, set the "
        + "CLAUDE_CODE_MAX_OUTPUT_TOKENS environment variable."

    init() throws {
        fixture = try CourtFixture()
    }

    /// A session the tool answers with an error of its own.
    private func refused(_ session: String, _ words: String = Self.overloaded) -> [SessionEvent] {
        [fixture.starts(.acharya, session: session), .turnResult(text: words, isError: true), .ended(exitCode: 1, errorOutput: "")]
    }

    /// A session that ends abruptly, with no answer from the tool.
    private func crashed(_ session: String) -> [SessionEvent] {
        [fixture.starts(.acharya, session: session), .ended(exitCode: 134, errorOutput: "Abort trap: 6")]
    }

    /// A court with Claude Code and Codex, and an order whose ACHARYA task runs `sessions`, one after another.
    private func order(
        _ sessions: [[SessionEvent]], retries: [TimeInterval], crashLoop: CourtCore.CrashLoop = .standard,
        stuckWait: TimeInterval = CourtCore.standardStuckWait
    ) async throws -> (CourtCore, EventLog, FakeBackend) {
        let codex = FakeBackend(id: .codex, displayName: "Codex")
        let core = try TestSupport.core(
            in: fixture.records, registry: BackendRegistry([backend, codex]), turnRetryDelays: retries, crashLoop: crashLoop,
            stuckWait: stuckWait, notifier: fixture.notifier)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."), saying: "At work."))
        for session in sessions { backend.script(.acharya, session) }
        await core.send(.issueOrder(text: "Plan"))
        return (core, log, codex)
    }

    /// The first hold the court announces. The court must be kept alive meanwhile: its tries are timed on it.
    private func held(_ log: EventLog, after seen: Int = 0) async throws -> StuckTask {
        try await log.first(after: seen) { event -> StuckTask? in
            if case .stuckTasksChanged(let stuck) = event { return stuck.first }
            return nil
        }
    }

    // MARK: - A tool that keeps refusing

    @Test func aToolThatKeepsRefusingHoldsTheTaskNamingTheToolAndWhatItSaidLast() async throws {
        let (core, log, _) = try await order(
            (1...6).map { refused("a-\($0)", $0 == 4 ? "API Error: 500 Internal server error." : Self.overloaded) },
            retries: [0.05, 0.05, 0.05])
        let stuck = try await held(log)
        // Counted: the first session and every try after it, and no more.
        #expect(stuck.tries == 4)
        #expect(stuck.why == .refused)
        #expect(stuck.backend == .claude)
        #expect(stuck.lastError == "API Error: 500 Internal server error.")
        #expect(stuck.movableTo == [.codex])
        #expect(stuck.triesAgainAt == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(backend.sessions(of: .acharya).count == 4)

        // Held, not failed: the order waits on the King, and MANTRI is not woken.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running])
        #expect(snapshot.stuckTasks.map(\.delegationID) == [stuck.delegationID])
        #expect(snapshot.personas.first { $0.persona == .acharya }?.detail == "Held: Claude Code kept failing; waits for your word")
        #expect(snapshot.personas.first { $0.persona == .mantri }?.detail == "Waiting for your word on ACHARYA's held task")
        #expect(backend.sessions(of: .mantri).count == 1)
        #expect(
            await log.activity.contains {
                $0.persona == .sarathi && $0.text.hasPrefix("Claude Code answered ACHARYA's last 4 tries with an error, so the court has stopped trying.")
                    && $0.text.contains("API Error: 500 Internal server error.")
            })
        // The King hears of it outside the window too.
        try await TestSupport.eventually { fixture.notifier.posted.contains { $0.title == "Claude Code keeps refusing ACHARYA's task" } }

        // Stopped: MANTRI hears why it was held.
        backend.script(.mantri, fixture.turn(saying: "My King, I will find another way."))
        await core.send(.stopTask(delegationID: stuck.delegationID))
        _ = try await log.order(.reported)
        let record = try await log.record(of: stuck.orderID, from: core)
        let task = try #require(record.delegations.first)
        #expect(task.status == .stopped)
        #expect(task.result?.contains("It had been held because Claude Code answered every try with an error: API Error: 500") == true)
        #expect(try await log.snapshot(from: core).stuckTasks.isEmpty)
    }

    @Test func aHeldTaskWaitsAndThenTriesAgainWithAsManyTriesAsAtFirst() async throws {
        let (core, log, _) = try await order([refused("a-1"), refused("a-2")], retries: [0.05], stuckWait: 0.3)
        let stuck = try await held(log)
        #expect(stuck.tries == 2)

        backend.script(.acharya, refused("a-1"))
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        let seen = await log.events.count
        await core.send(.waitOnStuckTask(delegationID: stuck.delegationID))
        let waiting = try await held(log, after: seen)
        #expect(waiting.triesAgainAt != nil)
        #expect(backend.sessions(of: .acharya).count == 2)
        // A second word to wait changes nothing.
        await core.send(.waitOnStuckTask(delegationID: stuck.delegationID))

        // After the wait it is tried again, and is given its retry once more.
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).count == 4)
        #expect(try await log.snapshot(from: core).stuckTasks.isEmpty)
        #expect(await log.activity.contains { $0.text == "Trying the task again on Claude Code, after the wait the King chose." })
    }

    @Test func aHeldTaskIsMovedToAnotherToolAtTheKingsWord() async throws {
        let (core, log, codex) = try await order([refused("a-1"), refused("a-2")], retries: [0.05])
        let stuck = try await held(log)
        // Not to the tool it is held on.
        await core.send(.moveTask(delegationID: stuck.delegationID, backend: .claude))
        try await TestSupport.eventually {
            await log.notices.contains("The task is held on Claude Code already. Wait and try again there, or move it to another tool.")
        }

        codex.script(.acharya, fixture.work(.acharya, session: "x-1", reporting: "Planned on Codex."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.moveTask(delegationID: stuck.delegationID, backend: .codex))
        _ = try await log.order(.reported)
        // Afresh on Codex, with a summary of the work so far.
        let moved = try #require(codex.sessions(of: .acharya).first).request
        #expect(moved.resumeSessionID == nil)
        #expect(moved.message.hasPrefix(HandoffBrief.marker))
        let record = try await log.record(of: stuck.orderID, from: core)
        let switched = try #require(record.toolUses.first { $0.persona == .acharya && $0.backend == .codex })
        #expect(switched.switchedFrom == .claude)
        #expect(switched.switchReason == .keptFailing)
        #expect(record.activity.contains { $0.persona == .sarathi && $0.text == "The King moved the task to Codex." })
        #expect(record.delegations.first?.status == .completed)
    }

    // MARK: - A reply cut off at a length limit

    @Test func aReplyCutOffAtALengthLimitIsNamedAsThatAndNotAsAnErrorInGeneral() async throws {
        let (core, log, _) = try await order([refused("a-1", Self.cutOff), refused("a-2", Self.cutOff)], retries: [0.05])
        let stuck = try await held(log)
        #expect(stuck.why == .lengthLimit)
        #expect(stuck.lastError == Self.cutOff)
        let notes = await log.activity.filter { $0.delegationID == stuck.delegationID }.map(\.text)
        #expect(notes.contains { $0.hasPrefix("Claude Code cut the reply off at its length limit: API Error: Claude's response exceeded") })
        #expect(!notes.contains { $0.hasPrefix("The session ended with an error") })
        #expect(notes.contains { $0.hasPrefix("Claude Code cut ACHARYA's reply off at its length limit on the last of 2 tries") })
        withExtendedLifetime(core) {}
    }

    @Test func lengthLimitsAreToldFromOtherErrors() {
        #expect(CourtCore.isLengthLimit(Self.cutOff))
        #expect(CourtCore.isLengthLimit("Prompt is too long"))
        #expect(CourtCore.isLengthLimit("stream error: context_length_exceeded"))
        #expect(CourtCore.isLengthLimit("Your input exceeds the context window of this model."))
        #expect(!CourtCore.isLengthLimit(Self.overloaded))
        #expect(!CourtCore.isLengthLimit("API Error: Unable to connect to API (ConnectionRefused)"))
        #expect(!CourtCore.isLengthLimit("Claude AI usage limit reached"))
    }

    // MARK: - A member that keeps crashing

    @Test func aMemberThatCrashesSeveralTimesInAShortSpanIsHeldRatherThanStartedAgain() async throws {
        // Tries enough for six more sessions: it is the crashes that hold it, after the third.
        let (core, log, _) = try await order(
            (1...7).map { crashed("a-\($0)") }, retries: Array(repeating: 0.05, count: 6),
            crashLoop: CourtCore.CrashLoop(count: 3, within: 60))
        let stuck = try await held(log)
        #expect(stuck.why == .crashing)
        #expect(stuck.tries == 3)
        #expect(stuck.lastError == "Abort trap: 6")
        try await Task.sleep(for: .milliseconds(300))
        #expect(backend.sessions(of: .acharya).count == 3)
        #expect(
            await log.activity.contains {
                $0.persona == .sarathi && $0.text.hasPrefix("ACHARYA's session on Claude Code ended abruptly on each of its last 3 tries")
            })
        try await TestSupport.eventually { fixture.notifier.posted.contains { $0.title == "ACHARYA keeps crashing on Claude Code" } }
        withExtendedLifetime(core) {}
    }

    @Test func crashesFurtherApartThanTheSpanAreStartedAgain() async throws {
        let (core, log, _) = try await order(
            [crashed("a-1"), crashed("a-2"), crashed("a-3"), fixture.work(.acharya, session: "a-1", reporting: "The plan.")],
            retries: [0.05, 0.05, 0.05], crashLoop: CourtCore.CrashLoop(count: 2, within: 0))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).count == 4)
        #expect(!(await log.events.contains { if case .stuckTasksChanged(let s) = $0 { return !s.isEmpty } else { return false } }))
        withExtendedLifetime(core) {}
    }
}

/// A task's processes, read from the system: its session and what it
/// started while it works, and what it left running once it has stopped,
/// which the King can end.
@Suite(.removesItsFolders) struct TaskProcessTests {
    let fixture: CourtFixture
    let claude: FakeClaude

    init() throws {
        fixture = try CourtFixture()
        claude = try FakeClaude()
    }

    /// Reads the task's processes until `isEnough` says they are what is waited for.
    private func read(
        _ id: String, _ core: CourtCore, _ log: EventLog, until isEnough: @escaping @Sendable (TaskProcesses) -> Bool
    ) async throws -> TaskProcesses {
        let deadline = Date().addingTimeInterval(TestSupport.timeout)
        while Date() < deadline {
            let seen = await log.events.count
            await core.send(.readTaskProcesses(delegationID: id))
            let read = try await log.first(after: seen) { event -> TaskProcesses? in
                if case .taskProcessesRead(let read) = event, read.delegationID == id { return read }
                return nil
            }
            if isEnough(read) { return read }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TimedOut()
    }

    @Test func aTaskShowsWhatItRunsAndWhatItLeftRunningCanBeEnded() async throws {
        let core = try TestSupport.core(in: fixture.records, backend: claude.backend, notifier: fixture.notifier)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        // SENAPATI works in a copy of its own, where what slipped out can be found by the folder it works in.
        try claude.plan(.mantri, [["delegate": ["senapati"], "say": "At work."], ["say": "Heard."]])
        try claude.plan(.senapati, [["linger": true]])
        await core.send(.issueOrder(text: "Plan"))
        let task = try await log.first { event -> Delegation? in
            if case .delegationChanged(let delegation) = event, delegation.status == .running { return delegation }
            return nil
        }
        var left: pid_t = 0
        defer { if left > 0 { kill(left, SIGKILL) } }

        // At work: the session, the command under it, and the one that slipped out, with what each takes.
        let atWork = try await read(task.id, core, log) { read in
            read.processes.contains { $0.command.hasSuffix("sleep 61") } && read.processes.contains { $0.command.hasSuffix("sleep 62") }
        }
        left = try #require(atWork.processes.first { $0.command.hasSuffix("sleep 62") }).pid
        #expect(atWork.isAtWork)
        #expect(atWork.processes.first?.isSession == true)
        #expect(atWork.processes.filter(\.isSession).count == 1)
        #expect(atWork.processes.allSatisfy { $0.memoryBytes > 0 && $0.cpuPercent >= 0 })
        // Ending is for a task that has stopped.
        await core.send(.endTaskProcesses(delegationID: task.id))
        try await TestSupport.eventually { await log.notices.contains("That task is still at work. Stop the task to end what it runs.") }
        #expect(kill(left, 0) == 0)

        // Stopped: only what slipped out is still running.
        await core.send(.stopTask(delegationID: task.id))
        _ = try await log.first { event -> Bool? in
            if case .delegationChanged(let delegation) = event, delegation.id == task.id, delegation.status == .stopped { return true }
            return nil
        }
        let stopped = try await read(task.id, core, log) { !$0.isAtWork && $0.processes.count == 1 }
        #expect(stopped.processes.map(\.pid) == [left])
        #expect(stopped.processes.first?.isSession == false)

        // The King ends it.
        let seen = await log.events.count
        await core.send(.endTaskProcesses(delegationID: task.id))
        let ended = try await log.first(after: seen) { event -> TaskProcesses? in
            if case .taskProcessesRead(let read) = event, read.delegationID == task.id { return read }
            return nil
        }
        #expect(ended.processes.isEmpty)
        #expect(ended.problem == nil)
        #expect(kill(left, 0) != 0)
        left = 0
        #expect(await log.activity.contains { $0.persona == .sarathi && $0.text == "The King ended a process the task had left running." })
    }

    @Test func psLinesAreReadIntoFigures() {
        let read = ProcessStatus.parse("  412  12.5  20480 /bin/sleep 62\n 9 0.0 8 python3 -u fake claude --agent x\nnonsense\n")
        #expect(read[412] == TaskProcess(pid: 412, command: "/bin/sleep 62", cpuPercent: 12.5, memoryBytes: 20480 * 1024))
        #expect(read[9]?.command == "python3 -u fake claude --agent x")
        #expect(read.count == 2)
    }
}

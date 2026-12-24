// POSIX processes, signals and pipes throughout: not built on Windows (see
// WindowsEngineTests for Windows' own).
#if !os(Windows)
import CourtContract
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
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
        #expect(stuck.crashes == 3)
        #expect(stuck.crashSpan == 60)
        #expect(stuck.lastError == "Abort trap: 6")
        try await Task.sleep(for: .milliseconds(300))
        #expect(backend.sessions(of: .acharya).count == 3)
        #expect(
            await log.activity.contains {
                $0.persona == .sarathi
                    && $0.text.hasPrefix(
                        "ACHARYA's sessions on Claude Code ended abruptly 3 times within 1 minute, counting all its tasks there, so the court holds this task rather than start it again. This task had 3 tries.")
            })
        try await TestSupport.eventually { fixture.notifier.posted.contains { $0.title == "ACHARYA keeps crashing on Claude Code" } }
        withExtendedLifetime(core) {}
    }

    @Test func crashesAreCountedAcrossTheMembersTasksAndSaidToBe() async throws {
        let codex = FakeBackend(id: .codex, displayName: "Codex")
        let core = try TestSupport.core(
            in: fixture.records, registry: BackendRegistry([backend, codex]), turnRetryDelays: [0.05, 0.05, 0.05],
            crashLoop: CourtCore.CrashLoop(count: 2, within: 60), notifier: fixture.notifier)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        backend.script(
            .mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan one") + fixture.delegates("c2", to: "acharya", "Plan two"), saying: "At work."))
        // Each task's first session crashes once; a task tried again waits.
        backend.script(.acharya, crashed("a-1"))
        backend.script(.acharya, crashed("a-2"))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-3")])
        await core.send(.issueOrder(text: "Plan"))

        // Two crashes of ACHARYA on Claude Code hold the second task on its own first try, and it is said so.
        let stuck = try await held(log)
        #expect(stuck.why == .crashing)
        #expect(stuck.tries == 1)
        #expect(stuck.crashes == 2)
        #expect(
            await log.activity.contains {
                $0.text.hasPrefix("ACHARYA's sessions on Claude Code ended abruptly 2 times within 1 minute, counting all its tasks there")
                    && $0.text.contains("This task had 1 try.")
            })
        withExtendedLifetime(core) {}
    }

    @Test func aTaskWhoseLastTryCrashesIsHeldSayingSoAndNotThatItKeepsCrashing() async throws {
        let (core, log, _) = try await order([crashed("a-1"), crashed("a-2")], retries: [0.05])
        let stuck = try await held(log)
        #expect(stuck.why == .crashing)
        #expect(stuck.tries == 2)
        #expect(stuck.crashes == nil)
        #expect(
            await log.activity.contains {
                $0.text.hasPrefix("ACHARYA's session on Claude Code ended abruptly on the last of this task's 2 tries, so the court has stopped trying.")
            })
        try await TestSupport.eventually {
            fixture.notifier.posted.contains { $0.title == "ACHARYA's session on Claude Code ended abruptly on its last try" }
        }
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
        // SENAPATI works in a copy of its own, where the King may have a terminal open too.
        try claude.plan(.mantri, [["delegate": ["senapati"], "say": "At work."], ["say": "Heard."]])
        try claude.plan(.senapati, [["linger": true]])
        await core.send(.issueOrder(text: "Plan"))
        let task = try await log.first { event -> Delegation? in
            if case .delegationChanged(let delegation) = event, delegation.status == .running { return delegation }
            return nil
        }
        var left: pid_t = 0
        defer { if left > 0 { kill(left, SIGKILL) } }
        // The King's own shell, working in the task's folder: never the task's.
        let kings = try kingsCommand(in: try #require(task.folder))
        defer { kill(kings, SIGKILL) }

        // At work: the session, the commands under it, with what each takes; the King's command is not there.
        let atWork = try await read(task.id, core, log) { read in
            read.processes.contains { $0.command.hasSuffix("sleep 61") } && read.processes.contains { $0.command.hasSuffix("sleep 62") }
                && read.processes.contains { $0.command.contains("released") }
        }
        left = try #require(atWork.processes.first { $0.command.hasSuffix("sleep 62") }).pid
        let leftStarted = try #require(ProcessTree.startTime(of: left))
        #expect(atWork.isAtWork)
        #expect(atWork.processes.first?.isSession == true)
        #expect(atWork.processes.filter(\.isSession).count == 1)
        #expect(atWork.processes.allSatisfy { $0.memoryBytes > 0 && $0.cpuPercent >= 0 })
        #expect(!atWork.processes.contains { $0.pid == kings })
        // Ending is for a task that has stopped.
        await core.send(.endTaskProcesses(delegationID: task.id))
        try await TestSupport.eventually { await log.notices.contains("That task is still at work. Stop the task to end what it runs.") }
        #expect(kill(left, 0) == 0)

        // The shell that started `sleep 62` ends, leaving it out from under the session; it is still the task's.
        try fixture.write("", to: "released", in: URL(fileURLWithPath: try #require(task.folder)))
        let escaped = left
        _ = try await read(task.id, core, log) { read in
            !read.processes.contains { $0.command.contains("released") } && read.processes.contains { $0.pid == escaped }
        }

        // Stopped: only what slipped out is still running, and the King's command is still not the task's.
        await core.send(.stopTask(delegationID: task.id))
        _ = try await log.first { event -> Bool? in
            if case .delegationChanged(let delegation) = event, delegation.id == task.id, delegation.status == .stopped { return true }
            return nil
        }
        let stopped = try await read(task.id, core, log) { !$0.isAtWork && $0.processes.count == 1 }
        #expect(stopped.processes.map(\.pid) == [left])
        #expect(stopped.processes.first?.isSession == false)

        // The King ends it, and only it.
        let seen = await log.events.count
        await core.send(.endTaskProcesses(delegationID: task.id))
        let ended = try await log.first(after: seen) { event -> TaskProcesses? in
            if case .taskProcessesRead(let read) = event, read.delegationID == task.id { return read }
            return nil
        }
        #expect(ended.processes.isEmpty)
        #expect(ended.problem == nil)
        // Ended, if perhaps not yet reaped: where the system's first process
        // reaps nothing, as in a container, it is listed until the end.
        #expect(!ProcessTree.isAlive(left, startedAt: leftStarted))
        left = 0
        #expect(kill(kings, 0) == 0)
        #expect(await log.activity.contains { $0.persona == .sarathi && $0.text == "The King ended a process the task had left running." })
    }

    /// Starts `sleep 63` in `folder` as the King would from a terminal: not under this test, nor under the court.
    ///
    /// Python starts it with every other file closed. On Linux, Foundation
    /// takes a program to have ended only once everything it left running
    /// has let go of a socket Foundation gives it, so a shell that left
    /// `sleep 63` in the background would be waited for until it ended.
    private func kingsCommand(in folder: String) throws -> pid_t {
        let starter = Process()
        starter.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        starter.arguments = [
            "python3", "-c",
            "import subprocess, sys; print(subprocess.Popen(['/bin/sleep', '63'], cwd=sys.argv[1], stdin=subprocess.DEVNULL, "
                + "stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).pid)",
            folder,
        ]
        let out = Spawning.pipe()
        starter.standardOutput = out
        try Spawning.run(starter)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        starter.waitUntilExit()
        return try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func aCommandOnlyWorkingInTheTasksFolderIsNotTheTasks() throws {
        let kings = try kingsCommand(in: fixture.workspace.path)
        defer { kill(kings, SIGKILL) }
        let entry = try #require(ProcessTree.all().first { $0.pid == kings })
        // Seen under nothing the court started, it is not found, however it works in the folder.
        #expect(ProcessStatus.find(session: nil, seen: []).processes.isEmpty)
        // Once the court has seen it under the task, it is.
        #expect(ProcessStatus.find(session: nil, seen: [entry]).processes.map(\.pid) == [kings])
    }

    /// Starts a shell leading a group of its own, which leaves `sleep <seconds>` in the background in its
    /// group; with `stays`, the shell waits for it, else it ends at once. Returns both ids.
    private func groupWithAMember(sleeping seconds: Int, stays: Bool) throws -> (shell: pid_t, member: pid_t) {
        let python = Process()
        python.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let shell = "/bin/sleep \(seconds) </dev/null >/dev/null 2>&1 & echo $!\(stays ? "; exec >/dev/null; wait" : "")"
        python.arguments = [
            "python3", "-c",
            "import subprocess, sys; p = subprocess.Popen(['/bin/sh', '-c', sys.argv[1]], stdout=subprocess.PIPE, stdin=subprocess.DEVNULL, "
                + "start_new_session=True); print(p.pid); print(p.stdout.readline().decode().strip())\(stays ? "" : "; p.wait()")",
            shell,
        ]
        let out = Spawning.pipe()
        python.standardOutput = out
        try Spawning.run(python)
        let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        python.waitUntilExit()
        let pids = lines.compactMap { pid_t($0) }
        try #require(pids.count == 2)
        return (pids[0], pids[1])
    }

    @Test func whatIsLeftInAGroupTheCourtStartedIsTheTasksThoughNeverSeen() throws {
        // A shell leading a group of its own leaves `sleep 64` in the background, and ends.
        let (shell, left) = try groupWithAMember(sleeping: 64, stays: false)
        defer { kill(left, SIGKILL) }
        let leader = ProcessTree.Entry(pid: shell, parent: 0, group: shell, startTime: 0)
        let seenNow = [shell: ProcessTree.now()]
        #expect(ProcessStatus.find(session: nil, seen: [leader], groupsSeen: seenNow).processes.map(\.pid) == [left])
        // A process the court never started is not taken for one of the group's.
        let stranger = ProcessTree.Entry(pid: shell, parent: 0, group: 0, startTime: 0)
        #expect(ProcessStatus.find(session: nil, seen: [stranger], groupsSeen: seenNow).processes.isEmpty)
    }

    @Test func aGroupLastSeenBeforeAnythingNowInItIsNotTheTasks() throws {
        // The group may have emptied since the court last saw it, and its id gone to someone else's group:
        // what is in it now, all started since, is not the task's.
        let (shell, left) = try groupWithAMember(sleeping: 66, stays: false)
        defer { kill(left, SIGKILL) }
        let started = try #require(ProcessTree.startTime(of: left))
        let leader = ProcessTree.Entry(pid: shell, parent: 0, group: shell, startTime: 0)
        let found = ProcessStatus.find(session: nil, seen: [leader], groupsSeen: [shell: started - 1])
        #expect(found.processes.isEmpty)
        #expect(found.groupsSeen.isEmpty)
        // Never seen with anything in it: nothing either.
        #expect(ProcessStatus.find(session: nil, seen: [leader]).processes.isEmpty)
    }

    /// A session ends before the court has looked at what runs under it,
    /// leaving a command in its group: the group was seen as the session
    /// started, with that command already in it, so the command is still
    /// the task's. On Linux that holds only if the moment the group was
    /// seen is told as start times are.
    @Test func whatASessionLeftInItsGroupIsTheTasksThoughItEndedBeforeTheCourtLooked() async throws {
        // A shell leading a group of its own, with `sleep 67` in it, stands for the session.
        let (shell, left) = try groupWithAMember(sleeping: 67, stays: true)
        defer { killpg(shell, SIGKILL) }
        let started = try #require(ProcessTree.startTime(of: shell))
        let (core, log) = try await fixture.readyCore()
        let backend = fixture.backend
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Look into it"), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a1"), .launched(processID: shell, startTime: started)])
        await core.send(.issueOrder(text: "Look"))
        let task = try await log.first { event -> Delegation? in
            if case .delegationChanged(let delegation) = event, delegation.status == .running { return delegation }
            return nil
        }
        // As soon as the court has the session's group, the session ends, leaving `sleep 67`.
        try await TestSupport.eventually { await core.seenGroups[task.id]?[shell] != nil }
        kill(shell, SIGKILL)
        let session = try #require(backend.sessions(of: .acharya).first)
        session.push(fixture.reports("Looked."))
        _ = try await log.first { event -> Bool? in
            if case .delegationChanged(let delegation) = event, delegation.id == task.id, delegation.status != .running { return true }
            return nil
        }
        let ended = try await read(task.id, core, log) { !$0.isAtWork }
        #expect(ended.processes.map(\.pid) == [left])
    }

    @Test func aProcessGivenALeadersIdAgainIsNeverClaimedNorStopped() async throws {
        // A live shell leads a group with `sleep 65` in it; the court remembers a leader that had the same id
        // but started at another time, so the id has been given out again.
        let (shell, member) = try groupWithAMember(sleeping: 65, stays: true)
        defer { killpg(shell, SIGKILL) }
        let earlier = ProcessTree.Entry(pid: shell, parent: 0, group: shell, startTime: 1)
        let found = ProcessStatus.find(session: nil, seen: [earlier], groupsSeen: [shell: ProcessTree.now()])
        #expect(found.processes.isEmpty)
        // Ending what the task left does not touch it, nor its group.
        let shellStarted = try #require(ProcessTree.startTime(of: shell))
        let memberStarted = try #require(ProcessTree.startTime(of: member))
        #expect(ProcessStatus.end([earlier], grace: 0.2) == 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(ProcessTree.isAlive(shell, startedAt: shellStarted))
        #expect(ProcessTree.isAlive(member, startedAt: memberStarted))
    }

    @Test func aCommandIsShownByItsProgramWithSecretsAndHomeFoldersHidden() {
        let shown = ProcessStatus.redacted
        #expect(shown("/usr/local/bin/node /Users/me/acme/server.js --port 8080") == "node ~/acme/server.js --port 8080")
        #expect(shown("/usr/bin/curl -H Authorization: Bearer abc123 https://api.acme.dev/x") == "curl -H Authorization: Bearer ••• https://api.acme.dev/x")
        #expect(shown("tool --token=ghp_0123456789abcdefABCDEF --password hunter2 -v") == "tool --token=••• --password ••• -v")
        #expect(shown("deploy API_KEY=s3cr3t --x-api-key: zzz") == "deploy API_KEY=••• --x-api-key: •••")
        #expect(shown("git clone https://me:pa55@git.acme.dev/acme/app.git") == "git clone https://•••@git.acme.dev/acme/app.git")
        #expect(shown("run sk-ant-0123456789abcdef aZ3kQ9pL2mX7vB4nC8dF1gH6jK5sT0wYe") == "run ••• •••")
        #expect(shown("/home/me/bin/sync --author me --keychain login") == "sync --author me --keychain login")
        #expect(shown("swift test --filter StuckTaskTests") == "swift test --filter StuckTaskTests")
    }

    @Test func psLinesAreReadIntoFigures() {
        let read = ProcessStatus.parse("  412  12.5  20480 /bin/sleep 62\n 9 0.0 8 python3 -u fake claude --agent x\nnonsense\n")
        #expect(read[412] == TaskProcess(pid: 412, command: "sleep 62", cpuPercent: 12.5, memoryBytes: 20480 * 1024))
        #expect(read[9]?.command == "python3 -u fake claude --agent x")
        #expect(read.count == 2)
    }
}
#endif

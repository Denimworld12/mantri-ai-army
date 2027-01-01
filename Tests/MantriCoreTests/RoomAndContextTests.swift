import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The room on this Mac, as a test sets it: what `RoomGauge.measure` reads,
/// and how many times it was read.
private final class Readings: @unchecked Sendable {
    private let lock = NSLock()
    private var _room: MachineRoom
    private var _first: [MachineRoom]
    private var _count = 0

    /// Reads `first`, one by one, then `room`.
    init(_ room: MachineRoom, first: [MachineRoom] = []) {
        _room = room
        _first = first
    }

    var room: MachineRoom {
        get { lock.withLock { _room } }
        set { lock.withLock { _room = newValue } }
    }
    var count: Int { lock.withLock { _count } }

    func read() -> MachineRoom {
        lock.withLock {
            _count += 1
            return _first.isEmpty ? _room : _first.removeFirst()
        }
    }
}

/// A clock that moves only when a test moves it.
private final class StillDate: @unchecked Sendable {
    private let lock = NSLock()
    private var _date = Date(timeIntervalSince1970: 1_800_000_000)
    func read() -> Date { lock.withLock { _date } }
    func advance(by seconds: TimeInterval) { lock.withLock { _date += seconds } }
}

private let roomy = MachineRoom(freeMemory: 16_000_000_000, load: 2, processors: 10)
private let shortOfMemory = MachineRoom(freeMemory: 1_200_000_000, load: 2, processors: 10)
private let shortWords = "only 1.2 GB of memory is free, under the 2 GB it waits for"

/// Heavy work waits until this Mac has room for it.
@Suite(.removesItsFolders) struct RoomTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    private func readyCore(_ readings: Readings, now: StillDate? = nil, interval: TimeInterval = 0.05) async throws -> (CourtCore, EventLog) {
        let gauge = RoomGauge(rule: .standard, interval: interval, measure: { readings.read() })
        let core = try TestSupport.core(
            in: fixture.records, backend: backend, roomGauge: gauge, now: { now?.read() ?? Date() })
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        return (core, log)
    }

    private func roomWait(_ log: EventLog) async throws -> RoomWait {
        try await log.first { event -> RoomWait? in
            if case .roomWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
    }

    @Test func theRuleSaysInPlainWordsWhatTheMacIsShortOf() {
        let rule = RoomRule.standard
        #expect(rule.shortage(roomy) == nil)
        #expect(rule.shortage(shortOfMemory) == shortWords)
        let busy = MachineRoom(freeMemory: 8_000_000_000, load: 23.44, processors: 10)
        #expect(rule.shortage(busy) == "its 10 processors are busy, with a load of 23.4, over the 15 it waits for")
        let both = MachineRoom(freeMemory: 900_000_000, load: 31, processors: 8)
        #expect(
            rule.shortage(both)
                == "only 0.9 GB of memory is free, under the 2 GB it waits for, and its 8 processors are busy, with a load of 31, over "
                + "the 12 it waits for")
        // The machine this runs on, a Mac or Linux, can be measured: memory in bytes, no more than it has.
        let here = try? #require(MachineRoom.measure())
        #expect((here?.freeMemory ?? 0) > 0 && (here?.processors ?? 0) > 0)
        #expect((here?.freeMemory ?? .max) <= ProcessInfo.processInfo.physicalMemory)
    }

    @Test func aTaskThatRunsCommandsWaitsForRoomAndStartsOnceThereIsRoom() async throws {
        let readings = Readings(shortOfMemory)
        let (core, log) = try await readyCore(readings)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it", brief: "Build the thing."), saying: "At work."))
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build"))

        let wait = try await roomWait(log)
        #expect(wait.persona == .senapati)
        #expect(wait.short == shortWords)
        // Measured again while it waits, and no session meanwhile.
        try await TestSupport.eventually { readings.count >= 4 }
        #expect(backend.sessions(of: .senapati).isEmpty)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.roomWaits.map(\.delegationID) == [wait.delegationID])
        #expect(snapshot.retryingTaskIDs == [wait.delegationID])
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running])
        #expect(snapshot.personas.first { $0.persona == .senapati }?.detail == "Waiting for room on this Mac")
        #expect(snapshot.personas.first { $0.persona == .mantri }?.detail == "Waiting for room on this Mac for SENAPATI")
        #expect(
            await log.activity.contains {
                $0.delegationID == wait.delegationID && $0.lane == .waiting
                    && $0.text == "SENAPATI waits for room on this Mac before it starts: \(shortWords). It starts by itself once there is room."
            })
        // MANTRI hears that the task waits, and why.
        let given = try #require(backend.sessions(of: .mantri).first?.answer(to: "c1")?.text)
        #expect(given.hasSuffix("It waits for room on this Mac before it starts (\(shortWords)), and starts by itself once there is room."))

        // Room again: it starts, and the order goes on as ever.
        readings.room = roomy
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .senapati).count == 1)
        let record = try await log.record(of: wait.orderID, from: core)
        #expect(record.activity.first { $0.text == "This Mac has room again, so SENAPATI starts." }?.lane == .working)
        #expect(record.delegations.first?.status == .completed)
        #expect(try await log.snapshot(from: core).roomWaits.isEmpty)
    }

    @Test func aMemberThatOnlyReadsIsNotMeasuredAndStartsAtOnce() async throws {
        let readings = Readings(shortOfMemory)
        let (core, log) = try await readyCore(readings)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read it"), saying: "At work."))
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "Read."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is read."))
        await core.send(.issueOrder(text: "Read"))
        _ = try await log.order(.reported)
        #expect(readings.count == 0)
        #expect(await !log.events.contains { if case .roomWaitsChanged = $0 { true } else { false } })
        _ = core
    }

    @Test func theKingStartsAWaitingTaskAtOnce() async throws {
        let readings = Readings(shortOfMemory)
        let (core, log) = try await readyCore(readings)
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "At work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Build"))
        let wait = try await roomWait(log)
        await core.send(.startWithoutRoom(delegationID: wait.delegationID))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        // The log takes events in as they come, which may be after the session has started.
        try await TestSupport.eventually {
            await log.activity.contains {
                $0.delegationID == wait.delegationID && $0.text == "The King started SENAPATI without waiting for room on this Mac."
            }
        }
        #expect(try await log.snapshot(from: core).roomWaits.isEmpty)
        // It was short all along, and is not held again.
        #expect(readings.room == shortOfMemory)
        await core.send(.startWithoutRoom(delegationID: wait.delegationID))
        try await TestSupport.eventually { await log.notices.contains("That task is no longer waiting for room, so nothing was started.") }
        #expect(backend.sessions(of: .senapati).count == 1)
    }

    @Test func waitingTasksLeaveTheirWaitOneAtATime() async throws {
        let readings = Readings(shortOfMemory)
        let clock = StillDate()
        let (core, log) = try await readyCore(readings, now: clock)
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build the server") + fixture.delegates("c2", to: "senapati", "Build the client"),
                saying: "At work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-2")])
        await core.send(.issueOrder(text: "Build both"))
        try await TestSupport.eventually { try await log.snapshot(from: core).roomWaits.count == 2 }

        readings.room = roomy
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        // The other measures the room again and again, and still waits its turn.
        let before = readings.count
        try await TestSupport.eventually { readings.count >= before + 6 }
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(try await log.snapshot(from: core).roomWaits.count == 1)

        clock.advance(by: 1)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        #expect(try await log.snapshot(from: core).roomWaits.isEmpty)
    }

    @Test func aNewTaskDoesNotGoAheadOfOneWaitingForRoom() async throws {
        // Short for the first task only: the second comes to a Mac with room while the first still waits.
        // The waiting one looks again only after an hour, so only the queue can keep the new one back.
        let readings = Readings(roomy, first: [shortOfMemory])
        let (core, log) = try await readyCore(readings, now: StillDate(), interval: 3600)
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build the server", brief: "Build the server.")
                    + fixture.delegates("c2", to: "senapati", "Build the client", brief: "Build the client."),
                saying: "At work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Build both"))

        try await TestSupport.eventually { try await log.snapshot(from: core).roomWaits.count == 2 }
        let waits = try await log.snapshot(from: core).roomWaits
        #expect(waits.map(\.short) == [shortWords, CourtCore.waitsBehindWords])
        #expect(backend.sessions(of: .senapati).isEmpty)
        #expect(
            await log.activity.contains {
                $0.delegationID == waits.last?.delegationID && $0.lane == .waiting
                    && $0.text == "SENAPATI waits for room on this Mac before it starts: \(CourtCore.waitsBehindWords). It starts by itself once there is room."
            })

        // The one that waited first goes first; the new one still waits, an interval behind it.
        await core.send(.startWithoutRoom(delegationID: waits[0].delegationID))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 1 }
        #expect(backend.sessions(of: .senapati).first?.request.message.contains("Build the server.") == true)
        #expect(try await log.snapshot(from: core).roomWaits.map(\.delegationID) == [waits[1].delegationID])
    }

    @Test func tasksThatComeTogetherToAMacWithRoomStartOneAnIntervalApart() async throws {
        let readings = Readings(roomy)
        let clock = StillDate()
        let (core, log) = try await readyCore(readings, now: clock)
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build the server") + fixture.delegates("c2", to: "senapati", "Build the client"),
                saying: "At work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-2")])
        await core.send(.issueOrder(text: "Build both"))

        try await TestSupport.eventually { try await log.snapshot(from: core).roomWaits.count == 1 }
        #expect(backend.sessions(of: .senapati).count == 1)
        #expect(try await log.snapshot(from: core).roomWaits.first?.short == CourtCore.justStartedWords)
        let before = readings.count
        try await TestSupport.eventually { readings.count >= before + 6 }
        #expect(backend.sessions(of: .senapati).count == 1)

        clock.advance(by: 1)
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == 2 }
        #expect(try await log.snapshot(from: core).roomWaits.isEmpty)
    }
}

/// Long sessions stay within their limits: summarised as they grow, long
/// answers put in a file, and a session that is full goes on in a new one.
@Suite(.removesItsFolders) struct ContextCareTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    // MARK: - Summarised

    @Test func theKingSeesANoteWhenAConversationWasSummarised() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            fixture.turn([.summarised(tokensBefore: nil)] + fixture.delegates("c1", to: "acharya", "Read it"), saying: "At work."))
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", [.summarised(tokensBefore: 182_400)], reporting: "Read."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is read."))
        await core.send(.issueOrder(text: "Read"))
        let order = try await log.order(.reported)
        let record = try await log.record(of: order.id, from: core)
        let task = try #require(record.delegations.first)
        #expect(
            record.activity.contains {
                $0.persona == .acharya && $0.delegationID == task.id && $0.kind == .note
                    && $0.text == "ACHARYA's conversation had grown long (about 182,000 tokens), so it was summarised to make room. The work carries on."
            })
        #expect(
            record.activity.contains {
                $0.persona == .mantri && $0.delegationID == nil
                    && $0.text == "MANTRI's conversation had grown long, so it was summarised to make room. The work carries on."
            })
        #expect(task.status == .completed)
    }

    @Test func claudeCodeSessionsAreSummarisedEarlierThanTheCLIWouldUnlessTheUserSaysOtherwise() throws {
        let folder = try TestSupport.temporaryFolder()
        let program = URL(fileURLWithPath: "/bin/sh")
        func environment(_ given: [String: String]) -> [String: String] {
            ClaudeCLIBackend(locator: ClaudeLocator(explicitPath: program.path, environment: given, homeDirectory: folder))
                .environment(for: program)
        }
        #expect(environment(["PATH": "/usr/bin:/bin"])["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] == "80")
        #expect(environment(["PATH": "/usr/bin:/bin", "CLAUDE_AUTOCOMPACT_PCT_OVERRIDE": "60"])["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"] == "60")
    }

    // MARK: - Read off the tools

    @Test func claudeCodeSaysWhenItSummarisedAndWhenTheConversationIsFull() {
        var parser = ClaudeStreamParser()
        let summarised = #"{"type":"system","subtype":"compact_boundary","session_id":"s-1","compact_metadata":{"trigger":"auto","pre_tokens":182400}}"#
        #expect(parser.parse(line: Data(summarised.utf8)) == [.summarised(tokensBefore: 182_400)])
        let bare = #"{"type":"system","subtype":"compact_boundary","session_id":"s-1"}"#
        #expect(parser.parse(line: Data(bare.utf8)) == [.summarised(tokensBefore: nil)])
        let full = #"{"type":"result","subtype":"success","is_error":true,"result":"Prompt is too long","session_id":"s-1"}"#
        #expect(parser.parse(line: Data(full.utf8)) == [.contextFull, .turnResult(text: "Prompt is too long", isError: true)])
        let other = #"{"type":"result","subtype":"success","is_error":true,"result":"API Error: 500","session_id":"s-1"}"#
        #expect(parser.parse(line: Data(other.utf8)) == [.turnResult(text: "API Error: 500", isError: true)])
    }

    @Test func codexSaysWhenItSummarisedAndWhenTheConversationIsFull() {
        var parser = CodexEventParser()
        #expect(parser.parse(method: "item/completed", params: ["item": ["type": "contextCompaction", "id": "i-1"]]) == [.summarised(tokensBefore: nil)])
        let failed: [String: Any] = [
            "turn": [
                "status": "failed",
                "error": ["message": "Your input exceeds the context window of this model.", "codexErrorInfo": "contextWindowExceeded"],
            ]
        ]
        #expect(
            parser.parse(method: "turn/completed", params: failed)
                == [.contextFull, .turnResult(text: "Your input exceeds the context window of this model.", isError: true)])
        // Said first as an error that will not be retried, then the turn fails without saying why.
        _ = parser.parse(
            method: "error",
            params: ["willRetry": false, "error": ["message": "Too long.", "codexErrorInfo": "contextWindowExceeded"]])
        #expect(
            parser.parse(method: "turn/completed", params: ["turn": ["status": "failed"]])
                == [.contextFull, .turnResult(text: "Too long.", isError: true)])
        let busy: [String: Any] = ["turn": ["status": "failed", "error": ["message": "Busy.", "codexErrorInfo": "serverOverloaded"]]]
        #expect(parser.parse(method: "turn/completed", params: busy) == [.turnResult(text: "Busy.", isError: true)])
    }

    // MARK: - Full

    private let full: [SessionEvent] = [
        .contextFull, .turnResult(text: "Prompt is too long", isError: true), .ended(exitCode: 1, errorOutput: ""),
    ]

    @Test func aTaskWhoseConversationIsFullGoesOnInANewSessionFromASummary() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read it all", brief: "Read every chapter."), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .said(.orchestrator, text: "Chapter one is read.")] + full)
        backend.script(.acharya, fixture.work(.acharya, session: "a-2", reporting: "All read."))
        backend.script(.mantri, fixture.turn(saying: "My King, all read."))
        await core.send(.issueOrder(text: "Read it all"))
        let order = try await log.order(.reported)

        let sessions = backend.sessions(of: .acharya)
        #expect(sessions.count == 2)
        let fresh = try #require(sessions.last).request
        #expect(fresh.resumeSessionID == nil)
        #expect(fresh.message.hasPrefix(HandoffBrief.marker))
        #expect(fresh.message.contains("(\(CourtCore.contextFullReason))"))
        #expect(fresh.message.contains("Last words recorded: \"Chapter one is read.\""))
        #expect(fresh.message.hasSuffix("Read every chapter."))
        let record = try await log.record(of: order.id, from: core)
        #expect(record.delegations.first?.status == .completed)
        #expect(record.delegations.first?.result == "All read.")
        #expect(record.activity.contains { $0.text.hasSuffix(": \(CourtCore.contextFullReason). It is given a summary of the work so far from the court's records.") })
    }

    @Test func aTaskWhoseConversationKeepsFillingUpFailsInTheEnd() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read it all"), saying: "At work."))
        for n in 1...(CourtCore.mostFreshStarts + 1) {
            backend.script(.acharya, [fixture.starts(.acharya, session: "a-\(n)")] + full)
        }
        backend.script(.mantri, fixture.turn(saying: "My King, it could not be read."))
        await core.send(.issueOrder(text: "Read it all"))
        let failed = try await log.delegation(.failed, persona: .acharya)
        #expect(failed.result == "Prompt is too long")
        #expect(backend.sessions(of: .acharya).count == CourtCore.mostFreshStarts + 1)
        _ = core
    }

    @Test func mantrisConversationThatIsFullGoesOnInANewOneFromASummary() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, [fixture.mantriStarts] + full)
        backend.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Do it"))
        let order = try await log.order(.reported)
        let turns = backend.sessions(of: .mantri)
        #expect(turns.count == 2)
        let fresh = try #require(turns.last).request
        #expect(fresh.resumeSessionID == nil)
        #expect(fresh.message.hasPrefix(HandoffBrief.marker))
        #expect(fresh.message.contains("(\(CourtCore.contextFullReason))"))
        #expect(fresh.message.hasSuffix("Do it"))
        #expect(order.status == .reported)
        _ = core
    }

    // MARK: - Long answers

    @Test func aLongAnswerIsPutInAFileThatTheConversationPointsTo() throws {
        let folder = try TestSupport.temporaryFolder()
        let file = folder.appendingPathComponent("answers/one.txt")
        #expect(LongAnswer.fit("Short.", writingTo: file) == "Short.")
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let long = (0..<600).map { "line \($0) of a long answer, with words enough to make it long" }.joined(separator: "\n")
        let given = LongAnswer.fit(long, writingTo: file)
        #expect(given.hasPrefix(String(long.prefix(LongAnswer.shown)) + "\n\n[The answer goes on: it is \(long.count) characters long"))
        #expect(given.hasSuffix("All of it is in the file \(file.path). Read that file, as far as you need, for the rest.]"))
        // The kept part, and a note that names the file, whose path is as long as this run's folder makes it.
        #expect(given.count < LongAnswer.shown + 250 + file.path.count)
        #expect(try String(contentsOf: file, encoding: .utf8) == long)
    }

    @Test func aLongGitHubAnswerReachesTheMemberAsAFileThatGoesWhenTheTaskEnds() async throws {
        let gh = try StandInGitHub()
        // `gh repo view` answers with a long README.
        let script = try String(contentsOf: gh.program, encoding: .utf8).replacingOccurrences(
            of: #""repo view") echo "name: $3"; echo 'description: A sample finder' ;;"#,
            with: #""repo view") i=0; while [ $i -lt 600 ]; do echo "line $i of the README, with words enough to make it long"; i=$((i+1)); done ;;"#)
        #expect(script.contains("line $i of the README"))
        try script.write(to: gh.program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.program.path)

        let core = try CourtCore(
            court: TestSupport.court(), store: CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: nil, gitHubCLI: gh.cli, stallAfter: 60, worktreesFolder: fixture.worktrees, turnRetryDelays: [])
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read the README"), saying: "At work."))
        backend.script(
            .acharya,
            [
                .started(sessionID: "a-1", tools: CourtFixture.memberTools[.acharya]! + ["mcp__court__github"], sandboxed: true),
                .toolCalled(callID: "g1", tool: .github, arguments: ["action": "view_repo", "repository": "acme/finder", "reason": "To read it."]),
            ])
        backend.script(.mantri, fixture.turn(saying: "My King, it is read."))
        await core.send(.issueOrder(text: "Read finder's README"))
        let action = try await log.first { event -> GitHubAction? in
            if case .githubActionChanged(let action) = event, action.status == .waiting { return action }
            return nil
        }
        await core.send(.runGitHubAction(actionID: action.id))
        try await TestSupport.eventually { backend.sessions(of: .acharya).first?.answer(to: "g1") != nil }
        let acharya = try #require(backend.sessions(of: .acharya).first)
        let answer = try #require(acharya.answer(to: "g1"))

        let file = fixture.records.appendingPathComponent("long-answers/\(action.delegationID)/\(action.id).txt")
        #expect(!answer.isError)
        #expect(answer.text.hasPrefix("Done. The app ran `gh repo view acme/finder`"))
        #expect(answer.text.contains("All of it is in the file \(file.path)."))
        #expect(!answer.text.contains("line 599 of the README"))
        let kept = try String(contentsOf: file, encoding: .utf8)
        #expect(kept.contains("line 0 of the README") && kept.contains("line 599 of the README"))

        // Once the task has ended, the file goes with it.
        acharya.push(fixture.reports("Read."))
        _ = try await log.order(.reported)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        await core.shutdown()
    }
}

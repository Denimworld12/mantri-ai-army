import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What a task waits on, and what the King can do about it: a task whose
/// tool has nobody signed in waits for a sign-in instead of failing; words
/// for a task with no session are held until it carries on; and a task gone
/// quiet can be waited out, handed back to MANTRI, or discarded.
@Suite(.removesItsFolders) struct TaskWaitTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    /// How a session ends with nobody signed in.
    private let signedOut: [SessionEvent] = [
        .signedOut, .turnResult(text: "Not logged in · Please run /login", isError: true), .ended(exitCode: 1, errorOutput: ""),
    ]

    /// A court with ACHARYA on Codex and leave to switch tools taken away, and
    /// an order whose ACHARYA task finds Codex signed out.
    private func taskWaitingForCodex() async throws -> (CourtCore, EventLog, FakeBackend, SignInWait) {
        let codex = FakeBackend(id: .codex, displayName: "Codex")
        let core = try TestSupport.core(in: fixture.records, registry: BackendRegistry([backend, codex]), turnRetryDelays: [600])
        let log = await EventLog(core)
        await core.send(.allowToolSwitching(allowed: false))
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        await core.send(.chooseBackend(persona: .acharya, backend: .codex))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."), saying: "At work."))
        codex.script(.acharya, [fixture.starts(.acharya, session: "a-1")] + signedOut)
        await core.send(.issueOrder(text: "Plan"))
        let wait = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
        return (core, log, codex, wait)
    }

    private func refusals(_ log: EventLog) async -> [(text: String, reason: String)] {
        await log.events.compactMap {
            if case .replyRefused(_, _, let text, let reason) = $0 { return (text, reason) }
            return nil
        }
    }

    // MARK: - Waiting for a sign-in

    @Test func aTaskWhoseToolIsSignedOutWaitsForASignInAndCarriesOnWhereItStopped() async throws {
        let (core, log, codex, wait) = try await taskWaitingForCodex()
        #expect(wait.persona == .acharya)
        #expect(wait.backend == .codex)
        #expect(wait.accountID == "codex:ordinary")
        // Claude Code is signed in and may run ACHARYA, so the card can offer it.
        #expect(wait.movableTo == [.claude])

        // The task is not failed and MANTRI is not woken: the order waits on the King.
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.map(\.status) == [.running])
        #expect(snapshot.signInWaits.map(\.delegationID) == [wait.delegationID])
        #expect(snapshot.personas.first { $0.persona == .acharya }?.detail == "Waiting for a sign-in to Codex")
        #expect(snapshot.personas.first { $0.persona == .mantri }?.detail == "Waiting for a sign-in for ACHARYA")
        #expect(backend.sessions(of: .mantri).count == 1)
        #expect(
            await log.activity.contains {
                $0.delegationID == wait.delegationID && $0.text.hasPrefix("No Codex account is signed in, so ACHARYA waits, with the work so far kept.")
                    // Its timeline counts the wait as the King's, not as work.
                    && $0.lane == .waiting
            })

        // What the King writes meanwhile is held, not refused.
        await core.send(.tellTask(delegationID: wait.delegationID, text: "Keep it to one page."))
        let held = try await log.first { event -> [HeldWords]? in
            if case .heldWordsChanged(let words) = event, !words.isEmpty { return words }
            return nil
        }
        #expect(held.map(\.text) == ["Keep it to one page."])
        #expect(held.first?.delegationID == wait.delegationID)
        #expect(await refusals(log).isEmpty)
        #expect(try await log.snapshot(from: core).heldWords.map(\.text) == ["Keep it to one page."])

        // Signed in again: the task carries on in its own conversation, told the King's words first.
        codex.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.checkBackendsAgain)
        _ = try await log.order(.reported)
        let carried = try #require(codex.sessions(of: .acharya).last).request
        #expect(codex.sessions(of: .acharya).count == 2)
        #expect(carried.resumeSessionID == "a-1")
        #expect(carried.message.hasPrefix(CourtCore.signedInAgainMessage))
        #expect(carried.message.hasSuffix("the King's word stands:\n\nKeep it to one page."))
        // The words are on record as told when they were told, and MANTRI hears of them with the result.
        let record = try await log.record(of: wait.orderID, from: core)
        #expect(record.activity.filter { $0.kind == .told }.map(\.text) == ["Keep it to one page."])
        #expect(record.activity.first { $0.text == "Codex can take the task now, so ACHARYA carries on." }?.lane == .working)
        #expect(backend.sessions(of: .mantri).last?.request.message.contains("- \"Keep it to one page.\"") == true)
        let after = try await log.snapshot(from: core)
        #expect(after.signInWaits.isEmpty)
        #expect(after.heldWords.isEmpty)
    }

    @Test func aTaskWaitingForASignInIsMovedToAnotherToolAtTheKingsWord() async throws {
        let (core, log, codex, wait) = try await taskWaitingForCodex()
        // A tool with nobody signed in cannot take it.
        await core.send(.moveTask(delegationID: wait.delegationID, backend: .codex))
        try await TestSupport.eventually { await log.notices.contains("Codex has no account that can take the task now, so ACHARYA still waits.") }

        backend.script(.acharya, fixture.work(.acharya, session: "c-1", reporting: "Planned on Claude Code."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.moveTask(delegationID: wait.delegationID, backend: .claude))
        _ = try await log.order(.reported)
        // Afresh on Claude Code, with a summary of the work so far.
        let moved = try #require(backend.sessions(of: .acharya).first).request
        #expect(moved.resumeSessionID == nil)
        #expect(moved.message.hasPrefix(HandoffBrief.marker))
        #expect(moved.message.hasSuffix("Plan the thing."))
        #expect(codex.sessions(of: .acharya).count == 1)
        // The report says why it ran where it did.
        let record = try await log.record(of: wait.orderID, from: core)
        let switched = try #require(record.toolUses.first { $0.persona == .acharya && $0.backend == .claude })
        #expect(switched.switchedFrom == .codex)
        #expect(switched.switchReason == .signedOut)
        #expect(record.activity.contains { $0.persona == .sarathi && $0.text == "The King moved the task to Claude Code." && $0.lane == .working })
        #expect(try await log.snapshot(from: core).signInWaits.isEmpty)

        // Once it has moved there is nothing left to move.
        await core.send(.moveTask(delegationID: wait.delegationID, backend: .claude))
        try await TestSupport.eventually { await log.notices.contains("That task is no longer waiting for a sign-in, so it was not moved.") }
    }

    @Test func settingAsideAnOrderWaitingForASignInDropsItsWaitAndKeepsTheKingsWordsForLater() async throws {
        let (core, log, codex, wait) = try await taskWaitingForCodex()
        await core.send(.tellTask(delegationID: wait.delegationID, text: "Keep it to one page."))
        _ = try await log.first { event -> Bool? in
            if case .heldWordsChanged(let words) = event, !words.isEmpty { return true }
            return nil
        }
        await core.send(.setOrderAside(orderID: wait.orderID))
        try await TestSupport.eventually {
            guard let snapshot = try? await log.snapshot(from: core) else { return false }
            return snapshot.signInWaits.isEmpty && snapshot.heldWords.isEmpty
        }

        // Taken up again, still signed out: it waits again, with the King's words still held.
        await core.send(.takeUpOrder(orderID: wait.orderID))
        try await TestSupport.eventually {
            guard let snapshot = try? await log.snapshot(from: core) else { return false }
            return snapshot.signInWaits.map(\.delegationID) == [wait.delegationID]
                && snapshot.heldWords.map(\.text) == ["Keep it to one page."]
        }
        #expect(await refusals(log).isEmpty)
        _ = codex
    }

    @Test func anInterruptedTaskWhoseToolIsSignedOutMeanwhileWaitsForASignInWithTheKingsWordsHeld() async throws {
        let codex = FakeBackend(id: .codex, displayName: "Codex")
        let core = try TestSupport.core(in: fixture.records, registry: BackendRegistry([backend, codex]), turnRetryDelays: [600])
        let log = await EventLog(core)
        await core.send(.allowToolSwitching(allowed: false))
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        await core.send(.chooseBackend(persona: .acharya, backend: .codex))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."), saying: "At work."))
        codex.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        await core.send(.issueOrder(text: "Plan"))
        let task = try await log.delegation(.running, persona: .acharya)
        try await TestSupport.eventually { codex.sessions(of: .acharya).count == 1 }

        await core.send(.interruptTask(delegationID: task.id))
        try await TestSupport.eventually { codex.sessions(of: .acharya).first?.hasEnded == true }
        _ = try await log.first { event -> Bool? in
            if case .delegationChanged(let changed) = event, changed.id == task.id, changed.interruptedAt != nil { return true }
            return nil
        }

        // Codex is signed out while the task waits; the King's words then take it up again.
        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        await core.send(.checkBackendsAgain)
        await core.send(.tellTask(delegationID: task.id, text: "Keep it to one page."))

        // It is not failed: it waits for a sign-in, with the King's words held for it.
        let wait = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first { $0.delegationID == task.id } }
            return nil
        }
        #expect(wait.backend == .codex)
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.first { $0.id == task.id }?.status == .running)
        #expect(snapshot.heldWords.map(\.text) == ["Keep it to one page."])
        #expect(snapshot.personas.first { $0.persona == .acharya }?.detail == "Waiting for a sign-in to Codex")
        #expect(codex.sessions(of: .acharya).count == 1)
        #expect(await refusals(log).isEmpty)

        // It cannot be interrupted again while it waits for the sign-in.
        await core.send(.interruptTask(delegationID: task.id))
        try await TestSupport.eventually {
            await log.notices.contains { $0.hasPrefix("ACHARYA is waiting for a sign-in to Codex, so there is no work going on to interrupt.") }
        }
    }

    @Test func choosingAnotherToolForTheMemberLetsAWaitingTaskCarryOnThere() async throws {
        let (core, log, _, wait) = try await taskWaitingForCodex()
        backend.script(.acharya, fixture.work(.acharya, session: "c-1", reporting: "Planned."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.chooseBackend(persona: .acharya, backend: .claude))
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .acharya).count == 1)
        #expect(await log.activity.contains { $0.delegationID == wait.delegationID && $0.text == "Claude Code can take the task now, so ACHARYA carries on." })
    }

    @Test func aTaskWaitingForASignInIsStoppedAtOnceAndItsHeldWordsComeBack() async throws {
        let (core, log, _, wait) = try await taskWaitingForCodex()
        await core.send(.tellTask(delegationID: wait.delegationID, text: "Use the old notes."))
        backend.script(.mantri, fixture.turn(saying: "My King, I will give it out again."))
        await core.send(.stopTask(delegationID: wait.delegationID, intent: .giveBack))
        let stopped = try await log.delegation(.stopped)
        #expect(stopped.result == CourtCore.handedBackReason)
        // MANTRI hears it was handed back, and may give it out again.
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .mantri).last?.request.message.contains(CourtCore.handedBackReason) == true)
        // The words it never heard go back to the card they were written on.
        let refused = await refusals(log)
        #expect(refused.map(\.text) == ["Use the old notes."])
        #expect(refused.first?.reason == "ACHARYA ended before it could be told this.")
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.signInWaits.isEmpty)
        #expect(snapshot.heldWords.isEmpty)
    }

    @Test func aTaskWaitingForASignInWhenTheAppQuitsWaitsAgainAtTheNextLaunch() async throws {
        let (core, _, codex, wait) = try await taskWaitingForCodex()
        await core.shutdown()
        // Codex is still signed out when the app opens again.
        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        let reopened = try TestSupport.core(in: fixture.records, registry: BackendRegistry([backend, codex]))
        let log = await EventLog(reopened)
        await reopened.send(.checkBackends)
        let again = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
        #expect(again.delegationID == wait.delegationID)
        #expect(try await log.snapshot(from: reopened).orders.first?.delegations.map(\.status) == [.running])
        await reopened.shutdown()
    }

    @Test func theTerminalCourtStopsASignInWaitNamingTheToolAndTellingMantriNotToGiveItOutAgain() async throws {
        let (core, log, _, wait) = try await taskWaitingForCodex()
        backend.script(.mantri, fixture.turn(saying: "My King, it needs a sign-in."))
        await core.send(.stopTask(delegationID: wait.delegationID, intent: .signInNeeded))
        let stopped = try await log.delegation(.stopped)
        #expect(stopped.result == CourtCore.signInNeededReason(tool: "Codex"))
        #expect(stopped.result?.contains("Codex") == true)
        #expect(stopped.result?.contains("Do not give it out again until the King has signed in") == true)
        _ = try await log.order(.reported)
        let told = try #require(backend.sessions(of: .mantri).last).request.message
        #expect(told.contains(CourtCore.signInNeededReason(tool: "Codex")))
        #expect(!told.contains("Give it out again, as it was"))
    }

    @Test func wordsHeldForATaskWaitingForASignInSurviveAQuitAndAreToldWhenItCarriesOn() async throws {
        let (core, _, codex, wait) = try await taskWaitingForCodex()
        await core.send(.tellTask(delegationID: wait.delegationID, text: "Keep it to one page."))
        await core.shutdown()

        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        let reopened = try TestSupport.core(in: fixture.records, registry: BackendRegistry([backend, codex]))
        let log = await EventLog(reopened)
        await reopened.send(.checkBackends)
        _ = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
        #expect(try await log.snapshot(from: reopened).heldWords.map(\.text) == ["Keep it to one page."])

        codex.readiness = .ready(version: "test", path: "/fake/codex")
        codex.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await reopened.send(.checkBackendsAgain)
        _ = try await log.order(.reported)
        let carried = try #require(codex.sessions(of: .acharya).last).request
        #expect(carried.message.hasSuffix("the King's word stands:\n\nKeep it to one page."))
        #expect(try await log.snapshot(from: reopened).heldWords.isEmpty)
        await reopened.shutdown()
    }

    @Test func wordsHeldForATaskGoBackToTheCardWhenItsSessionCannotBeStarted() async throws {
        let (core, log, codex, wait) = try await taskWaitingForCodex()
        await core.send(.tellTask(delegationID: wait.delegationID, text: "Keep it to one page."))
        codex.refuses = [.acharya]
        backend.script(.mantri, fixture.turn(saying: "My King, it could not start."))
        await core.send(.checkBackendsAgain)
        _ = try await log.delegation(.failed)
        let refused = await refusals(log)
        #expect(refused.map(\.text) == ["Keep it to one page."])
        let record = try await log.record(of: wait.orderID, from: core)
        #expect(record.activity.filter { $0.kind == .told }.isEmpty)
        #expect(try await log.snapshot(from: core).heldWords.isEmpty)
    }

    // MARK: - Words held between tries

    @Test func wordsForATaskBetweenTriesAreHeldAndToldFirstWhenItTriesAgain() async throws {
        let (core, log) = try await fixture.readyCore(turnRetryDelays: [2])
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        backend.script(
            .acharya,
            [fixture.starts(.acharya, session: "a-1"), .turnResult(text: "API Error: Connection error.", isError: true), .ended(exitCode: 1, errorOutput: "")])
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.issueOrder(text: "Plan"))
        let task = try await log.delegation(.running, persona: .acharya)
        try await TestSupport.eventually { await log.activity.contains { $0.text.hasPrefix("The session ended with an error") } }
        await core.send(.tellTask(delegationID: task.id, text: "Only the first chapter."))
        _ = try await log.order(.reported)
        let retried = try #require(backend.sessions(of: .acharya).last).request
        #expect(retried.message.hasPrefix(CourtCore.retryMessage))
        #expect(retried.message.hasSuffix("\n\nOnly the first chapter."))
        #expect(await refusals(log).isEmpty)
    }

    // MARK: - A task gone quiet

    @Test func theKingCanKeepWaitingForAQuietTaskAndSarathiFlagsItAgainIfItStaysQuiet() async throws {
        let clock = StillClock()
        let core = try CourtCore(
            court: TestSupport.court(), store: CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: nil, stallAfter: 0.2, toolStallAfter: 600, worktreesFolder: fixture.worktrees,
            awake: { clock.read() })
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        await core.send(.issueOrder(text: "Plan"))
        let task = try await log.delegation(.running, persona: .acharya)
        try await TestSupport.eventually { backend.sessions(of: .mantri).first?.hasEnded == true }

        // Silence is measured on a clock that only moves when this test moves it. On a busy machine the court
        // may hear the session start after a move, so the clock moves until ACHARYA is flagged. Only its flag counts.
        func flagged(after seen: Int) async throws -> StallFlag {
            try await TestSupport.eventually {
                clock.advance(by: 1)
                try await Task.sleep(for: .milliseconds(50))
                return await log.events.dropFirst(seen).contains {
                    if case .stallsChanged(let flags) = $0 { return flags.contains { $0.delegationID == task.id } }
                    return false
                }
            }
            return try await log.first(after: seen) { event -> StallFlag? in
                if case .stallsChanged(let flags) = event { return flags.first { $0.delegationID == task.id } }
                return nil
            }
        }
        let flag = try await flagged(after: 0)

        // Waiting on lifts the flag, and SARATHI says so.
        let seen = await log.events.count
        await core.send(.keepWaiting(orderID: flag.orderID, delegationID: task.id))
        _ = try await log.first(after: seen) { event -> Bool? in
            if case .stallsChanged(let flags) = event, !flags.contains(where: { $0.delegationID == task.id }) { return true }
            return nil
        }
        #expect(!(try await log.snapshot(from: core).stalls.contains { $0.delegationID == task.id }))
        #expect(
            await log.activity.contains {
                $0.persona == .sarathi && $0.text == "The King gave it more time: ACHARYA. SARATHI counts its silence again from now."
            })
        // Asked of something that is not flagged, it does nothing.
        await core.send(.keepWaiting(orderID: flag.orderID, delegationID: "nothing"))

        // Still quiet: flagged again.
        let again = try await flagged(after: seen)
        #expect(again.delegationID == task.id)

        // Discarded: MANTRI hears not to give it out again.
        backend.script(.mantri, fixture.turn(saying: "My King, it is dropped."))
        await core.send(.stopTask(delegationID: task.id, intent: .discard))
        #expect(try await log.delegation(.stopped).result == CourtCore.discardedReason)
        _ = try await log.order(.reported)
        #expect(backend.sessions(of: .mantri).last?.request.message.contains(CourtCore.discardedReason) == true)
        await core.shutdown()
    }
}

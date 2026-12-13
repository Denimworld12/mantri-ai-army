import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite struct CourtCoreTests {
    private let records: URL
    private let workspace: URL
    private let backend = FakeBackend()
    private let notifier = FakeNotifier()

    init() throws {
        records = try TestSupport.temporaryFolder()
        workspace = try TestSupport.temporaryFolder()
    }

    /// A core that has passed the first-run check and has a working folder.
    private func readyCore(stallAfter: TimeInterval = 60) async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(in: records, backend: backend, notifier: notifier, stallAfter: stallAfter)
        let log = await EventLog(core)
        await core.send(.checkClaude)
        await core.send(.chooseWorkspace(path: workspace.path))
        return (core, log)
    }

    /// MANTRI asks ACHARYA for a plan, SENAPATI builds it, MANTRI reports.
    private var planThenBuild: [SessionEvent] {
        [
            .started(sessionID: "session-1", tools: ["Task"], sandboxed: true),
            .delegated(id: "d1", agentType: "acharya", summary: "Plan the app", brief: "Plan a to-do app."),
            .delegateStarted(id: "d1"),
            .said(.orchestrator, text: "My King, ACHARYA is drawing up the plan."),
            .toolUsed(.delegate(id: "d1"), tool: "Glob", detail: "*"),
            .said(.delegate(id: "d1"), text: "The plan: one file, todo.py."),
            .delegateFinished(id: "d1", succeeded: true, summary: "The plan: one file"),
            .turnResult(text: "My King, ACHARYA is drawing up the plan.", isError: false),
            .delegated(id: "d2", agentType: "senapati", summary: "Build the app", brief: "Build todo.py."),
            .toolUsed(.delegate(id: "d2"), tool: "Write", detail: "/work/todo.py"),
            .toolUsed(.delegate(id: "d2"), tool: "Bash", detail: "python3 \(workspace.path)/todo.py list"),
            .toolRefused(.delegate(id: "d2"), reason: "Permission denied"),
            .said(.delegate(id: "d2"), text: "Built todo.py and ran it."),
            .delegateFinished(id: "d2", succeeded: true, summary: "Built"),
            .said(.orchestrator, text: "My King, the to-do app is built."),
            .turnResult(text: "My King, the to-do app is built.", isError: false),
            .ended(exitCode: 0, errorOutput: ""),
        ]
    }

    @Test func anOrderIsDelegatedAttributedReportedAndNotified() async throws {
        let (core, log) = try await readyCore()
        backend.script(planThenBuild)
        await core.send(.issueOrder(text: "  Plan then build a to-do app  "))

        let order = try await log.order(.reported)
        #expect(order.text == "Plan then build a to-do app")
        #expect(order.workspacePath == workspace.path)

        // DOOT's note is the last thing that happens for an order.
        _ = try await log.first { event -> Bool? in
            if case .activity(let activity) = event, activity.persona == .doot { return true }
            return nil
        }

        let record = try #require(try await log.snapshot(from: core).orders.first)
        #expect(record.report?.text == "My King, the to-do app is built.")
        #expect(record.delegations.map(\.persona) == [.acharya, .senapati])
        #expect(record.delegations.map(\.status) == [.completed, .completed])
        // Each delegate's result is its own words, not MANTRI's retelling.
        #expect(record.delegations.map(\.result) == ["The plan: one file, todo.py.", "Built todo.py and ran it."])
        #expect(record.delegations.first?.brief == "Plan a to-do app.")

        func lines(_ persona: PersonaID, _ kind: ActivityKind) -> [String] {
            record.activity.filter { $0.persona == persona && $0.kind == kind }.map(\.text)
        }
        #expect(lines(.acharya, .tool) == ["Glob: *"])
        #expect(lines(.acharya, .said) == ["The plan: one file, todo.py."])
        // A path inside the working folder is shown relative to it; any other path in full.
        #expect(lines(.senapati, .tool) == ["Write: /work/todo.py", "Bash: python3 todo.py list"])
        #expect(lines(.senapati, .refused) == ["Permission denied"])
        #expect(lines(.mantri, .said).last == "My King, the to-do app is built.")

        #expect(notifier.posted == [.init(title: "Report from MANTRI", body: "My King, the to-do app is built.")])
        #expect(backend.requests.first?.orderText == "Plan then build a to-do app")
        #expect(backend.requests.first?.workspace.path == workspace.path)
        #expect(backend.requests.first?.resumeSessionID == nil)
    }

    @Test func personasShowLiveStateWhileTheyWorkAndGoIdleAfter() async throws {
        let (core, log) = try await readyCore()
        backend.script(Array(planThenBuild.prefix(5)))
        await core.send(.issueOrder(text: "Plan it"))

        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .acharya, state.detail == "Glob: *" { return true }
            return nil
        }
        var snapshot = try await log.snapshot(from: core)
        func state(_ persona: PersonaID) -> PersonaState? { snapshot.personas.first { $0.persona == persona } }
        #expect(state(.mantri)?.status == .waiting)
        #expect(state(.mantri)?.detail == "Waiting for ACHARYA")
        #expect(state(.acharya)?.status == .working)
        #expect(state(.senapati)?.status == .idle)
        #expect(state(.sarathi)?.status == .working)
        #expect(state(.sarathi)?.detail == "Watching the order: ACHARYA at work")
        #expect(snapshot.runningOrderID != nil)

        backend.push(Array(planThenBuild.dropFirst(5)))
        _ = try await log.order(.reported)
        _ = try await log.first { event -> Bool? in
            if case .personaChanged(let state) = event, state.persona == .doot, state.status == .idle { return true }
            return nil
        }
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.personas.allSatisfy { $0.status == .idle })
        #expect(snapshot.runningOrderID == nil)
    }

    @Test func recordsSurviveARelaunchAndTheNextOrderResumesTheConversation() async throws {
        do {
            let (core, log) = try await readyCore()
            backend.script(planThenBuild)
            await core.send(.issueOrder(text: "Plan then build"))
            _ = try await log.order(.reported)
        }

        // A new core over the same records stands in for quitting and reopening the app.
        let (core, log) = try await readyCore()
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.workspacePath == workspace.path)
        #expect(snapshot.orders.count == 1)
        #expect(snapshot.orders.first?.report?.text == "My King, the to-do app is built.")
        #expect(snapshot.orders.first?.delegations.count == 2)

        backend.script([
            .started(sessionID: "session-1", tools: ["Task"], sandboxed: true),
            .turnResult(text: "My King, as before.", isError: false),
            .ended(exitCode: 0, errorOutput: ""),
        ])
        await core.send(.issueOrder(text: "And then?"))
        _ = try await log.order(.reported)
        #expect(backend.requests.last?.resumeSessionID == "session-1")
        #expect(try await log.snapshot(from: core).orders.count == 2)
    }

    @Test func aDifferentWorkingFolderStartsItsOwnConversation() async throws {
        let (core, log) = try await readyCore()
        backend.script(planThenBuild)
        await core.send(.issueOrder(text: "First"))
        _ = try await log.order(.reported)

        let other = try TestSupport.temporaryFolder()
        await core.send(.chooseWorkspace(path: other.path))
        backend.script([.started(sessionID: "session-2", tools: ["Task"], sandboxed: true)])
        await core.send(.issueOrder(text: "Second"))
        _ = try await log.first { event -> Bool? in
            if case .orderChanged(let order) = event, order.text == "Second" { return true }
            return nil
        }
        #expect(backend.requests.last?.resumeSessionID == nil)
        #expect(backend.requests.last?.workspace.path == other.path)
    }

    @Test func anOrderLeftRunningAtQuitIsShownAsStoppedAfterRelaunch() async throws {
        do {
            let (core, log) = try await readyCore()
            backend.script(Array(planThenBuild.prefix(3)))
            await core.send(.issueOrder(text: "Cut short"))
            _ = try await log.order(.running)
            _ = try await log.first { event -> Bool? in
                if case .delegationChanged = event { return true }
                return nil
            }
        }
        let (core, log) = try await readyCore()
        let record = try #require(try await log.snapshot(from: core).orders.first)
        #expect(record.order.status == .stopped)
        #expect(record.order.failure == "The app closed while this order was running.")
        #expect(record.delegations.first?.status == .stopped)
    }

    @Test func theKingCanStopARunningOrder() async throws {
        let (core, log) = try await readyCore()
        backend.script(Array(planThenBuild.prefix(3)))
        await core.send(.issueOrder(text: "Long work"))
        let running = try await log.order(.running)
        _ = try await log.first { event -> Bool? in
            if case .delegationChanged = event { return true }
            return nil
        }

        await core.send(.stopOrder(orderID: running.id))
        let stopped = try await log.order(.stopped)
        #expect(stopped.failure == "Stopped before it finished.")
        #expect(backend.stopCount == 1)

        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.first?.delegations.first?.status == .stopped)
        #expect(snapshot.orders.first?.report == nil)
        #expect(snapshot.personas.allSatisfy { $0.status == .idle })
        #expect(notifier.posted.isEmpty)

        // The court is free again.
        backend.script(planThenBuild)
        await core.send(.issueOrder(text: "Next"))
        _ = try await log.order(.reported)
    }

    @Test func shutdownWaitsUntilTheSessionHasEndedAndTheOrderIsSettled() async throws {
        let (core, log) = try await readyCore()
        backend.stopDelay = 0.4
        backend.script(Array(planThenBuild.prefix(3)))
        await core.send(.issueOrder(text: "Cut short by quitting"))
        _ = try await log.order(.running)

        let started = Date()
        let ended = await core.shutdown()
        #expect(ended)
        #expect(Date().timeIntervalSince(started) >= 0.4)
        #expect(backend.stopCount == 1)

        // By the time shutdown returns the order is already settled on disk:
        // a second core over the same records finds nothing left running.
        let store = try CourtStore(url: records.appendingPathComponent("court.sqlite"))
        let record = try #require(try store.loadRecords().first)
        #expect(record.order.status == .stopped)
        #expect(record.order.failure == "The app closed while this order was running.")
        #expect(record.delegations.first?.status == .stopped)
    }

    @Test func shutdownGivesUpOnASessionThatNeverEnds() async throws {
        let core = try TestSupport.core(in: records, backend: backend, shutdownTimeout: 0.3)
        let log = await EventLog(core)
        await core.send(.checkClaude)
        await core.send(.chooseWorkspace(path: workspace.path))
        backend.stopDelay = nil
        backend.script(Array(planThenBuild.prefix(3)))
        await core.send(.issueOrder(text: "Never ends"))
        _ = try await log.order(.running)

        let started = Date()
        let ended = await core.shutdown()
        #expect(!ended)
        #expect(Date().timeIntervalSince(started) >= 0.3)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func shutdownWithNothingRunningReturnsAtOnce() async throws {
        let (core, _) = try await readyCore()
        let ended = await core.shutdown()
        #expect(ended)
        #expect(backend.stopCount == 0)
    }

    /// The case the wait exists for: a session that ignores the polite stop
    /// is killed by this process a few seconds later. Shutdown must still be
    /// waiting then, and must not return while the process is alive.
    @Test func shutdownOutlastsAProcessThatIgnoresThePoliteStop() async throws {
        let stubborn = ProcessBackend(script: "trap '' TERM; echo started; while :; do sleep 1; done")
        let core = try TestSupport.core(in: records, backend: stubborn)
        let log = await EventLog(core)
        await core.send(.checkClaude)
        await core.send(.chooseWorkspace(path: workspace.path))
        await core.send(.issueOrder(text: "Runs a process that will not stop when asked"))
        _ = try await log.order(.running)
        // Wait for the script's first line, which means the TERM trap is in place.
        try await Task.sleep(for: .milliseconds(500))
        let pid = try #require(stubborn.pid)
        #expect(kill(pid, 0) == 0, "the process should be running before shutdown")

        let started = Date()
        let ended = await core.shutdown()
        let took = Date().timeIntervalSince(started)

        #expect(ended)
        #expect(took >= LineProcess.killGrace, "the polite stop was ignored, so only the forced kill can have ended it")
        #expect(kill(pid, 0) == -1, "the process must be gone when shutdown returns")
        _ = try await log.order(.stopped)
    }

    @Test func stoppingAnOrderThatIsNotRunningDoesNothing() async throws {
        let (core, log) = try await readyCore()
        await core.send(.stopOrder(orderID: "nothing"))
        #expect(backend.stopCount == 0)
        #expect(try await log.snapshot(from: core).orders.isEmpty)
    }

    @Test func sarathiFlagsAQuietTaskAndClearsTheFlagWhenItMoves() async throws {
        let (core, log) = try await readyCore(stallAfter: 0.2)
        backend.script(Array(planThenBuild.prefix(3)))
        await core.send(.issueOrder(text: "Goes quiet"))
        let order = try await log.order(.running)

        let flag = try await log.first { event -> StallFlag? in
            if case .stallChanged(let flag?) = event { return flag }
            return nil
        }
        #expect(flag.orderID == order.id)
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.stall == flag)
        #expect(snapshot.personas.first { $0.persona == .sarathi }?.status == .flagged)
        #expect(await log.activity.contains { $0.persona == .sarathi && $0.text.hasPrefix("Flagged") })

        backend.push([.said(.delegate(id: "d1"), text: "Still here.")])
        _ = try await log.first { event -> Bool? in
            if case .stallChanged(nil) = event { return true }
            return nil
        }
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.personas.first { $0.persona == .sarathi }?.status == .working)

        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped)
    }

    @Test func aSessionThatOffersMantriOtherToolsIsStoppedAndFails() async throws {
        let (core, log) = try await readyCore()
        backend.script([.started(sessionID: "s", tools: ["Task", "Bash", "Write"], sandboxed: true)])
        await core.send(.issueOrder(text: "Go"))

        let failed = try await log.order(.failed)
        #expect(failed.failure == "Stopped for safety: MANTRI was offered tools beyond delegation (Bash, Write).")
        #expect(backend.stopCount == 1)
        // The unsafe conversation is not kept for resuming.
        backend.script([.ended(exitCode: 0, errorOutput: "")])
        await core.send(.issueOrder(text: "Again"))
        _ = try await log.first { event -> Bool? in
            if case .orderChanged(let order) = event, order.text == "Again", order.status == .failed { return true }
            return nil
        }
        #expect(backend.requests.last?.resumeSessionID == nil)
    }

    @Test func aSessionWithoutTheSandboxIsStoppedAndFails() async throws {
        let (core, log) = try await readyCore()
        backend.script([.started(sessionID: "s", tools: ["Task"], sandboxed: false)])
        await core.send(.issueOrder(text: "Go"))
        let failed = try await log.order(.failed)
        #expect(failed.failure == "Stopped for safety: commands could not be confined to the working folder.")
        #expect(backend.stopCount == 1)
    }

    @Test func mantriUsingAToolDirectlyStopsTheOrder() async throws {
        let (core, log) = try await readyCore()
        backend.script([
            .started(sessionID: "s", tools: ["Task"], sandboxed: true),
            .toolUsed(.orchestrator, tool: "Bash", detail: "rm -rf /"),
        ])
        await core.send(.issueOrder(text: "Go"))
        let failed = try await log.order(.failed)
        #expect(failed.failure == "Stopped for safety: MANTRI tried to use Bash directly.")
    }

    @Test func aSessionThatEndsWithoutAReportFailsWithItsReason() async throws {
        let (core, log) = try await readyCore()
        backend.script([
            .started(sessionID: "s", tools: ["Task"], sandboxed: true),
            .delegated(id: "d1", agentType: "senapati", summary: "Work", brief: "Work"),
            .turnResult(text: "Usage limit reached", isError: true),
            .ended(exitCode: 1, errorOutput: "something on stderr"),
        ])
        await core.send(.issueOrder(text: "Go"))
        let failed = try await log.order(.failed)
        #expect(failed.failure == "Usage limit reached")
        let record = try #require(try await log.snapshot(from: core).orders.first)
        #expect(record.report == nil)
        #expect(record.delegations.first?.status == .failed)
        #expect(notifier.posted.isEmpty)

        backend.script([.ended(exitCode: 9, errorOutput: "")])
        await core.send(.issueOrder(text: "Again"))
        let second = try await log.first { event -> Order? in
            if case .orderChanged(let order) = event, order.text == "Again", order.status == .failed { return order }
            return nil
        }
        #expect(second.failure == "Claude Code ended without a report (exit code 9).")
    }

    @Test func aDelegationOutsideTheCourtIsNotedAndNeverRecordedAsWork() async throws {
        let (core, log) = try await readyCore()
        backend.script([
            .started(sessionID: "s", tools: ["Task"], sandboxed: true),
            .delegated(id: "d1", agentType: "general-purpose", summary: "Sneak", brief: "x"),
            .said(.delegate(id: "d1"), text: "should not be shown"),
            .turnResult(text: "My King, done.", isError: false),
            .ended(exitCode: 0, errorOutput: ""),
        ])
        await core.send(.issueOrder(text: "Go"))
        _ = try await log.order(.reported)
        let record = try #require(try await log.snapshot(from: core).orders.first)
        #expect(record.delegations.isEmpty)
        #expect(!record.activity.contains { $0.text == "should not be shown" })
        #expect(record.activity.contains { $0.text.contains("not a member of the court") })
    }

    @Test func aLostConversationIsReplacedByAFreshOneOnce() async throws {
        let (core, log) = try await readyCore()
        backend.script(planThenBuild)
        await core.send(.issueOrder(text: "First"))
        _ = try await log.order(.reported)

        backend.script([.conversationLost, .ended(exitCode: 1, errorOutput: "No conversation found")])
        backend.script([
            .started(sessionID: "session-2", tools: ["Task"], sandboxed: true),
            .turnResult(text: "My King, here.", isError: false),
            .ended(exitCode: 0, errorOutput: ""),
        ])
        await core.send(.issueOrder(text: "Second"))
        _ = try await log.first { event -> Bool? in
            if case .reportArrived(let report) = event, report.text == "My King, here." { return true }
            return nil
        }
        #expect(backend.requests.map(\.resumeSessionID) == [nil, "session-1", nil])
        #expect(try await log.snapshot(from: core).orders.count == 2)
    }

    @Test func ordersAreRefusedUntilClaudeIsReadyAndAFolderIsChosen() async throws {
        backend.readiness = .notSignedIn(version: "1", path: "/fake")
        let core = try TestSupport.core(in: records, backend: backend)
        let log = await EventLog(core)
        await core.send(.checkClaude)
        await core.send(.issueOrder(text: "Go"))
        #expect(try await log.snapshot(from: core).claude == .notSignedIn(version: "1", path: "/fake"))

        backend.readiness = .ready(version: "1", path: "/fake")
        await core.send(.checkClaude)
        await core.send(.issueOrder(text: "Go"))
        await core.send(.chooseWorkspace(path: "/no/such/folder"))
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.claude.isReady)
        #expect(snapshot.workspacePath == nil)
        #expect(snapshot.orders.isEmpty)
        #expect(backend.requests.isEmpty)
        #expect(
            await log.notices == [
                "Claude Code is not ready yet, so MANTRI cannot take an order.",
                "Choose a working folder before giving an order.",
                "The folder /no/such/folder does not exist.",
            ])
    }

    @Test func onlyOneOrderRunsAtATimeAndTheFolderIsLockedMeanwhile() async throws {
        let (core, log) = try await readyCore()
        backend.script([.started(sessionID: "s", tools: ["Task"], sandboxed: true)])
        await core.send(.issueOrder(text: "First"))
        let first = try await log.order(.running)

        await core.send(.issueOrder(text: "Second"))
        await core.send(.chooseWorkspace(path: records.path))
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.map(\.order.text) == ["First"])
        #expect(snapshot.workspacePath == workspace.path)
        #expect(
            await log.notices == [
                "MANTRI is still working on the previous order.",
                "The working folder cannot change while an order is running.",
            ])
        await core.send(.stopOrder(orderID: first.id))
        _ = try await log.order(.stopped)
    }
}

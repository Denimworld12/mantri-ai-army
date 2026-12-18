import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Work that goes on on Codex when Claude Code has nothing left: every
/// account at its limit, or none signed in. Played on two scripted tools,
/// `claude` and `codex`, so each step can be checked.
@Suite(.removesItsFolders) struct ToolSwitchingTests {
    let records: URL
    let workspace: URL
    let claude = FakeBackend()
    let codex = FakeBackend(
        id: .codex, displayName: "Codex",
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false))
    let fixture: CourtFixture

    init() throws {
        records = try TestSupport.temporaryFolder()
        workspace = try TestSupport.temporaryFolder()
        fixture = try CourtFixture()
    }

    private func core(
        _ backends: [any SessionBackend]? = nil, switching: Bool = true, override: BackendID? = nil,
        turnRetryDelays: [TimeInterval] = []
    ) async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(
            in: records, registry: BackendRegistry(backends ?? [claude, codex]), backendOverride: override,
            turnRetryDelays: turnRetryDelays)
        let log = await EventLog(core)
        if !switching { await core.send(.allowToolSwitching(allowed: false)) }
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: workspace.path))
        return (core, log)
    }

    private var store: CourtStore {
        get throws { try CourtStore(url: records.appendingPathComponent("court.sqlite")) }
    }

    /// A session whose account reaches its usage limit before it is done.
    private func limited(_ persona: PersonaID, _ session: String, words: String = "Claude AI usage limit reached") -> [SessionEvent] {
        [
            persona == .mantri ? fixture.mantriStarts : fixture.starts(persona, session: session),
            .roomObserved(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3600), limitReached: true)),
            .turnResult(text: words, isError: true), .ended(exitCode: 1, errorOutput: ""),
        ]
    }

    /// A session that finds nobody signed in to its account any more.
    private func signedOut(_ persona: PersonaID, _ session: String) -> [SessionEvent] {
        [
            fixture.starts(persona, session: session), .signedOut,
            .turnResult(text: "Not logged in · Please run /login", isError: true), .ended(exitCode: 1, errorOutput: ""),
        ]
    }

    /// MANTRI gives SENAPATI the work and waits.
    private func mantriGivesOut() -> [SessionEvent] {
        fixture.turn(fixture.delegates("c1", to: "senapati", "Build it", brief: "Build the thing."), saying: "At work.")
    }

    private func activity(_ log: EventLog) async -> [String] {
        await log.activity.map(\.text)
    }

    private func lastRecord(_ log: EventLog, _ core: CourtCore) async throws -> OrderRecord {
        try #require(try await log.snapshot(from: core).orders.last)
    }

    // MARK: - Limit, then switch

    @Test func aTaskWhoseToolReachesItsLimitGoesOnOnCodexWithABriefAndTheReportSaysSo() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        codex.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        #expect(claude.sessions(of: .senapati).count == 1)
        let moved = try #require(codex.sessions(of: .senapati).first)
        #expect(codex.sessions(of: .senapati).count == 1)
        #expect(moved.request.account == .ordinary(.codex))
        #expect(moved.request.resumeSessionID == nil)
        #expect(moved.request.message.hasPrefix(HandoffBrief.marker))
        #expect(moved.request.message.contains("every Claude Code account has reached its usage limit, so SENAPATI continues on Codex"))
        #expect(moved.request.message.hasSuffix("Build the thing."))
        // SENAPATI's copy of the folder is the one it worked in on Claude Code.
        #expect(moved.request.folder == claude.sessions(of: .senapati)[0].request.folder)

        let said = await activity(log)
        #expect(said.contains { $0.hasPrefix("Claude Code reached its limit; SENAPATI continues on Codex.") })
        // MANTRI's account was the one that reached its limit, so MANTRI follows.
        #expect(said.contains { $0.hasPrefix("Claude Code reached its limit; MANTRI continues on Codex.") })
        #expect(codex.sessions(of: .mantri).first?.request.message.hasPrefix(HandoffBrief.marker) == true)

        let record = try await lastRecord(log, core)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.result == "Built.")
        let report = try #require(record.report?.text)
        #expect(report.hasPrefix("My King, it is built."))
        #expect(
            report.hasSuffix(
                "Court note: Claude Code reached its limit, so SENAPATI continued on Codex. "
                    + "Claude Code reached its limit, so MANTRI continued on Codex."))
        let briefs = try store.handoffBriefs(orderID: record.id)
        #expect(briefs.filter { $0.delegationID != nil }.map(\.toBackend) == [.codex])
        #expect(briefs.allSatisfy { $0.fromBackend == .claude && $0.consumedAt != nil })

        // Each step's tools are on record, with the switch and why.
        let task = try #require(record.delegations.first?.id)
        let senapati = record.toolUses.filter { $0.persona == .senapati }
        #expect(senapati.map(\.delegationID) == [task, task])
        #expect(senapati.map(\.backend) == [.claude, .codex])
        #expect(senapati.map(\.switchedFrom) == [nil, .claude])
        #expect(senapati.map(\.switchReason) == [nil, .limit])
        let mantri = record.toolUses.filter { $0.persona == .mantri }
        #expect(mantri.map(\.delegationID) == [nil, nil])
        #expect(mantri.map(\.backend) == [.claude, .codex])
        #expect(mantri.last?.switchReason == .limit)
        let names: [BackendID: String] = [.claude: "Claude Code", .codex: "Codex"]
        let lines = ToolsUsed.lines(record.toolUses) { names[$0] ?? $0.rawValue }
        #expect(lines.map(\.persona) == [.mantri, .senapati])
        #expect(lines.map(\.tools) == ["Claude Code, then Codex", "Claude Code, then Codex"])
        #expect(lines.last?.switches == ["Claude Code reached its limit, so it went on on Codex."])
        #expect(await log.events.contains { if case .toolUsed(let use) = $0 { use.switchedFrom == .claude } else { false } })
    }

    @Test func aSwitchBackToTheMembersOwnToolIsListedAgain() {
        func use(_ persona: PersonaID, _ task: String?, _ backend: BackendID, from: BackendID? = nil) -> ToolUse {
            ToolUse(
                orderID: "o", persona: persona, delegationID: task, backend: backend, switchedFrom: from,
                switchReason: from == nil ? nil : .limit, at: Date())
        }
        let uses = [
            use(.mantri, nil, .claude), use(.senapati, "t1", .claude), use(.senapati, "t2", .codex, from: .claude),
            use(.mantri, nil, .codex, from: .claude), use(.senapati, "t3", .claude), use(.mantri, nil, .claude),
            use(.senapati, "t4", .claude),
        ]
        let lines = ToolsUsed.lines(uses) { $0 == .codex ? "Codex" : "Claude Code" }
        #expect(lines.map(\.persona) == [.mantri, .senapati])
        #expect(lines.map(\.tools) == ["Claude Code, then Codex, then Claude Code", "Claude Code, then Codex, then Claude Code"])
        #expect(lines.map(\.switches) == Array(repeating: ["Claude Code reached its limit, so it went on on Codex."], count: 2))
    }

    @Test func anOrderWithNoSwitchRecordsEachStepOnceWithItsModel() async throws {
        codex.defaultModel = "gpt-5.5"
        let (core, log) = try await core()
        await core.send(.chooseBackend(persona: .senapati, backend: .codex))
        claude.script(.mantri, mantriGivesOut())
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        claude.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        let record = try await lastRecord(log, core)
        // MANTRI took two turns on one tool: one record.
        #expect(record.toolUses.map(\.persona) == [.mantri, .senapati])
        #expect(record.toolUses.map(\.backend) == [.claude, .codex])
        #expect(record.toolUses.map(\.model) == [nil, "gpt-5.5"])
        #expect(record.toolUses.allSatisfy { $0.switchedFrom == nil })
        let lines = ToolsUsed.lines(record.toolUses) { $0 == .codex ? "Codex" : "Claude Code" }
        #expect(lines.map(\.tools) == ["Claude Code", "Codex (gpt-5.5)"])
        #expect(lines.allSatisfy { $0.switches.isEmpty })
    }

    @Test func mantrisTurnThatReachesTheLimitGoesOnOnCodexAtOnce() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, limited(.mantri, "mantri-1"))
        codex.script(.mantri, fixture.turn(saying: "My King, here it is."))
        await core.send(.issueOrder(text: "Think"))
        _ = try await log.order(.reported)
        #expect(claude.sessions(of: .mantri).count == 1)
        let moved = try #require(codex.sessions(of: .mantri).first)
        #expect(moved.request.message.hasPrefix(HandoffBrief.marker))
        // What the turn was told is told again there.
        #expect(moved.request.message.hasSuffix("Think"))
        #expect(await activity(log).contains { $0.hasPrefix("Claude Code reached its limit; MANTRI continues on Codex.") })
        #expect(try await lastRecord(log, core).report?.text.hasSuffix("so MANTRI continued on Codex.") == true)
    }

    @Test func anOrderIsTakenOnCodexWhileEveryClaudeAccountRests() async throws {
        let (core, log) = try await core()
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(1800), limitReached: true), of: "claude:ordinary")
        await core.send(.checkBackends)
        try await TestSupport.eventually { try store.accountUsage()["claude:ordinary"]?.coolingUntil != nil }
        codex.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Hello"))
        _ = try await log.order(.reported)
        #expect(claude.sessions.isEmpty)
        #expect(codex.sessions(of: .mantri).count == 1)
        #expect(await activity(log).contains("Claude Code reached its limit; MANTRI continues on Codex."))
    }

    // MARK: - Sign-out, then switch

    @Test func aTaskWhoseToolIsSignedOutGoesOnOnCodexAndTheCourtStaysReady() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, signedOut(.senapati, "s-1"))
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        codex.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        let moved = try #require(codex.sessions(of: .senapati).first)
        #expect(moved.request.message.contains("no Claude Code account is signed in, so SENAPATI continues on Codex"))
        let said = await activity(log)
        #expect(said.contains { $0.hasPrefix("No Claude Code account is signed in; SENAPATI continues on Codex.") })
        #expect(said.contains { $0.hasPrefix("No Claude Code account is signed in; MANTRI continues on Codex.") })
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.readiness.isReady)
        #expect(snapshot.backends.first { $0.id == .claude }?.readiness == .notSignedIn(version: "test", path: "/fake/claude"))
        #expect(snapshot.orders.last?.report?.text.contains("No Claude Code account was signed in, so SENAPATI continued on Codex.") == true)
    }

    @Test func withClaudeSignedOutAtLaunchTheCourtIsReadyOnCodexUnlessSwitchingIsOff() async throws {
        claude.readiness = .notSignedIn(version: "test", path: "/fake/claude")
        do {
            let (core, log) = try await core()
            try await TestSupport.eventually { try await log.snapshot(from: core).readiness.isReady }
            codex.script(.mantri, fixture.turn(saying: "My King, done."))
            await core.send(.issueOrder(text: "Hello"))
            _ = try await log.order(.reported)
            #expect(codex.sessions(of: .mantri).count == 1)
            #expect(await activity(log).contains("No Claude Code account is signed in; MANTRI continues on Codex."))
            #expect(await core.shutdown())
        }
        let (core, log) = try await core(switching: false)
        try await TestSupport.eventually {
            try await log.snapshot(from: core).readiness == .notSignedIn(version: "test", path: "/fake/claude")
        }
    }

    // MARK: - Nothing left

    @Test func aTaskFailsAsBeforeWhenItsToolReachesItsLimitAndCodexIsSignedOut() async throws {
        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        claude.script(.mantri, fixture.turn(saying: "My King, it could not be done."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)
        #expect(codex.sessions.isEmpty)
        let record = try await lastRecord(log, core)
        #expect(record.delegations.map(\.status) == [.failed])
        #expect(record.delegations.first?.result == "Claude AI usage limit reached")
        #expect(record.report?.text == "My King, it could not be done.")
        #expect(!(await activity(log)).contains { $0.contains("continues on") })
    }

    @Test func aTaskWaitsForASignInWhenClaudeIsSignedOutAndCodexHasReachedItsLimit() async throws {
        let (core, log) = try await core()
        codex.setRoom(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3600), limitReached: true), of: "codex:ordinary")
        await core.send(.checkBackends)
        try await TestSupport.eventually { try store.accountUsage()["codex:ordinary"]?.coolingUntil != nil }
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, signedOut(.senapati, "s-1"))
        await core.send(.issueOrder(text: "Build the thing"))
        // Nothing else can take the task, so it waits for the King to sign in, its work kept.
        let wait = try await log.first { event -> SignInWait? in
            if case .signInWaitsChanged(let waits) = event { return waits.first }
            return nil
        }
        #expect(wait.backend == .claude)
        #expect(wait.persona == .senapati)
        // Codex is at its limit, so it is not offered.
        #expect(wait.movableTo.isEmpty)
        #expect(codex.sessions.isEmpty)
        #expect(try await log.snapshot(from: core).orders.last?.order.status == .running)
    }

    // MARK: - No loop

    @Test func aTaskMovesToAnotherToolOnceAndFailsAsBeforeWhenThatRunsOutToo() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        codex.script(.senapati, limited(.senapati, "thr-s", words: "You've hit your usage limit."))
        // Both tools are spent, so MANTRI stays in its conversation on Claude Code.
        claude.script(.mantri, fixture.turn(saying: "My King, it could not be done."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        #expect(claude.sessions(of: .senapati).count == 1)
        #expect(codex.sessions(of: .senapati).count == 1)
        #expect(codex.sessions(of: .mantri).isEmpty)
        #expect(claude.sessions(of: .mantri).last?.request.resumeSessionID == "mantri-1")
        let record = try await lastRecord(log, core)
        #expect(record.delegations.map(\.status) == [.failed])
        #expect(record.delegations.first?.result == "You've hit your usage limit.")
        #expect(await activity(log).filter { $0.contains("continues on") }.count == 1)
        #expect(record.report?.text.hasSuffix("Court note: Claude Code reached its limit, so SENAPATI continued on Codex.") == true)
    }

    @Test func mantriMovesToAnotherToolOnceAndTheOrderFailsAsBeforeWhenThatRunsOutToo() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, limited(.mantri, "mantri-1"))
        codex.script(
            .mantri,
            [.started(sessionID: "thr-m", tools: CourtFixture.mantriTools, sandboxed: true)]
                + Array(limited(.mantri, "thr-m", words: "You've hit your usage limit.").dropFirst()))
        await core.send(.issueOrder(text: "Think"))
        let failed = try await log.order(.failed)
        #expect(claude.sessions(of: .mantri).count == 1)
        #expect(codex.sessions(of: .mantri).count == 1)
        #expect(failed.failure?.hasPrefix("You've hit your usage limit. Every Claude Code account is at its usage limit") == true)
    }

    @Test func aTaskOnCodexStaysThereWhileClaudeIsStillAtItsLimit() async throws {
        let (core, log) = try await core(turnRetryDelays: [0.05])
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        // The session on Codex drops; the next try continues it there, not on Claude Code.
        codex.script(
            .senapati,
            [fixture.starts(.senapati, session: "thr-s"), .turnResult(text: "Connection dropped", isError: true), .ended(exitCode: 1, errorOutput: "")])
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        codex.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)
        #expect(claude.sessions(of: .senapati).count == 1)
        #expect(codex.sessions(of: .senapati).map(\.request.resumeSessionID) == [nil, "thr-s"])
        #expect(await activity(log).filter { $0.contains("SENAPATI continues on") }.count == 1)
    }

    // MARK: - The setting

    @Test func withSwitchingOffATaskFailsAsBeforeAndTheChoiceIsKept() async throws {
        do {
            let (core, log) = try await core(switching: false)
            claude.script(.mantri, mantriGivesOut())
            claude.script(.senapati, limited(.senapati, "s-1"))
            claude.script(.mantri, fixture.turn(saying: "My King, it could not be done."))
            await core.send(.issueOrder(text: "Build the thing"))
            _ = try await log.order(.reported)
            #expect(codex.sessions.isEmpty)
            #expect(try await lastRecord(log, core).delegations.map(\.status) == [.failed])
            #expect(try await log.snapshot(from: core).backendChoice.switchesTools == false)
            #expect(await core.shutdown())
        }
        // Reopened: still off, and a new order is refused while Claude Code rests.
        let (core, log) = try await core()
        #expect(try await log.snapshot(from: core).backendChoice.switchesTools == false)
        await core.send(.issueOrder(text: "Again"))
        try await TestSupport.eventually { await log.notices.contains { $0.contains("Every Claude Code account is at its usage limit") } }
        #expect(codex.sessions.isEmpty)

        // Turned on again, the same order is taken on Codex.
        await core.send(.allowToolSwitching(allowed: true))
        #expect(try await log.snapshot(from: core).backendChoice.switchesTools)
        codex.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Again"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }
        #expect(codex.sessions(of: .mantri).count == 1)
    }

    @Test func mantriBackendKeepsEveryoneOnOneToolWithNoSwitching() async throws {
        let (core, log) = try await core(override: .claude)
        #expect(try await log.snapshot(from: core).backendChoice.switchesTools == false)
        claude.script(.mantri, limited(.mantri, "mantri-1"))
        await core.send(.issueOrder(text: "Think"))
        _ = try await log.order(.failed)
        #expect(codex.sessions.isEmpty)
    }

    // MARK: - Safety

    @Test func senapatiOnCodexThatCannotBeConfinedIsStoppedAsBefore() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        codex.script(
            .senapati,
            [.started(sessionID: "thr-s", tools: CourtFixture.memberTools[.senapati] ?? [], sandboxed: false), .toolUsed(.orchestrator, tool: "Bash", detail: "ls")])
        codex.script(.mantri, fixture.turn(saying: "My King, it was stopped."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)
        let task = try #require(try await lastRecord(log, core).delegations.first)
        #expect(task.status == .failed)
        #expect(task.result == "Stopped for safety: commands could not be confined to the working folder.")
        #expect(codex.sessions(of: .senapati).first?.stopCount ?? 0 > 0)
    }

    // MARK: - Three tools

    private var copilot: FakeBackend {
        FakeBackend(
            id: .copilot, displayName: "GitHub Copilot",
            abilities: BackendAbilities(
                steering: .whileWorking, commandConfinement: .proven, editConfinement: .declared, canRemoveBuiltInTools: true,
                resumes: true, listsModels: true))
    }

    @Test func workGoesOnOnCopilotWhenClaudeAndCodexHaveNothingLeft() async throws {
        let copilot = self.copilot
        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        let (core, log) = try await core([claude, codex, copilot])
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        copilot.script(.senapati, fixture.work(.senapati, session: "ses-s", reporting: "Built."))
        copilot.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        #expect(codex.sessions.isEmpty)
        #expect(copilot.sessions(of: .senapati).count == 1)
        let said = await activity(log)
        #expect(said.contains { $0.hasPrefix("Claude Code reached its limit; SENAPATI continues on GitHub Copilot.") })
        #expect(try await lastRecord(log, core).delegations.map(\.status) == [.completed])
    }

    @Test func codexComesBeforeCopilotAndATaskStillMovesOnlyOnce() async throws {
        let copilot = self.copilot
        let (core, log) = try await core([claude, codex, copilot])
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        codex.script(.senapati, limited(.senapati, "thr-s", words: "You've hit your usage limit."))
        // MANTRI's own account is spent, and Codex's too, so MANTRI goes on on Copilot.
        copilot.script(.mantri, fixture.turn(saying: "My King, it could not be done."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        #expect(claude.sessions(of: .senapati).count == 1)
        #expect(codex.sessions(of: .senapati).count == 1)
        // A task moves once: from Claude Code to Codex, and no further.
        #expect(copilot.sessions(of: .senapati).isEmpty)
        let record = try await lastRecord(log, core)
        #expect(record.delegations.map(\.status) == [.failed])
        #expect(await activity(log).filter { $0.contains("SENAPATI continues on") }.count == 1)
    }

    /// The court the app opens switches in the captain's order, not only a court built here.
    @Test func theAppsOwnCourtGoesFromClaudeCodeToCodexThenCopilot() {
        let configuration = CourtCore.Configuration(databaseURL: records.appendingPathComponent("court.sqlite"))
        let backends = CourtCore.standardBackends(configuration, claude: ClaudeLocator(explicitPath: nil))
        #expect(backends.map(\.id) == [.claude, .codex, .copilot])
        #expect(BackendRegistry(backends).fallback == .claude)
    }

    @Test func workThatChangesFilesNeverMovesToAToolWithNoSandbox() async throws {
        let open = FakeBackend(
            id: .copilot, displayName: "Open Tool",
            abilities: BackendAbilities(
                steering: .none, commandConfinement: .none, editConfinement: .none, canRemoveBuiltInTools: false,
                resumes: false, listsModels: false))
        let (core, log) = try await core([claude, open])
        claude.script(.mantri, mantriGivesOut())
        claude.script(.senapati, limited(.senapati, "s-1"))
        // MANTRI cannot run there either, so its turn stays on Claude Code, is refused, and the order fails.
        claude.script(.mantri, limited(.mantri, "mantri-1"))
        await core.send(.issueOrder(text: "Build the thing"))
        let failed = try await log.order(.failed)
        #expect(open.sessions.isEmpty)
        #expect(failed.failure?.contains("Every Claude Code account is at its usage limit") == true)
        #expect(try await lastRecord(log, core).delegations.map(\.status) == [.failed])
    }
}

/// The same, through the stand-in `claude` and `codex` programs and the
/// real backends that drive them.
@Suite(.serialized, .removesItsFolders) struct ToolSwitchingStandInTests {
    let fixture: CourtFixture
    let claude: FakeClaude
    let codexFolder: URL
    let codex: CodexAppServerBackend

    init() throws {
        fixture = try CourtFixture()
        claude = try FakeClaude()
        codexFolder = try TestSupport.temporaryFolder()
        let program = try FakeCodex.install(in: codexFolder)
        let signIn = codexFolder.appendingPathComponent("user-codex")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        try Data("{\"tokens\":\"secret\"}".utf8).write(to: signIn.appendingPathComponent("auth.json"))
        codex = CodexAppServerBackend(
            locator: ProgramLocator(
                program: "codex", explicitPath: program.path, environment: ["CODEX_HOME": signIn.path, "PATH": "/usr/bin:/bin"],
                homeDirectory: codexFolder),
            homesFolder: codexFolder.appendingPathComponent("homes"))
    }

    private func readyCore() async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(in: fixture.records, registry: BackendRegistry([claude.backend, codex]))
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        try await TestSupport.eventually { try await log.snapshot(from: core).readiness.isReady }
        return (core, log)
    }

    /// The `thread/start` each Codex session was opened with.
    private func codexThreads() throws -> [[String: Any]] {
        try FakeCodex.received(in: codexFolder).filter { $0["method"] as? String == "thread/start" }.compactMap { $0["params"] as? [String: Any] }
    }

    @Test(arguments: ["limit", "sign-out"])
    func senapatiGoesOnOnTheStandInCodexInItsSandbox(_ cause: String) async throws {
        let (core, log) = try await readyCore()
        try claude.plan(.mantri, [["delegate": ["senapati"], "say": "At work."]])
        try claude.plan(
            .senapati,
            [
                cause == "limit"
                    ? ["limited": Int(Date().addingTimeInterval(3600).timeIntervalSince1970)]
                    : ["error": "Not logged in · Please run /login", "as": ["authentication_failed", "no_credential"]]
            ])
        await core.send(.issueOrder(text: "Build"))
        _ = try await log.order(.reported)

        let threads = try codexThreads()
        // SENAPATI, then MANTRI, whose Claude Code account is spent too.
        #expect(threads.count == 2)
        #expect(threads.first?["sandbox"] as? String == "workspace-write")
        #expect(threads.last?["sandbox"] as? String == "read-only")
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.result == "Built on Codex.")
        let said = await log.activity.map(\.text)
        let words = cause == "limit" ? "Claude Code reached its limit;" : "No Claude Code account is signed in;"
        #expect(said.contains { $0.hasPrefix("\(words) SENAPATI continues on Codex.") })
        #expect(said.contains { $0.hasPrefix("\(words) MANTRI continues on Codex.") })
        let report = try #require(record.report?.text)
        #expect(report.hasPrefix("Hello again: "))
        #expect(report.contains("Court note: "))
        #expect(report.contains("so SENAPATI continued on Codex."))
        #expect(try claude.calls(of: .senapati).count == 1)
        #expect(await core.shutdown())
    }
}

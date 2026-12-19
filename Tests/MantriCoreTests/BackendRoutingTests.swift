import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A court over two scripted tools, `claude` and `codex`, and the
/// accounts, choices and handoffs that decide where each session runs.
@Suite(.removesItsFolders) struct BackendRoutingTests {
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

    /// With `switching` off, every persona stays on its own tool, as these
    /// tests of one tool's accounts expect; `ToolSwitchingTests` has the rest.
    private func core(
        extra: [any SessionBackend] = [], override: BackendID? = nil, switching: Bool = true
    ) async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(in: records, registry: BackendRegistry([claude, codex] + extra), backendOverride: override)
        let log = await EventLog(core)
        if !switching { await core.send(.allowToolSwitching(allowed: false)) }
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: workspace.path))
        _ = try await log.first { event -> Bool? in
            if case .readinessChanged(let readiness) = event, readiness.isReady { return true }
            return nil
        }
        return (core, log)
    }

    private var store: CourtStore {
        get throws { try CourtStore(url: records.appendingPathComponent("court.sqlite")) }
    }

    private func notices(_ log: EventLog) async -> [String] {
        await log.notices
    }

    // MARK: - Choosing a tool per persona

    @Test func eachPersonaRunsOnTheToolChosenForIt() async throws {
        let (core, log) = try await core()
        await core.send(.chooseBackend(persona: .senapati, backend: .codex))
        claude.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build it") + fixture.delegates("c2", to: "acharya", "Plan it"),
                saying: "At work."))
        codex.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built."))
        claude.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "Planned."))
        // MANTRI hears each task's result as it comes back.
        claude.script(.mantri, fixture.turn(saying: "One back."))
        claude.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Build and plan"))
        _ = try await log.order(.reported)

        #expect(claude.sessions.map(\.persona) == [.mantri, .acharya, .mantri, .mantri])
        #expect(codex.sessions.map(\.persona) == [.senapati])
        #expect(codex.sessions[0].request.account == .ordinary(.codex))
        #expect(claude.sessions.allSatisfy { $0.request.account == .ordinary(.claude) })
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.backendChoice.overrides == [.senapati: .codex])
        #expect(snapshot.backends.map(\.id) == [.claude, .codex])
    }

    @Test func theCourtDefaultMovesEveryoneWithoutAnOverrideAndTheChoiceIsKept() async throws {
        do {
            let (core, log) = try await core()
            await core.send(.chooseBackend(persona: nil, backend: .codex))
            await core.send(.chooseBackend(persona: .acharya, backend: .claude))
            let snapshot = try await log.snapshot(from: core)
            #expect(snapshot.backendChoice == BackendChoice(courtDefault: .codex, overrides: [.acharya: .claude]))
            #expect(await core.shutdown())
        }
        // Reopened: the choice is read back from the records.
        let (core, log) = try await core()
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.backendChoice.backend(for: .mantri) == .codex)
        #expect(snapshot.backendChoice.backend(for: .acharya) == .claude)

        // Back to the default.
        await core.send(.chooseBackend(persona: .acharya, backend: nil))
        #expect(try await log.snapshot(from: core).backendChoice.overrides.isEmpty)
        codex.script(.mantri, fixture.turn(saying: "My King."))
        await core.send(.issueOrder(text: "Hello"))
        _ = try await log.order(.reported)
        #expect(codex.sessions.map(\.persona) == [.mantri])
        #expect(claude.sessions.isEmpty)
    }

    @Test func mantriBackendOverridesTheKingsChoiceForEveryone() async throws {
        let (core, log) = try await core(override: .codex)
        codex.script(.mantri, fixture.turn(saying: "My King."))
        await core.send(.issueOrder(text: "Hello"))
        _ = try await log.order(.reported)
        #expect(codex.sessions.count == 1)
        #expect(claude.sessions.isEmpty)
    }

    // MARK: - The safety floor

    @Test func aPersonaThatChangesFilesIsNeverPutOnAToolWithNoSandbox() async throws {
        let open = FakeBackend(
            id: .copilot, displayName: "Open Tool",
            abilities: BackendAbilities(
                steering: .none, commandConfinement: .none, editConfinement: .none, canRemoveBuiltInTools: false,
                resumes: false, listsModels: false))
        let (core, log) = try await core(extra: [open])
        await core.send(.chooseBackend(persona: .senapati, backend: .copilot))
        await core.send(.chooseBackend(persona: .mantri, backend: .copilot))
        await core.send(.chooseBackend(persona: nil, backend: .copilot))
        // ACHARYA only reads, so the tool may run it.
        await core.send(.chooseBackend(persona: .acharya, backend: .copilot))
        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.backendChoice == BackendChoice(courtDefault: .claude, overrides: [.acharya: .copilot]))
        let said = await notices(log)
        #expect(said.contains { $0.contains("SENAPATI") && $0.contains("no sandbox") })
        #expect(said.contains { $0.contains("MANTRI") && $0.contains("none of its own tools") })
    }

    @Test func aToolThatOnlyDeclaresItsSandboxIsAllowedWithAWarningShownOnce() async throws {
        let declared = FakeBackend(
            id: .copilot, displayName: "Declared Tool",
            abilities: BackendAbilities(
                steering: .betweenStretches, commandConfinement: .declared, editConfinement: .declared,
                canRemoveBuiltInTools: true, resumes: true, listsModels: false))
        let (core, log) = try await core(extra: [declared])
        await core.send(.chooseBackend(persona: .senapati, backend: .copilot))
        await core.send(.chooseBackend(persona: .senapati, backend: .claude))
        await core.send(.chooseBackend(persona: .senapati, backend: .copilot))
        _ = try await log.snapshot(from: core)
        #expect(try await log.snapshot(from: core).backendChoice.overrides == [.senapati: .copilot])
        #expect(await notices(log).filter { $0.contains("best-effort") }.count == 1)
    }

    // MARK: - Accounts

    /// Adds an account to `backend` and returns its id.
    private func addAccount(_ core: CourtCore, _ backend: BackendID, _ label: String) async throws -> String {
        let folder = records.appendingPathComponent("account-\(label)")
        await core.send(.addAccount(backend: backend, label: label, configPath: folder.path))
        return try #require(store.addedAccounts().first { $0.label == label }?.id)
    }

    @Test func rotationPicksTheHealthiestAccountAndKeepsATaskOnItUntilItCannotBeUsed() async throws {
        var accountA = "", accountB = ""
        do {
            let (core, log) = try await core()
            accountA = try await addAccount(core, .claude, "A")
            accountB = try await addAccount(core, .claude, "B")
            // The ordinary account is nearly used up; A has the most room.
            claude.setRoom(AccountRoom(remaining: 0.02, resetsAt: nil, limitReached: false), of: "claude:ordinary")
            claude.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: accountA)
            claude.setRoom(AccountRoom(remaining: 0.4, resetsAt: nil, limitReached: false), of: accountB)
            await core.send(.checkBackends)
            let statuses = try await log.snapshot(from: core).backends.first { $0.id == .claude }?.accounts ?? []
            #expect(statuses.map(\.id) == ["claude:ordinary", accountA, accountB])
            #expect(statuses.first { $0.id == accountA }?.room == 0.9)

            claude.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."), saying: "Asking."))
            claude.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolUsed(.orchestrator, tool: "Read", detail: "notes.md")])
            await core.send(.issueOrder(text: "Plan the thing"))
            _ = try await log.first { event -> Bool? in
                if case .activity(let activity) = event, activity.text == "Read: notes.md" { return true }
                return nil
            }
            #expect(claude.sessions(of: .mantri).first?.request.account.id == accountA)
            #expect(claude.sessions(of: .acharya).first?.request.account.id == accountA)
            #expect(try store.tasksOfRunningOrders().first?.accountID == accountA)
            #expect(await core.shutdown())
        }

        do {
            // Reopened, B now has more room, but A is still healthy: the task goes back to A, and its conversation.
            claude.setRoom(AccountRoom(remaining: 0.5, resetsAt: nil, limitReached: false), of: accountA)
            claude.setRoom(AccountRoom(remaining: 0.95, resetsAt: nil, limitReached: false), of: accountB)
            claude.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolUsed(.orchestrator, tool: "Read", detail: "more.md")])
            let (core, log) = try await core()
            _ = try await log.first { event -> Bool? in
                if case .activity(let activity) = event, activity.text == "Read: more.md" { return true }
                return nil
            }
            let resumed = try #require(claude.sessions(of: .acharya).last)
            #expect(resumed.request.account.id == accountA)
            #expect(resumed.request.resumeSessionID == "a-1")
            #expect(await core.shutdown())
        }

        // Reopened again, A has reached its limit: the task moves to B, starts afresh, and is told the work so far.
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: nil, limitReached: true), of: accountA)
        claude.script(.acharya, fixture.work(.acharya, session: "a-2", reporting: "The plan."))
        claude.script(.mantri, fixture.turn(saying: "My King, the plan."))
        let (core, log) = try await core()
        _ = try await log.order(.reported)
        let moved = try #require(claude.sessions(of: .acharya).last)
        #expect(moved.request.account.id == accountB)
        #expect(moved.request.resumeSessionID == nil)
        #expect(moved.request.message.hasPrefix(HandoffBrief.marker))
        #expect(moved.request.message.contains("has reached its limit"))
        #expect(moved.request.message.contains("Read: more.md"))
        #expect(moved.request.message.hasSuffix("Plan the thing."))
        let order = try #require(try await log.snapshot(from: core).orders.last)
        let briefs = try store.handoffBriefs(orderID: order.id).filter { $0.delegationID != nil }
        #expect(briefs.count == 1)
        #expect(briefs.first?.fromAccount == accountA)
        #expect(briefs.first?.toAccount == accountB)
        #expect(briefs.first?.consumedAt != nil)
        // MANTRI's conversation in the folder was on A too, so it moves to B the same way.
        let mantri = try #require(claude.sessions(of: .mantri).last)
        #expect(mantri.request.account.id == accountB)
        #expect(mantri.request.message.hasPrefix(HandoffBrief.marker))
    }

    @Test func anAccountIsAddedCheckedAndRemoved() async throws {
        let (core, log) = try await core()
        let id = try await addAccount(core, .codex, "Work")
        #expect(id.hasPrefix("codex:"))
        #expect(FileManager.default.fileExists(atPath: records.appendingPathComponent("account-Work").path))
        var snapshot = try await log.snapshot(from: core)
        #expect(snapshot.backends.first { $0.id == .codex }?.accounts.map(\.id) == ["codex:ordinary", id])

        await core.send(.addAccount(backend: .codex, label: "Again", configPath: records.appendingPathComponent("account-Work").path))
        await core.send(.addAccount(backend: .codex, label: "Relative", configPath: "relative/path"))
        await core.send(.removeAccount(accountID: "codex:ordinary"))
        #expect(try store.addedAccounts().count == 1)

        await core.send(.removeAccount(accountID: id))
        snapshot = try await log.snapshot(from: core)
        #expect(snapshot.backends.first { $0.id == .codex }?.accounts.map(\.id) == ["codex:ordinary"])
        #expect(try store.addedAccounts().isEmpty)
        let said = await notices(log)
        #expect(said.contains { $0.contains("already") })
        #expect(said.contains { $0.contains("full path") })
        #expect(said.contains { $0.contains("cannot be removed") })
    }

    @Test func anUnknownAccountIsNamedAsUnknownWhenRemoved() async throws {
        let (core, log) = try await core()
        await core.send(.removeAccount(accountID: "does-not-exist"))
        try await TestSupport.eventually { await notices(log).contains("There is no account does-not-exist.") }
        #expect(!(await notices(log)).contains { $0.contains("cannot be removed") })
    }

    @Test func theOrdinarySignInFolderCannotBeAddedAgain() async throws {
        let ordinary = records.appendingPathComponent("ordinary-codex")
        try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: true)
        let link = records.appendingPathComponent("ordinary-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ordinary)
        codex.ordinaryFolder = ordinary
        let (core, log) = try await core()
        await core.send(.addAccount(backend: .codex, label: "Home", configPath: ordinary.path))
        await core.send(.addAccount(backend: .codex, label: "Linked", configPath: link.path))
        #expect(try store.addedAccounts().isEmpty)
        try await TestSupport.eventually { await notices(log).filter { $0.contains("ordinary sign-in") }.count == 2 }
        // The same folder is a fine account for another tool.
        await core.send(.addAccount(backend: .claude, label: "Other", configPath: ordinary.path))
        #expect(try store.addedAccounts().map(\.label) == ["Other"])
    }

    @Test func noAccountIsStillShownAsCheckingOnceTheCheckIsDone() async throws {
        let (core, log) = try await core()
        let signedOut = try await addAccount(core, .codex, "Empty")
        codex.setReadiness(.notSignedIn(version: "test", path: "/fake/codex"), of: signedOut)
        let seen = await log.events.count
        await core.send(.checkBackends)
        // The check ends by saying the court is ready again.
        try await TestSupport.eventually {
            await log.events.dropFirst(seen).contains { if case .readinessChanged(let r) = $0 { r.isReady } else { false } }
        }
        let last = try #require(
            await log.events.dropFirst(seen).compactMap { event -> [BackendStatus]? in
                if case .backendsChanged(let statuses, _) = event { statuses } else { nil }
            }.last)
        let accounts = last.flatMap(\.accounts)
        #expect(!accounts.isEmpty)
        #expect(accounts.allSatisfy { $0.readiness != .checking })
        #expect(accounts.first { $0.id == signedOut }?.readiness == .notSignedIn(version: "test", path: "/fake/codex"))
    }

    @Test func aSessionsReportedRoomIsRecorded() async throws {
        let (core, log) = try await core()
        claude.script(
            .mantri,
            [fixture.mantriStarts, .roomObserved(AccountRoom(remaining: 0.25, resetsAt: nil, limitReached: false))]
                + Array(fixture.turn(saying: "My King.").dropFirst()))
        await core.send(.issueOrder(text: "Hello"))
        _ = try await log.order(.reported)
        try await TestSupport.eventually { try store.accountUsage()["claude:ordinary"]?.room == 0.25 }
        #expect(try store.accountUsage()["claude:ordinary"]?.lastUsedAt != nil)
    }

    // MARK: - Handoff briefs

    @Test func whenEveryAccountIsAtItsLimitMantriStaysInItsConversation() async throws {
        let (core, log) = try await core(switching: false)
        let accountA = try await addAccount(core, .claude, "A")
        claude.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0.2, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        claude.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "Asking."))
        claude.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        await core.send(.issueOrder(text: "First"))
        try await TestSupport.eventually { claude.sessions(of: .mantri).first?.hasEnded == true }
        #expect(claude.sessions(of: .mantri).last?.request.account.id == accountA)

        // While the task works, both accounts reach their limit; A frees up later than the ordinary one.
        let soon = Date().addingTimeInterval(600)
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: soon.addingTimeInterval(3000), limitReached: true), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: soon, limitReached: true), of: "claude:ordinary")
        await core.send(.checkBackends)
        try await TestSupport.eventually {
            try await log.snapshot(from: core).backends.first { $0.id == .claude }?.accounts.allSatisfy { $0.coolingUntil != nil } == true
        }
        // MANTRI hears the result in the same conversation, on the account it was on.
        claude.script(.mantri, fixture.turn(saying: "My King, the plan."))
        try await TestSupport.eventually { !claude.sessions(of: .acharya).isEmpty }
        try #require(claude.sessions(of: .acharya).first).push(fixture.reports("The plan."))
        _ = try await log.order(.reported)
        let session = try #require(claude.sessions(of: .mantri).last)
        #expect(session.request.account.id == accountA)
        #expect(session.request.resumeSessionID == "mantri-1")
        #expect(session.request.message.hasPrefix("[Court inbox]"))
        let order = try #require(try await log.snapshot(from: core).orders.last)
        #expect(try store.handoffBriefs(orderID: order.id).isEmpty)
    }

    @Test func aNewOrderIsRefusedWhileEveryAccountIsRestingAndSaysWhenOneFreesUp() async throws {
        let (core, log) = try await core(switching: false)
        let accountA = try await addAccount(core, .claude, "A")
        let soon = Date().addingTimeInterval(1800)
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: soon.addingTimeInterval(3600), limitReached: true), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: soon, limitReached: true), of: "claude:ordinary")
        await core.send(.checkBackends)
        try await TestSupport.eventually {
            try await log.snapshot(from: core).backends.first { $0.id == .claude }?.accounts.allSatisfy { $0.coolingUntil != nil } == true
        }
        await core.send(.issueOrder(text: "Plan the thing"))
        try await TestSupport.eventually { await notices(log).contains { $0.contains("usage limit") } }
        let refusal = try #require(await notices(log).first { $0.contains("usage limit") })
        let clock = DateFormatter()
        clock.timeStyle = .short
        clock.dateStyle = Calendar.current.isDate(soon, inSameDayAs: Date()) ? .none : .medium
        #expect(refusal.contains("Every Claude Code account is at its usage limit"))
        #expect(refusal.contains("frees up at \(clock.string(from: soon)) (in about 30 minutes)"))
        // Nothing was started or recorded.
        #expect(claude.sessions.isEmpty)
        #expect(try await log.snapshot(from: core).orders.isEmpty)

        // One account signed in with room is enough for an order to be taken.
        claude.setRoom(AccountRoom(remaining: 0.5, resetsAt: nil, limitReached: false), of: accountA)
        await core.send(.checkBackends)
        claude.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Plan the thing"))
        _ = try await log.order(.reported)
    }

    @Test func anOrderWhoseTurnsReachTheLastAccountsLimitFailsNamingWhenOneFreesUp() async throws {
        let (core, log) = try await core(switching: false)
        let resets = Date().addingTimeInterval(45 * 60)
        claude.script(
            .mantri,
            [
                fixture.mantriStarts, .roomObserved(AccountRoom(remaining: 0, resetsAt: resets, limitReached: true)),
                .turnResult(text: "Claude AI usage limit reached", isError: true), .ended(exitCode: 1, errorOutput: ""),
            ])
        await core.send(.issueOrder(text: "Think"))
        let failed = try await log.order(.failed)
        #expect(failed.failure?.hasPrefix("Claude AI usage limit reached. Every Claude Code account is at its usage limit") == true)
        #expect(failed.failure?.contains("(in about 45 minutes)") == true)
    }

    @Test func checkingAgainLetsAnOrderTryARestingAccountWhoseToolCannotMeasureIt() async throws {
        let (core, log) = try await core(switching: false)
        let refused: [SessionEvent] = [
            fixture.mantriStarts,
            .roomObserved(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3 * 86400), limitReached: true)),
            .turnResult(text: "Claude AI usage limit reached", isError: true), .ended(exitCode: 1, errorOutput: ""),
        ]
        claude.script(.mantri, refused)
        await core.send(.issueOrder(text: "First"))
        _ = try await log.order(.failed)

        // The check made at launch does not lift the rest.
        await core.send(.checkBackends)
        await core.send(.issueOrder(text: "Second"))
        #expect(claude.sessions.count == 1)
        #expect(try store.accountUsage()["claude:ordinary"]?.coolingUntil != nil)

        // Asked for by the King, it does; an account still at its limit rests again.
        await core.send(.checkBackendsAgain)
        claude.script(.mantri, refused)
        await core.send(.issueOrder(text: "Third"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.map(\.order.status) == [.failed, .failed] }
        await core.send(.issueOrder(text: "Fourth"))
        #expect(claude.sessions.count == 2)

        // Once the limit is really lifted, orders are taken as usual.
        await core.send(.checkBackendsAgain)
        claude.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Fifth"))
        _ = try await log.order(.reported)
        #expect(try store.accountUsage()["claude:ordinary"]?.coolingUntil == nil)
    }

    @Test func ordersKeepBeingTakenOnAnAccountServedOnExtraUsage() async throws {
        let (core, log) = try await core()
        let resets = Int(Date().addingTimeInterval(3 * 86400).timeIntervalSince1970)
        let line =
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","isUsingOverage":true,"resetsAt":\#(resets),"unifiedWindows":{"seven_day":{"utilization":1.0,"resetsAt":\#(resets)}}}}"#
        var parser = ClaudeStreamParser()
        let served = parser.parse(line: Data(line.utf8))
        for count in 1...2 {
            claude.script(.mantri, [fixture.mantriStarts] + served + Array(fixture.turn(saying: "My King, done.").dropFirst()))
            await core.send(.issueOrder(text: "Order \(count)"))
            try await TestSupport.eventually {
                try await log.snapshot(from: core).orders.map(\.order.status) == Array(repeating: .reported, count: count)
            }
        }
        #expect(claude.sessions.count == 2)
    }

    @Test func checkingAgainKeepsTheRestOfAnAccountWhileAnotherCanTakeWork() async throws {
        let (core, log) = try await core()
        let accountA = try await addAccount(core, .claude, "A")
        let resets = Date().addingTimeInterval(3 * 86400)
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: resets, limitReached: true), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0.3, resetsAt: resets, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        // From here on the tool cannot say how much room either has.
        claude.setRoom(nil, of: accountA)
        claude.setRoom(nil, of: "claude:ordinary")
        await core.send(.checkBackendsAgain)
        #expect(try store.accountUsage()[accountA]?.coolingUntil != nil)
        claude.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Plan the thing"))
        _ = try await log.order(.reported)
        #expect(claude.sessions.map(\.request.account.id) == ["claude:ordinary"])
    }

    @Test func checkingAgainKeepsTheRestOfAnAccountItsToolStillMeasuresAtItsLimit() async throws {
        let (core, _) = try await core(switching: false)
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3600), limitReached: true), of: "claude:ordinary")
        await core.send(.checkBackendsAgain)
        await core.send(.checkBackendsAgain)
        await core.send(.issueOrder(text: "Plan the thing"))
        #expect(claude.sessions.isEmpty)
        #expect(try store.accountUsage()["claude:ordinary"]?.coolingUntil != nil)
    }

    // MARK: - A task whose account reaches its limit

    /// A task's session that reaches its account's limit before handing back.
    private func limited(_ session: String, resets: Date) -> [SessionEvent] {
        [
            fixture.starts(.acharya, session: session), .toolUsed(.orchestrator, tool: "Read", detail: "notes.md"),
            .roomObserved(AccountRoom(remaining: 0, resetsAt: resets, limitReached: true)),
            .turnResult(text: "Claude AI usage limit reached", isError: true), .ended(exitCode: 1, errorOutput: ""),
        ]
    }

    @Test func aTaskWhoseAccountReachesItsLimitStartsAgainOnAnotherAccountWithABrief() async throws {
        let (core, log) = try await core()
        let accountA = try await addAccount(core, .claude, "A")
        claude.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0.4, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        claude.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the thing."), saying: "Asking."))
        claude.script(.acharya, limited("a-1", resets: Date().addingTimeInterval(3600)))
        claude.script(.acharya, fixture.work(.acharya, session: "a-2", reporting: "The plan."))
        claude.script(.mantri, fixture.turn(saying: "My King, the plan."))
        await core.send(.issueOrder(text: "Plan the thing"))
        _ = try await log.order(.reported)

        let sessions = claude.sessions(of: .acharya)
        #expect(sessions.count == 2)
        #expect(sessions[0].request.account.id == accountA)
        let moved = sessions[1]
        #expect(moved.request.account.id == "claude:ordinary")
        #expect(moved.request.resumeSessionID == nil)
        #expect(moved.request.message.hasPrefix(HandoffBrief.marker))
        #expect(moved.request.message.contains("A, has reached its limit, so it moved to"))
        #expect(moved.request.message.contains("Read: notes.md"))
        #expect(moved.request.message.hasSuffix("Plan the thing."))
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.result == "The plan.")
        let briefs = try store.handoffBriefs(orderID: record.id).filter { $0.delegationID != nil }
        #expect(briefs.map(\.fromAccount) == [accountA])
        #expect(briefs.map(\.toAccount) == ["claude:ordinary"])
        // MANTRI heard only the result, not a failure.
        #expect(claude.sessions(of: .mantri).last?.request.message.contains("has handed back") == true)
    }

    @Test func aTaskIsMovedForALimitOnlyOnceAndFailsAsBeforeWhenNoAccountIsLeft() async throws {
        let (core, log) = try await core(switching: false)
        let accountA = try await addAccount(core, .claude, "A")
        claude.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0.4, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        claude.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "Asking."))
        // The second account reaches its limit too.
        claude.script(.acharya, limited("a-1", resets: Date().addingTimeInterval(3600)))
        claude.script(.acharya, limited("a-2", resets: Date().addingTimeInterval(3600)))
        claude.script(.mantri, fixture.turn(saying: "My King, it could not be done."))
        await core.send(.issueOrder(text: "Plan the thing"))
        _ = try await log.order(.reported)
        #expect(claude.sessions(of: .acharya).count == 2)
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.delegations.map(\.status) == [.failed])
        #expect(record.delegations.first?.result == "Claude AI usage limit reached")
    }

    @Test func aTaskStaysFailedWhenItsAccountReachesItsLimitAndNoOtherCanTakeIt() async throws {
        let (core, log) = try await core(switching: false)
        claude.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "Asking."))
        claude.script(.acharya, limited("a-1", resets: Date().addingTimeInterval(3600)))
        claude.script(.mantri, fixture.turn(saying: "My King, it could not be done."))
        await core.send(.issueOrder(text: "Plan the thing"))
        _ = try await log.order(.reported)
        #expect(claude.sessions(of: .acharya).count == 1)
        #expect(try await log.snapshot(from: core).orders.last?.delegations.map(\.status) == [.failed])
    }

    @Test func whenOnlyMantrisAccountIsAtItsLimitMantriMovesToOneWithRoomLeft() async throws {
        let (core, log) = try await core()
        let accountA = try await addAccount(core, .claude, "A")
        claude.setRoom(AccountRoom(remaining: 0.9, resetsAt: nil, limitReached: false), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0.2, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        claude.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "First"))
        _ = try await log.order(.reported)
        try await fixture.delivered(log)
        #expect(claude.sessions(of: .mantri).last?.request.account.id == accountA)

        // A reaches its limit; the ordinary account is nearly used up but can still take a session.
        claude.setRoom(AccountRoom(remaining: 0, resetsAt: Date().addingTimeInterval(3600), limitReached: true), of: accountA)
        claude.setRoom(AccountRoom(remaining: 0.03, resetsAt: nil, limitReached: false), of: "claude:ordinary")
        await core.send(.checkBackends)
        try await TestSupport.eventually {
            try await log.snapshot(from: core).backends.first { $0.id == .claude }?.accounts.first { $0.id == accountA }?.coolingUntil != nil
        }
        claude.script(.mantri, fixture.turn(saying: "My King, again."))
        await core.send(.issueOrder(text: "Second"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report?.text == "My King, again." }
        let session = try #require(claude.sessions(of: .mantri).last)
        #expect(session.request.account.id == "claude:ordinary")
        #expect(session.request.resumeSessionID == nil)
        #expect(session.request.message.hasPrefix(HandoffBrief.marker))
        #expect(session.request.message.hasSuffix("Second"))
    }

    @Test func movingMantriToAnotherToolHandsTheWorkOverInABrief() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Survey the code", brief: "Look."), saying: "Asking."))
        claude.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "The code is small."))
        claude.script(.mantri, fixture.turn(saying: "My King, it is small."))
        await core.send(.issueOrder(text: "How big is the code?"))
        _ = try await log.order(.reported)
        try await fixture.delivered(log)
        #expect(try store.conversation(forWorkspace: workspace.path)?.backend == .claude)

        await core.send(.chooseBackend(persona: .mantri, backend: .codex))
        codex.script(.mantri, [.started(sessionID: "thr-9", tools: CourtFixture.mantriTools, sandboxed: true)] + Array(fixture.turn(saying: "My King, onwards.").dropFirst()))
        await core.send(.issueOrder(text: "Now make it bigger"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report != nil }

        let session = try #require(codex.sessions.first)
        #expect(session.request.resumeSessionID == nil)
        let message = session.request.message
        #expect(message.hasPrefix(HandoffBrief.marker))
        #expect(message.contains("MANTRI now runs on Codex instead of Claude Code"))
        #expect(message.contains("How big is the code?"))
        #expect(message.contains("My King, it is small."))
        #expect(message.hasSuffix("Now make it bigger"))

        // Stored, and marked used once the new conversation began.
        let order = try #require(try await log.snapshot(from: core).orders.last)
        let brief = try #require(try store.handoffBriefs(orderID: order.id).first)
        #expect(brief.fromBackend == .claude)
        #expect(brief.toBackend == .codex)
        #expect(brief.consumedAt != nil)
        #expect(message.hasPrefix(brief.text))
        // The folder's conversation is now Codex's, and the next order continues it.
        let conversation = try store.conversation(forWorkspace: workspace.path)
        #expect(conversation?.backend == .codex)
        #expect(conversation?.sessionID == "thr-9")
        codex.script(.mantri, fixture.turn(saying: "My King, again."))
        await core.send(.issueOrder(text: "Once more"))
        try await TestSupport.eventually { try await log.snapshot(from: core).orders.last?.report?.text == "My King, again." }
        #expect(codex.sessions.last?.request.resumeSessionID == "thr-9")
        #expect(codex.sessions.last?.request.message == "Once more")
    }
}

/// How an account is picked.
@Suite(.removesItsFolders) struct AccountPickerTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    private func candidate(
        _ id: String, ready: Bool = true, room: Double? = nil, measured: Bool = true, resetsAt: Date? = nil, cooling: Date? = nil,
        used: Date? = nil
    ) -> AccountPicker.Candidate {
        AccountPicker.Candidate(
            account: BackendAccount(id: id, backend: .claude, label: id, configDirectory: nil),
            readiness: ready ? .ready(version: "1", path: "/c") : .notSignedIn(version: "1", path: "/c"),
            usage: CourtStore.AccountUsage(
                room: room, resetsAt: resetsAt, measuredAt: measured && room != nil ? now : nil, coolingUntil: cooling, lastUsedAt: used))
    }

    @Test func theAccountWithTheMostRoomIsPicked() {
        let picked = AccountPicker.pick([candidate("a", room: 0.3), candidate("b", room: 0.8), candidate("c", room: 0.5)], now: now)
        #expect(picked?.id == "b")
    }

    @Test func accountsThatAreSignedOutNearlyUsedUpOrCoolingAreSkipped() {
        let picked = AccountPicker.pick(
            [
                candidate("signed-out", ready: false, room: 1),
                candidate("low", room: 0.01),
                candidate("cooling", room: 0.9, cooling: now.addingTimeInterval(60)),
                candidate("fine", room: 0.2),
            ], now: now)
        #expect(picked?.id == "fine")
    }

    @Test func withNoMeasureTheLeastRecentlyUsedIsPicked() {
        let picked = AccountPicker.pick(
            [
                candidate("recent", used: now.addingTimeInterval(-10)),
                candidate("never"),
                candidate("older", used: now.addingTimeInterval(-1000)),
            ], now: now)
        #expect(picked?.id == "never")
        let next = AccountPicker.pick(
            [candidate("recent", used: now.addingTimeInterval(-10)), candidate("older", used: now.addingTimeInterval(-1000))], now: now)
        #expect(next?.id == "older")
    }

    @Test func aMeasureFromBeforeItsWindowResetCountsForNothing() {
        let stale = candidate("stale", room: 0.01, resetsAt: now.addingTimeInterval(-5))
        #expect(AccountPicker.knownRoom(stale.usage, now: now) == nil)
        #expect(AccountPicker.isHealthy(stale, now: now))
    }

    @Test func whenEveryAccountIsCoolingTheOneFreeSoonestIsPickedAndNoneWhenNoneIsSignedIn() {
        let picked = AccountPicker.pick(
            [
                candidate("late", room: 0, cooling: now.addingTimeInterval(600)),
                candidate("soon", room: 0, cooling: now.addingTimeInterval(60)),
            ], now: now)
        #expect(picked?.id == "soon")
        #expect(AccountPicker.pick([candidate("out", ready: false)], now: now) == nil)
    }

    @Test func aReachedLimitCoolsTheAccountUntilItsWindowResets() {
        let resets = now.addingTimeInterval(3600)
        let usage = AccountPicker.usage(after: AccountRoom(remaining: 0, resetsAt: resets, limitReached: true), was: nil, at: now)
        #expect(usage.coolingUntil == resets)
        #expect(usage.room == 0)
        let unknownReset = AccountPicker.usage(after: AccountRoom(remaining: 0, resetsAt: nil, limitReached: true), was: nil, at: now)
        #expect(unknownReset.coolingUntil == now.addingTimeInterval(AccountPicker.defaultCooling))
        let recovered = AccountPicker.usage(after: AccountRoom(remaining: 0.6, resetsAt: nil, limitReached: false), was: usage, at: now)
        #expect(recovered.coolingUntil == nil)
    }
}

/// Claude Code's own report of the account's allowance.
@Suite(.removesItsFolders) struct ClaudeRoomTests {
    @Test func aRateLimitEventBecomesTheAccountsRoom() throws {
        var parser = ClaudeStreamParser()
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1800000000,"unifiedWindows":{"five_hour":{"utilization":0.42,"resetsAt":1800000000},"seven_day":{"utilization":0.09}}}}"#
        let events = parser.parse(line: Data(line.utf8))
        guard case .roomObserved(let room)? = events.first else {
            Issue.record("no room in \(events)")
            return
        }
        #expect(abs(room.remaining - 0.58) < 0.0001)
        #expect(!room.limitReached)
        let rejected = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","unifiedWindows":{"five_hour":{"utilization":1.0}}}}"#
        guard case .roomObserved(let full)? = parser.parse(line: Data(rejected.utf8)).first else {
            Issue.record("no room")
            return
        }
        #expect(full.limitReached)
        #expect(full.remaining == 0)
    }

    @Test(arguments: [
        #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","isUsingOverage":true,"unifiedWindows":{"five_hour":{"utilization":1.0}}}}"#,
        #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","isUsingOverage":true}}"#,
    ])
    func anAccountServedOnExtraUsageIsNotAtItsLimit(line: String) throws {
        var parser = ClaudeStreamParser()
        guard case .roomObserved(let room)? = parser.parse(line: Data(line.utf8)).first else {
            Issue.record("no room")
            return
        }
        #expect(!room.limitReached)
        #expect(room.remaining > 0)
        let refusal = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","isUsingOverage":false}}"#
        guard case .roomObserved(let refused)? = parser.parse(line: Data(refusal.utf8)).first else {
            Issue.record("no room")
            return
        }
        #expect(refused.limitReached)
    }
}

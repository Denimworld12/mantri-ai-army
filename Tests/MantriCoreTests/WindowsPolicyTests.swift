import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The court on native Windows, where neither Claude Code nor GitHub Copilot
/// can be relied on to confine commands: MANTRI and ACHARYA may use them,
/// SENAPATI works on Codex, and with Codex unable to take the work SENAPATI
/// is refused with the plain reason. Played on any computer, with Windows'
/// rules (`HostRules.nativeWindows`) given to the court and scripted tools;
/// the stand-in Copilot says, as Copilot's own adapter does, that its
/// sandbox is confirmed at start.
@Suite(.removesItsFolders) struct WindowsPolicyTests {
    let records: URL
    let workspace: URL
    let claude = FakeBackend()
    let codex = FakeBackend(
        id: .codex, displayName: "Codex",
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false))
    let copilot = FakeBackend(
        id: .copilot, displayName: "GitHub Copilot",
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .declared, canRemoveBuiltInTools: true,
            resumes: true, listsModels: true))
    let fixture: CourtFixture

    init() throws {
        records = try TestSupport.temporaryFolder()
        workspace = try TestSupport.temporaryFolder()
        fixture = try CourtFixture()
    }

    private func core(
        rules: HostRules = .nativeWindows, override: BackendID? = nil, withCopilot: Bool = false
    ) async throws -> (CourtCore, EventLog) {
        let tools: [any SessionBackend] = withCopilot ? [claude, codex, copilot] : [claude, codex]
        let core = try TestSupport.core(
            in: records, registry: BackendRegistry(tools), backendOverride: override, hostRules: rules)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: workspace.path))
        return (core, log)
    }

    /// The session as Claude Code on Windows starts it: with no sandbox MANTRI relies on.
    private func unconfined(_ events: [SessionEvent]) -> [SessionEvent] {
        events.map { event in
            if case .started(let id, let tools, true) = event { return .started(sessionID: id, tools: tools, sandboxed: false) }
            return event
        }
    }

    private func mantriGivesOut(to member: String = "senapati") -> [SessionEvent] {
        unconfined(fixture.turn(fixture.delegates("c1", to: member, "Build it", brief: "Build the thing."), saying: "At work."))
    }

    @Test func senapatiWorksOnCodexWhileMantriStaysOnClaudeCode() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        claude.script(.mantri, unconfined(fixture.turn(saying: "My King, it is built.")))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)

        #expect(claude.sessions(of: .senapati).isEmpty)
        #expect(claude.sessions(of: .mantri).count == 2)
        let task = try #require(codex.sessions(of: .senapati).first)
        // Not a move from a session that was under way: SENAPATI starts on Codex.
        #expect(!task.request.message.hasPrefix(HandoffBrief.marker))
        let said = await log.activity.map(\.text)
        #expect(said.contains { $0.hasPrefix("Claude Code cannot be relied on to confine commands on this PC; SENAPATI works on Codex.") })
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.delegations.map(\.status) == [.completed], "\(record.delegations.map { "result=\($0.result ?? "nil") outcome=\($0.outcome ?? "nil")" })")
        #expect(record.report?.text.hasSuffix("Court note: Claude Code cannot be relied on to confine commands on this PC, so SENAPATI worked on Codex.") == true)
        // The order's record keeps why SENAPATI moved, in the same words.
        let moved = try #require(record.toolUses.first { $0.persona == .senapati })
        #expect(moved.switchedFrom == .claude)
        #expect(moved.switchReason == .notOnThisComputer)
        let lines = ToolsUsed.lines(record.toolUses) { $0 == .codex ? "Codex" : "Claude Code" }
        #expect(lines.first { $0.persona == .senapati }?.switches
            == ["Claude Code cannot be relied on to confine commands on this PC, so it went on on Codex."])
    }

    @Test func acharyaMayRunOnClaudeCodeWithNoSandboxSinceItRunsNoCommands() async throws {
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut(to: "acharya"))
        claude.script(.acharya, unconfined(fixture.work(.acharya, session: "a-1", reporting: "Found it.")))
        claude.script(.mantri, unconfined(fixture.turn(saying: "My King, here it is.")))
        await core.send(.issueOrder(text: "Look it up"))
        _ = try await log.order(.reported)

        #expect(codex.sessions.isEmpty)
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.delegations.first?.result == "Found it.")
    }

    @Test func withCodexUnableToTakeTheWorkSenapatiIsRefusedWithThePlainReason() async throws {
        codex.readiness = .unusable(reason: CodexWindowsSandbox.notReady(status: "notConfigured"))
        let (core, log) = try await core()
        claude.script(.mantri, mantriGivesOut())
        claude.script(.mantri, unconfined(fixture.turn(saying: "My King, it could not be built here.")))
        await core.send(.issueOrder(text: "Build the thing"))

        let failed = try await log.delegation(.failed, persona: .senapati)
        let senapati = try #require(TestSupport.court().persona(.senapati))
        let refusal = try #require(HostRules.nativeWindows.refusal(for: senapati, on: .claude, named: "Claude Code"))
        #expect(failed.result == "Stopped for safety: " + refusal)
        #expect(refusal.contains("Linux route (WSL2)"))
        #expect(refusal.contains("`mantri-court codex-sandbox setup`"))
        #expect(claude.sessions(of: .senapati).isEmpty)
        #expect(codex.sessions.isEmpty)
        await core.shutdown()
    }

    @Test func onlyAPersonaThatRunsNoCommandsMayGoWithoutASandbox() async throws {
        let (core, _) = try await core()
        let court = try TestSupport.court()
        let senapati = try #require(court.persona(.senapati))
        let acharya = try #require(court.persona(.acharya))
        func failure(_ persona: CourtDefinition.Persona, on backend: BackendID) async -> String? {
            await core.confinementFailure(
                of: persona, on: backend, tools: Array(claude.offeredToolNames(for: persona)), sandboxed: false)
        }
        #expect(await failure(court.orchestrator, on: .claude) == nil)
        #expect(await failure(acharya, on: .claude) == nil)
        // Even had it been placed there, an unconfined SENAPATI is stopped at once.
        #expect(await failure(senapati, on: .claude) == SandboxHelp.notConfined)
        // Codex confines commands on Windows itself: no sandbox there is never allowed.
        #expect(await failure(acharya, on: .codex) == SandboxHelp.notConfined)

        #expect(HostRules.nativeWindows.refusal(for: senapati, on: .claude, named: "Claude Code") != nil)
        #expect(HostRules.nativeWindows.refusal(for: senapati, on: .codex, named: "Codex") == nil)
        #expect(HostRules.nativeWindows.refusal(for: acharya, on: .claude, named: "Claude Code") == nil)
        #expect(HostRules.nativeWindows.refusal(for: court.orchestrator, on: .claude, named: "Claude Code") == nil)
        #expect(HostRules.unrestricted.refusal(for: senapati, on: .claude, named: "Claude Code") == nil)
        await core.shutdown()
    }

    @Test func theCourtDefaultMayBeClaudeCodeButSenapatiAloneMayNot() async throws {
        let (core, log) = try await core()
        await core.send(.chooseBackend(persona: nil, backend: .codex))
        await core.send(.chooseBackend(persona: nil, backend: .claude))
        await core.send(.chooseBackend(persona: .senapati, backend: .claude))
        await core.send(.refresh)
        let choice = try await log.snapshot(from: core).backendChoice
        #expect(choice.courtDefault == .claude)
        #expect(choice.overrides[.senapati] == nil)
        #expect(await log.notices.contains { $0.hasPrefix("MANTRI will not let Claude Code do SENAPATI's building work on this PC") })
        await core.shutdown()
    }

    @Test func senapatiMayGoBackToFollowingAClaudeCodeDefault() async throws {
        let (core, log) = try await core()
        await core.send(.chooseBackend(persona: nil, backend: .claude))
        await core.send(.chooseBackend(persona: .senapati, backend: .codex))
        #expect(try await log.snapshot(from: core).backendChoice.overrides[.senapati] == .codex)
        // Following the default puts SENAPATI on Codex all the same, so it is no refusal.
        await core.send(.chooseBackend(persona: .senapati, backend: nil))
        await core.send(.refresh)
        let choice = try await log.snapshot(from: core).backendChoice
        #expect(choice.courtDefault == .claude)
        #expect(choice.overrides[.senapati] == nil)
        #expect(await !log.notices.contains { $0.hasPrefix("MANTRI will not let") })

        claude.script(.mantri, mantriGivesOut())
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        claude.script(.mantri, unconfined(fixture.turn(saying: "My King, it is built.")))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)
        #expect(claude.sessions(of: .senapati).isEmpty)
        #expect(codex.sessions(of: .senapati).count == 1)
        await core.shutdown()
    }

    @Test func withOneToolForEveryPersonaSenapatiIsRefusedRatherThanMoved() async throws {
        let (core, log) = try await core(override: .claude)
        claude.script(.mantri, mantriGivesOut())
        claude.script(.mantri, unconfined(fixture.turn(saying: "My King, it could not be built here.")))
        await core.send(.issueOrder(text: "Build the thing"))

        let failed = try await log.delegation(.failed, persona: .senapati)
        #expect(failed.result?.hasPrefix("Stopped for safety: MANTRI will not let Claude Code") == true)
        #expect(codex.sessions.isEmpty)
        await core.shutdown()
    }

    // MARK: - GitHub Copilot

    @Test func copilotMayPlanAndResearchButNeverBuildOnWindows() async throws {
        let court = try TestSupport.court()
        let senapati = try #require(court.persona(.senapati))
        let acharya = try #require(court.persona(.acharya))
        let refusal = try #require(HostRules.nativeWindows.refusal(for: senapati, on: .copilot, named: "GitHub Copilot"))
        #expect(refusal.hasPrefix("MANTRI will not let GitHub Copilot do SENAPATI's building work on this PC, because "
            + "GitHub Copilot is not proven to keep its commands inside your folder on Windows"))
        #expect(refusal.contains("Linux route (WSL2)"))
        #expect(HostRules.nativeWindows.refusal(for: acharya, on: .copilot, named: "GitHub Copilot") == nil)
        #expect(HostRules.nativeWindows.refusal(for: court.orchestrator, on: .copilot, named: "GitHub Copilot") == nil)
        // Copilot's own sandbox is what it relies on on macOS and Linux.
        #expect(HostRules.unrestricted.refusal(for: senapati, on: .copilot, named: "GitHub Copilot") == nil)
    }

    @Test func senapatiNeverMovesToCopilotEvenWhenCodexCannotTakeTheWork() async throws {
        codex.readiness = .unusable(reason: CodexWindowsSandbox.notReady(status: "notConfigured"))
        let (core, log) = try await core(withCopilot: true)
        claude.script(.mantri, mantriGivesOut())
        claude.script(.mantri, unconfined(fixture.turn(saying: "My King, it could not be built here.")))
        await core.send(.issueOrder(text: "Build the thing"))

        let failed = try await log.delegation(.failed, persona: .senapati)
        #expect(failed.result?.hasPrefix("Stopped for safety: MANTRI will not let Claude Code") == true)
        #expect(copilot.sessions.isEmpty)
        #expect(codex.sessions.isEmpty)
        #expect(claude.sessions(of: .senapati).isEmpty)
        await core.shutdown()
    }

    @Test func senapatiChosenForCopilotWorksOnCodex() async throws {
        let (core, log) = try await core(withCopilot: true)
        await core.send(.chooseBackend(persona: .senapati, backend: .copilot))
        await core.send(.refresh)
        _ = try await log.snapshot(from: core)
        #expect(await log.notices.contains {
            $0.hasPrefix("MANTRI will not let GitHub Copilot do SENAPATI's building work on this PC")
        })
        // The court default may be Copilot: SENAPATI alone moves.
        await core.send(.chooseBackend(persona: nil, backend: .copilot))
        copilot.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it", brief: "Build."), saying: "At work."))
        codex.script(.senapati, fixture.work(.senapati, session: "thr-s", reporting: "Built."))
        copilot.script(.mantri, fixture.turn(saying: "My King, it is built."))
        await core.send(.issueOrder(text: "Build the thing"))
        _ = try await log.order(.reported)
        #expect(copilot.sessions(of: .senapati).isEmpty)
        #expect(codex.sessions(of: .senapati).count == 1)
        #expect(await log.activity.map(\.text).contains {
            $0.hasPrefix("GitHub Copilot cannot be relied on to confine commands on this PC; SENAPATI works on Codex.")
        })
        await core.shutdown()
    }

    @Test func theSwitchingOrderStaysClaudeCodeThenCodexThenCopilot() async throws {
        claude.readiness = .notSignedIn(version: "test", path: "/fake/claude")
        do {
            let (core, log) = try await core(withCopilot: true)
            try await TestSupport.eventually { try await log.snapshot(from: core).readiness.isReady }
            codex.script(.mantri, fixture.turn(saying: "My King, done."))
            await core.send(.issueOrder(text: "Hello"))
            _ = try await log.order(.reported)
            #expect(codex.sessions(of: .mantri).count == 1)
            #expect(copilot.sessions.isEmpty)
            await core.shutdown()
        }
        codex.readiness = .notSignedIn(version: "test", path: "/fake/codex")
        let (core, log) = try await core(withCopilot: true)
        try await TestSupport.eventually { try await log.snapshot(from: core).readiness.isReady }
        copilot.script(.mantri, fixture.turn(saying: "My King, done."))
        await core.send(.issueOrder(text: "Hello"))
        _ = try await log.order(.reported)
        #expect(copilot.sessions(of: .mantri).count == 1)
        await core.shutdown()
    }

    @Test func toolsAndAccountsTellsHowEachToolIsProtectedOnThisComputer() async throws {
        do {
            let (core, log) = try await core(withCopilot: true)
            let backends = try await log.snapshot(from: core).backends
            func status(_ id: BackendID) throws -> BackendStatus { try #require(backends.first { $0.id == id }) }
            #expect(backends.map(\.id) == [.claude, .codex, .copilot])
            let claudeNote = try #require(try status(.claude).protection)
            #expect(claudeNote.hasPrefix("Claude Code has a Windows sandbox, but it is new and not proven on this PC, so "
                + "MANTRI does not rely on it. On this PC it only plans"))
            #expect(claudeNote.contains("SENAPATI's building work never runs on it."))
            let copilotNote = try #require(try status(.copilot).protection)
            #expect(copilotNote.hasPrefix("GitHub Copilot is not proven to keep its commands inside your folder on Windows"))
            #expect(copilotNote.contains("only plans and researches"))
            let codexNote = try #require(try status(.codex).protection)
            #expect(codexNote.contains("a sandbox the system enforces"))
            #expect(codexNote.contains("`mantri-court codex-sandbox setup`"))
            #expect(codexNote.hasSuffix("Every member may use it."))
            // No sandbox is shown that the court does not count on.
            #expect(try status(.claude).abilities.commandConfinement == .none)
            #expect(try status(.copilot).abilities.commandConfinement == .none)
            #expect(try status(.codex).abilities.commandConfinement == .proven)
            await core.shutdown()
        }
        let (core, log) = try await core(rules: .unrestricted, withCopilot: true)
        let backends = try await log.snapshot(from: core).backends
        let copilotNote = try #require(backends.first { $0.id == .copilot }?.protection)
        #expect(copilotNote == "GitHub Copilot runs commands in a sandbox the system enforces, and MANTRI checks it is on "
            + "when each session starts. Its file edits are held to your folder only by GitHub Copilot's own check, "
            + "not by the system. Every member may use it.")
        #expect(backends.first { $0.id == .copilot }?.abilities.commandConfinement == .proven)
        #expect(backends.first { $0.id == .codex }?.protection?.contains("codex-sandbox") == false)
        await core.shutdown()
    }

    @Test func onMacAndLinuxNothingChanges() async throws {
        #if !os(Windows)
        #expect(HostRules.current == .unrestricted)
        #endif
        let (core, log) = try await core(rules: .unrestricted)
        // A session that reports no sandbox is stopped, as it always was.
        claude.script(.mantri, unconfined([fixture.mantriStarts]))
        await core.send(.issueOrder(text: "Anything"))
        let order = try await log.order(.failed)
        #expect(order.failure == SandboxHelp.notConfined)
    }
}

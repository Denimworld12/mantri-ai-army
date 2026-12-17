import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The court on native Windows, where Claude Code cannot confine commands:
/// MANTRI and ACHARYA may use it, SENAPATI works on Codex, and with Codex
/// unable to take the work SENAPATI is refused with the plain reason.
/// Played on any computer, with Windows' rules (`HostRules.nativeWindows`)
/// given to the court and two scripted tools.
@Suite(.removesItsFolders) struct WindowsPolicyTests {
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

    private func core(rules: HostRules = .nativeWindows, override: BackendID? = nil) async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(
            in: records, registry: BackendRegistry([claude, codex]), backendOverride: override, hostRules: rules)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: workspace.path))
        return (core, log)
    }

    /// The session as Claude Code on Windows starts it: with no sandbox.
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
        #expect(said.contains { $0.hasPrefix("Claude Code cannot confine commands on this PC; SENAPATI works on Codex.") })
        let record = try #require(try await log.snapshot(from: core).orders.last)
        #expect(record.delegations.map(\.status) == [.completed])
        #expect(record.report?.text.hasSuffix("Court note: Claude Code cannot confine commands on this PC, so SENAPATI worked on Codex.") == true)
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

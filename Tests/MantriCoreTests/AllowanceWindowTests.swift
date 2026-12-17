import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Each account's allowance in its two windows, the session and the week:
/// read from what each tool reports, kept in the records, and shown to the
/// King with the accounts.
@Suite(.removesItsFolders) struct AllowanceWindowTests {
    let records: URL
    let workspace: URL
    let claude = FakeBackend()
    let codex = FakeBackend(
        id: .codex, displayName: "Codex",
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false))
    let fixture: CourtFixture
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        records = try TestSupport.temporaryFolder()
        workspace = try TestSupport.temporaryFolder()
        fixture = try CourtFixture()
    }

    private func room(of line: String) throws -> AccountRoom {
        var parser = ClaudeStreamParser()
        let events = parser.parse(line: Data(line.utf8))
        guard case .roomObserved(let room)? = events.first else { throw Missing(what: "a room in \(events)") }
        return room
    }

    private struct Missing: Error { var what: String }

    // MARK: - What the tools report

    @Test func claudeCodesWindowsAreTheSessionAndTheWeek() throws {
        let room = try room(
            of: #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1800000000,"unifiedWindows":{"five_hour":{"utilization":0.42,"resetsAt":1800003600},"seven_day":{"utilization":0.09,"resetsAt":1800400000},"seven_day_opus":{"utilization":0.3}}}}"#
        )
        #expect(room.session == AllowanceWindow(used: 0.42, resetsAt: Date(timeIntervalSince1970: 1_800_003_600), length: 5 * 3600))
        // The fuller of the week-long windows is the week.
        #expect(room.week == AllowanceWindow(used: 0.3, resetsAt: nil, length: 7 * 24 * 3600))
        #expect(abs(room.remaining - 0.58) < 0.0001)
        #expect(!room.onExtraUsage)
    }

    @Test func claudeCodeCanReportOneWindowToALine() throws {
        let session = try room(
            of: #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","utilization":0.7,"resetsAt":1800003600}}"#)
        #expect(session.session?.used == 0.7)
        #expect(session.session?.resetsAt == Date(timeIntervalSince1970: 1_800_003_600))
        #expect(session.week == nil)
        #expect(abs(session.remaining - 0.3) < 0.0001)

        let week = try room(
            of: #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"seven_day","utilization":0.91,"resetsAt":1800400000}}"#)
        #expect(week.week?.used == 0.91)
        #expect(week.session == nil)

        // Paid extra use is no window of the allowance.
        let extra = try room(
            of: #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","isUsingOverage":true,"rateLimitType":"overage","utilization":0.5}}"#)
        #expect(extra.session == nil && extra.week == nil)
        #expect(extra.onExtraUsage)
        #expect(!extra.limitReached)
    }

    @Test func aOneWindowReportLeavesTheRoomOfTheTighterWindow() throws {
        let week = try room(
            of: #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"seven_day","utilization":0.95,"resetsAt":1800400000}}"#)
        let first = AccountPicker.usage(after: week, was: nil, at: now)
        let session = try room(
            of: #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","utilization":0.1,"resetsAt":1800003600}}"#)
        let second = AccountPicker.usage(after: session, was: first, at: now)
        #expect(second.week?.used == 0.95)
        #expect(abs((second.room ?? 1) - 0.05) < 0.0001)
        // The week still holds once the session starts over.
        #expect(abs((AccountPicker.knownRoom(second, now: now.addingTimeInterval(3700)) ?? 1) - 0.05) < 0.0001)
    }

    @Test func codexsWindowsAreTheSessionAndTheWeek() {
        let room = CodexEventParser.room(from: [
            "primary": ["usedPercent": 42, "resetsAt": 1_800_003_600, "windowDurationMins": 300],
            "secondary": ["usedPercent": 9, "resetsAt": 1_800_400_000, "windowDurationMins": 10080],
        ])
        #expect(room?.session == AllowanceWindow(used: 0.42, resetsAt: Date(timeIntervalSince1970: 1_800_003_600), length: 300 * 60))
        #expect(room?.week == AllowanceWindow(used: 0.09, resetsAt: Date(timeIntervalSince1970: 1_800_400_000), length: 10080 * 60))

        // Without lengths, the primary is the session and the secondary the week.
        let plain = CodexEventParser.room(from: ["primary": ["usedPercent": 30], "secondary": ["usedPercent": 70]])
        #expect(plain?.session == AllowanceWindow(used: 0.3, length: AllowanceWindow.sessionLength))
        #expect(plain?.week == AllowanceWindow(used: 0.7, length: AllowanceWindow.weekLength))

        // A length decides, whichever key it comes under.
        let swapped = CodexEventParser.room(from: ["primary": ["usedPercent": 5, "windowDurationMins": 10080]])
        #expect(swapped?.week?.used == 0.05)
        #expect(swapped?.session == nil)
    }

    // MARK: - What is kept between reports

    @Test func aWindowNotInAReportIsKeptUntilItStartsOver() {
        let week = AllowanceWindow(used: 0.6, resetsAt: now.addingTimeInterval(86400), length: AllowanceWindow.weekLength)
        let first = AccountPicker.usage(
            after: AccountRoom(remaining: 0.4, resetsAt: nil, limitReached: false, week: week), was: nil, at: now)
        let session = AllowanceWindow(used: 0.2, resetsAt: now.addingTimeInterval(3600), length: AllowanceWindow.sessionLength)
        let second = AccountPicker.usage(
            after: AccountRoom(remaining: 0.8, resetsAt: nil, limitReached: false, session: session), was: first, at: now)
        #expect(second.session == session)
        #expect(second.week == week)

        // Once the week has started over, what was said of it no longer holds.
        let later = now.addingTimeInterval(2 * 86400)
        let third = AccountPicker.usage(
            after: AccountRoom(remaining: 0.8, resetsAt: nil, limitReached: false, session: session), was: second, at: later)
        #expect(third.week == nil)
    }

    @Test func theWindowsSurviveReopeningAndGoWithTheirAccount() throws {
        let url = records.appendingPathComponent("court.sqlite")
        var usage = CourtStore.AccountUsage(room: 0.4, measuredAt: now)
        usage.session = AllowanceWindow(used: 0.25, resetsAt: now.addingTimeInterval(3600), length: AllowanceWindow.sessionLength)
        usage.week = AllowanceWindow(used: 0.6, resetsAt: nil, length: nil)
        usage.onExtraUsage = true
        do {
            let store = try CourtStore(url: url)
            try store.save(usage, forAccount: "codex:ordinary")
            try store.save(CourtStore.AccountUsage(room: 0.9), forAccount: "claude:ordinary")
        }
        let store = try CourtStore(url: url)
        #expect(try store.accountUsage()["codex:ordinary"] == usage)
        #expect(try store.accountUsage()["claude:ordinary"]?.session == nil)

        // Saving again without the windows forgets them.
        try store.save(CourtStore.AccountUsage(room: 0.4), forAccount: "codex:ordinary")
        #expect(try store.accountUsage()["codex:ordinary"]?.week == nil)
        try store.save(usage, forAccount: "codex:ordinary")
        try store.removeAccount(id: "codex:ordinary")
        try store.save(CourtStore.AccountUsage(room: 0.1), forAccount: "codex:ordinary")
        #expect(try store.accountUsage()["codex:ordinary"]?.session == nil)
    }

    @Test func recordsFromABuildWithoutWindowsOpenAndKeepWhatTheyHave() throws {
        let url = records.appendingPathComponent("court.sqlite")
        do {
            let store = try CourtStore(url: url)
            try store.save(CourtStore.AccountUsage(room: 0.5), forAccount: "claude:ordinary")
        }
        do {
            let old = try SQLiteDatabase(url: url)
            try old.execute("DROP TABLE account_windows")
        }
        let store = try CourtStore(url: url)
        #expect(try store.accountUsage()["claude:ordinary"]?.room == 0.5)
        #expect(try store.accountUsage()["claude:ordinary"]?.session == nil)
    }

    // MARK: - What the King is shown

    private func core() async throws -> (CourtCore, EventLog) {
        let core = try TestSupport.core(in: records, registry: BackendRegistry([claude, codex]))
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: workspace.path))
        _ = try await log.first { event -> Bool? in
            if case .readinessChanged(let readiness) = event, readiness.isReady { return true }
            return nil
        }
        return (core, log)
    }

    @Test func theAccountsShowBothWindowsAsMeasured() async throws {
        let session = AllowanceWindow(used: 0.42, resetsAt: Date().addingTimeInterval(3600), length: AllowanceWindow.sessionLength)
        let week = AllowanceWindow(used: 0.09, resetsAt: Date().addingTimeInterval(86400), length: AllowanceWindow.weekLength)
        codex.setRoom(AccountRoom(remaining: 0.58, resetsAt: session.resetsAt, limitReached: false, session: session, week: week), of: "codex:ordinary")
        let (core, log) = try await core()
        let account = try await log.snapshot(from: core).backends.first { $0.id == .codex }?.accounts.first
        #expect(account?.session == session)
        #expect(account?.week == week)
        #expect(account?.onExtraUsage == nil)
    }

    @Test func aSessionsReportOfOneWindowKeepsTheOtherAndIsShown() async throws {
        let week = AllowanceWindow(used: 0.5, resetsAt: Date().addingTimeInterval(86400), length: AllowanceWindow.weekLength)
        claude.setRoom(AccountRoom(remaining: 0.5, resetsAt: nil, limitReached: false, week: week), of: "claude:ordinary")
        let (core, log) = try await core()
        let session = AllowanceWindow(used: 0.25, resetsAt: Date().addingTimeInterval(3600), length: AllowanceWindow.sessionLength)
        claude.script(
            .mantri,
            [fixture.mantriStarts, .roomObserved(AccountRoom(remaining: 0.75, resetsAt: nil, limitReached: false, session: session))]
                + Array(fixture.turn(saying: "My King.").dropFirst()))
        let seen = await log.events.count
        await core.send(.issueOrder(text: "Hello"))
        // The change reaches the window without waiting for another check.
        let shown = try await log.first(after: seen) { event -> AccountStatus? in
            guard case .backendsChanged(let statuses, _) = event,
                let account = statuses.first(where: { $0.id == .claude })?.accounts.first, account.session != nil
            else { return nil }
            return account
        }
        #expect(shown.session == session)
        #expect(shown.week == week)
    }
}

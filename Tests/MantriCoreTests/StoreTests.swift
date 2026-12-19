import CourtContract
import Foundation
import Testing

@testable import MantriCore

@Suite(.removesItsFolders) struct CourtStoreTests {
    private let folder: URL
    private var databaseURL: URL { folder.appendingPathComponent("court.sqlite") }

    init() throws {
        folder = try TestSupport.temporaryFolder()
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func everythingUnderAnOrderSurvivesReopening() throws {
        let order = Order(
            id: "o1", text: "Build \"it\" — सब कुछ", workspacePath: "/work", status: .reported,
            createdAt: date(100), endedAt: date(200))
        let delegation = Delegation(
            id: "d1", orderID: "o1", persona: .acharya, summary: "Plan", brief: "Plan it",
            status: .completed, result: "The plan", startedAt: date(110), endedAt: date(120))
        let activity = Activity(id: "a1", orderID: "o1", persona: .senapati, kind: .tool, text: "Write: a.txt", at: date(130))
        // A line that starts a stretch of the task's timeline keeps its lane.
        let paused = Activity(
            id: "a2", orderID: "o1", persona: .acharya, delegationID: "d1", kind: .note, text: "Trying again in 1 seconds.", at: date(131),
            lane: .queued)
        let report = Report(id: "r1", orderID: "o1", text: "My King, it is done.", createdAt: date(200))

        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(order)
            try store.save(delegation)
            try store.save(activity)
            try store.save(paused)
            try store.save(report)
        }

        let records = try CourtStore(url: databaseURL).loadRecords()
        #expect(records == [OrderRecord(order: order, delegations: [delegation], activity: [activity, paused], report: report)])
    }

    @Test func aTimeReadBackEqualsTheTimeWritten() throws {
        // A real clock reading, with all its fractional bits.
        let now = Date()
        let store = try CourtStore(url: databaseURL)
        try store.save(Order(id: "o1", text: "Go", workspacePath: "/work", status: .reported, createdAt: now, endedAt: now))
        try store.save(Activity(id: "a1", orderID: "o1", persona: .mantri, kind: .said, text: "x", at: now))
        let record = try #require(try store.loadRecords().first)
        #expect(record.order.createdAt == now)
        #expect(record.order.endedAt == now)
        #expect(record.activity.first?.at == now)
    }

    @Test func savingAgainUpdatesStatusInPlace() throws {
        let store = try CourtStore(url: databaseURL)
        var order = Order(id: "o1", text: "Go", workspacePath: "/work", status: .running, createdAt: date(1))
        try store.save(order)
        order.status = .failed
        order.failure = "It broke"
        order.endedAt = date(5)
        try store.save(order)

        let records = try store.loadRecords()
        #expect(records.map(\.order) == [order])
    }

    @Test func ordersComeBackOldestFirst() throws {
        let store = try CourtStore(url: databaseURL)
        for (id, at) in [("late", 30.0), ("early", 10.0), ("middle", 20.0)] {
            try store.save(Order(id: id, text: id, workspacePath: "/work", status: .reported, createdAt: date(at)))
        }
        #expect(try store.loadRecords().map(\.id) == ["early", "middle", "late"])
    }

    @Test func aTaskKeepsWhereItWorksAndTheConversationItCanBeTakenUpIn() throws {
        let store = try CourtStore(url: databaseURL)
        try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
        let task = Delegation(
            id: "t1", orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .running,
            folder: "/trees/t1/app", branch: "mantri/task-t1", startedAt: date(2))
        try store.save(task, worktreeRoot: "/trees/t1", startedFrom: "1234abc refs/heads/main")
        #expect(
            try store.tasksOfRunningOrders() == [
                .init(delegation: task, sessionID: nil, worktreeRoot: "/trees/t1", startedFrom: "1234abc refs/heads/main")
            ])

        try store.saveSessionID("session-9", forDelegation: "t1")
        var finished = task
        finished.status = .completed
        finished.result = "Built"
        finished.outcome = "Brought in."
        finished.endedAt = date(5)
        // Saving the end of a task does not lose where it worked.
        try store.save(finished)

        let reopened = try CourtStore(url: databaseURL)
        #expect(try reopened.tasksOfRunningOrders() == [
            .init(delegation: finished, sessionID: "session-9", worktreeRoot: "/trees/t1", startedFrom: "1234abc refs/heads/main")
        ])
        #expect(try reopened.loadRecords().first?.delegations == [finished])
        #expect(try reopened.delegationExists("t1"))
        #expect(try !reopened.delegationExists("t2"))
    }

    @Test func recordsFromBeforeTimelineLanesOpenWithNoLanesAndKeepTheLanesSavedAfter() throws {
        let order = Order(id: "o1", text: "Build it", workspacePath: "/work/almanac", status: .running, createdAt: date(100))
        let before = Activity(id: "a1", orderID: "o1", persona: .senapati, delegationID: "d1", kind: .tool, text: "Bash: ls", at: date(110))
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(order)
            try store.save(before)
        }
        // As a build from before timeline lanes left them: no lane column.
        try SQLiteDatabase(url: databaseURL).execute("ALTER TABLE activity DROP COLUMN lane")

        let opened = try #require(try CourtStore(url: databaseURL).loadRecords().first)
        #expect(opened.activity == [before])

        let paused = Activity(
            id: "a2", orderID: "o1", persona: .senapati, delegationID: "d1", kind: .note, text: "Trying again in 5 seconds.",
            at: date(120), lane: .queued)
        let unknown = Activity(id: "a3", orderID: "o1", persona: .senapati, delegationID: "d1", kind: .note, text: "Resting.", at: date(130))
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(paused)
            try store.save(unknown)
        }
        // A lane a newer build wrote, which this one does not know, reads as none.
        try SQLiteDatabase(url: databaseURL).execute("UPDATE activity SET lane = 'resting' WHERE id = 'a3'")

        let reopened = try #require(try CourtStore(url: databaseURL).loadRecords().first)
        #expect(reopened.activity == [before, paused, unknown])
        #expect(reopened.activity.map(\.lane) == [nil, .queued, nil])
    }

    @Test func recordsWithTaskKeysButNoInterruptionsKeepBothOnceOpenedAndAnInterruptionIsSaved() throws {
        let order = Order(id: "o1", text: "Build it", workspacePath: "/work/almanac", status: .running, createdAt: date(100))
        var task = Delegation(
            id: "d1", orderID: "o1", persona: .senapati, summary: "Build", brief: "Build it", status: .running,
            folder: "/work/almanac-copy", branch: "mantri/d1", startedAt: date(110), key: "ALM-1")
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(order)
            try store.save(task, worktreeRoot: "/copies/d1", startedFrom: "abc123", builtOn: "held:d0")
            try store.saveSessionID("s-1", forDelegation: "d1")
        }
        // As a build from before interruptions left them: task keys, and no interrupted_at.
        try SQLiteDatabase(url: databaseURL).execute("ALTER TABLE delegations DROP COLUMN interrupted_at")

        func record() throws -> CourtStore.TaskRecord { try #require(try CourtStore(url: databaseURL).tasks(ofOrder: "o1").first) }
        let opened = try record()
        #expect(opened.delegation == task)
        #expect(opened.delegation.key == "ALM-1")
        #expect(opened.delegation.interruptedAt == nil)
        #expect(opened.sessionID == "s-1")
        #expect(opened.worktreeRoot == "/copies/d1")

        task.interruptedAt = date(150)
        try CourtStore(url: databaseURL).save(task)
        let interrupted = try record()
        #expect(interrupted.delegation.key == "ALM-1")
        #expect(interrupted.delegation.interruptedAt == date(150))
        #expect(interrupted.delegation == task)
        #expect(interrupted.sessionID == "s-1")
        #expect(interrupted.worktreeRoot == "/copies/d1")
        #expect(interrupted.startedFrom == "abc123")
        #expect(interrupted.builtOn == "held:d0")
        #expect(try CourtStore(url: databaseURL).loadRecords().first?.delegations == [task])

        // Clearing it is saved too.
        task.interruptedAt = nil
        try CourtStore(url: databaseURL).save(task)
        #expect(try record().delegation == task)
    }

    @Test func onlyRunningOrdersAndTheirTasksCountAsWorkInProgress() throws {
        let store = try CourtStore(url: databaseURL)
        try store.save(Order(id: "done", text: "a", workspacePath: "/work", status: .reported, createdAt: date(1)))
        try store.save(Order(id: "open", text: "b", workspacePath: "/work", status: .running, createdAt: date(2)))
        for (id, order) in [("t-done", "done"), ("t-open", "open")] {
            try store.save(
                Delegation(id: id, orderID: order, persona: .acharya, summary: "s", brief: "b", status: .completed, startedAt: date(3)))
        }
        #expect(try store.runningOrders().map(\.id) == ["open"])
        #expect(try store.tasksOfRunningOrders().map(\.delegation.id) == ["t-open"])
    }

    @Test func whatATaskHandedBackAndWhatBecameOfItsFilesAreKeptAcrossReopening() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
            for id in ["t1", "t2", "t3"] {
                try store.save(
                    Delegation(id: id, orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .running, startedAt: date(2)))
            }
            try store.saveHandedBack("Wrote x.", forDelegation: "t2")
            try store.saveHandedBack("Wrote y.", forDelegation: "t3")
            try store.saveBroughtIn("The work is recorded as commit abc.", forDelegation: "t3")
        }
        let tasks = try CourtStore(url: databaseURL).tasksOfRunningOrders()
        #expect(tasks.map(\.handedBack) == [nil, "Wrote x.", "Wrote y."])
        #expect(tasks.map(\.broughtIn) == [nil, nil, "The work is recorded as commit abc."])
    }

    @Test func eachStepsToolIsKeptOnceUntilItChangesAndSurvivesReopening() throws {
        let order = Order(id: "o", text: "a", workspacePath: "/work", status: .reported, createdAt: date(1))
        let mantri = ToolUse(orderID: "o", persona: .mantri, backend: .claude, model: "claude-opus-5-5", at: date(2))
        let onClaude = ToolUse(
            orderID: "o", persona: .senapati, delegationID: "t", backend: .claude, model: "claude-opus-5-5", at: date(3))
        let onCodex = ToolUse(
            orderID: "o", persona: .senapati, delegationID: "t", backend: .codex, model: "gpt-5.5", switchedFrom: .claude,
            switchReason: .limit, at: date(5))
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(order)
            #expect(try store.save(mantri))
            #expect(try store.save(onClaude))
            // MANTRI's next turn on the same tool and model is not news.
            #expect(try !store.save(ToolUse(orderID: "o", persona: .mantri, backend: .claude, model: "claude-opus-5-5", at: date(4))))
            #expect(try store.save(onCodex))
            #expect(try !store.save(onCodex))
        }
        let record = try #require(try CourtStore(url: databaseURL).loadRecord(orderID: "o"))
        #expect(record.toolUses == [mantri, onClaude, onCodex])
        // A snapshot without activity still carries them.
        #expect(try CourtStore(url: databaseURL).loadRecords(activity: false).first?.toolUses == [mantri, onClaude, onCodex])
    }

    @Test func ordersFromVersionSixHaveNoToolsRecorded() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .reported, createdAt: date(1)))
        }
        do {
            // As version 6 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in ["DROP TABLE tool_uses", "PRAGMA user_version = 6"] { try old.execute(sql) }
        }
        let store = try CourtStore(url: databaseURL)
        #expect(try store.loadRecord(orderID: "o")?.toolUses == [])
        #expect(try store.save(ToolUse(orderID: "o", persona: .mantri, backend: .codex, at: date(2))))
        #expect(try store.loadRecord(orderID: "o")?.toolUses.map(\.backend) == [.codex])
    }

    @Test func anOrderKeepsTheOrderItFollowsUpAndOrdersFromVersionSevenFollowUpNone() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .reported, createdAt: date(1)))
        }
        do {
            // As version 7 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in ["ALTER TABLE orders DROP COLUMN follow_up_of", "PRAGMA user_version = 7"] { try old.execute(sql) }
        }
        do {
            let store = try CourtStore(url: databaseURL)
            #expect(try store.order(id: "o")?.followUpOf == nil)
            let next = Order(id: "p", text: "b", workspacePath: "/work", status: .running, createdAt: date(2), followUpOf: "o")
            try store.save(next)
            // Saving it again as it ends keeps the link.
            var ended = next
            ended.status = .reported
            try store.save(ended)
        }
        let store = try CourtStore(url: databaseURL)
        #expect(try store.loadRecords(activity: false).map(\.order.followUpOf) == [nil, "o"])
    }

    @Test func questionsAreKeptWithTheirOrderAndRecordsFromVersionEightHaveNone() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
        }
        do {
            // As version 8 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in ["DROP TABLE questions", "PRAGMA user_version = 8"] { try old.execute(sql) }
        }
        let item = QuestionItem(
            prompt: "Which?", options: [QuestionOption(label: "A", isDefault: true), QuestionOption(label: "B", detail: "b", isRecommended: true)],
            tradeoff: Tradeoff(columns: ["Option", "Cost"], rows: [["A", "1"], ["B", "2"]]))
        var asked = CourtQuestion(
            id: "q1", orderID: "o", delegationID: "t1", persona: .senapati, kind: .choice, title: "Pick", context: "Why", items: [item],
            askedAt: date(2))
        let plan = CourtQuestion(
            id: "q2", orderID: "o", delegationID: "t2", persona: .acharya, kind: .plan, title: "Plan", steps: [PlanStep(title: "One")],
            askedAt: date(3))
        do {
            let store = try CourtStore(url: databaseURL)
            #expect(try store.loadRecord(orderID: "o")?.questions == [])
            try store.save(asked)
            try store.save(plan)
            #expect(try store.openQuestions().map(\.id) == ["q1", "q2"])
            // Saved again as it is answered, in place.
            asked.status = .answered
            asked.answer = QuestionAnswer(choices: [QuestionChoice(option: 1)], note: "n", answeredAt: date(4))
            asked.endedAt = date(4)
            try store.save(asked)
        }
        let store = try CourtStore(url: databaseURL)
        #expect(try store.openQuestions() == [plan])
        #expect(try store.loadRecord(orderID: "o")?.questions == [asked, plan])
        #expect(try store.loadRecords(activity: false).first?.questions == [asked, plan])
        #expect(try store.questions(delegationID: "t1") == [asked])
        try store.deleteOrder(id: "o")
        #expect(try store.openQuestions().isEmpty)
        #expect(try store.questions(delegationID: "t1").isEmpty)
    }

    @Test func whatTheKingToldATaskIsReadBackForThatTaskAlone() throws {
        let store = try CourtStore(url: databaseURL)
        try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
        for (id, task, kind, text) in [("1", "t1", ActivityKind.told, "First"), ("2", "t2", .told, "Other"), ("3", "t1", .steered, "MANTRI's"), ("4", "t1", .told, "Second")] {
            try store.save(Activity(id: id, orderID: "o", persona: .senapati, delegationID: task, kind: kind, text: text, at: date(Double(id)!)))
        }
        #expect(try store.toldLines(delegationID: "t1") == ["First", "Second"])
        #expect(try store.toldLines(delegationID: "t3") == [])
    }

    @Test func recordsFromVersionSevenHaveNoWorkWaitingAndCanHoldSome() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .reported, createdAt: date(1)))
            try store.save(
                Delegation(
                    id: "t", orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .completed, result: "Done.",
                    folder: "/trees/t", branch: "mantri/task-t", startedAt: date(2)),
                worktreeRoot: "/trees/t", startedFrom: "abc refs/heads/main")
        }
        do {
            // As version 7 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in ["DROP TABLE waiting_merges", "PRAGMA user_version = 7"] { try old.execute(sql) }
        }
        let store = try CourtStore(url: databaseURL)
        #expect(try store.waitingMerges().isEmpty)
        #expect(try store.asksBeforeMerging(in: "/work") == nil)
        let files = [ChangedFile(path: "a.txt", added: 2, removed: 1)]
        try store.saveWaitingMerge(
            delegationID: "t", orderID: "o", commit: "abc1234", files: files, checked: ["tests"], notChecked: [], at: date(3))
        try store.setMergeProblem("CONFLICT", forDelegation: "t")
        let held = try #require(try store.waitingMerges().first)
        #expect(held.merge.files == files)
        #expect(held.merge.why == "Done.")
        #expect(held.merge.orderText == "a")
        #expect(held.merge.problem == "CONFLICT")
        #expect(held.worktreeRoot == "/trees/t")
        #expect(held.startedFrom == "abc refs/heads/main")
        // Held again, it is the same work, with no problem yet.
        try store.saveWaitingMerge(
            delegationID: "t", orderID: "o", commit: "abc1234", files: files, checked: ["tests"], notChecked: [], at: date(4))
        #expect(try store.waitingMerges().map(\.merge.problem) == [nil])
        #expect(try store.waitingMerges().map(\.merge.createdAt) == [date(3)])
        try store.deleteOrder(id: "o")
        #expect(try store.waitingMerges().isEmpty)
    }

    @Test func recordsFromVersionTenHaveNothingBuiltOnHeldWorkAndCanRecordIt() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
            try store.save(
                Delegation(
                    id: "t1", orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .completed, result: "Done.",
                    folder: "/trees/t1", branch: "mantri/task-t1", startedAt: date(2)),
                worktreeRoot: "/trees/t1", startedFrom: "abc refs/heads/main")
        }
        do {
            // As version 10 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in ["ALTER TABLE delegations DROP COLUMN built_on", "PRAGMA user_version = 10"] { try old.execute(sql) }
        }
        let store = try CourtStore(url: databaseURL)
        #expect(try store.tasksOfRunningOrders().map(\.builtOn) == [nil])
        try store.save(
            Delegation(
                id: "t2", orderID: "o", persona: .senapati, summary: "s2", brief: "b", status: .completed, result: "Done.",
                folder: "/trees/t2", branch: "mantri/task-t2", startedAt: date(3)),
            worktreeRoot: "/trees/t2", startedFrom: "abc refs/heads/main", builtOn: "def t1")
        #expect(try store.tasksOfRunningOrders().map(\.builtOn) == [nil, "def t1"])
        for id in ["t1", "t2"] {
            try store.saveWaitingMerge(delegationID: id, orderID: "o", commit: "c", files: [], checked: [], notChecked: [], at: date(4))
        }
        #expect(try store.waitingMerges().map(\.builtOn) == [nil, "def t1"])
        try store.setWaitingMergeFiles([ChangedFile(path: "two.txt", added: 1, removed: 0)], forDelegation: "t2")
        #expect(try store.waitingMerges().last?.merge.files.map(\.path) == ["two.txt"])
    }

    @Test func recordsFromVersionElevenHaveNoDeliveryAndOneOnceRecordedStaysAcrossReopening() throws {
        let delegation = Delegation(
            id: "t1", orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .completed, result: "Done.",
            folder: "/trees/t1", branch: "mantri/task-t1", startedAt: date(2))
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
            try store.save(delegation, worktreeRoot: "/trees/t1")
        }
        do {
            // As version 11 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in ["ALTER TABLE delegations DROP COLUMN delivery", "PRAGMA user_version = 11"] { try old.execute(sql) }
        }
        let delivery = Delivery(
            way: .merged, byKing: false, workspacePath: "/work", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "a.txt", added: 2, removed: 1)], checked: ["ran the tests"], notChecked: ["the phone"],
            at: date(5))
        do {
            let store = try CourtStore(url: databaseURL)
            #expect(try store.delegation(id: "t1")?.delivery == nil)
            var delivered = delegation
            delivered.delivery = delivery
            try store.save(delivered)
            // A later save that does not know of it does not forget it.
            try store.save(delegation)
        }
        let reopened = try CourtStore(url: databaseURL)
        #expect(try reopened.delegation(id: "t1")?.delivery == delivery)
        #expect(try reopened.loadRecords(activity: false).first?.delegations.first?.delivery == delivery)
        #expect(try reopened.tasksOfRunningOrders().map(\.worktreeRoot) == ["/trees/t1"])
    }

    @Test func tasksFromVersionFiveAreBroughtForwardAsNotHandedBack() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
            try store.save(
                Delegation(id: "t", orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .running, startedAt: date(2)),
                worktreeRoot: "/trees/t", startedFrom: "abc refs/heads/main")
        }
        do {
            // As version 5 left them.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in [
                "ALTER TABLE delegations DROP COLUMN handed_back", "ALTER TABLE delegations DROP COLUMN brought_in",
                "PRAGMA user_version = 5",
            ] { try old.execute(sql) }
        }
        let store = try CourtStore(url: databaseURL)
        let task = try #require(try store.tasksOfRunningOrders().first)
        #expect(task.delegation.id == "t")
        #expect(task.worktreeRoot == "/trees/t")
        #expect(task.startedFrom == "abc refs/heads/main")
        #expect(task.handedBack == nil)
        #expect(task.broughtIn == nil)
        try store.saveHandedBack("Wrote x.", forDelegation: "t")
        #expect(try store.tasksOfRunningOrders().first?.handedBack == "Wrote x.")
    }

    @Test func theInboxHoldsWhatMantriHasNotHeardOldestFirstAcrossReopening() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            try store.save(Order(id: "o1", text: "a", workspacePath: "/work", status: .running, createdAt: date(1)))
            try store.save(Order(id: "o2", text: "b", workspacePath: "/work", status: .running, createdAt: date(2)))
            try store.enqueue(.init(id: "late", orderID: "o1", delegationID: "t1", text: "result", createdAt: date(30)))
            try store.enqueue(.init(id: "early", orderID: "o1", delegationID: nil, text: "order a", createdAt: date(10)))
            try store.enqueue(.init(id: "other", orderID: "o2", delegationID: nil, text: "order b", createdAt: date(20)))
        }
        let store = try CourtStore(url: databaseURL)
        var waiting = try store.waitingInbox()
        #expect(waiting.map(\.id) == ["early", "other", "late"])
        #expect(waiting[2] == .init(id: "late", orderID: "o1", delegationID: "t1", text: "result", createdAt: date(30)))

        try store.markDelivered([waiting[0]], at: date(40))
        waiting = try store.waitingInbox()
        #expect(waiting.map(\.id) == ["other", "late"])

        // What was waiting for an order that has ended is no longer owed to anyone.
        try store.save(Order(id: "o1", text: "a", workspacePath: "/work", status: .stopped, createdAt: date(1), endedAt: date(50)))
        #expect(try store.waitingInbox().map(\.id) == ["other"])
    }

    @Test func anOrderIsSavedWithMantrisNoticeOfItOrNotAtAll() throws {
        let store = try CourtStore(url: databaseURL)
        let first = Order(id: "o1", text: "a", workspacePath: "/work", status: .running, createdAt: date(1))
        try store.save(first, heardAs: .init(id: "i1", orderID: "o1", delegationID: nil, text: "a", createdAt: date(1)))
        #expect(try store.waitingInbox().map(\.id) == ["i1"])

        // The notice cannot be written (its id is taken), so the order is not kept either.
        let second = Order(id: "o2", text: "b", workspacePath: "/work", status: .running, createdAt: date(2))
        #expect(throws: (any Error).self) {
            try store.save(second, heardAs: .init(id: "i1", orderID: "o2", delegationID: nil, text: "b", createdAt: date(2)))
        }
        #expect(try store.runningOrders().map(\.id) == ["o1"])
    }

    @Test func recordsFromTheFirstVersionAreBroughtForwardAndItsUnfinishedOrdersClosed() throws {
        do {
            // The schema version 1 of the app wrote, with an order it left running.
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in [
                "CREATE TABLE orders (id TEXT PRIMARY KEY, text TEXT NOT NULL, workspace_path TEXT NOT NULL, status TEXT NOT NULL, created_at REAL NOT NULL, ended_at REAL, failure TEXT)",
                "CREATE TABLE delegations (id TEXT PRIMARY KEY, order_id TEXT NOT NULL REFERENCES orders(id), persona TEXT NOT NULL, summary TEXT NOT NULL, brief TEXT NOT NULL, status TEXT NOT NULL, result TEXT, started_at REAL NOT NULL, ended_at REAL)",
                "CREATE TABLE reports (id TEXT PRIMARY KEY, order_id TEXT NOT NULL UNIQUE REFERENCES orders(id), text TEXT NOT NULL, created_at REAL NOT NULL)",
                "CREATE TABLE activity (id TEXT PRIMARY KEY, order_id TEXT NOT NULL REFERENCES orders(id), persona TEXT NOT NULL, kind TEXT NOT NULL, text TEXT NOT NULL, at REAL NOT NULL)",
                "CREATE TABLE conversations (workspace_path TEXT PRIMARY KEY, session_id TEXT NOT NULL, updated_at REAL NOT NULL)",
                "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
                "INSERT INTO orders VALUES ('done', 'a', '/work', 'reported', 1, 2, NULL)",
                "INSERT INTO orders VALUES ('cut', 'b', '/work', 'running', 3, NULL, NULL)",
                "INSERT INTO delegations VALUES ('d', 'cut', 'senapati', 's', 'b', 'running', NULL, 4, NULL)",
                "INSERT INTO activity VALUES ('x', 'cut', 'senapati', 'tool', 'Write: a', 5)",
                "INSERT INTO settings VALUES ('workspace_path', '/work')",
                "PRAGMA user_version = 1",
            ] { try old.execute(sql) }
        }
        let store = try CourtStore(url: databaseURL)
        let records = try store.loadRecords()
        #expect(records.map(\.order.status) == [.reported, .stopped])
        #expect(records[1].order.failure == "The app closed while this order was running.")
        #expect(records[1].delegations.first?.status == .stopped)
        #expect(records[1].activity.map(\.text) == ["Write: a"])
        #expect(records[1].activity.first?.delegationID == nil)
        #expect(try store.runningOrders().isEmpty)
        #expect(try store.workspacePath == "/work")
        // The new shapes work on the old records.
        try store.enqueue(.init(id: "i", orderID: "done", delegationID: nil, text: "t", createdAt: date(9)))
    }

    @Test func conversationsFromBeforeSeveralToolsAreClaudesOnTheOrdinaryAccount() throws {
        do {
            let old = try SQLiteDatabase(url: databaseURL)
            for sql in [
                "CREATE TABLE orders (id TEXT PRIMARY KEY, text TEXT NOT NULL, workspace_path TEXT NOT NULL, status TEXT NOT NULL, created_at REAL NOT NULL, ended_at REAL, failure TEXT)",
                "CREATE TABLE delegations (id TEXT PRIMARY KEY, order_id TEXT NOT NULL REFERENCES orders(id), persona TEXT NOT NULL, summary TEXT NOT NULL, brief TEXT NOT NULL, status TEXT NOT NULL, result TEXT, started_at REAL NOT NULL, ended_at REAL)",
                "CREATE TABLE reports (id TEXT PRIMARY KEY, order_id TEXT NOT NULL UNIQUE REFERENCES orders(id), text TEXT NOT NULL, created_at REAL NOT NULL)",
                "CREATE TABLE activity (id TEXT PRIMARY KEY, order_id TEXT NOT NULL REFERENCES orders(id), persona TEXT NOT NULL, kind TEXT NOT NULL, text TEXT NOT NULL, at REAL NOT NULL)",
                "CREATE TABLE conversations (workspace_path TEXT PRIMARY KEY, session_id TEXT NOT NULL, updated_at REAL NOT NULL)",
                "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
                "INSERT INTO conversations VALUES ('/work', 'sess-1', 1)",
                "PRAGMA user_version = 1",
            ] { try old.execute(sql) }
        }
        let store = try CourtStore(url: databaseURL)
        #expect(try store.conversation(forWorkspace: "/work") == .init(sessionID: "sess-1", backend: .claude, accountID: "claude:ordinary"))
        try store.saveSessionID("thr-1", forWorkspace: "/work", at: date(2), backend: .codex, accountID: "codex:abc")
        #expect(try store.conversation(forWorkspace: "/work") == .init(sessionID: "thr-1", backend: .codex, accountID: "codex:abc"))

        // The King's choice of tools.
        #expect(try store.backendChoice(fallback: .claude) == BackendChoice())
        try store.setCourtBackend(.codex)
        try store.setBackend(.claude, for: .senapati)
        #expect(try store.backendChoice(fallback: .claude) == BackendChoice(courtDefault: .codex, overrides: [.senapati: .claude]))
        try store.setBackend(nil, for: .senapati)
        #expect(try store.backendChoice(fallback: .claude).overrides.isEmpty)

        // Switching tools is on unless it was turned off.
        #expect(try store.backendChoice(fallback: .claude).switchesTools)
        try store.setToolSwitching(false)
        #expect(try store.backendChoice(fallback: .claude).switchesTools == false)
        try store.setToolSwitching(true)
        #expect(try store.backendChoice(fallback: .claude).switchesTools)
        #expect(try store.setting("backend.switching") == nil)
    }

    @Test func aChoiceSavedBeforeToolsCouldBeSwitchedReadsWithSwitchingOn() throws {
        let old = Data(#"{"courtDefault":"codex","overrides":["senapati","claude"]}"#.utf8)
        let choice = try JSONDecoder().decode(BackendChoice.self, from: old)
        #expect(choice == BackendChoice(courtDefault: .codex, overrides: [.senapati: .claude], switchesTools: true))
        let off = BackendChoice(switchesTools: false)
        #expect(try JSONDecoder().decode(BackendChoice.self, from: JSONEncoder().encode(off)) == off)
    }

    /// Two orders, each with a task, a line of activity, a report and an inbox item.
    private func twoOrders(in store: CourtStore) throws -> [OrderRecord] {
        var records: [OrderRecord] = []
        for (index, id) in ["o1", "o2"].enumerated() {
            let start = Double(index * 100)
            let order = Order(
                id: id, text: "Order \(id)", workspacePath: "/work", status: .reported, createdAt: date(start + 1),
                endedAt: date(start + 9))
            let delegation = Delegation(
                id: "d-\(id)", orderID: id, persona: .senapati, summary: "Build", brief: "Build it", status: .failed,
                result: "boom", folder: "/trees/d-\(id)", branch: "mantri/task-d-\(id)", startedAt: date(start + 2),
                endedAt: date(start + 3))
            let activity = Activity(id: "a-\(id)", orderID: id, persona: .senapati, kind: .tool, text: "Write", at: date(start + 2))
            let report = Report(id: "r-\(id)", orderID: id, text: "Done \(id)", createdAt: date(start + 9))
            try store.save(order)
            try store.save(delegation, worktreeRoot: "/trees/d-\(id)")
            try store.save(activity)
            try store.save(report)
            try store.enqueue(.init(id: "i-\(id)", orderID: id, delegationID: nil, text: "t", createdAt: date(start + 1)))
            let use = ToolUse(
                orderID: id, persona: .senapati, delegationID: "d-\(id)", backend: .claude, model: "claude-opus-5-5",
                at: date(start + 2))
            _ = try store.save(use)
            records.append(
                OrderRecord(order: order, delegations: [delegation], activity: [activity], report: report, toolUses: [use]))
        }
        return records
    }

    @Test func recordsCanBeReadWithoutActivityAndOneOrderInFull() throws {
        let store = try CourtStore(url: databaseURL)
        let full = try twoOrders(in: store)

        let headers = try store.loadRecords(activity: false)
        #expect(headers.map(\.id) == ["o1", "o2"])
        #expect(headers.allSatisfy { $0.activity.isEmpty })
        #expect(headers.map(\.delegations) == full.map(\.delegations))
        #expect(headers.map(\.report) == full.map(\.report))

        #expect(try store.loadRecord(orderID: "o2") == full[1])
        #expect(try store.loadRecord(orderID: "nothing") == nil)
        #expect(try store.loadRecords() == full)
    }

    @Test func deletingAnOrderRemovesEverythingUnderItAndNothingElse() throws {
        let store = try CourtStore(url: databaseURL)
        let full = try twoOrders(in: store)
        #expect(try store.endedTasksWithOwnFolder().map(\.delegation.id) == ["d-o1", "d-o2"])

        try store.deleteOrder(id: "o1")
        #expect(try store.loadRecords() == [full[1]])
        #expect(try store.order(id: "o1") == nil)
        #expect(try !store.delegationExists("d-o1"))
        let kept = try store.endedTasksWithOwnFolder()
        #expect(kept.map(\.delegation.id) == ["d-o2"])
        #expect(kept.first?.worktreeRoot == "/trees/d-o2")
        #expect(kept.first?.workspacePath == "/work")
        // The records reopen as they were left.
        #expect(try CourtStore(url: databaseURL).loadRecords() == [full[1]])
    }

    @Test func eachWorkingFolderKeepsItsOwnConversation() throws {
        let store = try CourtStore(url: databaseURL)
        #expect(try store.sessionID(forWorkspace: "/a") == nil)
        try store.saveSessionID("one", forWorkspace: "/a", at: date(1))
        try store.saveSessionID("two", forWorkspace: "/b", at: date(1))
        try store.saveSessionID("three", forWorkspace: "/a", at: date(2))
        #expect(try store.sessionID(forWorkspace: "/a") == "three")
        #expect(try store.sessionID(forWorkspace: "/b") == "two")
        try store.forgetSession(forWorkspace: "/a")
        #expect(try store.sessionID(forWorkspace: "/a") == nil)
    }

    @Test func theWorkingFolderIsRemembered() throws {
        do {
            let store = try CourtStore(url: databaseURL)
            #expect(try store.workspacePath == nil)
            try store.setWorkspacePath("/first")
            try store.setWorkspacePath("/second")
        }
        #expect(try CourtStore(url: databaseURL).workspacePath == "/second")
    }

    @Test func recordsFromANewerAppAreNotOpened() throws {
        do {
            let database = try SQLiteDatabase(url: databaseURL)
            try database.execute("PRAGMA user_version = 99")
        }
        #expect(throws: SQLiteError.self) { try CourtStore(url: databaseURL) }
    }
}

@Suite(.removesItsFolders) struct SupervisorTests {
    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
    /// A moment `seconds` in, on a Mac that has not slept: both clocks agree.
    private func at(_ seconds: TimeInterval) -> Supervisor.Moment { Supervisor.Moment(date: date(seconds), awake: seconds) }

    /// `#expect` cannot call a mutating method, so each step is taken first and checked after.
    private func check(_ supervisor: inout Supervisor, at seconds: TimeInterval) -> [StallFlag] {
        supervisor.check(at: at(seconds))
    }

    private func noteEvent(_ supervisor: inout Supervisor, _ key: String, at seconds: TimeInterval) -> Bool {
        supervisor.noteEvent(key: key, at: at(seconds))
    }

    private func watch(_ supervisor: inout Supervisor, task: String, at seconds: TimeInterval) {
        supervisor.begin(key: task, orderID: "o1", delegationID: task, persona: .senapati, at: at(seconds))
    }

    @Test func aQuietSessionIsFlaggedOnceAfterTheLimit() {
        var supervisor = Supervisor(stallAfter: 60)
        watch(&supervisor, task: "t1", at: 0)
        let early = check(&supervisor, at: 59)
        #expect(early.isEmpty)

        let flags = check(&supervisor, at: 61)
        #expect(flags == [StallFlag(orderID: "o1", delegationID: "t1", persona: .senapati, quietSeconds: 61, flaggedAt: date(61))])
        #expect(supervisor.flags == flags)
        let again = check(&supervisor, at: 120)
        #expect(again.isEmpty)
    }

    @Test func aSignOfLifeResetsTheClockAndClearsTheFlag() {
        var supervisor = Supervisor(stallAfter: 60)
        watch(&supervisor, task: "t1", at: 0)
        let clearedNothing = noteEvent(&supervisor, "t1", at: 50)
        #expect(!clearedNothing)
        let notYet = check(&supervisor, at: 100)
        #expect(notYet.isEmpty)

        let flagged = check(&supervisor, at: 111)
        #expect(flagged.count == 1)
        let cleared = noteEvent(&supervisor, "t1", at: 112)
        #expect(cleared)
        #expect(supervisor.flags.isEmpty)
        let quietAgainTooSoon = check(&supervisor, at: 113)
        #expect(quietAgainTooSoon.isEmpty)
        let flaggedAgain = check(&supervisor, at: 172)
        #expect(flaggedAgain.count == 1)
    }

    @Test func everySessionIsWatchedOnItsOwnClock() {
        var supervisor = Supervisor(stallAfter: 60)
        supervisor.begin(key: Supervisor.orchestratorKey, orderID: "o1", delegationID: nil, persona: .mantri, at: at(0))
        watch(&supervisor, task: "t1", at: 10)
        watch(&supervisor, task: "t2", at: 20)
        #expect(supervisor.sessions.map(\.delegationID) == [nil, "t1", "t2"])

        // Only t2 keeps moving. The other two go quiet, each when its own time is up.
        _ = noteEvent(&supervisor, "t2", at: 55)
        let first = check(&supervisor, at: 61)
        #expect(first.map(\.persona) == [.mantri])
        _ = noteEvent(&supervisor, "t2", at: 70)
        let second = check(&supervisor, at: 71)
        #expect(second.map(\.delegationID) == ["t1"])
        #expect(supervisor.flags.map(\.delegationID) == [nil, "t1"])

        // A sign of life from one clears only its own flag.
        let cleared = noteEvent(&supervisor, "t1", at: 72)
        #expect(cleared)
        #expect(supervisor.flags.map(\.persona) == [.mantri])
        // Ending a flagged session says it was flagged; ending a healthy one does not.
        let wasFlagged = supervisor.end(key: Supervisor.orchestratorKey)
        #expect(wasFlagged)
        let wasHealthy = !supervisor.end(key: "t2")
        #expect(wasHealthy)
        #expect(supervisor.flags.isEmpty)
    }

    @Test func aSessionRunningALongCommandIsHeldToTheLongerLimit() {
        var supervisor = Supervisor(stallAfter: 60, toolStallAfter: 600)
        watch(&supervisor, task: "t1", at: 0)
        // SENAPATI starts `swift build`. The stream says nothing more until it returns.
        _ = noteEvent(&supervisor, "t1", at: 10)
        supervisor.toolStarted(key: "t1", callID: "build")
        #expect(supervisor.session("t1")?.isRunningATool == true)
        let wellPastTheShortLimit = check(&supervisor, at: 300)
        #expect(wellPastTheShortLimit.isEmpty)
        let justInsideTheLongLimit = check(&supervisor, at: 609)
        #expect(justInsideTheLongLimit.isEmpty)

        // The build returns: the ordinary limit applies again, from the return.
        _ = noteEvent(&supervisor, "t1", at: 609)
        supervisor.toolReturned(key: "t1", callID: "build")
        #expect(supervisor.session("t1")?.isRunningATool == false)
        let soonAfter = check(&supervisor, at: 660)
        #expect(soonAfter.isEmpty)
        let quietAfterwards = check(&supervisor, at: 670)
        #expect(quietAfterwards.map(\.quietSeconds) == [61])
    }

    @Test func aCommandThatNeverReturnsIsStillFlaggedOnceItsOwnLimitIsUp() {
        var supervisor = Supervisor(stallAfter: 60, toolStallAfter: 600)
        watch(&supervisor, task: "t1", at: 0)
        supervisor.toolStarted(key: "t1", callID: "a")
        supervisor.toolStarted(key: "t1", callID: "b")
        // One of two calls running at once returns; the other still holds the longer limit.
        supervisor.toolReturned(key: "t1", callID: "a")
        let held = check(&supervisor, at: 599)
        #expect(held.isEmpty)
        let flagged = check(&supervisor, at: 601)
        #expect(flagged == [StallFlag(orderID: "o1", delegationID: "t1", persona: .senapati, quietSeconds: 601, flaggedAt: date(601))])
    }

    @Test func aSessionWithNoCommandRunningIsFlaggedAtTheOrdinaryLimit() {
        var supervisor = Supervisor(stallAfter: 60, toolStallAfter: 600)
        watch(&supervisor, task: "t1", at: 0)
        supervisor.toolStarted(key: "t1", callID: "read")
        supervisor.toolReturned(key: "t1", callID: "read")
        // A call that returned no longer counts, and one for another session never did.
        supervisor.toolStarted(key: "other", callID: "build")
        let flagged = check(&supervisor, at: 61)
        #expect(flagged.map(\.delegationID) == ["t1"])
    }

    @Test func timeTheMacSpentAsleepIsNotCountedAsSilence() {
        var supervisor = Supervisor(stallAfter: 60)
        watch(&supervisor, task: "t1", at: 0)
        supervisor.begin(key: "t2", orderID: "o1", delegationID: "t2", persona: .acharya, at: at(0))
        // The lid closes 30 seconds in and opens eight hours later: the
        // wall clock has moved on, the awake clock has not.
        let awoken = Supervisor.Moment(date: date(30 + 8 * 3600), awake: 31)
        let afterWaking = supervisor.check(at: awoken)
        #expect(afterWaking.isEmpty)
        // Silence after waking still counts.
        let later = supervisor.check(at: Supervisor.Moment(date: date(30 + 8 * 3600 + 40), awake: 71))
        #expect(later.count == 2)
        #expect(later.allSatisfy { $0.quietSeconds == 71 && $0.flaggedAt == date(30 + 8 * 3600 + 40) })
    }

    @Test func theToolLimitIsNeverShorterThanTheOrdinaryOne() {
        #expect(Supervisor(stallAfter: 120).toolStallAfter == 1800)
        #expect(Supervisor(stallAfter: 2).toolStallAfter == 30)
        #expect(Supervisor(stallAfter: 60, toolStallAfter: 10).toolStallAfter == 60)
    }

    @Test func nothingIsFlaggedWhenNothingRuns() {
        var supervisor = Supervisor(stallAfter: 1)
        let idle = check(&supervisor, at: 100)
        #expect(idle.isEmpty)
        let cleared = noteEvent(&supervisor, "t1", at: 100)
        #expect(!cleared)
        watch(&supervisor, task: "t1", at: 0)
        supervisor.end(key: "t1")
        let afterEnd = check(&supervisor, at: 100)
        #expect(afterEnd.isEmpty)
    }
}

@Suite(.removesItsFolders) struct WorkspaceTests {
    @Test func aRealFolderIsAcceptedAndResolved() throws {
        let folder = try TestSupport.temporaryFolder()
        let link = try TestSupport.temporaryFolder().appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(try Workspace.validated(path: link.path).path == folder.path)
    }

    @Test func aMissingFolderAndAFileAreRefused() throws {
        let folder = try TestSupport.temporaryFolder()
        let missing = folder.appendingPathComponent("nope").path
        #expect(throws: Workspace.Problem.missing(missing)) { try Workspace.validated(path: missing) }

        let file = folder.appendingPathComponent("file.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: Workspace.Problem.notAFolder(file.path)) { try Workspace.validated(path: file.path) }
    }
}

@Suite(.removesItsFolders) struct SQLiteDatabaseTests {
    /// Lets a test hand a connection to another thread. Each use is one at a time.
    private final class Connection: @unchecked Sendable {
        let database: SQLiteDatabase
        init(_ url: URL) throws { database = try SQLiteDatabase(url: url) }
    }

    @Test func aWriteThatMeetsAnotherConnectionsLockWaitsForIt() throws {
        let url = try TestSupport.temporaryFolder().appendingPathComponent("court.sqlite")
        let first = try Connection(url)
        let second = try Connection(url)
        try first.database.execute("CREATE TABLE notes (text TEXT NOT NULL)")

        // As when the app and `mantri-court` write at the same moment.
        try first.database.execute("BEGIN IMMEDIATE")
        try first.database.execute("INSERT INTO notes (text) VALUES ('first')")
        // A thread of its own: the write below blocks one of Swift concurrency's
        // few threads, and other tests may be holding the rest. If the release
        // fails, the lock stays and the write fails.
        Thread {
            Thread.sleep(forTimeInterval: 0.3)
            try? first.database.execute("COMMIT")
        }.start()

        try second.database.execute("INSERT INTO notes (text) VALUES ('second')")
        #expect(try second.database.query("SELECT text FROM notes ORDER BY rowid").map { $0.first?.string } == ["first", "second"])
    }
}

@Suite(.removesItsFolders) struct DispatchTests {
    @Test func theNotificationBodyIsOnePlainShortParagraph() {
        #if os(macOS)
        #expect(Dispatch.body(for: "My King,\n\n**Done.** See `todo.py`.") == "My King, Done. See todo.py.")
        #else
        // Linux's Foundation has no markdown reader: the marks stay.
        #expect(Dispatch.body(for: "My King,\n\n**Done.** See `todo.py`.") == "My King, **Done.** See `todo.py`.")
        #endif
        let long = Dispatch.body(for: String(repeating: "word ", count: 100))
        #expect(long.count == Dispatch.bodyLimit)
        #expect(long.hasSuffix("…"))
    }
}

@Suite(.removesItsFolders) struct ContractTests {
    @Test func commandsAndEventsSurviveBeingSentAsJSON() throws {
        let commands: [CourtCommand] = [
            .refresh, .checkBackends, .checkBackendsAgain, .chooseWorkspace(path: "/work"), .issueOrder(text: "Go"), .stopOrder(orderID: "o1"),
            .stopTask(delegationID: "t1"), .loadOrder(orderID: "o1"), .deleteOrder(orderID: "o1"),
            .removeKeptWorktree(delegationID: "t1"), .tellTask(delegationID: "t1", text: "Use pnpm."),
            .followUp(orderID: "o1", text: "And the README."), .setAskBeforeMerging(asks: true), .mergeWork(delegationID: "t1"),
            .discardWork(delegationID: "t1"), .putBackOnMergeCard(delegationID: "t1"),
        ]
        let decodedCommands = try JSONDecoder().decode([CourtCommand].self, from: JSONEncoder().encode(commands))
        #expect(decodedCommands == commands)

        // A kept folder from a sender that does not say whether its work can be merged is not offered for merging.
        let kept = KeptWorktree(
            delegationID: "t1", orderID: "o1", persona: .senapati, summary: "Build it", status: .completed, path: "/kept/t1",
            branch: "mantri/task-t1", endedAt: nil, mergeable: true)
        #expect(try JSONDecoder().decode(KeptWorktree.self, from: JSONEncoder().encode(kept)) == kept)
        let older = #"{"delegationID":"t1","orderID":"o1","persona":"senapati","summary":"Build it","status":"completed","path":"/kept/t1","branch":"mantri/task-t1"}"#
        #expect(try JSONDecoder().decode(KeptWorktree.self, from: Data(older.utf8)).mergeable == false)

        let at = Date(timeIntervalSince1970: 1000)
        let events: [CourtEvent] = [
            .readinessChanged(.ready(version: "1", path: "/c")),
            .readinessChanged(.notSignedIn(version: "1", path: "/c")),
            .workspaceChanged(path: nil),
            .personaChanged(PersonaState(persona: .sarathi, status: .flagged, detail: "Quiet", since: at)),
            .orderChanged(Order(id: "o", text: "t", workspacePath: "/w", status: .running, createdAt: at)),
            .activity(Activity(id: "a", orderID: "o", persona: .acharya, kind: .said, text: "x", at: at)),
            .reportArrived(Report(id: "r", orderID: "o", text: "My King", createdAt: at)),
            .delegationChanged(
                Delegation(
                    id: "t1", orderID: "o", persona: .senapati, summary: "s", brief: "b", status: .completed, result: "r",
                    folder: "/trees/t1", branch: "mantri/task-t1", outcome: "Brought in.", startedAt: at, endedAt: at)),
            .activity(Activity(id: "b", orderID: "o", persona: .senapati, delegationID: "t1", kind: .steered, text: "x", at: at)),
            .stallsChanged([StallFlag(orderID: "o", delegationID: "t1", persona: .senapati, quietSeconds: 120, flaggedAt: at)]),
            .stallsChanged([]),
            .notice("n"),
            .folderRefused("f"),
            .orderRefused(text: "t", reason: "r"),
            .replyRefused(orderID: "o", delegationID: "t1", text: "t", reason: "r"),
            .replyRefused(orderID: "o", delegationID: nil, text: "t", reason: "r"),
            .orderChanged(Order(id: "o2", text: "t", workspacePath: "/w", status: .running, createdAt: at, followUpOf: "o")),
            .activity(Activity(id: "c", orderID: "o", persona: .senapati, delegationID: "t1", kind: .told, text: "x", at: at)),
            .orderLoaded(
                OrderRecord(
                    order: Order(id: "o", text: "t", workspacePath: "/w", status: .reported, createdAt: at),
                    activity: [Activity(id: "a", orderID: "o", persona: .acharya, kind: .said, text: "x", at: at)])),
            .toolUsed(
                ToolUse(
                    orderID: "o", persona: .senapati, delegationID: "t1", backend: .codex, model: "gpt-5.5", switchedFrom: .claude,
                    switchReason: .signedOut, at: at)),
            .orderDeleted(orderID: "o"),
            .keptWorktreesChanged([
                KeptWorktree(
                    delegationID: "t1", orderID: "o", persona: .senapati, summary: "s", status: .failed, path: "/trees/t1",
                    branch: "mantri/task-t1", endedAt: at)
            ]),
            .askBeforeMergingChanged(asks: false),
            .waitingMergesChanged([
                WaitingMerge(
                    delegationID: "t1", orderID: "o", persona: .senapati, summary: "s", orderText: "t", why: "r",
                    workspacePath: "/w", branch: "mantri/task-t1", commit: "abc1234",
                    files: [ChangedFile(path: "a.txt", added: 1, removed: 0), ChangedFile(path: "b.png", added: nil, removed: nil)],
                    checked: ["tests"], notChecked: ["the phone"], problem: "CONFLICT", createdAt: at)
            ]),
        ]
        let decodedEvents = try JSONDecoder().decode([CourtEvent].self, from: JSONEncoder().encode(events))
        #expect(decodedEvents == events)
    }

    @Test func aRecordSentBeforeToolsWereRecordedReadsWithNone() throws {
        let json = #"{"order":{"id":"o","text":"t","workspacePath":"/w","status":"reported","createdAt":0},"delegations":[],"activity":[]}"#
        let record = try JSONDecoder().decode(OrderRecord.self, from: Data(json.utf8))
        #expect(record.toolUses == [])
        #expect(record.report == nil)
    }
}

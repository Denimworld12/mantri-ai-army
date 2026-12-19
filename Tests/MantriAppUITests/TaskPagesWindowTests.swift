import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A task's Cards, Files and Session tabs (taskpages.js), in the shipped page
/// fed with real court events.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date(timeIntervalSince1970: 1_790_000_000)
private func at(_ seconds: TimeInterval) -> Date { given.addingTimeInterval(seconds) }

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func snapshot(_ orders: [OrderRecord], actions: [GitHubAction] = []) -> CourtEvent {
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [])
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle, readiness: ready, backends: [tool], backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: orders, runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id),
            waitingOrderIDs: [], stalls: [], keptWorktrees: [], githubActions: actions))
}

/// SENAPATI's task ALM-4 of order "a", at work or ended; or another member's, which may have no branch of its own.
private func record(
    _ status: DelegationStatus = .running, delivery: Delivery? = nil, questions: [CourtQuestion] = [], persona: PersonaID = .senapati,
    branch: String? = "mantri/task-t1"
) -> OrderRecord {
    let task = Delegation(
        id: "t1", orderID: "a", persona: persona, summary: "Add the flag", brief: "Add a --loud flag, and test it.", status: status,
        result: status == .completed ? "Added **--loud**, with a test." : nil, branch: branch, startedAt: given,
        endedAt: status == .running ? nil : at(95), key: "ALM-4", delivery: delivery)
    let order = Order(
        id: "a", text: "Add a loud flag", workspacePath: "/work/almanac", status: status == .running ? .running : .reported, createdAt: given,
        endedAt: status == .running ? nil : at(100))
    return OrderRecord(order: order, delegations: [task], questions: questions)
}

private func line(_ n: Int, _ kind: ActivityKind, _ text: String, at seconds: TimeInterval) -> Activity {
    Activity(id: "l\(n)", orderID: "a", persona: .senapati, delegationID: "t1", kind: kind, text: text, at: at(seconds))
}

private extension OpenPage {
    /// Opens task t1's record with its order's activity loaded, on the tab given, if one is.
    func openRecord(_ record: OrderRecord, activity: [Activity] = [], actions: [GitHubAction] = [], on tab: String? = nil) async throws {
        try await say(snapshot([record], actions: actions))
        try await run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await waitForCommand(.loadOrder(orderID: "a"))
        var loaded = record
        loaded.activity = activity
        try await say(.orderLoaded(loaded))
        try await press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        if let tab { try await press("#task-tab-\(tab)") }
    }
    func tabs() async throws -> String {
        try await string(
            "[...document.querySelectorAll('.task-tabs [role=tab]')].map((t) => t.textContent + (t.ariaSelected === 'true' ? '*' : '')).join()")
    }
    /// The rows of a list in the panel, each as its parts' words joined by " / ".
    func rows(_ selector: String) async throws -> [String] {
        let joined = try await string(
            """
            [...document.querySelectorAll(`\(selector)`)].map((row) =>
              [...row.children].map((c) => c.textContent.replace(/\\s+/g, ' ').trim()).filter(Boolean).join(' / ')).join('\\n')
            """)
        return joined.isEmpty ? [] : joined.split(separator: "\n").map(String.init)
    }
    func readsOf(_ id: String) async -> Int {
        await court.commands.filter { $0 == .readTaskChanges(delegationID: id) }.count
    }
}

extension WebCourtTests {
    @Test func aTasksRecordHasCardsFilesAndSessionTabsTheArrowKeysReach() async throws {
        let page = try await OpenPage()
        try await page.openRecord(record())
        #expect(try await page.tabs() == "Info,Activity*,Timeline,History,Cards,Files,Session,Processes")

        try await page.run("$('#task-tab-history').focus()")
        try await page.press(key: "ArrowRight")
        #expect(try await page.tabs() == "Info,Activity,Timeline,History,Cards*,Files,Session,Processes")
        #expect(try await page.string("$('#task-panel').getAttribute('aria-labelledby')") == "task-tab-cards")
        #expect(try await page.string("document.activeElement.id") == "task-tab-cards")
        try await page.press(key: "ArrowRight")
        #expect(try await page.tabs() == "Info,Activity,Timeline,History,Cards,Files*,Session,Processes")
        try await page.press(key: "ArrowRight")
        #expect(try await page.tabs() == "Info,Activity,Timeline,History,Cards,Files,Session*,Processes")
        // End and Home go to either end; from the first, the left arrow goes round to the last.
        try await page.press(key: "Home")
        #expect(try await page.tabs() == "Info*,Activity,Timeline,History,Cards,Files,Session,Processes")
        try await page.press(key: "ArrowLeft")
        #expect(try await page.tabs() == "Info,Activity,Timeline,History,Cards,Files,Session,Processes*")
        try await page.press(key: "ArrowLeft")
        #expect(try await page.tabs() == "Info,Activity,Timeline,History,Cards,Files,Session*,Processes")
    }

    @Test func theCardsTabListsEveryCardTheTaskRaisedWithItsAnswerEachToBeRead() async throws {
        let page = try await OpenPage()
        let name = QuestionItem(prompt: "Which name should the flag have?", options: [QuestionOption(label: "--loud"), QuestionOption(label: "--shout")])
        let answered = CourtQuestion(
            id: "q1", orderID: "a", delegationID: "t1", persona: .senapati, kind: .choice, title: "The flag's name", items: [name],
            status: .answered, answer: QuestionAnswer(choices: [QuestionChoice(option: 1)], answeredAt: at(40)), askedAt: at(30), endedAt: at(40))
        let open = CourtQuestion(
            id: "q2", orderID: "a", delegationID: "t1", persona: .senapati, kind: .plan, title: "How to test it",
            steps: [PlanStep(title: "Add a test"), PlanStep(title: "Run it")], askedAt: at(60))
        let others = CourtQuestion(
            id: "q3", orderID: "a", delegationID: "t9", persona: .acharya, kind: .choice, title: "Not this task's", items: [name],
            askedAt: at(50))
        let step = GitHubAction(
            id: "g1", orderID: "a", delegationID: "t1", persona: .senapati, kind: .viewRepo, command: "gh repo view acme/almanac",
            summary: "Show acme/almanac", reason: "To read its README.", status: .declined, createdAt: at(20), endedAt: at(25))
        try await page.openRecord(record(questions: [answered, open, others]), actions: [step], on: "cards")

        // Oldest first, each with its answer; another task's card is not among them.
        let cards = try await page.string(
            """
            [...document.querySelectorAll('#task-panel .task-card summary')].map((s) =>
              [...s.querySelectorAll('.kind, b, .task-card-title > span, time')].map((e) => e.textContent.trim()).join(' / ')).join('\\n')
            """)
        let when = { (seconds: TimeInterval) in try await page.string("at(new Date(\(at(seconds).timeIntervalSince1970 * 1000)))") }
        #expect(
            cards.split(separator: "\n").map(String.init) == [
                "GitHub / Show acme/almanac / Not run, at your word / \(try await when(20))",
                "Decision / The flag's name / Picked “--shout” / \(try await when(30))",
                "Plan / How to test it / Awaits your word / \(try await when(60))",
            ])
        #expect(try await page.text("#task-panel > .label") == "3 cards")
        // The one still waiting is marked so by more than its colour.
        #expect(try await page.bool("$('#task-panel .task-card.is-open summary').textContent.includes('Awaits your word')"))

        // Opened, a card is shown as it was put, with the answer marked, and nothing to answer it with.
        try await page.press("#task-panel [data-key='taskcard:ask:q1']")
        #expect(try await page.bool("ui.opened['taskcard:ask:q1']"))
        let read = "#task-panel .task-card-read"
        #expect(try await page.text("\(read) .read-only") == "As it was put to you. It can be read here, not answered.")
        #expect(try await page.text("\(read) .tile.picked") == "--shout Your choice")
        #expect(try await page.text("\(read) .your-answer").hasPrefix("Your answer"))
        #expect(try await page.bool("!$('\(read) input, \(read) textarea, \(read) [data-action^=answer], \(read) [data-action^=pick]')"))

        // The GitHub step opens to what it would have run and why.
        try await page.press("#task-panel [data-key='taskcard:step:g1']")
        #expect(try await page.bool("[...document.querySelectorAll('#task-panel .task-card-read dd')].some((d) => d.textContent === 'gh repo view acme/almanac')"))

        // The plan still waits: read here, it says so, and goes to the card where it is answered.
        try await page.press("#task-panel [data-key='taskcard:ask:q2']")
        #expect(try await page.text("#task-panel .task-card.is-open .your-answer") == "Not answered yet: it awaits your word.")
        try await page.press("#task-panel .task-card.is-open [data-action=openWaiting]")
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("ui.cardTask") == "null")
    }

    @Test func theCardsTabOfATaskThatRaisedNoneSaysSo() async throws {
        let page = try await OpenPage()
        try await page.openRecord(record(), on: "cards")
        #expect(try await page.text("#task-panel .task-empty") == "SENAPATI has put no card before you for this task.")
    }

    @Test func theFilesTabReadsWhatATaskAtWorkHasWrittenAndOpensAnyFilesChange() async throws {
        let page = try await OpenPage()
        let steps = [line(1, .tool, "Edit: notes.txt", at: 10)]
        try await page.openRecord(record(), activity: steps, on: "files")

        // Shown, the tab asks the court for what the task has written so far.
        try await page.waitForCommand(.readTaskChanges(delegationID: "t1"))
        #expect(try await page.text("#task-panel .files-head + .note") == "Reading the changes…")
        let changes = TaskChanges(
            delegationID: "t1", source: .soFar,
            counts: [ChangedFile(path: "new.txt", added: 1, removed: 0), ChangedFile(path: "notes.txt", added: 1, removed: 1), ChangedFile(path: "logo.png", added: nil, removed: nil)],
            files: [
                FileChanges(path: "new.txt", lines: "@@ -0,0 +1 @@\n+new"),
                FileChanges(path: "notes.txt", lines: "@@ -1,2 +1,2 @@\n one\n-two\n+2"),
                FileChanges(path: "logo.png", lines: nil, isBinary: true),
            ],
            readAt: at(120))
        try await page.say(.taskChangesRead(changes))
        #expect(try await page.text("#task-panel .files-head .label").hasPrefix("What SENAPATI has written in its own folder so far, as of"))
        #expect(try await page.text("#task-panel .files-sum") == "3 files · +2 −1")
        #expect(
            try await page.rows("#task-panel .task-file summary") == [
                "new.txt / +1 −0", "notes.txt / +1 −1", "logo.png / not counted in lines",
            ])

        // Any file opens to its change, line by line, each line marked by what it is.
        try await page.press("#task-panel [data-key='taskfile:t1:notes.txt']")
        #expect(try await page.string("[...document.querySelectorAll('#task-panel .diff span')].map((s) => s.className + ':' + s.textContent).join('|')") == "at:@@ -1,2 +1,2 @@|around: one|removed:-two|added:+2")
        try await page.press("#task-panel [data-key='taskfile:t1:logo.png']")
        #expect(try await page.bool("[...document.querySelectorAll('#task-panel .task-file .note')].some((n) => n.textContent === 'Git does not show this file in lines.')"))

        // It is read once while shown, and again at the King's word: what it writes goes on changing.
        #expect(await page.readsOf("t1") == 1)
        try await page.press("#task-panel [data-action=readTaskChangesAgain]")
        try await waitUntil("a second reading") { await page.readsOf("t1") == 2 }
        try await page.say(.taskChangesRead(changes))
        // Shown again after another tab, it is read again.
        try await page.press("#task-tab-session")
        try await page.press("#task-tab-files")
        try await waitUntil("a third reading") { await page.readsOf("t1") == 3 }
        try await page.say(.taskChangesRead(changes))

        // A reading the court could not make for it, as it was when asked, answers the ask: it is not asked again and again.
        try await page.press("#task-panel [data-action=readTaskChangesAgain]")
        try await waitUntil("a fourth reading") { await page.readsOf("t1") == 4 }
        try await page.say(
            .taskChangesRead(TaskChanges(delegationID: "t1", source: .delivered, counts: [], files: [], problem: "Nothing of its work is left to read.", readAt: at(130))))
        try await page.run("draw(); draw()")
        #expect(try await page.text("#task-panel .fact.bad") == "The changes could not be read: Nothing of its work is left to read.")
        #expect(await page.readsOf("t1") == 4)
    }

    @Test func theFilesTabOfDeliveredWorkListsItsFilesAtOnceAndTakesOnlyAReadingOfThatWork() async throws {
        let page = try await OpenPage()
        let delivery = Delivery(
            way: .merged, byKing: true, workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "Sources/Flags.swift", added: 12, removed: 3)], at: at(200))
        try await page.openRecord(record(.completed, delivery: delivery), on: "files")
        try await page.waitForCommand(.readTaskChanges(delegationID: "t1"))
        // What was delivered is known before the court has read it line by line.
        #expect(try await page.text("#task-panel .files-head .label") == "Merged into almanac by you")
        #expect(try await page.rows("#task-panel .task-file summary") == ["Sources/Flags.swift / +12 −3"])
        try await page.press("#task-panel [data-key='taskfile:t1:Sources/Flags.swift']")
        #expect(try await page.text("#task-panel .task-file details .note") == "Reading the change…")

        // One the court could not make says why, and the files stay listed.
        try await page.say(
            .taskChangesRead(TaskChanges(delegationID: "t1", source: .delivered, counts: [], files: [], problem: "git diff failed", readAt: at(300))))
        #expect(try await page.text("#task-panel .fact.bad") == "The changes could not be read: git diff failed")
        #expect(try await page.rows("#task-panel .task-file summary") == ["Sources/Flags.swift / +12 −3"])
        #expect(try await page.text("#task-panel .task-file details .note") == "Its change could not be read.")
        #expect(await page.readsOf("t1") == 1)

        // A reading not asked for as the task stands now (one asked while it worked, come late) is not taken for the
        // work delivered: the files stay as delivered, and the court is asked again.
        try await page.say(
            .taskChangesRead(
                TaskChanges(
                    delegationID: "t1", source: .soFar, counts: [ChangedFile(path: "old.txt", added: 1, removed: 0)],
                    files: [FileChanges(path: "old.txt", lines: "@@ -0,0 +1 @@\n+old")], readAt: at(50))))
        #expect(try await page.rows("#task-panel .task-file summary") == ["Sources/Flags.swift / +12 −3"])
        try await waitUntil("a second reading") { await page.readsOf("t1") == 2 }
    }

    @Test func theFilesTabOfAMemberWithNoCopyOfItsOwnSaysPlainlyItHasNoFilesOfItsOwn() async throws {
        // At work: asked like any other, the court answers that it works without a copy, which is no fault.
        let page = try await OpenPage()
        try await page.openRecord(record(persona: .acharya, branch: nil), on: "files")
        try await page.waitForCommand(.readTaskChanges(delegationID: "t1"))
        try await page.say(.taskChangesRead(TaskChanges(delegationID: "t1", source: .noCopy, counts: [], files: [], readAt: at(120))))
        #expect(
            try await page.text("#task-panel .task-empty")
                == "ACHARYA works without a copy of the folder of its own, so there are no files of its own to show.")
        #expect(try await page.bool("!$('#task-panel .fact.bad') && !$('#task-panel .files-head')"))
        // That answer is taken: the court is not asked again and again.
        try await page.run("draw(); draw()")
        #expect(await page.readsOf("t1") == 1)

        // Ended: said plainly at once, and the court is not asked.
        let ended = try await OpenPage()
        try await ended.openRecord(record(.completed, persona: .acharya, branch: nil), on: "files")
        #expect(
            try await ended.text("#task-panel .task-empty")
                == "ACHARYA had no copy of the folder of its own, so there are no files of its own to show.")
        #expect(await ended.readsOf("t1") == 0)
    }

    @Test func theFilesTabOfATaskWhoseWorkWasNotBroughtInNamesTheFilesItsStepsEdited() async throws {
        let page = try await OpenPage()
        let steps = [line(1, .tool, "Edit: Sources/Flags.swift", at: 10), line(2, .tool, "Write: Tests/FlagTests.swift, Sources/Flags.swift", at: 20)]
        try await page.openRecord(record(.failed), activity: steps, on: "files")
        #expect(try await page.text("#task-panel .task-empty").hasPrefix("SENAPATI's work was not brought in"))
        #expect(try await page.rows("#task-panel .task-files.named .task-file") == ["Sources/Flags.swift", "Tests/FlagTests.swift"])
        #expect(await page.readsOf("t1") == 0)
    }

    @Test func theSessionTabShowsWhatATaskAtWorkIsDoingAndItsReportOnceItEnds() async throws {
        let page = try await OpenPage()
        let steps = [
            line(1, .said, "Adding the flag, then its test.", at: 10),
            line(2, .tool, "Edit: Sources/Flags.swift", at: 20),
            line(3, .tool, "Bash: swift test", at: 30),
        ]
        try await page.openRecord(record(), activity: steps, on: "session")
        #expect(try await page.text("#task-panel .session-now") == "Now Bash: swift test")
        #expect(try await page.text("#task-panel .session-words .prose") == "Adding the flag, then its test.")
        #expect(try await page.rows("#task-panel .live-steps li") == ["Edit: Sources/Flags.swift / └ done", "Bash: swift test / └ running…"])
        // What it is writing comes in as it is written.
        try await page.say(.replyWriting(ReplyDraft(orderID: "a", persona: .senapati, delegationID: "t1", text: "The flag is in")))
        #expect(try await page.text("#task-panel .session-words.is-writing .prose") == "The flag is in")
        #expect(try await page.bool("!$('#task-panel .session-report')"))

        // Once it has ended, its report in full.
        var done = record(.completed)
        done.activity = steps
        try await page.say(.orderChanged(done.order), .delegationChanged(done.delegations[0]))
        #expect(try await page.text("#task-panel .session-now").hasPrefix("Handed back"))
        #expect(try await page.text("#task-panel .session-report .label") == "Its report")
        #expect(try await page.text("#task-panel .session-report .prose") == "Added --loud, with a test.")
        #expect(try await page.string("$('#task-panel .session-report b')?.textContent") == "--loud")
        #expect(try await page.bool("!$('#task-panel .live-steps')"))
    }
}

import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The small things that make a long card readable: each question inside the
/// part of the member's words it is about, new wording with what goes struck
/// through, task keys and pull requests in a report as links that say what
/// they are, very long addresses as words to select, and tips that wait for
/// the pointer to rest and then follow it. The shipped page, fed real events.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func snapshot(_ orders: [OrderRecord]) -> CourtEvent {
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
            waitingOrderIDs: [], stalls: [], keptWorktrees: []))
}

/// SENAPATI's task ALM-4 of order "a": at work, or done with `report` as the order's report.
private func record(report: String? = nil) -> OrderRecord {
    let isDone = report != nil
    let task = Delegation(
        id: "t1", orderID: "a", persona: .senapati, summary: "Add the flag", brief: "Add a --loud flag.", status: isDone ? .completed : .running,
        result: isDone ? "Added it." : nil, branch: "mantri/task-t1", startedAt: given, endedAt: isDone ? given.addingTimeInterval(90) : nil,
        key: "ALM-4")
    let order = Order(
        id: "a", text: "Add a loud flag", workspacePath: "/work/almanac", status: isDone ? .reported : .running, createdAt: given,
        endedAt: isDone ? given.addingTimeInterval(100) : nil)
    return OrderRecord(order: order, delegations: [task], report: report.map { Report(id: "r", orderID: "a", text: $0, createdAt: given) })
}

private let longContext = """
    What I found in the folder.

    ## Install
    The README says npm, and the lock file is pnpm's.

    ### What the lock file says
    It was made by pnpm 9.

    ## Tests
    They run on CI only.
    """

private func question(_ items: [QuestionItem], context: String = longContext) -> CourtQuestion {
    CourtQuestion(
        id: "q1", orderID: "a", delegationID: "t1", persona: .senapati, kind: .choice, title: "Tidy the README", context: context,
        items: items, askedAt: given.addingTimeInterval(30))
}

private let byPart = """
    [...$('#card-ask .decision').children].map((el) =>
      el.matches('.prose') ? 'words: ' + [...el.querySelectorAll('h3, h4, h5, h6')].map((h) => h.textContent).join(' + ')
      : el.matches('ol.in-part') ? 'inside: ' + [...el.querySelectorAll('.prompt')].map((p) => p.textContent).join(' + ')
      : el.matches('ol') ? 'after: ' + [...el.querySelectorAll('.prompt')].map((p) => p.textContent).join(' + ') : ''
    ).filter(Boolean).join('\\n')
    """

/// Words as they are seen: what only a screen reader is told left out.
private let seen = "((el) => { const copy = el.cloneNode(true); copy.querySelectorAll('.spoken').forEach((s) => s.remove()); return copy.textContent; })"

extension WebCourtTests {
    @Test func aQuestionAboutOnePartOfALongCardIsDrawnInsideThatPartWithItsTradeoffs() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([record()]))
        try await page.run("ui.isHeld = true; setStillness()")
        let items = [
            QuestionItem(
                prompt: "Which package manager?", options: [QuestionOption(label: "npm"), QuestionOption(label: "pnpm", isRecommended: true)],
                tradeoff: Tradeoff(columns: ["Option", "Gains", "Costs"], rows: [["npm", "Nothing to learn", "Slow"], ["pnpm", "Fast", "A new tool"]]),
                section: "install"),
            QuestionItem(prompt: "Run them before each merge?", options: [QuestionOption(label: "Yes", isRecommended: true), QuestionOption(label: "No")], section: "## TESTS"),
            QuestionItem(prompt: "Anything else?", options: [QuestionOption(label: "No", isRecommended: true), QuestionOption(label: "Yes")]),
        ]
        try await page.say(.questionChanged(question(items)))
        // Each question sits at the end of its part, the part's own smaller parts included; one about the whole card comes after.
        #expect(
            try await page.string(byPart) == """
                words: Install + What the lock file says
                inside: 1/3 Which package manager?
                words: Tests
                inside: 2/3 Run them before each merge?
                after: 3/3 Anything else?
                """)
        // Its fold sets out what each choice gains and costs, side by side.
        #expect(try await page.text("#card-ask .in-part .tradeoff summary") == "The trade-offs")
        try await page.run("$('#card-ask .in-part .tradeoff summary').click()")
        #expect(
            try await page.string("[...$('#card-ask .in-part .tradeoff').querySelectorAll('tr')].map((r) => [...r.cells].map((c) => c.textContent).join(' | ')).join('\\n')")
                == "Option | Gains | Costs\nnpm | Nothing to learn | Slow\npnpm | Fast | A new tool")
        // Wherever a question is drawn, it is answered as before: in order, by keys.
        for _ in 0..<3 { try await page.command("1", code: "Digit1") }
        try await page.command("Enter", code: "Enter")
        try await page.waitForCommand(
            .answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 1), QuestionChoice(option: 0), QuestionChoice(option: 0)], verdict: nil, note: nil))
        // A part named that the words do not have leaves its question after them, with the rest.
        let elsewhere = [QuestionItem(prompt: "Which?", options: [QuestionOption(label: "A"), QuestionOption(label: "B")], section: "Usage")]
        var asked = question(elsewhere)
        asked.id = "q2"
        try await page.say(.questionChanged(asked))
        try await page.run("ui.activeQuestion = 'q2'; draw()")
        #expect(try await page.bool("$('#card-ask [data-question=q2] ol.ask-items:not(.in-part) .prompt')?.textContent === 'Which?'"))
        #expect(try await page.bool("!$('#card-ask [data-question=q2] .in-part')"))
    }

    @Test func newWordingShowsTheWordsTakenOutStruckThroughAndThosePutInMarked() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([record()]))
        try await page.run("ui.isHeld = true; setStillness()")
        let reword = Rewording(current: "Run the tests on CI only.", proposed: "Run every test on CI and before each merge.")
        try await page.say(
            .questionChanged(
                question([QuestionItem(prompt: "Change the line?", options: [QuestionOption(label: "Yes"), QuestionOption(label: "No")], rewording: reword)])))
        let words = "$('#card-ask .rewording p')"
        // Read as it is seen: the words kept, what goes, then what comes in its place.
        #expect(try await page.string("\(seen)(\(words))") == "Run the testsevery test on CI only.and before each merge.")
        #expect(try await page.string("[...\(words).querySelectorAll('del')].map(\(seen)).join(' / ')") == "the tests / only.")
        #expect(try await page.string("[...\(words).querySelectorAll('ins')].map(\(seen)).join(' / ')") == "every test / and before each merge.")
        // Struck through and marked by more than colour, and both said aloud.
        #expect(try await page.string("getComputedStyle(\(words).querySelector('del')).textDecorationLine") == "line-through")
        #expect(try await page.string("getComputedStyle(\(words).querySelector('ins')).textDecorationLine") == "underline")
        #expect(try await page.text("#card-ask .rewording del") == "[taken out: the tests]")
        #expect(try await page.text("#card-ask .rewording ins") == "[put in: every test]")
        // The card of a question answered long ago shows it the same way.
        #expect(try await page.bool("pastDecision(threadQuestions(court.records[0])[0]).includes('<del>')"))
        // Words that only grow have nothing struck; a change too long to compare word by word is struck whole.
        #expect(try await page.string("JSON.stringify(rewordingPieces('a dog', 'a big dog'))") == #"[["kept","a "],["in","big "],["kept","dog"]]"#)
        #expect(try await page.string("JSON.stringify(rewordingPieces('w '.repeat(700), 'x'))") == #"[["out","\#(String(repeating: "w ", count: 700))"],["in","x"]]"#)
    }

    @Test func taskKeysAndPullRequestsInAReportAreLinksThatSayWhatTheyAre() async throws {
        let page = try await OpenPage()
        let report = "ALM-4 added the flag, as acme/finder#12 asked. ALM-99 is no task here, and `ALM-4` in code is code."
        try await page.say(snapshot([record(report: report)]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        let key = "$('#card-body .prose button.ref')"
        #expect(try await page.number("document.querySelectorAll('#card-body .prose .ref').length") == 2)
        #expect(try await page.string("\(key).textContent") == "ALM-4")
        // What the task is, on hover and on focus, and read out with the key.
        let fact = try await page.string("\(key).dataset.tip")
        let standing = try await page.string("taskStanding(court.records[0], court.records[0].delegations[0]).word")
        #expect(fact == "SENAPATI's task: Add the flag\n\(standing)")
        #expect(try await page.string("\(key).ariaLabel") == "ALM-4, SENAPATI's task: Add the flag. \(standing). Open its work")
        // The pull request opens on GitHub, and says which it is.
        let pull = "$('#card-body .prose a.ref')"
        #expect(try await page.string("\(pull).href") == "https://github.com/acme/finder/pull/12")
        #expect(try await page.string("\(pull).dataset.tip") == "Pull request 12 of acme/finder, on GitHub")
        #expect(try await page.string("\(seen)(\(pull))") == "acme/finder#12")
        // A key no task has, and one in code, stay words.
        #expect(try await page.text("#card-body .prose code") == "ALM-4")
        // The key opens the task's work.
        try await page.press("#card-body .prose button.ref")
        #expect(try await page.string("ui.cardTask") == "t1")
        // Outside a report, as in a line of activity, a key is only words.
        #expect(try await page.string("inline('ALM-4 began')") == "ALM-4 began")
    }

    @Test func aKeyOpensTheTaskOfItsOwnFoldersCardNeverAnotherFoldersWithTheSameKey() async throws {
        let page = try await OpenPage()
        // "almanac" and "almond" both give ALM: each folder has its own ALM-4.
        var other = record(report: "ALM-4 grew the trees. See ALM-4 again.")
        other.order.id = "b"
        other.order.workspacePath = "/work/almond"
        other.delegations[0].id = "t2"
        other.delegations[0].orderID = "b"
        other.delegations[0].summary = "Grow the trees"
        if var report = other.report { report.orderID = "b"; other.report = report }
        try await page.say(snapshot([record(report: "ALM-4 added the flag."), other]))
        let key = "$('#card-body .prose button.ref')"
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.string("\(key).dataset.tip").hasPrefix("SENAPATI's task: Add the flag\n"))
        try await page.press("#card-body .prose button.ref")
        #expect(try await page.string("ui.cardTask") == "t1")
        try await page.run("ACTIONS.closeTask(); ACTIONS.openCard('b'); draw()")
        #expect(try await page.string("\(key).dataset.tip").hasPrefix("SENAPATI's task: Grow the trees\n"))
        // Named twice, each is a link of its own, found again by its own place when the card is drawn again.
        #expect(try await page.string("[...document.querySelectorAll('#card-body .prose button.ref')].map((b) => b.dataset.key).join()") == "ref:ALM-4:1,ref:ALM-4:2")
        try await page.press("#card-body .prose button.ref")
        #expect(try await page.string("ui.cardTask") == "t2")
        // Read for no folder at all, a key two tasks have names neither: it stays words.
        #expect(try await page.string("markdown('ALM-4', null)") == "<p>ALM-4</p>")
    }

    @Test func aKeyInTheTalkOpensTheTaskOfItsOwnOrdersFolderNotTheCourtsFolder() async throws {
        let page = try await OpenPage()
        // The court works in /work/almanac now, with its own ALM-4; orders b and c were given in /work/almond.
        var other = record(report: "ALM-4 grew the trees.")
        other.order.id = "b"
        other.order.workspacePath = "/work/almond"
        other.delegations[0].id = "t2"
        other.delegations[0].orderID = "b"
        other.delegations[0].summary = "Grow the trees"
        if var report = other.report { report.orderID = "b"; other.report = report }
        // c is talk: it gave out no work, and its answer names b's task.
        var talk = record(report: "ALM-4 is in: the trees are up.")
        talk.order.id = "c"
        talk.order.workspacePath = "/work/almond"
        talk.delegations = []
        if var report = talk.report { report.orderID = "c"; talk.report = report }
        try await page.say(snapshot([record(report: "ALM-4 added the flag."), other, talk]))
        try await page.run("ui.card = null")
        #expect(try await page.string("court.workspacePath") == "/work/almanac")
        // The whole of b's word, opened from its line above the order box.
        let whole = try await page.string("wholeAnswer(recordOf('b'))")
        #expect(whole.contains("data-value=\"b|t2\""))
        #expect(!whole.contains("data-value=\"a|t1\""))
        // c's answer, read in the talk itself.
        let said = try await page.string("roundRow(recordOf('c'), { isOlder: false, asking: null })")
        #expect(said.contains("says answer talk"))
        #expect(said.contains("data-value=\"b|t2\""))
        #expect(!said.contains("data-value=\"a|t1\""))
    }

    @Test(arguments: [
        ("<https://example.com/\(String(repeating: "a", count: 70))>", "<p><span class=\"address\">https://example.com/\(String(repeating: "a", count: 70))</span></p>"),
        (
            "[https://e.com/\(String(repeating: "b", count: 80))](https://e.com/\(String(repeating: "b", count: 80)))",
            "<p><span class=\"address\">https://e.com/\(String(repeating: "b", count: 80))</span></p>"
        ),
        (
            "[the notes](https://e.com/\(String(repeating: "c", count: 80)))",
            "<p><a href=\"https://e.com/\(String(repeating: "c", count: 80))\" data-tip=\"https://e.com/\(String(repeating: "c", count: 80))\">the notes<span class=\"spoken\"> (https://e.com/\(String(repeating: "c", count: 80)))</span></a></p>"
        ),
        ("<https://example.com/short>", "<p><a href=\"https://example.com/short\" data-tip=\"https://example.com/short\">https://example.com/short</a></p>"),
    ])
    func aVeryLongAddressShownAsItselfStaysWordsToSelect(text: String, html: String) async throws {
        let page = try await OpenPage()
        let drawn = try await page.web.webView.callAsyncJavaScript("return markdown(text)", arguments: ["text": text], contentWorld: .page)
        #expect(drawn as? String == html)
    }

    @Test func aVeryLongAddressInAReportCanBeSelectedByADrag() async throws {
        let page = try await OpenPage()
        let address = "https://example.com/builds/\(String(repeating: "7", count: 70))/logs"
        try await page.say(snapshot([record(report: "The log is at <\(address)>.")]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.number("document.querySelectorAll('#card-body .prose a').length") == 0)
        #expect(try await page.string("getComputedStyle($('#card-body .prose .address')).webkitUserSelect") != "none")
        #expect(try await page.string("(getSelection().selectAllChildren($('#card-body .prose .address')), getSelection().toString())") == address)
    }

    @Test func aPointersTipWaitsForThePointerToRestAndThenFollowsIt() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([record()]))
        try await page.run("ui.isHeld = true; setStillness(); draw()")
        let tip = "($('#tip') && !$('#tip').hidden ? $('#tip').textContent : '')"
        let settings = "$('#bar-right [data-action=openPage]')"
        try await page.run(
            """
            const box = \(settings).getBoundingClientRect();
            window.over = { x: box.left + box.width / 2, y: box.top + 3 };
            window.moveTo = (type, y) => \(settings).dispatchEvent(new PointerEvent(type, { bubbles: true, clientX: over.x, clientY: y }));
            """)
        // A pointer passing over it brings out nothing at once, nor a moment later. Pointing, waiting and reading
        // are one step in the page, timed there: on a loaded machine a wait can run past the rest a tip waits for,
        // and then the tip is due, so "a moment later" is only judged when under 450 ms have truly gone by.
        let early = try await page.run(
            """
            moveTo('pointerover', over.y);
            const atOnce = \(tip);
            const from = Date.now();
            await new Promise((done) => setTimeout(done, 200));
            const later = \(tip);
            return JSON.stringify([atOnce, Date.now() - from < 450 ? later : ""]);
            """) as? String
        #expect(early == #"["",""]"#)
        // At rest, the fact comes, just below the pointer.
        try await waitUntil("the fact under the pointer") { try await page.string(tip) == "Settings" }
        let first = try await page.number("$('#tip').getBoundingClientRect().top")
        #expect(first > (try await page.number("over.y")))
        // It follows the pointer as the pointer moves on what it is about.
        try await page.run("moveTo('pointermove', over.y + 9)")
        #expect(try await page.number("$('#tip').getBoundingClientRect().top") == first + 9)
        // The keyboard's focus still brings it out at once, below what has the focus.
        try await page.run("$('#card-scroll, #app').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }))")
        #expect(try await page.string(tip) == "")
        try await page.run("usesKeys = true; \(settings).focus()")
        #expect(try await page.string(tip) == "Settings")
        #expect(try await page.bool("$('#tip').getBoundingClientRect().top >= \(settings).getBoundingClientRect().bottom"))
    }
}

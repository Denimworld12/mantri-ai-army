import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The guards on a card, in the shipped page fed with real court events: closing a
/// card with choices not yet sent asks first, a withdrawn card stays in view ended
/// until the King dismisses it, every card button that cannot be used says why just
/// above it, and a card too long to lay out (or one that fails to be) is shown as
/// plain text.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(
        id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start,
        endedAt: status == .running ? nil : start.addingTimeInterval(60))
}

private func task(_ id: String, of orderID: String, _ status: DelegationStatus = .running, outcome: String? = nil) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: .senapati, summary: "Add the flag", brief: "Do it well.", status: status,
        result: status == .running ? nil : "Done.", branch: "mantri/task-\(id)", outcome: outcome, startedAt: start)
}

private func snapshot(_ orders: [OrderRecord], merges: [WaitingMerge] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), stalls: [], waitingMerges: merges))
}

/// Two questions on one card: the first has SENAPATI's default, the second has none.
private func choice(
    _ id: String, of orderID: String = "a", task taskID: String = "t1", _ status: QuestionStatus = .open, because reason: String? = nil,
    context: String? = "The brief does not say."
) -> CourtQuestion {
    CourtQuestion(
        id: id, orderID: orderID, delegationID: taskID, persona: .senapati, kind: .choice, title: "How to install", context: context,
        items: [
            QuestionItem(
                prompt: "Which package manager?",
                options: [QuestionOption(label: "npm", isDefault: true), QuestionOption(label: "pnpm", isRecommended: true)]),
            QuestionItem(prompt: "Keep the lock file?", options: [QuestionOption(label: "Yes"), QuestionOption(label: "No")]),
        ],
        status: status, withdrawnBecause: reason, askedAt: start.addingTimeInterval(30),
        endedAt: status == .withdrawn ? start.addingTimeInterval(90) : nil)
}

private func plan(_ id: String, of orderID: String = "a", task taskID: String) -> CourtQuestion {
    CourtQuestion(
        id: id, orderID: orderID, delegationID: taskID, persona: .senapati, kind: .plan, title: "Rename the module", context: "It clashes.",
        steps: [PlanStep(title: "Rename"), PlanStep(title: "Fix the imports")], askedAt: start.addingTimeInterval(40))
}

extension OpenPage {
    fileprivate var dialogButtons: String {
        get async throws { try await string("[...document.querySelectorAll('#scrim .dialog footer button')].map((b) => b.textContent).join('|')") }
    }

    /// Every button in the card room that cannot be used, checked as the King meets it: it is still reached by Tab
    /// and by the pointer, it says why in its name, and its reason is shown above it when the focus comes to it and
    /// when the pointer rests on it. Returns what is wrong, one line each, and how many buttons were off.
    fileprivate func offButtonProblems() async throws -> (problems: [String], off: Int) {
        let result =
            try await run(
                """
                const problems = [];
                const tip = () => ($('#tip') && !$('#tip').hidden ? $('#tip') : null);
                const wait = (ms) => new Promise((done) => setTimeout(done, ms));
                const keys = [...document.querySelectorAll('#card-room button')].filter((b) => b.checkVisibility()).map((b) => b.dataset.key || b.id);
                // Taking the focus can draw the card again (its keys move to the question it is on): each button is found afresh by its key.
                const find = (key) => withKey(key, $('#card-room')) || document.getElementById(key);
                let off = 0;
                for (const key of keys) {
                  let b = find(key);
                  const name = `${b.dataset.key || b.id || b.className}: ${(b.getAttribute('aria-label') || b.textContent).trim()}`;
                  if (b.disabled) { problems.push(`${name} is disabled and says no reason`); continue; }
                  if (b.getAttribute('aria-disabled') !== 'true') continue;
                  off += 1;
                  const why = b.dataset.tip || '';
                  if (!why || b.dataset.off === undefined) { problems.push(`${name} is off with no reason`); continue; }
                  if (!(b.getAttribute('aria-label') || b.textContent).includes(why)) problems.push(`${name} does not say "${why}" aloud`);
                  // The keyboard's focus.
                  usesKeys = true;
                  b.focus();
                  await wait(50);
                  b = find(key);
                  const shown = tip();
                  if (document.activeElement !== b) problems.push(`${name} cannot take the focus`);
                  else if (!shown || shown.textContent !== why) problems.push(`${name}: focus shows "${shown?.textContent ?? 'nothing'}", not "${why}"`);
                  else {
                    const box = b.getBoundingClientRect();
                    const room = box.top - $('#app').getBoundingClientRect().top;
                    if (room >= shown.offsetHeight + 16 && shown.getBoundingClientRect().bottom > box.top) problems.push(`${name}: its reason is not above it`);
                  }
                  b.blur();
                  document.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }));
                  // The pointer, resting on it.
                  await wait(50);
                  b = find(key);
                  b.dispatchEvent(new PointerEvent('pointerover', { bubbles: true }));
                  await wait(650);
                  if (tip()?.textContent !== why) problems.push(`${name}: the pointer shows "${tip()?.textContent ?? 'nothing'}", not "${why}"`);
                  document.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }));
                }
                return JSON.stringify({ problems, off });
                """) as? String ?? "{}"
        struct Found: Decodable {
            let problems: [String]
            let off: Int
        }
        let found = try JSONDecoder().decode(Found.self, from: Data(result.utf8))
        return (found.problems, found.off)
    }
}

@Suite(.serialized) @MainActor struct CardGuardTests {
    // MARK: C12, closing a card with choices not yet sent

    @Test func closingACardWithUnsentChoicesAsksToSendDropOrStay() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(choice("q1")))
        #expect(try await page.string("ui.card") == "a")

        // Nothing chosen yet: the card closes as it always did.
        try await page.press(".card-top [data-action=closeCard]")
        #expect(try await page.bool("ui.card === null && !ui.dialog"))

        // Chosen and not sent: closing asks first, and the card stays until the King says.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|0|1']")
        try await page.press(".card-top [data-action=closeCard]")
        #expect(try await page.string("ui.dialog?.kind") == "unsentChoices")
        #expect(try await page.text("#dialog-title") == "Send what you chose?")
        #expect(
            try await page.text("#dialog-text")
                == "You chose on this card but have not sent it, and SENAPATI is still waiting for your answer. Send it now, drop what you chose, or stay on the card.")
        #expect(try await page.dialogButtons == "Stay on the card|Drop and close|Send and close")
        #expect(try await page.string("document.activeElement.textContent") == "Stay on the card")
        #expect(try await page.string("ui.card") == "a")

        // Stay: the card and what was chosen on it are as they were.
        try await page.press("#scrim [data-action=cancel]")
        #expect(try await page.bool("ui.card === 'a' && !ui.dialog"))
        #expect(try await page.number("ui.answers.q1.picks[0]") == 1)

        // Escape asks the same, and a second Escape stays.
        try await page.run("escapeKey(); draw()")
        #expect(try await page.string("ui.dialog?.kind") == "unsentChoices")
        try await page.run("escapeKey(); draw()")
        #expect(try await page.bool("ui.card === 'a' && !ui.dialog"))

        // Send and close with a question still unanswered: nothing goes, the card stays and says why.
        try await page.press(".card-top [data-action=closeCard]")
        try await page.press("#scrim [data-action=confirm]")
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text("#card-ask .decision [role=alert]") == "Question 2 has no answer yet.")
        #expect(await !page.court.commands.contains { if case .answerQuestion = $0 { true } else { false } })

        // With every question answered, Send and close sends it and closes the card.
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|1|0']")
        try await page.press(".card-top [data-action=closeCard]")
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(
            .answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 1), QuestionChoice(option: 0)], verdict: nil, note: nil))
        #expect(try await page.bool("ui.card === null && !ui.dialog"))
    }

    @Test func droppingUnsentChoicesClosesTheCardAndForgetsThem() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(choice("q1")))

        // Own words count as a choice too.
        try await page.press("#card-ask [data-action=pickOther][data-value='q1|1']")
        try await page.run("const box = $('[data-other=\"q1|1\"]'); box.value = 'Only on main'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press(".card-top [data-action=closeCard]")
        #expect(try await page.string("ui.dialog?.kind") == "unsentChoices")
        try await page.press("#scrim [data-action=dropChoices]")
        #expect(try await page.bool("ui.card === null && !ui.dialog"))
        #expect(try await page.bool("ui.answers.q1 === undefined"))
        #expect(await !page.court.commands.contains { if case .answerQuestion = $0 { true } else { false } })

        // Reopened, the card is as SENAPATI set it: nothing of the King's is left on it.
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-ask .count") == "1 of 2 chosen, 1 as the member set it, 0 changed")

        // Set aside for later keeps what is chosen with it, so it asks nothing.
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|0|1']")
        try await page.press("#card-ask [data-action=putAside]")
        #expect(try await page.bool("ui.card === null && !ui.dialog"))
        #expect(try await page.number("ui.answers.q1.picks[0]") == 1)
    }

    // MARK: C13, a card its member withdrew

    @Test func aWithdrawnCardStaysEndedWithWhoseItWasAndWhyUntilDismissed() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(choice("q1")))
        #expect(try await page.bool("$('#card-ask .decision[data-question=q1]')"))

        // Withdrawn while it waited: it stays on the card, dimmed and marked ended, with whose it was and why.
        let why = "The task was stopped before the King answered."
        try await page.say(.questionChanged(choice("q1", .withdrawn, because: why)))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.bool("!$('#card-ask .decision[data-question=q1]')"))
        #expect(try await page.text("#card-ask .decision.ended .kind") == "Ended")
        #expect(try await page.text("#card-ask .decision.ended .decision-top b") == "SENAPATI")
        #expect(try await page.text("#card-ask .decision.ended .decision-top .mute") == "withdrew this question")
        #expect(try await page.text("#card-ask .decision.ended h3") == "How to install")
        #expect(try await page.text("#card-ask .decision.ended .ended-why") == why)
        #expect(try await page.number("getComputedStyle($('#card-ask .decision.ended h3')).opacity") < 1)
        #expect(try await page.number("getComputedStyle($('#card-ask .decision.ended [data-action=dismissEnded]')).opacity") == 1)
        // It is not an ask with nothing to press: Dismiss is there.
        #expect(try await page.bool("!$('#card-ask .broken')"))

        // Closed, the card's ended card waits in the list instead, until it is dismissed.
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.text("#lines .ended-row [data-action=openEnded]") == "Ended SENAPATI How to install")
        try await page.press("#lines .ended-row [data-action=openEnded]")
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.bool("$('#card-ask .decision.ended')"))

        // Dismissed, it is gone from the card and from the list.
        try await page.press("#card-ask .decision.ended [data-action=dismissEnded]")
        #expect(try await page.bool("!$('#card-ask .decision.ended')"))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.bool("!$('#lines .ended-row')"))

        // From the list, Dismiss puts it away as well.
        try await page.say(.questionChanged(choice("q2")))
        try await page.say(.questionChanged(choice("q2", .withdrawn, because: why)))
        try await page.run("ACTIONS.closeCard(); draw()")
        try await page.press("#lines .ended-row [data-action=dismissEnded]")
        #expect(try await page.bool("!$('#lines .ended-row')"))
    }

    @Test func aCardAskedAgainOrWithdrawnBeforeTheWindowSawItLeavesNoEndedCard() async throws {
        let page = try await OpenPage()
        // Withdrawn before this launch: part of the record, not something to dismiss.
        var past = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        past.questions = [choice("q0", .withdrawn, because: "The task had ended when the app reopened.")]
        try await page.say(snapshot([past]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.bool("!$('#card-ask .decision.ended')"))

        // Withdrawn before the window ever showed it open: there was no card to keep.
        try await page.say(
            .orderChanged(order("b", "Test it")),
            .questionChanged(choice("qb", of: "b", task: "t2", .withdrawn, because: "The task ended before the King answered.")))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.bool("!$('#lines .ended-row')"))
        try await page.run("ACTIONS.openCard('a'); draw()")

        // Asked again: the new card stands where the old one was, and the old one is not kept as ended.
        try await page.say(.questionChanged(choice("q1")))
        try await page.say(
            .questionChanged(choice("q1", .withdrawn, because: "SENAPATI asked again.")),
            .questionChanged(choice("q2")))
        #expect(try await page.bool("$('#card-ask .decision[data-question=q2]')"))
        #expect(try await page.bool("!$('#card-ask .decision.ended')"))
    }

    // MARK: E7, why a button cannot be used

    @Test func everyCardButtonThatIsOffSaysWhyAboveItOnHoverAndOnFocus() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a"), task("t2", of: "a")])
        try await page.say(snapshot([record]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(choice("q1")), .questionChanged(plan("p1", task: "t2")))
        try await page.run("ACTIONS.openCard('a'); draw()")

        // The reply box is empty: Give is off, and pressing it only says why.
        #expect(try await page.bool("$('#reply-send').getAttribute('aria-disabled') === 'true'"))
        try await page.press("#reply-send")
        try await waitUntil("the reason told aloud") { try await page.bool("$('#live').textContent === 'Write something in the box first.'") }
        do {
            let (problems, off) = try await page.offButtonProblems()
            #expect(problems == [])
            #expect(off == 1)
        }

        // Both answers sent: every tile and button that answers is off until the court takes them.
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|1|0']")
        try await page.press("#card-ask [data-action=sendAnswer]")
        try await page.press("#card-ask [data-action=judgePlan][data-value='p1|approve']")
        try await page.waitForCommand(.answerQuestion(questionID: "p1", choices: [], verdict: .approve, note: nil))
        #expect(try await page.string("$('#card-ask [data-action=sendAnswer]').dataset.tip") == "Your answer is on its way to SENAPATI.")
        do {
            let (problems, off) = try await page.offButtonProblems()
            #expect(problems == [])
            // Six tiles and Send on the choice card, three answers on the plan, and Give.
            #expect(off == 11)
        }
        // An off button does nothing when pressed.
        let before = await page.court.commands.count
        try await page.press("#card-ask [data-action=judgePlan][data-value='p1|abandon']")
        #expect(await page.court.commands.count == before)

        // A Merge card the King has said to merge: its buttons are off, and say why.
        let outcome = "The work is recorded as commit abc1234 on branch mantri/task-t9 and waits on a Merge card."
        let done = OrderRecord(order: order("b", "Greet the King", .reported), delegations: [task("t9", of: "b", .completed, outcome: outcome)])
        let merge = WaitingMerge(
            delegationID: "t9", orderID: "b", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Added hello.", workspacePath: "/work/almanac", branch: "mantri/task-t9", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 3, removed: 1)], checked: [], createdAt: start)
        try await page.say(snapshot([record, done], merges: [merge]))
        try await page.run("ACTIONS.openMerge('t9'); draw()")
        try await page.press("#card-foot [data-action=mergeWork]")
        try await page.waitForCommand(.mergeWork(delegationID: "t9"))
        #expect(try await page.string("$('#card-foot [data-action=discardWork]').dataset.tip") == "It is being merged.")
        do {
            let (problems, off) = try await page.offButtonProblems()
            #expect(problems == [])
            #expect(off >= 2)
        }
    }

    // MARK: E8, a card too long to lay out

    @Test func aCardTooLongToLayOutOrThatFailsToBeIsShownAsPlainText() async throws {
        let page = try await OpenPage()
        let long = String(repeating: "A **long** line of the report.\n", count: 7000)
        let report = Report(id: "r-a", orderID: "a", text: long, createdAt: start.addingTimeInterval(60))
        try await page.say(snapshot([OrderRecord(order: order("a", "Build it", .reported), delegations: [task("t1", of: "a", .completed)], report: report)]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-body .plain-why") == "This is too long to lay out, so it is shown as plain text.")
        #expect(try await page.string("$('#card-body .plain-words').textContent") == long)
        #expect(try await page.bool("!$('#card-body .prose b')"))

        // A short one is laid out as ever.
        let short = Report(id: "r-b", orderID: "b", text: "It is **done**.", createdAt: start.addingTimeInterval(60))
        try await page.say(
            snapshot([
                OrderRecord(order: order("a", "Build it", .reported), delegations: [task("t1", of: "a", .completed)], report: report),
                OrderRecord(order: order("b", "Test it", .reported), delegations: [task("t2", of: "b", .completed)], report: short),
            ]))
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.text("#card-body .prose b") == "done")
        #expect(try await page.bool("!$('#card-body .plain-why')"))

        // One that fails to be laid out is shown as plain text too, with a note saying so.
        try await page.run("reportBody = () => { throw new Error('a part it cannot read') }; draw()")
        #expect(try await page.text("#card-body .plain-why") == "This could not be laid out, so it is shown as plain text.")
        #expect(try await page.string("$('#card-body .plain-words').textContent") == "It is **done**.")
    }

    @Test func aQuestionWhoseWordsAreTooLongToLayOutStillHasItsTiles() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        let context = String(repeating: "Some *context* for the question.\n", count: 7000)
        try await page.say(.questionChanged(choice("q1", context: context)))
        #expect(try await page.text("#card-ask .decision .plain-why") == "This is too long to lay out, so it is shown as plain text.")
        #expect(try await page.string("$('#card-ask .decision .plain-words').textContent") == context)
        #expect(try await page.number("document.querySelectorAll('#card-ask .decision [data-action=pickOption]').length") == 4)
    }

    @Test func everyWordOnACardTooLongToLayOutOrThatFailsToBeIsShownAsPlainText() async throws {
        let page = try await OpenPage()
        let long = String(repeating: "A **long** line of the work.\n", count: 7500)
        let tooLong = "This is too long to lay out, so it is shown as plain text."
        func plainWords(_ part: String) async throws -> String {
            try await page.string("$('\(part) .plain-words')?.textContent ?? ''")
        }
        // A running order: MANTRI's newest word, and a task's result under the court's work.
        let said = Activity(id: "s1", orderID: "a", persona: .mantri, kind: .said, text: long, at: start)
        var handedBack = task("t2", of: "a", .completed)
        handedBack.result = long
        let running = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a"), handedBack], activity: [said])
        try await page.say(snapshot([running]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-body .plain-why") == tooLong)
        #expect(try await plainWords("#card-body") == long)
        #expect(try await page.bool("!$('#card-body .prose b')"))
        #expect(try await page.text("#card-tasks .plain-why") == tooLong)
        #expect(try await plainWords("#card-tasks") == long)

        // A Merge card's Why.
        let done = OrderRecord(order: order("b", "Greet the King", .reported), delegations: [task("t9", of: "b", .completed)])
        let merge = WaitingMerge(
            delegationID: "t9", orderID: "b", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: long, workspacePath: "/work/almanac", branch: "mantri/task-t9", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 3, removed: 1)], checked: [], createdAt: start)
        try await page.say(snapshot([running, done], merges: [merge]))
        try await page.run("ACTIONS.openMerge('t9'); draw()")
        #expect(try await page.text("#card-body .merge-part .plain-why") == tooLong)
        #expect(try await plainWords("#card-body .merge-part") == long)

        // A note on work merged on its own: its Why is the task's result.
        var delivered = task("t5", of: "c", .completed)
        delivered.result = long
        delivered.delivery = Delivery(
            way: .merged, byKing: false, workspacePath: "/work/almanac", branch: "mantri/task-t5", commit: "def5678",
            files: [ChangedFile(path: "flag.swift", added: 2, removed: 0)], checked: [], at: start)
        let merged = OrderRecord(order: order("c", "Add a flag", .reported), delegations: [delivered])
        try await page.say(snapshot([running, merged]))
        try await page.run("ACTIONS.openDelivery('t5'); draw()")
        #expect(try await page.text("#card-head .kind") == "Note")
        #expect(try await page.text("#card-body .merge-part .plain-why") == tooLong)
        #expect(try await plainWords("#card-body .merge-part") == long)

        // MANTRI's word that fails to be laid out is still there to read, with a note saying so.
        let shortSaid = Activity(id: "s2", orderID: "a", persona: .mantri, kind: .said, text: "It is **nearly** done.", at: start.addingTimeInterval(5))
        let saidAgain = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a"), handedBack], activity: [said, shortSaid])
        try await page.say(snapshot([saidAgain]))
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-body .prose b") == "nearly")
        try await page.run("markdown = () => { throw new Error('a part it cannot read') }; draw()")
        #expect(try await page.text("#card-body .plain-why") == "This could not be laid out, so it is shown as plain text.")
        #expect(try await plainWords("#card-body") == "It is **nearly** done.")
    }

    @Test func wordsPutInTheOrderBoxOverUnsentChoicesLeaveTheFocusInTheQuestion() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot([OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(choice("q1")))
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|0|1']")
        // The court behind a dialog is inert, so the order box cannot take the focus from the question.
        try await page.run("putInOrderBox('Count the moons'); draw()")
        #expect(try await page.string("ui.dialog?.kind") == "unsentChoices")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await page.bool("!!document.activeElement.closest('#scrim')"))
        // The words wait in the box for when the King has answered.
        #expect(try await page.string("ui.draft") == "Count the moons")
    }

    @Test func aNumberKeyOnACardAlreadyAnsweredSaysWhyNothingHappens() async throws {
        let page = try await OpenPage()
        let onItsWay = "$('#live').textContent === 'Your answer is on its way to SENAPATI.'"
        try await page.say(
            snapshot([
                OrderRecord(order: order("a", "Build it"), delegations: [task("t2", of: "a")]),
                OrderRecord(order: order("b", "Test it"), delegations: [task("t3", of: "b")]),
            ]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(plan("p1", task: "t2")), .questionChanged(choice("q1", of: "b", task: "t3")))

        // A plan answered: its number keys say why they do nothing.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-ask [data-action=judgePlan][data-value='p1|approve']")
        try await page.waitForCommand(.answerQuestion(questionID: "p1", choices: [], verdict: .approve, note: nil))
        try await page.run("$('#live').textContent = ''; numberKey(3); draw()")
        try await waitUntil("the reason told aloud") { try await page.bool(onItsWay) }

        // A choice card sent: its number keys and ⌘Return say the same.
        try await page.run("ACTIONS.openCard('b'); draw()")
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|1|0']")
        try await page.press("#card-ask [data-action=sendAnswer]")
        try await page.waitForCommand(
            .answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 0), QuestionChoice(option: 0)], verdict: nil, note: nil))
        try await page.run("$('#live').textContent = ''; numberKey(1); draw()")
        try await waitUntil("the reason told aloud") { try await page.bool(onItsWay) }
        try await page.run("$('#live').textContent = ''; sendChoices(activeQuestion(recordOf('b'))); draw()")
        try await waitUntil("the reason told aloud") { try await page.bool(onItsWay) }
    }
}

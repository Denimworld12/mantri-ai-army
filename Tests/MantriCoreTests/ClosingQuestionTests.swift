import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// MANTRI's report on the King's order to copy callynix-leads, as it ended (the owner's records, 2026-12-17).
let reportEndingOnAGoAhead = """
    My King, `callynix-leads` is now on your machine, but it's in the folder **`callynix-leads-repo/`**, not `callynix-leads/`. The clone tool refused to overwrite the old empty folder of that name.

    - **Repo:** github.com/callynixai/callynix-leads (private), `main` branch, with full history
    - Nothing was changed, installed or run.

    **To use the proper name**, run this in your terminal. It deletes the old empty folder, which holds only `.DS_Store` files:
    ```
    cd /Users/nikhil/Developer/Closet/Projects && rm -rf callynix-leads && mv callynix-leads-repo callynix-leads
    ```

    **Please confirm this is the right repo.** GitHub describes it as an "internal org/lead-gen tool: team tasks, schedules, and opt-in lead outreach". The Denimworld12 account was not checked.

    **Next step:** tell me to go ahead and ACHARYA will review this code as planned.
    """

/// MANTRI's answer to "is that done", the King's next order.
let answerEndingOnSayGo = """
    My King, the copy is done, but the review hasn't started yet.

    **Not done yet:**
    1. **The rename.** You'd need to run this yourself:
       ```
       mv callynix-leads-repo callynix-leads
       ```
    2. **The code review.** I'm waiting for your go-ahead. GitHub describes this repo as "team tasks", so please confirm it's the lead finder you meant.

    Say "go" and ACHARYA will start reviewing the code.
    """

@Suite struct ClosingQuestionTests {
    @Test func aReportThatEndsOnAGoAheadAsksForItAndForTheConfirmationBeforeIt() throws {
        let asks = try #require(ClosingQuestion.of(reportEndingOnAGoAhead))
        #expect(asks.hasPrefix("Please confirm this is the right repo."))
        #expect(asks.hasSuffix("Next step: tell me to go ahead and ACHARYA will review this code as planned."))
        // The command before it is not part of the question.
        #expect(!asks.contains("rm -rf"))
    }

    @Test func anAnswerThatEndsOnSayGoAsksForIt() throws {
        let asks = try #require(ClosingQuestion.of(answerEndingOnSayGo))
        #expect(asks.hasPrefix("The code review. I'm waiting for your go-ahead."))
        #expect(asks.hasSuffix("Say \"go\" and ACHARYA will start reviewing the code."))
    }

    @Test(arguments: [
        "Shall I start on the README?",
        "Do you want me to add the tests too?",
        "I can do either. Let me know which you prefer.",
        "It is ready. Should I merge it, or wait for your review?",
    ])
    func aLastParagraphThatAsksIsTheQuestion(text: String) {
        #expect(ClosingQuestion.of("My King, the work is done.\n\n\(text)") == text)
    }

    @Test(arguments: [
        "My King, the flag is added and the tests pass.",
        "Done. See https://example.com/page?id=4 for the docs.",
        "Is it done? Yes.\n\nThe flag is added.",
        "What should change?\n\n```\nwhy?\n```",
        "Done. I added the flag and the tests pass.\n\nLet me know if you have any questions.",
        "Done.\n\nWhy did the build fail? The token had expired, so I renewed it.",
        "The README is written.\n\nAnything else?",
        "The page is up.\n\nLet me know what you think.",
        "Done.\n\nWould you like me to do anything else?",
        "Done.\n\nDo you have any other questions?",
        "Done.\n\nIs there anything else I can help with?",
        "Done.\n\nWould you like me to do anything else?\n\nLet me know what you think.",
        "",
    ])
    func aReportThatEndsOnNoQuestionAsksNothing(text: String) {
        #expect(ClosingQuestion.of(text) == nil)
    }

    @Test(arguments: [
        ("Shall I open the PR?\n\nWould you like me to do anything else?", "Shall I open the PR?"),
        ("Shall I open the PR?\n\nLet me know if you have any questions.", "Shall I open the PR?"),
        ("Please confirm this is the right repo.\n\nAnything else?\n\nHope this helps.", "Please confirm this is the right repo."),
        ("Should I delete anything else?", "Should I delete anything else?"),
    ])
    func aRealQuestionIsNotLostToASignOffAfterIt(text: String, question: String) {
        #expect(ClosingQuestion.of("My King, the work is done.\n\n\(text)") == question)
    }

    @Test(arguments: [
        (reportEndingOnAGoAhead, true),
        (answerEndingOnSayGo, true),
        ("Shall I start on the README?", true),
        ("Do you want me to add the tests too?", true),
        ("Is this the repo you meant?", true),
        ("Which one should ACHARYA review, callynix-leads or callynix-web?", false),
        ("I can do either. Let me know which you prefer.", false),
        ("It is ready. Should I merge it, or wait for your review?", false),
        ("What should the new folder be called?", false),
        ("Shall I go on?\n\nOr which part should come first?", false),
        ("Should I update the README with what changed?", true),
        ("Do you want me to open a PR when the review is done?", true),
        ("Shall I also add tests for how the parser handles empty input?", true),
        ("And where should the new folder go?", false),
        ("Please confirm this is the right repo, and tell me if you need anything else.", true),
        // Go ahead only for the known go-ahead forms, after an address or a small opening word.
        ("My King, shall I go ahead?", true),
        ("So, should I open the PR now?", true),
        ("Is it OK to delete the old folder?", true),
        ("My King, is this the repo you meant?", true),
        ("Would you like me to start the review?", true),
        ("My King, which branch should I use?", false),
        ("If that is fine, which repo should I clone?", false),
        ("Before I start, where should the new folder go?", false),
        ("Should I proceed, and what should the folder be called?", false),
        ("Can you tell me which branch to use?", false),
        ("Is the build green on your side?", false),
        ("Do you know where the old folder went?", false),
        ("Should I delete anything else?", false),
    ])
    func onlyAQuestionAYesOrNoAnswersGetsGoAheadAndNo(text: String, isYesNo: Bool) throws {
        let asking = try #require(ClosingQuestion.reading("My King, the work is done.\n\n\(text)"))
        #expect(asking.isYesNo == isYesNo)
        #expect(Report(id: "r", orderID: "o", text: text, createdAt: Date()).asksYesNo == isYesNo)
    }

    @Test func onlyTheLastTwoParagraphsThatAskAreTakenAndALongQuestionIsCut() throws {
        let three = "Shall I go on?\n\nOr should I stop?\n\nOr do you want both?"
        #expect(ClosingQuestion.of(three) == "Or should I stop? Or do you want both?")
        let long = try #require(ClosingQuestion.of(String(repeating: "word ", count: 200) + "ok?"))
        #expect(long.count == ClosingQuestion.lengthLimit)
        #expect(long.hasSuffix("…"))
    }

    @Test func theQuestionGoesWithTheReportToTheWindowAndIsNeverReadBack() throws {
        let report = Report(id: "r", orderID: "o", text: answerEndingOnSayGo, createdAt: Date(timeIntervalSince1970: 1000))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any]
        #expect(json?["asks"] as? String == report.asks)
        #expect(json?["asksYesNo"] as? Bool == true)
        #expect(try JSONDecoder().decode(Report.self, from: JSONEncoder().encode(report)) == report)
        let plain = Report(id: "r", orderID: "o", text: "Done.", createdAt: Date(timeIntervalSince1970: 1000))
        let plainJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]
        #expect(plainJSON?.keys.sorted() == ["createdAt", "id", "orderID", "text"])
    }

    @Test func theNotificationOfAReportThatAsksSaysTheQuestion() async throws {
        let notifier = FakeNotifier()
        let mantri = PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator)
        let order = Order(id: "o", text: "Put callynix-leads in local", workspacePath: "/work", status: .reported, createdAt: Date())
        let asking = Report(id: "r1", orderID: "o", text: reportEndingOnAGoAhead, createdAt: Date())
        let telling = Report(id: "r2", orderID: "o", text: "My King, it is **done**.", createdAt: Date())
        #expect(await Dispatch(poster: notifier).deliver(asking, for: order, from: mantri))
        #expect(await Dispatch(poster: notifier).deliver(telling, for: order, from: mantri))
        let posted = notifier.posted
        #expect(posted.first?.title == "MANTRI asks you")
        #expect(posted.first?.body.hasPrefix("“Please confirm this is the right repo.") == true)
        #expect(posted.first?.body.hasSuffix("” Open it to answer.") == true)
        #expect(posted.last == FakeNotifier.Posted(title: "Report from MANTRI", body: "My King, it is done."))
    }
}

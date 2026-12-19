import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What DOOT's notifications say: each title what its card asks of the King,
/// and for which folder; each body what about.
struct NotificationWordsTests {
    private let notifier = FakeNotifier()
    private var dispatch: Dispatch { Dispatch(poster: notifier) }
    private let at = Date(timeIntervalSince1970: 1_790_000_000)
    private let mantri = PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator)

    private func order(_ text: String = "Add a flag", in folder: String = "/work/almanac") -> Order {
        Order(id: "o1", text: text, workspacePath: folder, status: .running, createdAt: at)
    }

    @Test func eachSaysWhatItsCardAsksAndForWhichFolder() async throws {
        #expect(await dispatch.deliver(Report(id: "r1", orderID: "o1", text: "My King, **done**.", createdAt: at), for: order(), from: mantri))
        #expect(await dispatch.deliverFailure(of: order("Ship it"), reason: "API Error: overloaded"))
        let choice = CourtQuestion(
            id: "q1", orderID: "o1", delegationID: "t1", persona: .senapati, kind: .choice, title: "Which manager",
            items: [QuestionItem(prompt: "Which?", options: [QuestionOption(label: "npm"), QuestionOption(label: "pnpm")])], askedAt: at)
        #expect(await dispatch.deliverQuestion(choice, from: "SENAPATI", in: "/work/almanac"))
        let several = CourtQuestion(
            id: "q2", orderID: "o1", delegationID: "t1", persona: .senapati, kind: .choice, title: "Setup",
            items: Array(repeating: QuestionItem(prompt: "Which?", options: [QuestionOption(label: "A")]), count: 3), askedAt: at)
        #expect(await dispatch.deliverQuestion(several, from: "SENAPATI", in: "/work/almanac/"))
        let plan = CourtQuestion(
            id: "p1", orderID: "o1", delegationID: "t1", persona: .acharya, kind: .plan, title: "Rename the module",
            steps: [PlanStep(title: "Rename")], askedAt: at)
        #expect(await dispatch.deliverQuestion(plan, from: "ACHARYA", in: "/work/almanac"))
        let merge = WaitingMerge(
            delegationID: "t1", orderID: "o1", persona: .senapati, summary: "Add the flag", orderText: "Add a flag", why: "Done.",
            workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "a.txt", added: 1, removed: 0), ChangedFile(path: "b.txt", added: 2, removed: 1)], createdAt: at)
        #expect(await dispatch.deliverMerge(merge, from: "SENAPATI"))

        #expect(
            notifier.posted == [
                .init(title: "Report to read · almanac", body: "MANTRI: My King, \(TestSupport.readAsPlain("**done**"))."),
                .init(title: "Order failed · almanac", body: "“Ship it”: API Error: overloaded"),
                .init(title: "Decision needed · almanac", body: "SENAPATI asks “Which manager”: choose an answer on its card."),
                .init(title: "Decision needed · almanac", body: "SENAPATI asks “Setup”: 3 questions to answer on its card."),
                .init(
                    title: "Plan to approve · almanac",
                    body: "ACHARYA proposes “Rename the module”. Approve it, send it back or let it go on its card."),
                .init(
                    title: "Ready to merge · almanac",
                    body: "SENAPATI's work on “Add the flag” changes 2 files. Merge or discard it on its card."),
            ])
        // A click on any of them opens the order it is about.
        #expect(notifier.orderIDs == Array(repeating: "o1", count: 6))
    }

    @Test func aFolderWithNoNameLeavesTheTitleToTheAsk() {
        #expect(Dispatch.title("Order failed", in: "/") == "Order failed")
        #expect(Dispatch.title("Order failed", in: "") == "Order failed")
        #expect(Dispatch.title("Ready to merge", in: "/Users/king/My App") == "Ready to merge · My App")
    }

    @Test func withNowhereToPostNothingIsPosted() async {
        let nowhere = Dispatch(poster: nil)
        #expect(await !nowhere.deliverFailure(of: order(), reason: "No."))
    }
}

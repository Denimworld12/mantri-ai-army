import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The `mantri-court` CLI asks the King in its terminal. When the input
/// ends before an answer (Ctrl-D, a closed pipe), it must not ask forever:
/// the member is told nobody can answer, as with no terminal at all.
struct TerminalAnswerTests {
    private static func question(_ kind: QuestionKind, withDefault: Bool = false) -> CourtQuestion {
        CourtQuestion(
            id: "q-1", orderID: "o-1", delegationID: "d-1", persona: .senapati, kind: kind, title: "How to install",
            items: kind == .plan ? [] : [QuestionItem(prompt: "Which?", options: [
                QuestionOption(label: "npm", isDefault: withDefault), QuestionOption(label: "pnpm")])],
            steps: kind == .plan ? [PlanStep(title: "Rename")] : [], askedAt: Date())
    }

    /// Answers `question` from `lines`, then input ends. If it reads again
    /// after the end, that is recorded and a line that ends the asking is
    /// typed, so a broken loop fails the test instead of hanging it.
    private static func answer(_ question: CourtQuestion, _ lines: [String]) -> (CourtCommand, keptAsking: Bool, notices: [String]) {
        var left = lines[...]
        var ended = false
        var keptAsking = false
        var notices: [String] = []
        let command = TerminalAnswer.answer(
            question, who: "SENAPATI", inTerminal: true,
            readLine: {
                if let line = left.popFirst() { return line }
                if !ended { ended = true; return nil }
                keptAsking = true
                return question.kind == .plan ? "a" : "1"
            },
            prompt: { _ in }, notice: { notices.append($0) })
        return (command, keptAsking, notices)
    }

    private static func parts(_ command: CourtCommand) -> (choices: [QuestionChoice], verdict: PlanVerdict?, note: String?)? {
        guard case .answerQuestion(_, let choices, let verdict, let note) = command else { return nil }
        return (choices, verdict, note)
    }

    @Test(arguments: [
        (QuestionKind.plan, [String]()), (.plan, ["?", "c"]), (.choice, []), (.choice, ["", "9"]),
    ])
    func inputThatEndsTellsTheMemberNobodyCanAnswer(kind: QuestionKind, lines: [String]) throws {
        let (command, keptAsking, notices) = Self.answer(Self.question(kind), lines)
        #expect(!keptAsking, "kept asking after input ended")
        let answer = try #require(Self.parts(command))
        #expect(notices == ["input ended before an answer; SENAPATI is told so"])
        if kind == .plan {
            #expect(answer.verdict == .critique)
            #expect(answer.note?.hasPrefix(TerminalAnswer.away) == true)
        } else {
            #expect(answer.choices.count == 1)
            #expect(answer.choices[0].other?.hasPrefix(TerminalAnswer.away) == true)
        }
    }

    @Test func linesTypedBeforeTheEndStillAnswer() throws {
        let plan = try #require(Self.parts(Self.answer(Self.question(.plan), ["c", "Smaller steps"]).0))
        #expect(plan.verdict == .critique && plan.note == "Smaller steps")
        let choice = try #require(Self.parts(Self.answer(Self.question(.choice, withDefault: true), [""]).0))
        #expect(choice.choices == [QuestionChoice(option: 0)])
    }
}

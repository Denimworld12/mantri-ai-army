import CourtContract
import Foundation

/// The King's answer to a court member's question, read line by line from a
/// terminal (the `mantri-court` CLI). With nobody to ask, either because
/// there is no terminal or because its input has ended, the member is told
/// so and takes its own default, or for a plan does only what is safe.
public enum TerminalAnswer {
    public static let away = "The King cannot answer from here: the court runs in a terminal with nobody to ask."

    /// - Parameters:
    ///   - readLine: the next line typed, or `nil` once input has ended.
    ///   - prompt: shows a prompt before a line is read.
    ///   - notice: says why no answer was read.
    public static func answer(
        _ question: CourtQuestion, who: String, inTerminal: Bool,
        readLine: () -> String?, prompt: (String) -> Void, notice: (String) -> Void
    ) -> CourtCommand {
        guard inTerminal else {
            notice("no terminal to answer in; \(who) is told so")
            return unanswered(question)
        }
        /// The trimmed line, or `nil` once input has ended.
        func ask(_ text: String) -> String? {
            prompt(text)
            return readLine()?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func ended() -> CourtCommand {
            notice("input ended before an answer; \(who) is told so")
            return unanswered(question)
        }
        if question.kind == .plan {
            while true {
                guard let words = ask("Approve (a), send back with changes (c) or let it go (x)?") else { return ended() }
                switch words.lowercased() {
                case "a": return .answerQuestion(questionID: question.id, choices: [], verdict: .approve, note: nil)
                case "x": return .answerQuestion(questionID: question.id, choices: [], verdict: .abandon, note: nil)
                case "c":
                    guard let change = ask("What should change?") else { return ended() }
                    if !change.isEmpty { return .answerQuestion(questionID: question.id, choices: [], verdict: .critique, note: change) }
                default: continue
                }
            }
        }
        var choices: [QuestionChoice] = []
        for (number, item) in question.items.enumerated() {
            let fallback = item.defaultIndex.map { " (Return for \($0 + 1))" } ?? ""
            while true {
                guard let words = ask("Answer \(number + 1): an option's number, or your own words\(fallback):") else { return ended() }
                if words.isEmpty, let index = item.defaultIndex { choices.append(QuestionChoice(option: index)); break }
                if let index = Int(words), item.options.indices.contains(index - 1) { choices.append(QuestionChoice(option: index - 1)); break }
                if !words.isEmpty, Int(words) == nil { choices.append(QuestionChoice(other: words)); break }
            }
        }
        return .answerQuestion(questionID: question.id, choices: choices, verdict: nil, note: nil)
    }

    /// The answer when nobody can give one.
    static func unanswered(_ question: CourtQuestion) -> CourtCommand {
        if question.kind == .plan {
            return .answerQuestion(
                questionID: question.id, choices: [], verdict: .critique,
                note: away + " Do only what is safe and easy to undo, and say in your report what was left for the King.")
        }
        return .answerQuestion(
            questionID: question.id, choices: question.items.map { _ in QuestionChoice(other: away + " Take your default, or your recommendation, and say so.") },
            verdict: nil, note: nil)
    }
}

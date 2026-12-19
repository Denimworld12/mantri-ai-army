import CourtContract
import Foundation

/// The court's own tools: the typed actions a persona's session may ask the
/// app to carry out. They are the app's, not the model runtime's. A session
/// asks; the core does the work and answers.
///
/// Which persona is offered which tool is written in `court.json`.
enum CourtTool: String, Sendable, CaseIterable, Codable {
    /// MANTRI gives a piece of work to a court member, who works on it in a
    /// session of their own. Returns at once with a task id.
    case delegate
    /// MANTRI asks what is running.
    case courtStatus = "court_status"
    /// MANTRI sends a running task a new instruction.
    case steer
    /// A court member hands their result back.
    case report
    /// A court member asks the King one or more questions with options, and
    /// waits for the answer. The King answers on the task's card.
    case ask
    /// A court member proposes a plan of steps to the King, and waits for
    /// the King to approve, critique or abandon it.
    case propose
    /// A court member asks the King to have the app run one GitHub action
    /// (list, view, clone or create a repository). Nothing is run before the
    /// King's click; the answer comes when it has run, or was declined.
    case github

    /// The name the tools are grouped under when offered to a session.
    static let server = "court"

    /// The tool's name as a `claude` session sees it.
    var sessionName: String { "mcp__\(Self.server)__\(rawValue)" }

    /// What the model is told the tool is for.
    var summary: String {
        switch self {
        case .delegate:
            "Give a piece of work to a member of the court. They work on it on their own, in their own session, "
                + "and this returns at once with a task id. Their result is brought to you later as a message. "
                + "Call it once for each piece of work; pieces that do not depend on each other can be given out together."
        case .courtStatus:
            "List the tasks that are running now: the task id, who has it, what it is, and how long it has been going."
        case .steer:
            "Send a new instruction to a task that is still running, without starting it again. "
                + "The court member receives it while they work."
        case .report:
            "Hand your finished work back to MANTRI. Call it once, when the work is done, with your complete answer."
                + " Do not end it on a question for the King: the King cannot answer a report with a press. When you need "
                + "the King's go-ahead or a choice, ask with the `ask` tool, with options, before you report."
        case .ask:
            "When you need the King's go-ahead or a choice, ask it here, with options (for example Go ahead, Not this "
                + "repo), never as a question at the end of your report: only the options you give here become buttons "
                + "the King can press. "
                + "Ask the King a decision you cannot make well yourself, and wait for the answer. The King sees it as a "
                + "card with your options as tiles and answers there; this call returns with the King's answer, which may "
                + "take a while. The rest of the court works on meanwhile. Give two to four options per question, mark the "
                + "one you recommend and the one you would take by default, and add a trade-off table when the choice is "
                + "close. The King may also answer in words of their own. Ask only what matters to the result; decide "
                + "small things yourself and say what you assumed in your report. Never ask only for a go-ahead on work you "
                + "were already given; ask to confirm it only on concrete evidence the target may be wrong, and say that evidence."
        case .propose:
            "Propose a plan of steps to the King before carrying it out, and wait for the verdict: approve (carry it "
                + "out), critique (the King's words say what to change; propose again or follow them) or abandon (do not "
                + "carry it out; hand back saying so). This call returns with the verdict, which may take a while. The rest "
                + "of the court works on meanwhile. Use it before work that is large, risky or hard to undo, not for a go-ahead "
                + "on work the brief already asks for. Mark a step `king` when only the King can do it (a sign-in, a secret, a "
                + "payment, a word with someone): you leave it for the King, who is asked to do it once your work is merged. "
                + "Give a step `after` (the numbers of the earlier steps it waits for; empty when it can start at once) only "
                + "when the steps are separate pieces of work: once such a plan is approved, the court gives each step that is "
                + "not the King's to a task of its own, which starts once the steps it waits for are merged, and you hand back "
                + "without carrying any of it out. Mark `careful` a step whose work should be looked at closely before it is merged."
        case .github:
            "Ask the King to have the app run one GitHub action for you. Your own commands cannot reach GitHub. "
                + "The King sees the exact command, and the app runs it with the King's own GitHub sign-in only after "
                + "the King clicks, or at once where the King lets safe steps run by themselves (a read, or a copy of a "
                + "repository the King named); this call waits until then and answers with what GitHub said, or that it "
                + "was not run. "
                + "Actions: list_repos (owner), view_repo (repository), clone_repo (repository, and folder: a name inside "
                + "the King's working folder; defaults to the repository's name), create_repo (repository or name, "
                + "visibility private or public, description). Nothing else can be asked for: no push, merge or delete."
        }
    }

    /// The tool's arguments: name, what it is, and whether it must be given.
    /// Text, unless `inputSchema` says otherwise.
    var parameters: [(name: String, summary: String, required: Bool)] {
        switch self {
        case .delegate:
            [
                ("to", "The court member to give the work to, by id.", true),
                ("summary", "A few words naming the work, shown to the King.", true),
                ("brief", "Everything the court member needs. They see only this, never your conversation.", true),
            ]
        case .courtStatus:
            []
        case .steer:
            [
                ("task", "The task id, as `delegate` or `court_status` gave it.", true),
                ("instruction", "The new instruction, complete in itself.", true),
            ]
        case .report:
            [("result", "Your complete answer: what you found or did, and anything that failed or was refused.", true)]
        case .ask:
            [
                ("title", "A few words naming the decision, shown as the card's title.", true),
                ("context", "Why you ask: what you found, and what depends on the answer. Short.", false),
                ("questions", "One or more questions, each with its options.", true),
            ]
        case .propose:
            [
                ("title", "A few words naming the plan, shown as the card's title.", true),
                ("summary", "How the plan fits the work: what it achieves and what it leaves out. Short.", false),
                ("steps", "The steps, in the order they are to be done.", true),
            ]
        case .github:
            [
                ("action", "One of: list_repos, view_repo, clone_repo, create_repo.", true),
                ("reason", "One sentence for the King: why the work needs this.", true),
                ("repository", "owner/name, such as Denimworld12/finder. For create_repo, name or owner/name.", false),
                ("owner", "For list_repos: the account or organisation. Leave it out for the King's own.", false),
                ("folder", "For clone_repo: the folder's name inside the King's working folder.", false),
                ("visibility", "For create_repo: private (the default) or public.", false),
                ("description", "For create_repo: one line describing the repository.", false),
            ]
        }
    }

    /// The arguments as a JSON Schema object.
    var inputSchema: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = ["type": "string", "description": parameter.summary]
        }
        switch self {
        case .ask:
            let option: [String: Any] = [
                "type": "object",
                "properties": [
                    "label": ["type": "string", "description": "The option, in a few words."],
                    "detail": ["type": "string", "description": "What choosing it means, in one line."],
                    "recommended": ["type": "boolean", "description": "You recommend this option. Mark one at most."],
                    "default": ["type": "boolean", "description": "What you would do unless the King says otherwise. Mark one at most."],
                ],
                "required": ["label"],
            ]
            let tradeoff: [String: Any] = [
                "type": "object",
                "description": "The trade-off between the options as a small table: column names (such as Option, Gains, Costs), then one row per option.",
                "properties": [
                    "columns": ["type": "array", "items": ["type": "string"]],
                    "rows": ["type": "array", "items": ["type": "array", "items": ["type": "string"]]],
                ],
                "required": ["columns", "rows"],
            ]
            properties["questions"] = [
                "type": "array",
                "description": "One or more questions, each with its options.",
                "minItems": 1,
                "items": [
                    "type": "object",
                    "properties": [
                        "question": ["type": "string", "description": "The question, complete in itself."],
                        "options": ["type": "array", "minItems": 2, "maxItems": 6, "items": option],
                        "tradeoff": tradeoff,
                        "section": [
                            "type": "string",
                            "description": "When the question is about one part of your context: that part's heading, word for word "
                                + "(a line starting with #). The card shows the question inside that part.",
                        ],
                        "rewording": [
                            "type": "object",
                            "description": "When the question is whether to change some words: the words as they are, and yours. "
                                + "The card shows the words taken out struck through and the words put in marked.",
                            "properties": [
                                "current": ["type": "string", "description": "The words as they are now."],
                                "proposed": ["type": "string", "description": "The words you would put in their place."],
                            ],
                            "required": ["current", "proposed"],
                        ] as [String: Any],
                    ] as [String: Any],
                    "required": ["question", "options"],
                ] as [String: Any],
            ]
        case .propose:
            properties["steps"] = [
                "type": "array",
                "description": "The steps, in the order they are to be done.",
                "minItems": 1,
                "items": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string", "description": "The step, in a few words."],
                        "detail": ["type": "string", "description": "What the step does, in a line or two."],
                        "king": ["type": "boolean", "description": "Only the King can do this step; you leave it for the King."],
                        "after": [
                            "type": "array", "items": ["type": "integer", "minimum": 1],
                            "description": "The numbers of the earlier steps it waits for, from 1. Empty: it starts at once. "
                                + "Left out: it follows the step before it. Given on any step, each step becomes a task of its own once approved.",
                        ] as [String: Any],
                        "careful": ["type": "boolean", "description": "Its work should be looked at closely before it is merged."],
                    ],
                    "required": ["title"],
                ] as [String: Any],
            ]
        default:
            break
        }
        return [
            "type": "object",
            "properties": properties,
            "required": parameters.filter(\.required).map(\.name),
        ]
    }

    /// One argument of a tool call as the core reads it: text as it is, and
    /// anything else (the questions of `ask`, the steps of `propose`) as JSON.
    static func argumentText(_ value: Any) -> String {
        if let text = value as? String { return text }
        if value is NSNull { return "" }
        if JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
            let text = String(data: data, encoding: .utf8)
        {
            return text
        }
        if let flag = value as? Bool, type(of: value) == Bool.self { return flag ? "true" : "false" }
        if let number = value as? NSNumber {
            // A JSON true or false comes as an NSNumber; keep it as JSON writes it.
            return isJSONBoolean(number) ? (number.boolValue ? "true" : "false") : number.stringValue
        }
        return "\(value)"
    }

    /// Every argument of a tool call, as the core reads them.
    static func arguments(_ raw: [String: Any]) -> [String: String] {
        raw.mapValues(argumentText)
    }
}

/// What a member's `ask` or `propose` call puts to the King, read from its
/// arguments. A call that cannot be read is refused with the reason, so the
/// member can call again.
enum KingsQuestion {
    struct Asked: Equatable {
        var title: String
        var context: String?
        var items: [QuestionItem]
        var steps: [PlanStep]
    }

    /// The most questions one card holds, and the most options one question has.
    static let questionLimit = 6
    static let optionLimit = 6
    static let stepLimit = 30

    static func read(_ tool: CourtTool, _ arguments: [String: String]) -> Result<Asked, Refusal> {
        let title = text(arguments["title"]) ?? ""
        guard !title.isEmpty else { return .failure(Refusal("The title is empty. Name the decision in a few words.")) }
        switch tool {
        case .ask:
            guard let list = array(arguments["questions"]), !list.isEmpty else {
                return .failure(Refusal("Give at least one question, as a list of objects with \"question\" and \"options\"."))
            }
            guard list.count <= questionLimit else {
                return .failure(Refusal("Ask at most \(questionLimit) questions at once."))
            }
            let context = text(arguments["context"])
            let headings = Set(headingsOf(context ?? "").map(sectionKey))
            var items: [QuestionItem] = []
            for (number, entry) in list.enumerated() {
                guard let object = entry as? [String: Any] else {
                    return .failure(Refusal("Question \(number + 1) is not an object with \"question\" and \"options\"."))
                }
                let prompt = text(object["question"] ?? object["prompt"]) ?? ""
                guard !prompt.isEmpty else { return .failure(Refusal("Question \(number + 1) has no words.")) }
                let options = (array(object["options"]) ?? []).compactMap(option)
                guard options.count >= 2 else {
                    return .failure(Refusal("Question \(number + 1) needs at least two options, each with a \"label\"."))
                }
                guard options.count <= optionLimit else {
                    return .failure(Refusal("Question \(number + 1) has more than \(optionLimit) options."))
                }
                let section = text(object["section"]).map { $0.replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression) }
                if let section, !headings.contains(sectionKey(section)) {
                    return .failure(
                        Refusal(
                            "Question \(number + 1)'s section \"\(section)\" is not a heading of your context. "
                                + "Give a heading as it is written there, or leave the section out."))
                }
                let rewording = rewording(object["rewording"])
                if object["rewording"] != nil, !(object["rewording"] is NSNull), rewording == nil {
                    return .failure(Refusal("Question \(number + 1)'s rewording needs \"current\" and \"proposed\" words, and they must differ."))
                }
                items.append(
                    QuestionItem(prompt: prompt, options: tidy(options), tradeoff: tradeoff(object["tradeoff"]), section: section, rewording: rewording))
            }
            return .success(Asked(title: title, context: context, items: items, steps: []))
        case .propose:
            guard let list = array(arguments["steps"]), !list.isEmpty else {
                return .failure(Refusal("Give the plan's steps, as a list of objects with a \"title\"."))
            }
            guard list.count <= stepLimit else { return .failure(Refusal("A plan has at most \(stepLimit) steps.")) }
            var steps: [PlanStep] = []
            for (number, entry) in list.enumerated() {
                if let words = text(entry), !words.isEmpty {
                    steps.append(PlanStep(title: words))
                    continue
                }
                guard let object = entry as? [String: Any], let title = text(object["title"]), !title.isEmpty else {
                    return .failure(Refusal("Step \(number + 1) has no title."))
                }
                var after: [Int]?
                if let waits = object["after"], !(waits is NSNull) {
                    guard let numbers = stepNumbers(waits) else {
                        return .failure(Refusal("Step \(number + 1): \"after\" is a list of step numbers, such as [1, 2]."))
                    }
                    guard numbers.allSatisfy({ $0 >= 1 && $0 <= number }) else {
                        return .failure(
                            Refusal("Step \(number + 1) can wait only for steps before it\(number == 0 ? "; it is the first" : ", 1 to \(number)")."))
                    }
                    after = Array(Set(numbers)).sorted()
                }
                steps.append(
                    PlanStep(
                        title: title, detail: text(object["detail"]), byKing: flag(object["king"] ?? object["byKing"]), after: after,
                        careful: flag(object["careful"])))
            }
            return .success(Asked(title: title, context: text(arguments["summary"]), items: [], steps: steps))
        default:
            return .failure(Refusal("That tool does not put anything to the King."))
        }
    }

    struct Refusal: Error, Equatable {
        var reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// Trimmed text, or `nil` for nothing.
    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A list, given as one, or as the JSON text of one.
    private static func array(_ value: Any?) -> [Any]? {
        if let list = value as? [Any] { return list }
        guard let text = value as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [Any]
    }

    /// Whole step numbers, given as a list or as the JSON text of one. `nil` when it is not that.
    private static func stepNumbers(_ value: Any) -> [Int]? {
        guard let list = array(value) else { return nil }
        var numbers: [Int] = []
        for entry in list {
            if let number = entry as? NSNumber, !isJSONBoolean(number), number.doubleValue == number.doubleValue.rounded() {
                numbers.append(number.intValue)
            } else if let words = entry as? String, let number = Int(words.trimmingCharacters(in: .whitespaces)) {
                numbers.append(number)
            } else {
                return nil
            }
        }
        return numbers
    }

    private static func flag(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let text = value as? String { return text.lowercased() == "true" }
        return false
    }

    private static func option(_ entry: Any) -> QuestionOption? {
        if let label = text(entry) { return QuestionOption(label: label) }
        guard let object = entry as? [String: Any], let label = text(object["label"]) else { return nil }
        return QuestionOption(
            label: label, detail: text(object["detail"]), isRecommended: flag(object["recommended"]),
            isDefault: flag(object["default"]))
    }

    /// At most one recommended option and one default: the first of each.
    private static func tidy(_ options: [QuestionOption]) -> [QuestionOption] {
        var options = options
        if let first = options.firstIndex(where: \.isRecommended) {
            for index in options.indices where index != first { options[index].isRecommended = false }
        }
        if let first = options.firstIndex(where: \.isDefault) {
            for index in options.indices where index != first { options[index].isDefault = false }
        }
        return options
    }

    /// The headings of Markdown text (`#` lines), outside fenced code, as the card finds them.
    static func headingsOf(_ text: String) -> [String] {
        var headings: [String] = []
        var fence: String?
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                continue
            }
            guard let match = trimmed.firstMatch(of: /^#{1,6}(?:\s+(.*))?$/) else { continue }
            let words = String(match.1 ?? "").replacingOccurrences(of: #"(^|\s+)#+$"#, with: "", options: .regularExpression)
            headings.append(words.trimmingCharacters(in: .whitespaces))
        }
        return headings
    }

    /// A heading as two spellings of it are matched: case, spacing and its marks aside.
    static func sectionKey(_ heading: String) -> String {
        heading.replacingOccurrences(of: #"[*_`]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func rewording(_ value: Any?) -> Rewording? {
        var object = value as? [String: Any]
        if object == nil, let text = value as? String, let data = text.data(using: .utf8) {
            object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let object, let current = object["current"] as? String, let proposed = object["proposed"] as? String,
            current != proposed, !(current + proposed).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return Rewording(current: current, proposed: proposed)
    }

    private static func tradeoff(_ value: Any?) -> Tradeoff? {
        var object = value as? [String: Any]
        if object == nil, let text = value as? String, let data = text.data(using: .utf8) {
            object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let object else { return nil }
        let columns = (array(object["columns"]) ?? []).compactMap { text($0) }
        let rows = (array(object["rows"]) ?? []).compactMap { row in (row as? [Any])?.map { text($0) ?? "" } }
        guard !columns.isEmpty, !rows.isEmpty else { return nil }
        return Tradeoff(columns: columns, rows: rows.map { Array($0.prefix(columns.count)) })
    }
}

/// Whether a number `JSONSerialization` gave is a JSON true or false.
func isJSONBoolean(_ number: NSNumber) -> Bool {
    #if canImport(Darwin)
    return CFGetTypeID(number) == CFBooleanGetTypeID()
    #else
    // Linux's Foundation has no CFBoolean to compare with, but its JSON true
    // and false are the one shared NSNumber for each.
    return number === NSNumber(value: true) || number === NSNumber(value: false)
    #endif
}

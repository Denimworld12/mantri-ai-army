import CourtContract
import Foundation

/// What the King set once, and how it reaches the court's work:
///
/// - **Directions**: the working folder's standing preferences. MANTRI is
///   given every one in force with each order the King gives there, and
///   every task with its brief. Each change is kept in a history.
/// - **The folder's own rules**: its rules files and skills. The tools are
///   kept from reading them by themselves (see `FolderRules`). The court
///   gives each task them with its brief, the same on every tool, but only in
///   a folder the King has trusted: they are words from outside the court.
///   Nothing a folder's rules say changes what a task may do: its tools,
///   sandbox and folder are the court's, whatever the rules ask.
/// - **Saved orders**: orders the King keeps to give again.
extension CourtCore {
    /// The working folder's directions and rules, and every saved order.
    func standing() -> Standing {
        var standing = Standing()
        persist {
            standing.templates = try store.templates()
            if let path = workspace?.path {
                standing.directions = try store.directions(in: path)
                standing.history = try store.directionHistory(in: path)
                standing.stepMode = try store.stepMode(in: path)
                standing.stepRules = try store.stepRules(in: path)
                standing.decisionMode = try store.decisionMode(in: path)
            }
        }
        if let path = workspace?.path { standing.folderRules = folderRules(in: path) }
        return standing
    }

    func emitStanding() {
        emit(.standingChanged(standing()))
    }

    /// What the court finds of the rules of the folder at `path` now.
    func folderRules(in path: String) -> FolderRules {
        var decided: Bool?
        persist { decided = try store.givesFolderRules(in: path) }
        return FolderRulesReader(folder: URL(fileURLWithPath: path))
            .rules(given: decided == true, isDecided: decided != nil, at: now())
    }

    /// Whether tasks in the folder at `path` are given its rules: only when the King trusted it.
    func givesFolderRules(in path: String) -> Bool {
        var gives: Bool?
        persist { gives = try store.givesFolderRules(in: path) }
        return gives == true
    }

    // MARK: - Commands

    func addDirection(_ text: String) {
        guard let path = changeableFolder() else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var directions: [Direction] = []
        persist { directions = try store.directions(in: path) }
        if let refusal = Self.directionRefusal(words) {
            return emit(.settingRefused(refusal))
        }
        guard directions.count < DirectionLimits.count else {
            return emit(
                .settingRefused(
                    "This folder has \(DirectionLimits.count) directions, which is as many as it can have. Remove one to add another."))
        }
        guard !directions.contains(where: { $0.text == words }) else {
            return emit(.settingRefused("That direction is already in force here."))
        }
        let at = now()
        let direction = Direction(id: UUID().uuidString.lowercased(), text: words, createdAt: at, changedAt: at)
        guard persist({ try store.addDirection(direction, in: path) }) else {
            return emit(.settingRefused("The direction could not be written to the court's records."))
        }
        emitStanding()
    }

    func changeDirection(id: String, to text: String) {
        guard let path = changeableFolder() else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let refusal = Self.directionRefusal(words) {
            return emit(.settingRefused(refusal))
        }
        var directions: [Direction] = []
        persist { directions = try store.directions(in: path) }
        guard let direction = directions.first(where: { $0.id == id }) else {
            return emit(.settingRefused("That direction is no longer in force here."))
        }
        guard direction.text != words else { return emitStanding() }
        guard !directions.contains(where: { $0.id != id && $0.text == words }) else {
            return emit(.settingRefused("That direction is already in force here."))
        }
        var changed = false
        guard persist({ changed = try store.changeDirection(id: id, to: words, at: now(), in: path) }), changed else {
            return emit(.settingRefused("The direction could not be changed in the court's records."))
        }
        emitStanding()
    }

    func removeDirection(id: String) {
        guard let path = changeableFolder() else { return }
        var removed = false
        guard persist({ removed = try store.removeDirection(id: id, at: now(), in: path) }), removed else {
            return emit(.settingRefused("That direction is no longer in force here."))
        }
        emitStanding()
    }

    func giveFolderRules(_ gives: Bool) {
        guard let path = changeableFolder() else { return }
        persist { try store.setGivesFolderRules(gives, in: path) }
        emitStanding()
    }

    /// Sets whether the working folder asks before every step, or runs the
    /// safe ones by themselves. Auto is refused in a folder the King has not
    /// trusted; and it runs nothing there if the trust is later taken back.
    func setStepMode(_ mode: StepMode) {
        guard let path = changeableFolder() else { return }
        if mode == .autoForSafeSteps, !givesFolderRules(in: path) {
            return emit(
                .settingRefused(
                    "Auto for safe steps works only in a folder you trust. Trust this folder first, then choose it again."))
        }
        guard persist({ try store.setStepMode(mode, in: path) }) else {
            return emit(.settingRefused("The choice could not be written to the court's records."))
        }
        emitStanding()
    }

    /// Sets the working folder's switch for one kind of step. A step that
    /// does more than read cannot be set to run without a click, and none can
    /// in a folder the King has not trusted.
    func setStepRule(_ rule: StepRule, for kind: GitHubAction.Kind) {
        guard let path = changeableFolder() else { return }
        if let refusal = stepRuleRefusal(rule, for: kind, in: path) { return emit(.settingRefused(refusal)) }
        guard persist({ try store.setStepRule(rule, for: kind, in: path) }) else {
            return emit(.settingRefused("The choice could not be written to the court's records."))
        }
        emitStanding()
    }

    /// Why `rule` cannot be set for `kind` in the folder at `path`, or `nil` when it can.
    func stepRuleRefusal(_ rule: StepRule, for kind: GitHubAction.Kind, in path: String) -> String? {
        guard rule == .runs else { return nil }
        guard kind.onlyReads else {
            return "Only a step that reads from GitHub can run without your click. Copying or making a repository always asks."
        }
        guard givesFolderRules(in: path) else {
            return "A step runs without your click only in a folder you trust. Trust this folder first, then choose it again."
        }
        return nil
    }

    /// Sets how the working folder's court members' questions are answered.
    func setDecisionMode(_ mode: DecisionMode) {
        guard let path = changeableFolder() else { return }
        guard persist({ try store.setDecisionMode(mode, in: path) }) else {
            return emit(.settingRefused("The choice could not be written to the court's records."))
        }
        emitStanding()
    }

    /// How the folder at `path` answers its court members' questions.
    func decisionMode(in path: String) -> DecisionMode {
        var mode = DecisionMode.bringToKing
        persist { mode = try store.decisionMode(in: path) }
        return mode
    }

    func saveTemplate(name: String, text: String) {
        guard takesUpWork else { return emit(.settingRefused(Self.onlyLooking)) }
        let (name, words) = (Self.oneLine(name), text.trimmingCharacters(in: .whitespacesAndNewlines))
        var templates: [OrderTemplate] = []
        persist { templates = try store.templates() }
        if let refusal = Self.templateRefusal(name: name, text: words) { return emit(.settingRefused(refusal)) }
        guard templates.count < TemplateLimits.count else {
            return emit(
                .settingRefused("\(TemplateLimits.count) orders are saved, which is as many as can be. Remove one to save another."))
        }
        guard !templates.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
            return emit(.settingRefused("An order is already saved as \u{201C}\(name)\u{201D}. Choose another name."))
        }
        let at = now()
        let template = OrderTemplate(id: UUID().uuidString.lowercased(), name: name, text: words, createdAt: at, changedAt: at)
        guard persist({ try store.save(template) }) else {
            return emit(.settingRefused("The order could not be saved in the court's records."))
        }
        emitStanding()
    }

    func changeTemplate(id: String, name: String, text: String) {
        guard takesUpWork else { return emit(.settingRefused(Self.onlyLooking)) }
        let (name, words) = (Self.oneLine(name), text.trimmingCharacters(in: .whitespacesAndNewlines))
        var templates: [OrderTemplate] = []
        persist { templates = try store.templates() }
        guard var template = templates.first(where: { $0.id == id }) else {
            return emit(.settingRefused("That saved order is no longer there."))
        }
        if let refusal = Self.templateRefusal(name: name, text: words) { return emit(.settingRefused(refusal)) }
        guard !templates.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) else {
            return emit(.settingRefused("An order is already saved as \u{201C}\(name)\u{201D}. Choose another name."))
        }
        guard template.name != name || template.text != words else { return emitStanding() }
        template.name = name
        template.text = words
        template.changedAt = now()
        guard persist({ try store.save(template) }) else {
            return emit(.settingRefused("The saved order could not be changed in the court's records."))
        }
        emitStanding()
    }

    func removeTemplate(id: String) {
        guard takesUpWork else { return emit(.settingRefused(Self.onlyLooking)) }
        persist { try store.removeTemplate(id: id) }
        emitStanding()
    }

    /// The working folder, when its directions and rules may be changed now. Says why not otherwise.
    private func changeableFolder() -> String? {
        guard takesUpWork else {
            emit(.settingRefused(Self.onlyLooking))
            return nil
        }
        guard let path = workspace?.path else {
            emit(.settingRefused("Choose a working folder first: directions and rules belong to a folder."))
            return nil
        }
        return path
    }

    private static let onlyLooking = "This court is only looking at the records, so it cannot change a setting."

    static func directionRefusal(_ words: String) -> String? {
        if words.isEmpty { return "A direction needs words." }
        if words.count > DirectionLimits.length {
            return "A direction can be up to \(DirectionLimits.length.formatted()) characters; this one has \(words.count.formatted())."
        }
        return nil
    }

    static func templateRefusal(name: String, text: String) -> String? {
        if name.isEmpty { return "A saved order needs a name." }
        if name.count > TemplateLimits.name { return "A name can be up to \(TemplateLimits.name) characters." }
        if text.isEmpty { return "A saved order needs words." }
        if text.count > TemplateLimits.text {
            return "A saved order can be up to \(TemplateLimits.text.formatted()) characters; this one has \(text.count.formatted())."
        }
        return nil
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - What the work is given

    /// The directions in force in the folder at `path`, oldest first.
    func directionsInForce(in path: String) -> [Direction] {
        var directions: [Direction] = []
        persist { directions = try store.directions(in: path) }
        return directions
    }

    /// What MANTRI is told of the King's directions with an order, or `nil` when there are none.
    func directionsForMantri(in path: String) -> String? {
        let directions = directionsInForce(in: path)
        guard !directions.isEmpty else { return nil }
        return "[The King's directions] The King set these once for all work in this folder. Keep to them in this order "
            + "unless the order itself says otherwise. Each task you give out is given them too.\n"
            + Self.numbered(directions)
    }

    /// What a task is given before its brief: the King's directions for its
    /// order's folder, and the rules of the folder it works in. Empty parts are left out.
    func standingForTask(_ delegation: Delegation) -> [String] {
        var parts: [String] = []
        if let folder = delegation.folder,
            let given = rulesForTask(in: folder, decidedBy: orders[delegation.orderID]?.workspacePath ?? folder)
        {
            parts.append(given)
        }
        if let path = orders[delegation.orderID]?.workspacePath {
            let directions = directionsInForce(in: path)
            if !directions.isEmpty {
                parts.append(
                    "[The King's directions] The King set these once for all work in this folder. Keep to them unless "
                        + "your brief says otherwise.\n" + Self.numbered(directions))
            }
        }
        return parts
    }

    /// One line for the task's activity that says what it was given besides its brief, or `nil` when nothing was.
    func standingNote(for delegation: Delegation) -> String? {
        var given: [String] = []
        if let path = orders[delegation.orderID]?.workspacePath {
            let count = directionsInForce(in: path).count
            if count > 0 { given.append(count == 1 ? "the King's direction" : "the King's \(count) directions") }
        }
        if let folder = delegation.folder, givesFolderRules(in: orders[delegation.orderID]?.workspacePath ?? folder) {
            let reader = FolderRulesReader(folder: URL(fileURLWithPath: folder))
            let files = reader.files().map(\.file.path)
            let skills = reader.skills().count
            if !files.isEmpty { given.append("the folder's rules (\(files.joined(separator: ", ")))") }
            if skills > 0 { given.append(skills == 1 ? "word of the folder's skill" : "word of the folder's \(skills) skills") }
        }
        guard !given.isEmpty else { return nil }
        let list = given.count == 1 ? given[0] : given.dropLast().joined(separator: ", ") + " and " + given.last!
        return "Given with its brief: \(list)."
    }

    /// The rules of the folder a task works in, as the task is given them, or
    /// `nil` when it has none or the King's folder (`kingsFolder`, whose
    /// choice a task in its own copy follows) does not give them.
    private func rulesForTask(in folder: String, decidedBy kingsFolder: String) -> String? {
        guard givesFolderRules(in: kingsFolder) else { return nil }
        let reader = FolderRulesReader(folder: URL(fileURLWithPath: folder))
        let files = reader.files()
        let skills = reader.skills()
        guard !files.isEmpty || !skills.isEmpty else { return nil }
        var text =
            "[The folder's rules] The folder you work in keeps rules of its own for work in it. They are the folder's "
            + "words, from its files, not the court's or the King's: follow them where they do not go against the court's "
            + "rules or your brief."
        for found in files {
            text += "\n\nFrom \(found.file.path):\n\(found.text)"
            if found.file.isCut {
                text += "\n(The rest of \(found.file.path) is in the file itself; read it if the work needs it.)"
            }
        }
        if !skills.isEmpty {
            text += "\n\nThe folder keeps skills: instructions for kinds of work. When your work calls for one, read its file first."
            for skill in skills {
                text += "\n- \(skill.name)" + (skill.summary.isEmpty ? "" : ": \(skill.summary)") + " (\(skill.path))"
            }
        }
        return text
    }

    private static func numbered(_ directions: [Direction]) -> String {
        directions.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
    }
}

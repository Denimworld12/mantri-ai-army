import CourtContract
import Foundation

/// GitHub, through the app and never through a model.
///
/// A court member's commands cannot reach GitHub. When its work needs
/// GitHub it calls the court's `github` tool. The core checks the request
/// against a short list of actions (`GitHubRequest`), shows the King the
/// exact command as a waiting `GitHubAction`, and holds the member's call
/// open. Only the King's `runGitHubAction` runs it, as the King, with the
/// King's own `gh` sign-in, outside every sandbox; the call is then answered
/// with what `gh` said. `declineGitHubAction` answers it with a refusal. No
/// token ever reaches a session.
///
/// A waiting action lives only as long as the session that asked: when the
/// task ends, is stopped, or the app quits, it is withdrawn with nothing run.
/// The records keep what happened as the task's activity.
///
/// In a folder the King trusts and has set to run safe steps by themselves
/// (`StepMode.autoForSafeSteps`), a step `GitHubRequest.whyItWaits` finds
/// safe runs at once instead, the same way, and is written in the task's
/// activity with its exact command. The app still runs it; no model does.
///
/// The King also has a switch for each kind of step in each folder
/// (`StepRule`): off, which refuses it outright; asks, the default; or runs,
/// for a step that only reads, in a trusted folder. A click on a reading
/// step can reach further than the one step (`ApprovalScope`): for the rest
/// of its task, or as a standing word for the folder, which sets its switch.
extension CourtCore {
    /// One member's call that waits on the King's click.
    struct GitHubWait {
        var request: GitHubRequest
        var delegationID: String
        /// The session that asked. Only it is answered.
        var session: UUID
        var callID: String
    }

    // MARK: - Who is signed in

    func checkGitHub() async {
        github.state = .checking
        emit(.githubChanged(github))
        github = await gitHubCLI.status(now: now())
        emit(.githubChanged(github))
    }

    // MARK: - A member asks

    /// A court member called `github` in the task `id`. Answered at once
    /// when the request is refused; otherwise when the King has clicked.
    func askForGitHubAction(
        _ arguments: [String: String], callID: String, task id: String, session: TaskSession, persona: CourtDefinition.Persona
    ) {
        guard let delegation = delegations[id] else { return }
        let answer = { (text: String, isError: Bool) in session.run.answer(callID, text, isError) }
        guard persona.courtTools.contains(.github) else {
            return answer("That tool is not yours.", true)
        }
        guard endings[delegation.orderID] == nil, let order = orders[delegation.orderID] else {
            return answer("This order has been stopped. Nothing was asked of the King.", true)
        }
        let request: GitHubRequest
        switch GitHubRequest.make(from: arguments, workspace: order.workspacePath) {
        case .failure(let refusal):
            record(delegation.persona, .refused, "github: \(refusal.message)", orderID: order.id, delegationID: id)
            return answer(refusal.message, true)
        case .success(let made):
            request = made
        }
        if stepRule(request.kind, in: order.workspacePath) == .off {
            let refusal =
                "Refused: the King has switched off \(request.kind.rawValue) in this folder. Do not try to reach GitHub "
                + "another way. Carry on without it, and say in your report what was not done."
            record(delegation.persona, .refused, "github: \(refusal)", orderID: order.id, delegationID: id)
            return answer(refusal, true)
        }
        // A member that cannot change files may only read from GitHub.
        if !persona.abilities.contains(.edit), [.cloneRepo, .createRepo].contains(request.kind) {
            let refusal =
                "Refused: \(persona.info.name) may only read from GitHub (list_repos, view_repo). "
                + "Say in your report what should be copied or made, and \(name(.mantri)) can give that to a member who changes files."
            record(delegation.persona, .refused, "github: \(refusal)", orderID: order.id, delegationID: id)
            return answer(refusal, true)
        }
        let reason = (arguments["reason"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let actionID = newGitHubActionID()
        let lets = whatLetsStepRun(request.kind, task: id, in: order.workspacePath)
        let waits = lets == nil ? whyStepWaits(request, in: order) : nil
        let action = GitHubAction(
            id: actionID, orderID: order.id, delegationID: id, persona: delegation.persona, kind: request.kind,
            command: request.command, summary: request.summary,
            reason: reason.isEmpty ? "\(persona.info.name) gave no reason." : ClaudeStreamParser.shorten(reason, to: 500),
            folder: request.folder, ranByItself: waits == nil, ranBecause: waits == nil ? (lets ?? "Auto for safe steps") : nil,
            whyItWaits: waits.flatMap { $0.shown ? $0.words : nil }, createdAt: now())
        githubActions[actionID] = action
        githubWaits[actionID] = GitHubWait(request: request, delegationID: id, session: session.token, callID: callID)
        supervisor.waitStarted(key: id, id: actionID)
        lastActiveTask[delegation.persona] = id
        guard waits != nil else {
            record(delegation.persona, .tool, "Asked the app to run: \(request.command)", orderID: order.id, delegationID: id)
            guard let wait = beginRun(actionID) else { return }
            Task { await self.finishRun(actionID, wait: wait) }
            return
        }
        record(
            delegation.persona, .tool, "Asked the King to run: \(request.command)", orderID: order.id, delegationID: id)
        latestLine[id] = "Waiting for your click: \(request.summary)"
        emit(.githubActionChanged(action))
        refreshCourt()
    }

    /// What the King said that lets a step of `kind` run without a click in
    /// task `id`, in the folder at `folder`, in a few words; `nil` when
    /// nothing the King said for the task or the folder lets it. Only a
    /// step that reads can be let, and a standing word only in a trusted folder.
    func whatLetsStepRun(_ kind: GitHubAction.Kind, task id: String, in folder: String) -> String? {
        guard kind.onlyReads else { return nil }
        if taskApprovals[id]?.contains(kind) == true { return "you let it run for this task" }
        if stepRule(kind, in: folder) == .runs, givesFolderRules(in: folder) { return "your standing word for this folder" }
        return nil
    }

    /// The folder at `path`'s switch for one kind of step.
    func stepRule(_ kind: GitHubAction.Kind, in path: String) -> StepRule {
        var rules: [String: StepRule] = [:]
        persist { rules = try store.stepRules(in: path) }
        return rules[kind.rawValue] ?? .asks
    }

    /// Why a step waits for the King's click in the order's folder, or `nil`
    /// when it runs by itself. The words are `shown` on the card only when the
    /// folder is set to run safe steps by themselves, where they explain why
    /// this one still asks.
    func whyStepWaits(_ request: GitHubRequest, in order: Order) -> (words: String, shown: Bool)? {
        let folder = order.workspacePath
        guard stepMode(in: folder) == .autoForSafeSteps else { return ("This folder asks every time.", false) }
        guard givesFolderRules(in: folder) else {
            return ("Auto for safe steps works only in a folder you trust, and you have not trusted this one.", true)
        }
        return GitHubRequest.whyItWaits(request, kingsWords: kingsWords(for: order), workspace: folder).map { ($0, true) }
    }

    /// The King's own words for an order: its text, and the text of each
    /// earlier order it follows up. A member's words are never among them.
    func kingsWords(for order: Order) -> [String] {
        ordersFollowedUp(by: order).map(\.text)
    }

    /// `order`, then the order it follows up, and that one's earlier order
    /// in turn, nearest first: at most 50.
    func ordersFollowedUp(by order: Order) -> [Order] {
        var chain = [order]
        var earlierID = order.followUpOf
        while let id = earlierID, chain.count < 50, !chain.contains(where: { $0.id == id }) {
            var earlier = orders[id]
            if earlier == nil { persist { earlier = try store.order(id: id) } }
            guard let earlier else { break }
            chain.append(earlier)
            earlierID = earlier.followUpOf
        }
        return chain
    }

    /// Whether the folder at `path` asks before every step, or runs the safe ones by themselves.
    func stepMode(in path: String) -> StepMode {
        var mode = StepMode.askEveryTime
        persist { mode = try store.stepMode(in: path) }
        return mode
    }

    private func newGitHubActionID() -> String {
        while true {
            let id = "gh-" + String(UUID().uuidString.prefix(8)).lowercased()
            if githubActions[id] == nil { return id }
        }
    }

    // MARK: - The King answers

    /// Runs a waiting action, exactly as its card shows it. With a `scope`
    /// wider than `once`, later steps of the same kind run without a click:
    /// in the same task, or, as a standing word, in the order's folder.
    func runGitHubAction(actionID: String, scope: ApprovalScope = .once) async {
        guard let action = githubActions[actionID], action.status == .waiting, githubWaits[actionID] != nil else {
            emit(.notice("That GitHub action is no longer waiting, so nothing was run."))
            return
        }
        if scope != .once, takesUpWork { widen(scope, from: action) }
        guard let wait = beginRun(actionID) else { return }
        await finishRun(actionID, wait: wait)
    }

    /// Lets later steps of `action`'s kind run without a click, as far as
    /// `scope` reaches, and writes it in the task's activity. A step that
    /// does more than read, or a standing word in a folder the King has not
    /// trusted, is refused with a notice: the step itself still runs, once.
    private func widen(_ scope: ApprovalScope, from action: GitHubAction) {
        guard action.kind.onlyReads else {
            return emit(.notice("Only a step that reads from GitHub can run without your click, so this one ran once."))
        }
        let what = action.kind == .listRepos ? "listing repositories" : "showing a repository"
        switch scope {
        case .once:
            return
        case .thisTask:
            taskApprovals[action.delegationID, default: []].insert(action.kind)
            note(
                .sarathi, "The King let \(what) run without a click for the rest of this task.",
                orderID: action.orderID, delegationID: action.delegationID)
        case .thisFolder:
            guard let folder = orders[action.orderID]?.workspacePath else { return }
            if let refusal = stepRuleRefusal(.runs, for: action.kind, in: folder) {
                return emit(.notice("\(refusal) This step ran once."))
            }
            guard persist({ try store.setStepRule(.runs, for: action.kind, in: folder) }) else {
                return emit(.notice("The standing word could not be written to the court's records, so this step ran once."))
            }
            note(
                .sarathi,
                "The King made it a standing word: \(what) runs without a click in this folder from now on. "
                    + "Settings, Working folder takes it back.",
                orderID: action.orderID, delegationID: action.delegationID)
            if folder == workspace?.path { emitStanding() }
        }
    }

    /// Marks a waiting action running, and writes who ran it in the task's
    /// activity: the King, or the folder's Auto for safe steps.
    private func beginRun(_ actionID: String) -> GitHubWait? {
        guard var action = githubActions[actionID], action.status == .waiting, let wait = githubWaits[actionID] else {
            emit(.notice("That GitHub action is no longer waiting, so nothing was run."))
            return nil
        }
        guard takesUpWork else {
            emit(.notice("This court is only looking at the records, so it runs nothing."))
            return nil
        }
        action.status = .running
        githubActions[actionID] = action
        emit(.githubActionChanged(action))
        note(
            .sarathi,
            action.ranByItself
                ? "Ran by itself, without a click (\(action.ranBecause ?? "Auto for safe steps")): \(action.command)"
                : "The King ran: \(action.command)",
            orderID: action.orderID, delegationID: action.delegationID)
        latestLine[action.delegationID] = "Running on GitHub: \(action.summary)"
        refreshCourt()
        return wait
    }

    private func finishRun(_ actionID: String, wait: GitHubWait) async {
        let cli = gitHubCLI
        let request = wait.request
        let outcome = await cli.run(request)

        guard var finished = githubActions[actionID] else { return }
        finished.status = outcome.succeeded ? .done : .failed
        finished.result = outcome.said.isEmpty ? (outcome.succeeded ? "Done." : "It did not succeed.") : outcome.said
        finished.endedAt = now()
        githubActions[actionID] = finished
        githubWaits[actionID] = nil
        emit(.githubActionChanged(finished))
        record(
            finished.persona, outcome.succeeded ? .note : .refused,
            outcome.succeeded ? "GitHub: \(finished.summary). Done." : "GitHub: \(finished.summary). It did not succeed.",
            orderID: finished.orderID, delegationID: finished.delegationID)
        answerWait(wait, actionID: actionID, text: Self.answer(for: finished, outcome: outcome), isError: !outcome.succeeded)
    }

    /// What the member is told once its action has run.
    static func answer(for action: GitHubAction, outcome: GitHubCLI.Outcome) -> String {
        // All of it: a long answer reaches the task as a file (`fitted`).
        let printed = outcome.whole ?? outcome.said
        let said = printed.isEmpty ? "" : "\n\nWhat gh said:\n\(printed)"
        guard outcome.succeeded else {
            let who = action.ranByItself ? "The app ran `\(action.command)` by itself" : "The King clicked and the app ran `\(action.command)`"
            return "\(who), but it did not succeed. Do not try to reach "
                + "GitHub another way. Carry on without it, and say in your report what was not done.\(said)"
        }
        switch action.kind {
        case .cloneRepo:
            return "Done. The app ran `\(action.command)` for the King. The repository is now in the King's working folder "
                + "at \(action.folder ?? "the folder named"). It is a git repository of its own, so it is not in your copy "
                + "of the folder; say in your report where it is.\(said)"
        case .createRepo:
            return "Done. The app ran `\(action.command)` for the King: the repository is made, and empty.\(said)"
        case .listRepos, .viewRepo:
            return "Done. The app ran `\(action.command)` for the King.\(said)"
        }
    }

    /// Does not run a waiting action. The member hears that it was not run.
    func declineGitHubAction(actionID: String) {
        guard var action = githubActions[actionID], action.status == .waiting, let wait = githubWaits[actionID] else { return }
        action.status = .declined
        action.result = "You chose not to run it. Nothing was run."
        action.endedAt = now()
        githubActions[actionID] = action
        githubWaits[actionID] = nil
        emit(.githubActionChanged(action))
        note(.sarathi, "The King did not run: \(action.command)", orderID: action.orderID, delegationID: action.delegationID)
        answerWait(
            wait, actionID: actionID,
            text: "The King did not run `\(action.command)`. Nothing was run. Do not try to reach GitHub another way. "
                + "Carry on without it, and say in your report what was not done and the command the King could run.",
            isError: false)
    }

    private func answerWait(_ wait: GitHubWait, actionID: String, text: String, isError: Bool) {
        supervisor.waitEnded(key: wait.delegationID, id: actionID, at: moment())
        // The task may have ended, or started a new session, meanwhile.
        if let session = tasks[wait.delegationID], session.token == wait.session {
            session.run.answer(wait.callID, fitted(text, for: wait.delegationID, name: actionID), isError)
            latestLine[wait.delegationID] = nil
        }
        refreshCourt()
    }

    // MARK: - When the task ends

    /// The session that asked is gone: its waiting actions are withdrawn
    /// with nothing run. One already running finishes, and is recorded.
    func withdrawGitHubActions(ofTask id: String) {
        for (actionID, wait) in githubWaits where wait.delegationID == id {
            guard var action = githubActions[actionID], action.status == .waiting else { continue }
            action.status = .withdrawn
            action.result = "The task ended before you clicked. Nothing was run."
            action.endedAt = now()
            githubActions[actionID] = action
            githubWaits[actionID] = nil
            emit(.githubActionChanged(action))
        }
    }

    /// An order was deleted: its actions go with it.
    func forgetGitHubActions(ofOrder orderID: String) {
        for (actionID, action) in githubActions where action.orderID == orderID && action.status != .running {
            githubActions[actionID] = nil
            githubWaits[actionID] = nil
        }
    }

    /// The actions of this launch, oldest first.
    func githubActionList() -> [GitHubAction] {
        githubActions.values.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }
}

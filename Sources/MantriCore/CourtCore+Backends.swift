import CourtContract
import Foundation

/// Which tool and which account each session runs on: the readiness of
/// every tool, the King's choice, the accounts and their room, where a
/// session goes, and the handoff brief a fresh session is given in place of
/// one it cannot continue.
extension CourtCore {
    /// Where one session runs.
    struct SessionPlace {
        var backend: any SessionBackend
        var account: BackendAccount
    }

    /// What a session that cannot continue its predecessor's conversation
    /// is told about it, and why.
    struct Handoff {
        var fromBackend: BackendID?
        var fromAccount: String?
        var reason: String
    }

    /// Why a session runs on a tool other than the one chosen for its
    /// persona: that tool has no account left to use, and the King lets the
    /// court switch tools (`BackendChoice.switchesTools`).
    struct ToolSwitch: Equatable {
        enum Why: Equatable {
            /// Every signed-in account of the chosen tool is at its limit.
            case limit
            /// No account of the chosen tool is signed in.
            case signedOut
            /// The chosen tool kept failing the task, and the King moved it (see `CourtCore+Stuck`).
            case keptFailing
            /// The chosen tool cannot confine the persona's commands on
            /// this computer (`HostRules`).
            case notOnThisComputer
        }
        /// The tool chosen for the persona, and the one it runs on instead.
        var from: BackendID
        var to: BackendID
        var why: Why
    }

    /// How a session for a persona is to start.
    enum Resolution {
        /// Continue the conversation `sessionID` where it was held.
        case resume(SessionPlace, sessionID: String, away: ToolSwitch? = nil)
        /// Start a new conversation. With a handoff, it takes the place of
        /// one that cannot be continued, and is told the work so far.
        case fresh(SessionPlace, handoff: Handoff?, away: ToolSwitch? = nil)

        var place: SessionPlace {
            switch self {
            case .resume(let place, _, _), .fresh(let place, _, _): place
            }
        }

        /// Set when the session runs away from its persona's own tool.
        var away: ToolSwitch? {
            switch self {
            case .resume(_, _, let away), .fresh(_, _, let away): away
            }
        }
    }

    // MARK: - The King's choice

    /// The choice in force: the King's, unless `MANTRI_BACKEND` overrides
    /// it. That puts every persona on one tool, so none switches to another.
    var effectiveChoice: BackendChoice {
        guard let backendOverride else { return choice }
        return BackendChoice(courtDefault: backendOverride, switchesTools: false)
    }

    /// The tool `persona`'s sessions run on.
    func backend(for persona: PersonaID) -> any SessionBackend {
        registry.backend(for: persona, choice: effectiveChoice)
    }

    /// Why `persona` may not run on `backend` at all, if it may not.
    ///
    /// The safety floor: a persona that changes files never runs on a tool
    /// with no sandbox for its commands, on this computer or at all, and
    /// MANTRI, which may run nothing, never runs on a tool whose own tools
    /// cannot be taken away.
    func policyRefusal(for persona: CourtDefinition.Persona, on backend: any SessionBackend) -> String? {
        if let refusal = hostRefusal(for: persona, on: backend) { return refusal }
        if persona.changesFiles, backend.abilities.commandConfinement == .none {
            return "\(backend.displayName) has no sandbox for commands, so \(persona.info.name), who changes files, "
                + "cannot run on it."
        }
        if persona.abilities.isEmpty, !persona.courtTools.isEmpty, !backend.abilities.canRemoveBuiltInTools {
            return "\(backend.displayName) cannot run a session with none of its own tools, so \(persona.info.name) "
                + "cannot run on it."
        }
        return nil
    }

    /// Why `persona` may not run on `backend` on this computer, if it may
    /// not: Claude Code on native Windows, for a persona that changes files.
    func hostRefusal(for persona: CourtDefinition.Persona, on backend: any SessionBackend) -> String? {
        hostRules.refusal(for: persona, on: backend.id, named: backend.displayName)
    }

    /// A tool that confines file changes less than the court promises is
    /// allowed for a persona that changes files, with a warning shown once
    /// per tool.
    func warning(for persona: CourtDefinition.Persona, on backend: any SessionBackend) -> String? {
        guard persona.changesFiles,
            backend.abilities.commandConfinement == .declared || backend.abilities.editConfinement == .none
        else { return nil }
        return "\(backend.displayName) confines \(persona.info.name)'s file changes to the working folder only on a "
            + "best-effort basis. A change outside the folder may not be stopped."
    }

    /// Shows the tool's warning for `persona` once, the first time it applies.
    func warnOnce(for persona: CourtDefinition.Persona, on backend: any SessionBackend, orderID: String? = nil) {
        guard let warning = warning(for: persona, on: backend) else { return }
        var warned = false
        persist { warned = try store.setting("backend.warned.\(backend.id.rawValue)") != nil }
        guard !warned else { return }
        persist { try store.setSetting("backend.warned.\(backend.id.rawValue)", "1") }
        emit(.notice(warning))
        if let orderID { note(.sarathi, warning, orderID: orderID) }
    }

    func chooseBackend(_ backendID: BackendID?, for persona: PersonaID?) {
        if let backendID, registry.backend(backendID) == nil {
            emit(.settingRefused("There is no tool named \(backendID.rawValue) in this app."))
            return
        }
        guard let persona else {
            guard let backendID, let backend = registry.backend(backendID) else { return }
            // Every persona without an override follows the default. One
            // that may not run on it on this computer works on another tool
            // (see `resolvePlace`), so the default may still be chosen.
            for member in court.personas where member.info.kind != .service && choice.overrides[member.info.id] == nil {
                if hostRefusal(for: member, on: backend) != nil { continue }
                if let refusal = policyRefusal(for: member, on: backend) {
                    emit(.settingRefused(refusal))
                    return
                }
            }
            persist { try store.setCourtBackend(backendID) }
            choice.courtDefault = backendID
            for member in court.personas where choice.overrides[member.info.id] == nil {
                warnOnce(for: member, on: backend)
            }
            backendChoiceChanged()
            return
        }
        guard let member = court.persona(persona), member.info.kind != .service else { return }
        if let backendID, let backend = registry.backend(backendID) {
            if let refusal = policyRefusal(for: member, on: backend) {
                emit(.settingRefused(refusal))
                return
            }
            warnOnce(for: member, on: backend)
        } else {
            // Following the default: as when the default is chosen, a
            // persona that may not run on it on this computer works on
            // another tool (see `resolvePlace`), so that is no refusal.
            let defaultBackend = registry.backend(for: persona, choice: BackendChoice(courtDefault: choice.courtDefault))
            if hostRefusal(for: member, on: defaultBackend) == nil, let refusal = policyRefusal(for: member, on: defaultBackend) {
                emit(.settingRefused(refusal))
                return
            }
        }
        persist { try store.setBackend(backendID, for: persona) }
        choice.overrides[persona] = backendID
        backendChoiceChanged()
    }

    func allowToolSwitching(_ allowed: Bool) {
        guard persist({ try store.setToolSwitching(allowed) }) else { return }
        choice.switchesTools = allowed
        backendChoiceChanged()
    }

    /// The model the King chose for `backend`, if any.
    func chosenModel(on backend: BackendID) -> String? {
        chosenModels[backend]
    }

    static func modelSettingKey(_ backend: BackendID) -> String { "backend.model.\(backend.rawValue)" }

    /// Runs every session on `backend` on `model`, or on its default with `nil`.
    func chooseModel(_ model: String?, for backendID: BackendID) {
        guard let backend = registry.backend(backendID) else {
            emit(.settingRefused("There is no tool named \(backendID.rawValue) in this app."))
            return
        }
        guard backend.defaultModel != nil else {
            emit(.settingRefused("\(backend.displayName) runs each member on the model the court names for it; there is no model to choose."))
            return
        }
        let model = model.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        // A model the account is known not to offer would fail every session.
        if let model, let offered = backendModels[backendID], !offered.isEmpty, !offered.contains(where: { $0.id == model }) {
            emit(.settingRefused("\(backend.displayName) does not offer the model \(model) to the signed-in account."))
            return
        }
        guard persist({ try store.setSetting(Self.modelSettingKey(backendID), model) }) else { return }
        chosenModels[backendID] = model
        announceBackends()
    }

    private func backendChoiceChanged() {
        if backendOverride != nil {
            emit(.settingRefused("MANTRI_BACKEND is set, so every persona runs on \(backendOverride!.rawValue) until it is removed."))
        }
        announceBackends()
        settleReadiness()
        // The member's tool, or the court's leave to switch, may have changed.
        if readiness.isReady, takesUpWork { resumeSignInWaits() }
    }

    // MARK: - Accounts

    /// Every account on a tool: the ordinary one first, then those the King added.
    func accounts(of backend: BackendID) -> [BackendAccount] {
        [.ordinary(backend)]
            + addedAccounts.filter { $0.backend == backend }.map {
                BackendAccount(
                    id: $0.id, backend: backend, label: $0.label, configDirectory: URL(fileURLWithPath: $0.configPath))
            }
    }

    func account(id: String) -> BackendAccount? {
        registry.ids.lazy.flatMap { self.accounts(of: $0) }.first { $0.id == id }
    }

    /// A tool is ready when any of its accounts is; otherwise it is as its
    /// ordinary account is.
    func readiness(of backend: BackendID) -> BackendReadiness {
        let all = accounts(of: backend).map { accountReadiness[$0.id] ?? .unknown }
        return all.first { $0.isReady } ?? all.first ?? .unknown
    }

    func addAccount(backend backendID: BackendID, label: String, configPath: String) async {
        guard let backend = registry.backend(backendID) else {
            emit(.settingRefused("There is no tool named \(backendID.rawValue) in this app."))
            return
        }
        let trimmed = configPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (trimmed as NSString).expandingTildeInPath
        guard Host.isAbsolutePath(path) else {
            emit(.settingRefused("The folder for a \(backend.displayName) account must be a full path, such as ~/.codex-work."))
            return
        }
        // One folder written two ways (through a link, say) is one account.
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        // The ordinary account's own folder is the same sign-in under another name.
        if let ordinary = backend.ordinarySignInFolder(), resolved(ordinary.path) == resolved(path) {
            emit(.settingRefused("That folder is \(backend.displayName)'s ordinary sign-in, which is already one of its accounts."))
            return
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            emit(.settingRefused("The folder \(path) could not be made: \(error.localizedDescription)"))
            return
        }
        let folder = resolved(path)
        guard !addedAccounts.contains(where: { $0.backend == backendID && resolved($0.configPath) == folder }) else {
            emit(.settingRefused("That folder is already one of \(backend.displayName)'s accounts."))
            return
        }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = CourtStore.AccountRecord(
            id: "\(backendID.rawValue):\(UUID().uuidString.prefix(8).lowercased())", backend: backendID,
            label: name.isEmpty ? URL(fileURLWithPath: folder).lastPathComponent : name, configPath: folder, createdAt: now())
        guard persist({ try store.save(record) }) else { return }
        addedAccounts.append(record)
        let account = accounts(of: backendID).first { $0.id == record.id }!
        accountReadiness[record.id] = .checking
        announceBackends()
        let checked = await backend.checkReadiness(account: account)
        let room = checked.isReady ? await backend.measureRoom(account: account) : nil
        // The account may have been removed while it was checked.
        guard addedAccounts.contains(where: { $0.id == record.id }) else { return }
        accountReadiness[record.id] = checked
        if let room { observeRoom(room, accountID: record.id, announce: false) }
        if !checked.isReady {
            emit(.settingRefused("\(record.label) is added but nobody is signed in to it yet. \(backend.signInHint(folder: folder))"))
        }
        announceBackends()
        settleReadiness()
    }

    func removeAccount(_ id: String) {
        guard addedAccounts.contains(where: { $0.id == id }) else {
            if registry.ids.contains(where: { BackendAccount.ordinary($0).id == id }) {
                emit(.settingRefused("The ordinary account of a tool cannot be removed."))
            } else {
                emit(.settingRefused("There is no account \(id)."))
            }
            return
        }
        guard persist({ try store.removeAccount(id: id) }) else { return }
        for use in AccountUse.allCases {
            for (backend, chosen) in accountChoices[use] ?? [:] where chosen == id {
                persist { try store.setSetting(Self.accountChoiceKey(use, backend), nil) }
                accountChoices[use]?[backend] = nil
            }
        }
        addedAccounts.removeAll { $0.id == id }
        accountReadiness[id] = nil
        accountUsage[id] = nil
        announceBackends()
        settleReadiness()
    }

    /// Records what a tool said of an account's allowance.
    func observeRoom(_ room: AccountRoom, accountID: String, announce: Bool = true) {
        let before = accountUsage[accountID]
        let after = AccountPicker.usage(after: room, was: before, at: now())
        accountUsage[accountID] = after
        persist { try store.save(after, forAccount: accountID) }
        let moved =
            abs((before?.room ?? -1) - (after.room ?? -1)) >= 0.01 || before?.coolingUntil != after.coolingUntil
            || AllowanceWindow.moved(before?.session, after.session) || AllowanceWindow.moved(before?.week, after.week)
            || before?.onExtraUsage != after.onExtraUsage
        if announce, moved { announceBackends() }
    }

    /// Records that nobody is signed in to an account any more, as one of
    /// its sessions found out. No session goes there until a check finds it
    /// signed in again, and if it was the last one of MANTRI's tool the
    /// court is no longer ready, which brings up the steps for signing in.
    func noteSignedOut(accountID: String) {
        guard case .ready(let version, let path)? = accountReadiness[accountID] else { return }
        accountReadiness[accountID] = .notSignedIn(version: version, path: path)
        announceBackends()
        settleReadiness()
    }

    /// Why work cannot go on with no account of `backend` signed in, and
    /// what to do about it. `accountID` is the one it last ran on, if any.
    func nobodySignedIn(on backend: any SessionBackend, accountID: String? = nil) -> String {
        let folder = accounts(of: backend.id).first { $0.id == accountID }?.configDirectory?.path
        return "No \(backend.displayName) account is signed in. To sign in, run “\(backend.signInCommand(folder: folder))” in the "
            + "Terminal. Then choose Check Again and give the order again."
    }

    private func forgetRoom(accountID: String) {
        let usage = CourtStore.AccountUsage(lastUsedAt: accountUsage[accountID]?.lastUsedAt)
        accountUsage[accountID] = usage
        persist { try store.save(usage, forAccount: accountID) }
    }

    /// Notes that a session is starting on `account`, which the picker uses to spread work.
    func noteUse(of account: BackendAccount) {
        var usage = accountUsage[account.id] ?? CourtStore.AccountUsage()
        usage.lastUsedAt = now()
        accountUsage[account.id] = usage
        persist { try store.save(usage, forAccount: account.id) }
    }

    // MARK: - Readiness

    /// Checks every tool and every account, measures each signed-in
    /// account's room where the tool can say without spending any of it,
    /// and asks each ready tool for its models.
    ///
    /// With `retryingResting`, when every signed-in account of a tool is
    /// resting at its limit, what was known of those the tool could not
    /// measure is forgotten, so the next session finds out whether they
    /// still are. While one is not resting, work goes there instead.
    func checkBackends(retryingResting: Bool = false) async {
        let usageBefore = accountUsage
        readiness = .checking
        emit(.readinessChanged(readiness))
        let targets = registry.backends.flatMap { backend in accounts(of: backend.id).map { (backend, $0) } }
        accountsBeingChecked = Set(targets.map { $0.1.id })
        let results = await withTaskGroup(of: (String, BackendReadiness, AccountRoom?).self) { group in
            for (backend, account) in targets {
                group.addTask {
                    let checked = await backend.checkReadiness(account: account)
                    let room = checked.isReady ? await backend.measureRoom(account: account) : nil
                    return (account.id, checked, room)
                }
            }
            var all: [(String, BackendReadiness, AccountRoom?)] = []
            for await result in group { all.append(result) }
            return all
        }
        for (id, checked, room) in results {
            // An account removed while it was checked stays removed.
            guard account(id: id) != nil else { continue }
            accountReadiness[id] = checked
            if let room { observeRoom(room, accountID: id, announce: false) }
        }
        if retryingResting {
            let stuck = Set(registry.ids.filter { everyAccountResting(on: $0) != nil })
            for (id, checked, room) in results where checked.isReady && room == nil {
                guard let account = account(id: id), stuck.contains(account.backend),
                    usageBefore[id]?.measuredAt == accountUsage[id]?.measuredAt
                else { continue }
                forgetRoom(accountID: id)
            }
        }
        // Every account has its answer now, so none is still shown as checking.
        accountsBeingChecked = []
        for backend in registry.backends where backend.abilities.listsModels {
            guard let ready = accounts(of: backend.id).first(where: { accountReadiness[$0.id]?.isReady == true }) else { continue }
            backendModels[backend.id] = await backend.models(account: ready)
        }
        let mantri = courtReadiness()
        // Before the court counts as ready, so no order starts a session
        // beside one that is still running from the last launch.
        if mantri.isReady, takesUpWork { await endLeftoverSessions() }
        announceBackends()
        readiness = mantri
        emit(.readinessChanged(readiness))
        if readiness.isReady, takesUpWork {
            recover()
            pump()
            // A task that waited for a sign-in carries on once its tool has one.
            resumeSignInWaits()
        }
    }

    /// Works out again whether MANTRI's tool is ready, after the choice or
    /// the accounts changed, and starts work if it now is.
    func settleReadiness() {
        guard readiness != .checking, readiness != .unknown || !accountReadiness.isEmpty else { return }
        let current = courtReadiness()
        guard current != readiness else { return }
        readiness = current
        emit(.readinessChanged(readiness))
        guard readiness.isReady, takesUpWork else { return }
        Task {
            await endLeftoverSessions()
            recover()
            pump()
        }
    }

    /// Whether the court can take up work: as MANTRI's tool is, unless that
    /// has nobody signed in and the King lets the court switch tools; then
    /// as the first other tool MANTRI may run on that is ready.
    func courtReadiness() -> BackendReadiness {
        let tool = backend(for: .mantri)
        let own = readiness(of: tool.id)
        guard !own.isReady, effectiveChoice.switchesTools else { return own }
        for other in registry.backends where other.id != tool.id && policyRefusal(for: court.orchestrator, on: other) == nil {
            let theirs = readiness(of: other.id)
            if theirs.isReady { return theirs }
        }
        return own
    }

    /// Every tool with its accounts, as the settings screen shows them.
    func backendStatuses() -> [BackendStatus] {
        registry.backends.map { backend in
            let accounts = accounts(of: backend.id).map { account -> AccountStatus in
                let usage = accountUsage[account.id]
                return AccountStatus(
                    id: account.id, backend: backend.id, label: account.label, configPath: account.configDirectory?.path,
                    readiness: accountsBeingChecked.contains(account.id) ? .checking : accountReadiness[account.id] ?? .unknown,
                    room: AccountPicker.knownRoom(usage, now: now()), roomMeasuredAt: usage?.measuredAt,
                    coolingUntil: AccountPicker.isCooling(usage, now: now()) ? usage?.coolingUntil : nil,
                    lastUsedAt: usage?.lastUsedAt,
                    signInCommand: backend.signInCommand(folder: account.configDirectory?.path),
                    signsInFromApp: backend.signsInFromApp, session: usage?.session, week: usage?.week,
                    onExtraUsage: usage?.onExtraUsage == true ? true : nil)
            }
            let folder = (FileManager.default.homeDirectoryForCurrentUser.path as NSString)
                .appendingPathComponent(".\(backend.id.rawValue)-second")
            return BackendStatus(
                id: backend.id, displayName: backend.displayName, readiness: readiness(of: backend.id),
                abilities: hostRules.abilities(of: backend.id, saying: backend.abilities), models: backendModels[backend.id] ?? [],
                accounts: accounts,
                signInHint: backend.signInHint(folder: folder), defaultModel: backend.defaultModel,
                chosenModel: backend.defaultModel == nil ? nil : chosenModel(on: backend.id),
                accountForMantri: chosenAccount(for: .mantri, on: backend.id),
                accountForMembers: chosenAccount(for: .members, on: backend.id),
                protection: hostRules.protection(of: backend.id, named: backend.displayName, abilities: backend.abilities))
        }
    }

    func announceBackends() {
        emit(.backendsChanged(backendStatuses(), effectiveChoice))
        // Where a task waiting for a sign-in could be moved follows the accounts.
        if !signInHolds.isEmpty { announceSignInWaits() }
        if !stuckHolds.isEmpty { announceStuckTasks() }
    }

    // MARK: - Where a session runs

    /// When the first account of `backend` frees up, if every signed-in
    /// account of it is known to be resting at its usage limit. `nil` when
    /// any signed-in account can be tried, or none is signed in.
    func everyAccountResting(on backend: BackendID) -> Date? {
        let signedIn = accounts(of: backend).filter { accountReadiness[$0.id]?.isReady == true }
        let resting = signedIn.compactMap { account -> Date? in
            AccountPicker.isCooling(accountUsage[account.id], now: now()) ? accountUsage[account.id]?.coolingUntil : nil
        }
        guard !signedIn.isEmpty, resting.count == signedIn.count else { return nil }
        return resting.min()
    }

    /// `date` as the King reads it in a notice: the time of day, with the
    /// day too when it is not today, and how far off it is.
    static func describeTime(_ date: Date, from now: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDate(date, inSameDayAs: now) ? .none : .medium
        let minutes = max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
        let away =
            minutes < 120 ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : "\(Int((Double(minutes) / 60).rounded())) hours"
        return "at \(formatter.string(from: date)) (in about \(away))"
    }

    /// Whether an account can take a session now.
    func isUsable(_ account: BackendAccount) -> Bool {
        AccountPicker.isHealthy(
            AccountPicker.Candidate(account: account, readiness: accountReadiness[account.id] ?? .unknown, usage: accountUsage[account.id]),
            now: now())
    }

    /// The account a fresh session of `persona` on `backend` runs on, or
    /// `nil` if none is signed in: the one the King chose for MANTRI or for
    /// the members while it can be used, otherwise the one with most room.
    func pickAccount(on backend: BackendID, for persona: PersonaID) -> BackendAccount? {
        if let id = chosenAccount(for: Self.accountUse(of: persona), on: backend), let chosen = account(id: id),
            chosen.backend == backend, isUsable(chosen)
        {
            return chosen
        }
        return pickAccount(on: backend)
    }

    /// Whose account choice applies to `persona`'s sessions.
    static func accountUse(of persona: PersonaID) -> AccountUse {
        persona == .mantri ? .mantri : .members
    }

    /// The account a fresh session on `backend` runs on, or `nil` if none is signed in.
    func pickAccount(on backend: BackendID) -> BackendAccount? {
        AccountPicker.pick(
            accounts(of: backend).map {
                AccountPicker.Candidate(account: $0, readiness: accountReadiness[$0.id] ?? .unknown, usage: accountUsage[$0.id])
            }, now: now())
    }

    /// Why no session can go to `backend` now, if none can: no account of
    /// it is signed in, or every signed-in one is at its limit. `nil` when
    /// one can take a session.
    func nothingLeft(on backend: BackendID) -> ToolSwitch.Why? {
        if pickAccount(on: backend) == nil { return .signedOut }
        return everyAccountResting(on: backend) == nil ? nil : .limit
    }

    /// The tool `persona`'s work goes on on when `chosen` has nothing left:
    /// the first other tool, in the order the settings screen lists them,
    /// that the persona may run on and that has an account to take the
    /// session. `nil` when the King keeps every persona on its own tool, or
    /// no other tool can take it.
    func toolToSwitchTo(for persona: CourtDefinition.Persona, leaving chosen: BackendID) -> (any SessionBackend)? {
        guard effectiveChoice.switchesTools else { return nil }
        return registry.backends.first {
            $0.id != chosen && policyRefusal(for: persona, on: $0) == nil && nothingLeft(on: $0.id) == nil
        }
    }

    /// Where a session for `persona` runs, given where its last one ran.
    ///
    /// On the persona's own tool, unless that has nothing left (every
    /// account at its limit, or none signed in) and the King lets the court
    /// switch tools. Then a session whose last one already ran on another
    /// tool stays there, in its conversation, so the work never goes back
    /// and forth between two tools that are both spent. Otherwise, with
    /// `mayChangeTool`, it moves to another tool that can take it, starting
    /// afresh there with a handoff brief, since one tool cannot continue
    /// another's conversation. The caller allows one such move per task,
    /// and per order for MANTRI.
    ///
    /// Returns `nil` when no account of the persona's tool is signed in and
    /// the work goes to no other tool.
    ///
    /// A persona that may not run on its tool on this computer (SENAPATI on
    /// Claude Code on native Windows) works on another tool it may run on,
    /// whatever the King allows, unless `MANTRI_BACKEND` holds every
    /// persona on one tool. With no such tool signed in, the session is
    /// placed on its own tool all the same, and the caller refuses it with
    /// the plain reason.
    func resolvePlace(for persona: CourtDefinition.Persona, after previous: ResumePoint?, mayChangeTool: Bool) -> Resolution? {
        let chosen = backend(for: persona.info.id)
        if hostRefusal(for: persona, on: chosen) != nil {
            return placeElsewhere(persona, awayFrom: chosen, after: previous)
        }
        if effectiveChoice.switchesTools, let why = nothingLeft(on: chosen.id) {
            if let earlierID = previous?.backend, earlierID != chosen.id, let earlier = registry.backend(earlierID),
                policyRefusal(for: persona, on: earlier) == nil,
                let resolved = resolvePlace(
                    for: persona, on: earlier, after: previous, away: ToolSwitch(from: chosen.id, to: earlierID, why: why))
            {
                return resolved
            }
            if mayChangeTool, let other = toolToSwitchTo(for: persona, leaving: chosen.id) {
                return resolvePlace(for: persona, on: other, after: previous, away: ToolSwitch(from: chosen.id, to: other.id, why: why))
            }
        }
        return resolvePlace(for: persona, on: chosen, after: previous, away: nil)
    }

    /// Where a session for `persona` runs when its own tool, `chosen`, may
    /// not run it on this computer: the first other tool it may run on that
    /// can take a session, or else one whose accounts are only resting at
    /// their limit, where it waits as on its own tool. With neither, a
    /// place on `chosen`, which the caller refuses.
    private func placeElsewhere(
        _ persona: CourtDefinition.Persona, awayFrom chosen: any SessionBackend, after previous: ResumePoint?
    ) -> Resolution? {
        // In the switching order (Claude Code, Codex, then Copilot): first a
        // tool with room, then one whose every account is at its limit.
        let allowed = backendOverride == nil ? registry.backends.filter { $0.id != chosen.id && policyRefusal(for: persona, on: $0) == nil } : []
        let candidates = allowed.filter { nothingLeft(on: $0.id) == nil } + allowed.filter { nothingLeft(on: $0.id) == .limit }
        for other in candidates {
            let away = ToolSwitch(from: chosen.id, to: other.id, why: .notOnThisComputer)
            if let resolved = resolvePlace(for: persona, on: other, after: previous, away: away) { return resolved }
        }
        let account = pickAccount(on: chosen.id) ?? BackendAccount.ordinary(chosen.id)
        return .fresh(SessionPlace(backend: chosen, account: account), handoff: nil)
    }

    /// Where a session for `persona` runs on `backend`, given where its last one ran.
    ///
    /// The last session's account is kept while it can be used, so a task
    /// taken up again, or a turn tried again, stays where it was. Only
    /// when the persona moved to another tool, or the account can no
    /// longer be used (signed out, removed, at its limit), does the session
    /// move, with a handoff brief in place of the conversation; and not
    /// even then while every account of the tool is at its limit. `away` is
    /// set when `backend` is not the persona's own tool.
    /// Returns `nil` when no account of `backend` is signed in.
    func resolvePlace(
        for persona: CourtDefinition.Persona, on backend: any SessionBackend, after previous: ResumePoint?, away: ToolSwitch?
    ) -> Resolution? {
        let lastAccount = previous?.backend.map { previous?.accountID ?? BackendAccount.ordinary($0).id }
        // The last session's account, if it is on this tool and can be used.
        if let previous, previous.backend == backend.id, let lastAccount, let account = account(id: lastAccount),
            isUsable(account)
        {
            let place = SessionPlace(backend: backend, account: account)
            if let sessionID = previous.sessionID { return .resume(place, sessionID: sessionID, away: away) }
            return .fresh(place, handoff: nil, away: away)
        }
        guard let account = pickAccount(on: backend.id, for: persona.info.id) else { return nil }
        // When every account of the tool is at its limit, another one is no
        // better, and moving would lose the conversation: stay on the last
        // account while it is signed in.
        if let previous, previous.backend == backend.id, let sessionID = previous.sessionID, let lastAccount,
            account.id != lastAccount, AccountPicker.isCooling(accountUsage[account.id], now: now()),
            let last = self.account(id: lastAccount), accountReadiness[last.id]?.isReady == true
        {
            return .resume(SessionPlace(backend: backend, account: last), sessionID: sessionID, away: away)
        }
        let place = SessionPlace(backend: backend, account: account)
        guard let previous, let sessionID = previous.sessionID, let previousBackend = previous.backend else {
            return .fresh(place, handoff: nil, away: away)
        }
        // Nowhere better to go: continue where it was.
        if previousBackend == backend.id, account.id == lastAccount {
            return .resume(place, sessionID: sessionID, away: away)
        }
        let reason: String
        if let away, previousBackend != backend.id {
            reason = reasonWords(for: away, persona: persona.info.name)
        } else if previousBackend != backend.id {
            let before = registry.backend(previousBackend)?.displayName ?? previousBackend.rawValue
            reason = "\(persona.info.name) now runs on \(backend.displayName) instead of \(before)"
        } else if let lastAccount, let old = self.account(id: lastAccount) {
            let why =
                accountReadiness[old.id]?.isReady != true
                ? "is not signed in" : AccountPicker.isCooling(accountUsage[old.id], now: now()) ? "has reached its limit" : "is nearly used up"
            reason = "the \(backend.displayName) account it ran on, \(old.label), \(why), so it moved to \(account.label)"
        } else {
            reason = "the \(backend.displayName) account it ran on was removed, so it moved to \(account.label)"
        }
        return .fresh(place, handoff: Handoff(fromBackend: previousBackend, fromAccount: lastAccount, reason: reason), away: away)
    }

    // MARK: - Switching tools

    private func toolName(_ id: BackendID) -> String {
        registry.backend(id)?.displayName ?? id.rawValue
    }

    /// Why the work moved, as a handoff brief gives it.
    private func reasonWords(for away: ToolSwitch, persona: String) -> String {
        switch away.why {
        case .limit:
            "every \(toolName(away.from)) account has reached its usage limit, so \(persona) continues on \(toolName(away.to))"
        case .signedOut:
            "no \(toolName(away.from)) account is signed in, so \(persona) continues on \(toolName(away.to))"
        case .keptFailing:
            "\(toolName(away.from)) kept failing the task, so the King moved \(persona) on to \(toolName(away.to))"
        case .notOnThisComputer:
            "\(toolName(away.from)) cannot be relied on to keep \(persona)'s commands inside the folder on this "
                + "computer, so \(persona) continues on \(toolName(away.to))"
        }
    }

    /// The order's activity line for a session that runs away from its persona's own tool.
    func switchWords(for away: ToolSwitch, persona: PersonaID) -> String {
        switch away.why {
        case .limit: "\(toolName(away.from)) reached its limit; \(name(persona)) continues on \(toolName(away.to))."
        case .signedOut: "No \(toolName(away.from)) account is signed in; \(name(persona)) continues on \(toolName(away.to))."
        case .keptFailing: "\(toolName(away.from)) kept failing; the King moved \(name(persona)) on to \(toolName(away.to))."
        case .notOnThisComputer:
            "\(toolName(away.from)) cannot be relied on to confine commands on this PC; \(name(persona)) works on "
                + "\(toolName(away.to))."
        }
    }

    /// Records that the work `key` names (a task, or MANTRI's part in an
    /// order) runs away from its persona's own tool, and returns the words
    /// for the order's activity. `nil` when that was recorded already.
    ///
    /// From here the work does not move to another tool again, and the
    /// order's report says what happened.
    func noteSwitch(_ away: ToolSwitch, persona: PersonaID, orderID: String, key: String) -> String? {
        guard switchedTools.insert(key).inserted else { return nil }
        let told: String
        switch away.why {
        case .limit: told = "\(toolName(away.from)) reached its limit, so \(name(persona)) continued on \(toolName(away.to))."
        case .signedOut: told = "No \(toolName(away.from)) account was signed in, so \(name(persona)) continued on \(toolName(away.to))."
        case .keptFailing: told = "\(toolName(away.from)) kept failing, so the King moved \(name(persona)) on to \(toolName(away.to))."
        case .notOnThisComputer:
            told = "\(toolName(away.from)) cannot be relied on to confine commands on this PC, so \(name(persona)) "
                + "worked on \(toolName(away.to))."
        }
        if toolSwitches[orderID, default: []].contains(told) == false { toolSwitches[orderID, default: []].append(told) }
        return switchWords(for: away, persona: persona)
    }

    /// What a report adds about the order's work that went on on another tool, if any did.
    func switchesNote(for orderID: String) -> String? {
        guard let told = toolSwitches[orderID], !told.isEmpty else { return nil }
        return "Court note: " + told.joined(separator: " ")
    }

    /// Records which tool and model a step of an order runs on now, and
    /// tells the clients when that is new for the step. `away` is set when
    /// the court switched the step off its member's own tool.
    func recordToolUse(
        on place: SessionPlace, request: SessionRequest, away: ToolSwitch?, orderID: String, delegationID: String?
    ) {
        let use = ToolUse(
            orderID: orderID, persona: request.persona.info.id, delegationID: delegationID, backend: place.backend.id,
            model: place.backend.modelInUse(for: request), switchedFrom: away?.from,
            switchReason: away.map {
                switch $0.why {
                case .limit: .limit
                case .signedOut: .signedOut
                case .keptFailing: .keptFailing
                case .notOnThisComputer: .notOnThisComputer
                }
            }, at: now())
        var recorded = false
        persist { recorded = try store.save(use) }
        if recorded { emit(.toolUsed(use)) }
    }

    static func switchKey(task id: String) -> String { "task:" + id }
    static func switchKey(order id: String) -> String { "order:" + id }

    // MARK: - Handoff briefs

    /// Writes MANTRI's handoff brief for a new conversation in the order's
    /// folder, and returns it. `nil` if it could not be written.
    func writeMantriHandoff(for order: Order, handoff: Handoff, to place: SessionPlace) -> CourtStore.HandoffRecord? {
        var current = OrderRecord(order: order)
        var earlier: [OrderRecord] = []
        persist {
            current = try store.loadRecord(orderID: order.id) ?? current
            earlier = try store.orders(inWorkspace: order.workspacePath).filter { $0.id != order.id }
                .suffix(HandoffBrief.earlierOrderLimit).compactMap { try store.loadRecord(orderID: $0.id) }
        }
        let text = HandoffBrief.forMantri(current: current, earlier: earlier, reason: handoff.reason, name: name)
        return saveHandoff(
            text, orderID: order.id, delegationID: nil, workspacePath: order.workspacePath, handoff: handoff, to: place)
    }

    /// Writes a task's handoff brief and returns it. `nil` if it could not be written.
    func writeTaskHandoff(for delegation: Delegation, handoff: Handoff, to place: SessionPlace) -> CourtStore.HandoffRecord? {
        var activity: [Activity] = []
        persist { activity = try store.loadRecord(orderID: delegation.orderID)?.activity ?? [] }
        let text = HandoffBrief.forTask(delegation, activity: activity, reason: handoff.reason, name: name)
        return saveHandoff(
            text, orderID: delegation.orderID, delegationID: delegation.id,
            workspacePath: orders[delegation.orderID]?.workspacePath ?? delegation.folder ?? "", handoff: handoff, to: place)
    }

    private func saveHandoff(
        _ text: String, orderID: String, delegationID: String?, workspacePath: String, handoff: Handoff, to place: SessionPlace
    ) -> CourtStore.HandoffRecord? {
        let record = CourtStore.HandoffRecord(
            id: UUID().uuidString, orderID: orderID, delegationID: delegationID, workspacePath: workspacePath,
            fromBackend: handoff.fromBackend, fromAccount: handoff.fromAccount, toBackend: place.backend.id,
            toAccount: place.account.id, reason: handoff.reason, text: text, createdAt: now())
        return persist({ try store.save(record) }) ? record : nil
    }
}

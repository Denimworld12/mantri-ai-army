import CourtContract
import Foundation

/// What the court keeps and for how long, at the King's word: ended orders
/// removed once they are older than the King keeps them, every order
/// removed at once, the whole court put back as it was first opened, and
/// the account on each tool that MANTRI, and the members, go to first.
extension CourtCore {
    // MARK: - How long ended orders are kept

    static let keepForKey = "data.keepFor"
    /// The days an order may be kept for. The window offers some of them.
    static let keepForRange = 1...3650

    /// How long ended orders are kept, in days. `nil`: until the King deletes them.
    static func keepForDays(in store: CourtStore) -> Int? {
        (try? store.setting(keepForKey)).flatMap { $0.flatMap(Int.init) }.flatMap { keepForRange.contains($0) ? $0 : nil }
    }

    func keepForDays() -> Int? {
        Self.keepForDays(in: store)
    }

    func setKeepFor(days: Int?) {
        guard takesUpWork else {
            return emit(.settingRefused("This court is only looking at the records, so it cannot change a setting."))
        }
        if let days, !Self.keepForRange.contains(days) {
            return emit(.settingRefused("Orders can be kept for 1 to 3650 days, or until you delete them."))
        }
        guard persist({ try store.setSetting(Self.keepForKey, days.map(String.init)) }) else { return }
        emit(.keepForChanged(days: days))
    }

    /// Removes, from the records and the folder of files sent with orders,
    /// every ended order that ended longer ago than the King keeps them.
    /// Run as the court opens, before anything is read of the records.
    ///
    /// An order is left while any of its work is held for the King's seal
    /// or kept in a task folder: work never brought in is not lost to a
    /// date. Running and set-aside orders have not ended, so they stay too.
    /// Returns the ids of the orders removed.
    @discardableResult
    static func removeOrdersPastKeeping(store: CourtStore, worktreesFolder: URL, now: Date) -> [String] {
        guard let days = keepForDays(in: store) else { return [] }
        let cutoff = now.addingTimeInterval(-TimeInterval(days) * 24 * 3600)
        guard let ended = try? store.endedOrders(), let held = try? store.waitingMerges(),
            let folders = try? store.endedTasksWithOwnFolder()
        else { return [] }
        var keeps = Set(held.map(\.merge.orderID))
        for folder in folders where FileManager.default.fileExists(atPath: folder.worktreeRoot) {
            keeps.insert(folder.delegation.orderID)
        }
        let files = AttachmentStore(
            folder: store.url.deletingLastPathComponent().appendingPathComponent("attachments", isDirectory: true))
        var removed: [String] = []
        for order in ended where (order.endedAt ?? order.createdAt) < cutoff && !keeps.contains(order.id) {
            guard (try? store.deleteOrder(id: order.id)) != nil else { continue }
            files.remove(for: order.id)
            removed.append(order.id)
        }
        return removed
    }

    // MARK: - Deleting every order, and resetting the court

    /// Why the records cannot be cleared now, if they cannot. Nothing at
    /// work is stopped for it, and no work that was never brought in is
    /// thrown away unasked: the King finishes those first.
    private func clearingRefusal() -> String? {
        guard takesUpWork else { return "This court is only looking at the records, so it cannot delete anything." }
        if !orders.isEmpty || turn != nil || !tasks.isEmpty || !preparing.isEmpty || !landing.isEmpty {
            return "Nothing was deleted: an order is running. Stop it first."
        }
        var setAside = 0
        persist { setAside = try store.setAsideOrders().count }
        if setAside > 0 {
            let which = setAside == 1 ? "An order is" : "\(setAside) orders are"
            return "Nothing was deleted: \(which) set aside. Take each one up again and stop it first."
        }
        if !waitingMergeRecords().isEmpty || !reviewSessions.isEmpty {
            return "Nothing was deleted: work is waiting for your seal. Merge it or discard it first."
        }
        if !deleting.isEmpty || !discarding.isEmpty || !merging.isEmpty {
            return "Nothing was deleted: something is being removed or merged now. Try again in a moment."
        }
        return nil
    }

    /// Removes every order with its report, tasks, activity, files sent
    /// with it and kept task folders, and the conversations the tools kept
    /// in the app's own folders for them.
    func deleteAllContent() async {
        if let refusal = clearingRefusal() { return emit(.notice(refusal)) }
        guard let count = await clearRecords() else { return }
        emit(.snapshot(snapshot()))
        emit(
            .notice(
                count == 0
                    ? "There were no orders to delete."
                    : "\(Self.orders(count)) deleted, with everything kept for \(count == 1 ? "it" : "them")."))
    }

    /// Everything `deleteAllContent` removes, then every setting, added
    /// account, direction and saved order: the court as it was first
    /// opened. The King's own sign-ins, and each tool's own folders, stay.
    func resetEverything() async {
        if let refusal = clearingRefusal() { return emit(.notice(refusal)) }
        guard await clearRecords() != nil, persist({ try store.eraseEverything() }) else { return }
        choice = BackendChoice(courtDefault: registry.fallback)
        chosenModels = [:]
        accountChoices = [:]
        for account in addedAccounts { accountReadiness[account.id] = nil }
        addedAccounts = []
        accountUsage = [:]
        workspace = nil
        githubActions = githubActions.filter { $0.value.status == .running }
        githubWaits = [:]
        taskApprovals = [:]
        switchedTools = []
        toolSwitches = [:]
        limitsNoted = []
        emit(.courtReset)
        emit(.snapshot(snapshot()))
        settleReadiness()
        emit(.notice("MANTRI was reset: its records and settings are as they were when it was first opened."))
    }

    /// Removes every ended order and what is kept for it, and MANTRI's
    /// conversation, which holds the orders' words. Returns how many orders
    /// went, or `nil` when a kept folder or an order could not be removed:
    /// then nothing shared with the orders left is taken from under them.
    private func clearRecords() async -> Int? {
        for task in keptTasks() {
            if let problem = await discard(task) {
                emit(.notice("Nothing more was deleted. \(problem)"))
                announceKeptWorktrees()
                return nil
            }
        }
        var ended: [Order] = []
        persist { ended = try store.endedOrders() }
        var count = 0
        for order in ended {
            guard persist({ try store.deleteOrder(id: order.id) }) else {
                emit(.snapshot(snapshot()))
                announceKeptWorktrees()
                return nil
            }
            forgetGitHubActions(ofOrder: order.id)
            count += 1
        }
        // MANTRI's conversation remembers every order: its next one starts afresh.
        guard persist({ try store.forgetAllSessions() }) else { return nil }
        // Folder news points at orders that no longer exist: nothing is left to hear it.
        guard persist({ try store.forgetAllFolderNews() }) else { return nil }
        // Files and the tools' own folders hold nothing an order still needs: none is running or set aside.
        let manager = FileManager.default
        try? manager.removeItem(at: attachments.folder)
        let data = store.url.deletingLastPathComponent()
        for (homes, parts) in Self.toolConversations {
            let root = data.appendingPathComponent(homes, isDirectory: true)
            for home in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                for part in parts { try? manager.removeItem(at: home.appendingPathComponent(part)) }
            }
        }
        announceKeptWorktrees()
        return count
    }

    /// Where Codex and Copilot keep their conversations inside the folders
    /// the app makes for them beside the records, one per account. Only
    /// these go: the rest of each folder links to, or copies, the King's
    /// own sign-in, and a sign-in Codex refreshed in place must not be lost.
    static let toolConversations = [
        ("codex-homes", ["sessions", "archived_sessions", "history.jsonl"]),
        ("copilot-homes", ["session-state"]),
    ]

    private static func orders(_ count: Int) -> String {
        count == 1 ? "1 order" : "\(count) orders"
    }

    // MARK: - The account MANTRI, and the members, go to first

    static func accountChoiceKey(_ use: AccountUse, _ backend: BackendID) -> String {
        "account.\(use.rawValue).\(backend.rawValue)"
    }

    static func readAccountChoices(store: CourtStore, backends: [BackendID]) throws -> [AccountUse: [BackendID: String]] {
        var choices: [AccountUse: [BackendID: String]] = [:]
        for use in AccountUse.allCases {
            for backend in backends {
                if let id = try store.setting(accountChoiceKey(use, backend)) { choices[use, default: [:]][backend] = id }
            }
        }
        return choices
    }

    /// The account the King chose on `backend` for `use`, while it is still one of the tool's.
    func chosenAccount(for use: AccountUse, on backend: BackendID) -> String? {
        guard let id = accountChoices[use]?[backend], accounts(of: backend).contains(where: { $0.id == id }) else { return nil }
        return id
    }

    func chooseAccount(_ accountID: String?, for use: AccountUse, on backendID: BackendID) {
        guard takesUpWork else {
            return emit(.settingRefused("This court is only looking at the records, so it cannot change a setting."))
        }
        guard let backend = registry.backend(backendID) else {
            return emit(.settingRefused("There is no tool named \(backendID.rawValue) in this app."))
        }
        if let accountID, !accounts(of: backendID).contains(where: { $0.id == accountID }) {
            return emit(.settingRefused("\(backend.displayName) has no account \(accountID)."))
        }
        guard persist({ try store.setSetting(Self.accountChoiceKey(use, backendID), accountID) }) else { return }
        accountChoices[use, default: [:]][backendID] = accountID
        announceBackends()
    }
}

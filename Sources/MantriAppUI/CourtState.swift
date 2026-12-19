import CourtContract
import Foundation

/// Everything the window shows, built only from court events.
///
/// A plain value with one way in, `apply`, so what the window shows for a
/// given run of events can be checked without a window.
public struct CourtState: Equatable, Sendable {
    public var court: [PersonaInfo] = []
    public var personas: [PersonaID: PersonaState] = [:]
    /// Whether the tool MANTRI runs on is ready.
    public var readiness: BackendReadiness = .unknown {
        didSet { if readiness != .checking { lastKnownReadiness = readiness } }
    }
    /// What the last finished check found: `readiness`, except while a check runs.
    public private(set) var lastKnownReadiness: BackendReadiness = .unknown
    /// The window shows the court, not the setup screen. A later check leaves
    /// the court on show, and what is open in it, unless it finds the tool unusable.
    public var showsCourt: Bool { lastKnownReadiness.isReady }
    /// Every tool the app knows, with its accounts.
    public var backends: [BackendStatus] = []
    /// Which tool each persona runs on.
    public var backendChoice = BackendChoice()
    public var workspacePath: String?
    /// Oldest first.
    public var records: [OrderRecord] = []
    /// The orders the court is working on, oldest first.
    public var runningOrderIDs: [String] = []
    /// The running orders MANTRI has not taken up yet, oldest first.
    public var waitingOrderIDs: [String] = []
    /// Every session SARATHI has flagged as gone quiet.
    public var stalls: [StallFlag] = []
    private struct Notice: Equatable {
        var text: String
        var isFolderRefusal: Bool
    }
    private var standingNotices: [Notice] = []
    /// Newest last, each told once.
    public var notices: [String] { standingNotices.map(\.text) }
    /// How many refused folders are told of at once. An older one gives way to
    /// a newer. Every other notice stands until it is dismissed.
    public static let folderRefusalLimit = 3
    /// Task folders kept aside (`KeptWorktree` says why).
    public var keptWorktrees: [KeptWorktree] = []
    /// Whether the working folder asks before merging. Only the new window
    /// shows it, with the work held for a merge.
    public var asksBeforeMerging = false
    public var waitingMerges: [WaitingMerge] = []
    /// The order shown in the detail pane. Moving away from an order lets
    /// go of its activity, so only the order being looked at holds it.
    public var selectedOrderID: String? {
        didSet {
            guard oldValue != selectedOrderID, let left = oldValue else { return }
            unloadActivity(of: left)
        }
    }
    /// Orders whose activity is held in full. The rest have none: it is
    /// asked for (`loadOrder`) when the order is shown.
    public var loadedOrderIDs: Set<String> = []
    /// False until the first snapshot arrives.
    public var isLoaded = false

    public init() {}

    public var selectedRecord: OrderRecord? {
        records.first { $0.id == selectedOrderID }
    }

    /// The order on show, when its activity has not been loaded yet.
    public var selectedOrderNeedingActivity: String? {
        guard let selectedOrderID, selectedRecord != nil, !loadedOrderIDs.contains(selectedOrderID) else { return nil }
        return selectedOrderID
    }

    public func isLoaded(_ orderID: String) -> Bool {
        loadedOrderIDs.contains(orderID)
    }

    /// The kept task folders of one order.
    public func keptWorktrees(under orderID: String) -> [KeptWorktree] {
        keptWorktrees.filter { $0.orderID == orderID }
    }

    private mutating func unloadActivity(of orderID: String) {
        loadedOrderIDs.remove(orderID)
        if let index = records.firstIndex(where: { $0.id == orderID }) {
            records[index].activity = []
        }
    }

    public func isRunning(_ orderID: String) -> Bool {
        runningOrderIDs.contains(orderID)
    }

    /// The order is running, but MANTRI has not taken it up yet: it is busy
    /// with another order's turn, and hears orders one at a time.
    public func isWaiting(_ orderID: String) -> Bool {
        waitingOrderIDs.contains(orderID)
    }

    /// Shows a notice. One failure can be told many times over (every write
    /// to records that cannot be written, say), so a notice is shown once while it stands.
    public mutating func addNotice(_ text: String) {
        add(Notice(text: text, isFolderRefusal: false))
    }

    /// Shows why a chosen folder was refused. The King can choose one refused
    /// folder after another, so only the newest few refusals are kept.
    private mutating func addFolderRefusal(_ text: String) {
        add(Notice(text: text, isFolderRefusal: true))
        if standingNotices.count(where: \.isFolderRefusal) > Self.folderRefusalLimit,
            let oldest = standingNotices.firstIndex(where: \.isFolderRefusal)
        {
            standingNotices.remove(at: oldest)
        }
    }

    private mutating func add(_ notice: Notice) {
        guard !notices.contains(notice.text) else { return }
        standingNotices.append(notice)
    }

    public mutating func dismissNotice(at index: Int) {
        guard standingNotices.indices.contains(index) else { return }
        standingNotices.remove(at: index)
    }

    public mutating func dismissAllNotices() {
        standingNotices = []
    }

    /// The sessions SARATHI has flagged under one order.
    public func stalls(under orderID: String) -> [StallFlag] {
        stalls.filter { $0.orderID == orderID }
    }

    /// Why an order cannot be given right now, or `nil` if it can. Work
    /// already under way does not stand in the way: MANTRI hears orders in turn.
    public var orderBlocker: String? {
        if readiness == .checking { return "Checking \(toolName(for: .mantri))…" }
        if !readiness.isReady { return "\(toolName(for: .mantri)) is not ready." }
        if workspacePath == nil { return "Choose a working folder first." }
        if let freeAt = everyAccountResting(on: backend(for: .mantri)) {
            let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(freeAt) ? .omitted : .abbreviated
            return "Every \(toolName(for: .mantri)) account is at its usage limit. The first one frees up at "
                + "\(freeAt.formatted(date: day, time: .shortened)). If the limit was lifted sooner, choose Check Again in Tools and Accounts."
        }
        return nil
    }

    /// When the first account of `tool` frees up, if every signed-in one is
    /// resting at its limit and MANTRI's order cannot go on on another tool.
    private func everyAccountResting(on tool: BackendStatus?) -> Date? {
        let signedIn = tool?.accounts.filter(\.readiness.isReady) ?? []
        let resting = signedIn.compactMap(\.coolingUntil).filter { $0 > Date() }
        guard resting.count == signedIn.count else { return nil }
        let elsewhere = backends.contains { other in
            other.id != tool?.id && other.abilities.canRemoveBuiltInTools
                && other.accounts.contains { $0.readiness.isReady && ($0.coolingUntil ?? .distantPast) <= Date() }
        }
        return backendChoice.switchesTools && elsewhere ? nil : resting.min()
    }

    /// The tool a persona runs on, as the settings screen shows it.
    public func backend(for persona: PersonaID) -> BackendStatus? {
        backends.first { $0.id == backendChoice.backend(for: persona) }
    }

    /// The name of the tool a persona runs on.
    public func toolName(for persona: PersonaID) -> String {
        toolName(backendChoice.backend(for: persona))
    }

    /// A tool's name as the settings screen shows it.
    public func toolName(_ id: BackendID) -> String {
        if let known = backends.first(where: { $0.id == id }) { return known.displayName }
        switch id {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .copilot: return "GitHub Copilot"
        default: return id.rawValue
        }
    }

    /// The "Tools used" lines of an order's report. Empty for an order from
    /// before tools were recorded.
    public func toolsUsed(in record: OrderRecord) -> [ToolsUsed.Line] {
        ToolsUsed.lines(record.toolUses) { toolName($0) }
    }

    public func name(_ persona: PersonaID) -> String {
        court.first { $0.id == persona }?.name ?? persona.rawValue.uppercased()
    }

    public mutating func apply(_ event: CourtEvent) {
        switch event {
        case .snapshot(let snapshot):
            court = snapshot.court
            personas = Dictionary(uniqueKeysWithValues: snapshot.personas.map { ($0.persona, $0) })
            readiness = snapshot.readiness
            backends = snapshot.backends
            backendChoice = snapshot.backendChoice
            workspacePath = snapshot.workspacePath
            // A snapshot carries no activity. The order on show has its
            // activity asked for again.
            records = snapshot.orders
            loadedOrderIDs = []
            runningOrderIDs = snapshot.runningOrderIDs
            waitingOrderIDs = snapshot.waitingOrderIDs
            stalls = snapshot.stalls
            keptWorktrees = snapshot.keptWorktrees
            asksBeforeMerging = snapshot.asksBeforeMerging
            waitingMerges = snapshot.waitingMerges
            if selectedRecord == nil {
                selectedOrderID = snapshot.runningOrderIDs.last ?? snapshot.orders.last?.id
            }
            isLoaded = true

        case .readinessChanged(let readiness):
            self.readiness = readiness

        case .backendsChanged(let backends, let choice):
            self.backends = backends
            backendChoice = choice

        case .workspaceChanged(let path):
            workspacePath = path

        case .personaChanged(let state):
            personas[state.persona] = state

        case .orderChanged(let order):
            if let index = records.firstIndex(where: { $0.id == order.id }) {
                records[index].order = order
            } else {
                records.append(OrderRecord(order: order))
                // A new order has no activity yet, so it is all here.
                loadedOrderIDs.insert(order.id)
                selectedOrderID = order.id
            }
            if order.status == .running {
                if !isRunning(order.id) { runningOrderIDs.append(order.id) }
            } else {
                runningOrderIDs.removeAll { $0 == order.id }
                waitingOrderIDs.removeAll { $0 == order.id }
                stalls.removeAll { $0.orderID == order.id }
            }

        case .delegationChanged(let delegation):
            guard let index = records.firstIndex(where: { $0.id == delegation.orderID }) else { return }
            if let existing = records[index].delegations.firstIndex(where: { $0.id == delegation.id }) {
                records[index].delegations[existing] = delegation
            } else {
                records[index].delegations.append(delegation)
            }

        case .activity(let activity):
            // An order whose activity is not held gets it all when it is loaded.
            guard isLoaded(activity.orderID), let index = records.firstIndex(where: { $0.id == activity.orderID })
            else { return }
            records[index].activity.append(activity)

        case .reportArrived(let report):
            guard let index = records.firstIndex(where: { $0.id == report.orderID }) else { return }
            records[index].report = report

        case .stallsChanged(let flags):
            stalls = flags

        case .waitingOrdersChanged(let orderIDs):
            waitingOrderIDs = orderIDs

        case .orderLoaded(let record):
            guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
            // Only the order on show holds its activity.
            guard record.id == selectedOrderID else { return }
            records[index] = record
            loadedOrderIDs.insert(record.id)

        case .toolUsed(let use):
            guard let index = records.firstIndex(where: { $0.id == use.orderID }) else { return }
            records[index].toolUses.append(use)

        case .attachmentsKept(let orderID, let attachments):
            guard let index = records.firstIndex(where: { $0.id == orderID }) else { return }
            records[index].attachments = attachments

        case .attachmentLoaded:
            // This window does not show the files themselves.
            break

        case .orderDeleted(let orderID):
            records.removeAll { $0.id == orderID }
            runningOrderIDs.removeAll { $0 == orderID }
            waitingOrderIDs.removeAll { $0 == orderID }
            stalls.removeAll { $0.orderID == orderID }
            keptWorktrees.removeAll { $0.orderID == orderID }
            waitingMerges.removeAll { $0.orderID == orderID }
            loadedOrderIDs.remove(orderID)
            if selectedOrderID == orderID { selectedOrderID = records.last?.id }

        case .keptWorktreesChanged(let kept):
            keptWorktrees = kept

        case .askBeforeMergingChanged(let asks):
            asksBeforeMerging = asks

        case .waitingMergesChanged(let merges):
            waitingMerges = merges

        case .githubActionChanged(let action) where action.status == .waiting:
            // This window has no action cards: the new one runs or declines them.
            addNotice(
                "\(court.first { $0.id == action.persona }?.name ?? action.persona.rawValue.uppercased()) asks to run a GitHub "
                    + "action: \(action.command). Choose View > Fallback Window to go back to the app's window and run it or not.")

        // This window shows a reply only once it is finished (.replyWriting).
        case .githubChanged, .githubActionChanged, .signInChanged, .standingChanged, .heldChangesRead, .taskChangesRead, .replyWriting,
             .reviewBeforeMergingChanged, .signInWaitsChanged, .heldWordsChanged, .retryingTasksChanged, .stuckTasksChanged,
             .taskProcessesRead, .roomWaitsChanged,
             // A reset is followed by a snapshot, which this window takes whole.
             .keepForChanged, .courtReset:
            break

        case .notice(let text), .settingRefused(let text):
            addNotice(text)

        case .folderRefused(let text):
            addFolderRefusal(text)

        case .orderRefused(_, let reason), .replyRefused(_, _, _, let reason), .answerRefused(_, let reason):
            addNotice(reason)

        case .questionChanged(let question):
            guard let index = records.firstIndex(where: { $0.id == question.orderID }) else { return }
            if let existing = records[index].questions.firstIndex(where: { $0.id == question.id }) {
                records[index].questions[existing] = question
            } else {
                records[index].questions.append(question)
            }
            // This window has no cards to answer on: the King is told where to answer.
            if question.status == .open {
                addNotice(
                    "\(question.persona.rawValue.uppercased()) is waiting for your answer to “\(question.title)”. Answer it on "
                        + "its card in the app's window: turn the fallback window off under View.")
            }
        }
    }
}

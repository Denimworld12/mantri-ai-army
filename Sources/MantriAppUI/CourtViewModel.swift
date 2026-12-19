import CourtContract
import Foundation
import Observation

/// The window's link to the court: it sends commands and keeps `state` in
/// step with the events that come back. It knows the contract and nothing
/// behind it.
@MainActor
@Observable
public final class CourtViewModel {
    public private(set) var state = CourtState()
    public var draftOrder = ""
    /// The sheet over the window. Buttons and menu commands both open it.
    var sheet: CourtSheet?
    /// The folder dialog is open. The working-folder bar, the empty order
    /// pane and the menu can open it.
    var isChoosingFolder = false
    /// The order on show is asking whether to delete it.
    var isConfirmingDelete = false
    /// Goes up each time the keyboard is asked to go to the order box.
    private(set) var orderBoxRequests = 0
    /// The window is up, on the screen or in the Dock.
    var isOnShow = false

    private let client: any CourtClient
    private var listening: Task<Void, Never>?
    /// Orders whose activity has been asked for and has not yet come.
    private var loading: Set<String> = []

    public init(client: any CourtClient) {
        self.client = client
    }

    /// Starts listening, then asks for the court's state and the check of every tool.
    public func start() {
        guard listening == nil else { return }
        listening = Task { [weak self, client] in
            let events = await client.events()
            await client.send(.refresh)
            await client.send(.checkBackends)
            for await event in events {
                self?.apply(event)
            }
        }
    }

    /// Takes one event from the court, then asks for the activity of the
    /// order on show if it is not there.
    func apply(_ event: CourtEvent) {
        switch event {
        case .snapshot: loading = []
        case .orderLoaded(let record): loading.remove(record.id)
        case .orderDeleted(let orderID): loading.remove(orderID)
        case .orderRefused(let text, _):
            // Back into the box it was sent from, before anything typed since.
            draftOrder = draftOrder.isEmpty ? text : text + "\n" + draftOrder
        default: break
        }
        state.apply(event)
        loadSelectedActivity()
    }

    /// The order shown in the detail pane.
    public var selectedOrderID: String? {
        get { state.selectedOrderID }
        set {
            state.selectedOrderID = newValue
            loadSelectedActivity()
        }
    }

    private func loadSelectedActivity() {
        guard let orderID = state.selectedOrderNeedingActivity, !loading.contains(orderID) else { return }
        loading.insert(orderID)
        send(.loadOrder(orderID: orderID))
    }

    public func checkBackendsAgain() {
        send(.checkBackendsAgain)
    }

    /// Runs `persona`'s sessions on `backend`; with no persona, sets the
    /// court-wide default; with no backend, the persona follows the default.
    public func chooseBackend(_ backend: BackendID?, for persona: PersonaID?) {
        send(.chooseBackend(persona: persona, backend: backend))
    }

    /// Lets a persona whose tool has no account left go on on another tool, or keeps each on its own.
    public func allowToolSwitching(_ allowed: Bool) {
        send(.allowToolSwitching(allowed: allowed))
    }

    /// Runs every session on `backend` on `chosen`, or on the tool's default with `nil`.
    public func chooseModel(_ chosen: String?, for backend: BackendID) {
        send(.chooseModel(backend: backend, model: chosen))
    }

    public func addAccount(backend: BackendID, label: String, configPath: String) {
        send(.addAccount(backend: backend, label: label, configPath: configPath))
    }

    public func removeAccount(_ accountID: String) {
        send(.removeAccount(accountID: accountID))
    }

    public func chooseWorkspace(path: String) {
        send(.chooseWorkspace(path: path))
    }

    /// Takes the folder dialog's outcome. A folder goes to the court, which
    /// answers with the new folder or a notice saying why it was refused. A
    /// failure of the dialog itself is told to the King here, since the court
    /// never hears of it. (Cancelling the dialog is not a failure and does
    /// not come through here.)
    public func folderChoiceEnded(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            chooseWorkspace(path: url.path)
        case .failure(let error):
            state.addNotice("The folder could not be chosen: \(error.localizedDescription)")
        }
    }

    public func issueOrder() {
        let text = draftOrder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, state.orderBlocker == nil else { return }
        draftOrder = ""
        send(.issueOrder(text: text))
    }

    /// Stops one order and every session working on it.
    public func stopOrder(_ orderID: String) {
        guard state.isRunning(orderID) else { return }
        send(.stopOrder(orderID: orderID))
    }

    /// Stops one task and leaves the rest of its order at work.
    public func stopTask(_ delegationID: String) {
        send(.stopTask(delegationID: delegationID))
    }

    /// Removes an order that has ended, with the task folders it kept aside.
    public func deleteOrder(_ orderID: String) {
        guard !state.isRunning(orderID) else { return }
        send(.deleteOrder(orderID: orderID))
    }

    /// Removes a kept task folder and its branch.
    public func removeKeptWorktree(_ delegationID: String) {
        send(.removeKeptWorktree(delegationID: delegationID))
    }

    // MARK: Menu commands

    /// The court is on show with nothing over it, so its buttons can be used.
    private var isCourtInReach: Bool { state.readiness.isReady && isWindowInReach }
    private var isWindowInReach: Bool { state.isLoaded && sheet == nil && !isChoosingFolder && !isConfirmingDelete }

    // Each command can be used exactly when its button can.
    var canGoToOrderBox: Bool { isCourtInReach }
    var canChooseFolder: Bool { isCourtInReach && state.runningOrderIDs.isEmpty }
    var canShowKeptFolders: Bool { isCourtInReach && !state.keptWorktrees.isEmpty }
    var canShowTools: Bool { isWindowInReach }
    var canStopSelectedOrder: Bool { isCourtInReach && state.selectedOrderID.map(state.isRunning) == true }

    func goToOrderBox() {
        guard canGoToOrderBox else { return }
        orderBoxRequests += 1
    }

    /// Stops the order on show, and no other.
    func stopSelectedOrder() {
        guard canStopSelectedOrder, let orderID = state.selectedOrderID else { return }
        stopOrder(orderID)
    }

    public func dismissNotice(at index: Int) {
        state.dismissNotice(at: index)
    }

    public func dismissAllNotices() {
        state.dismissAllNotices()
    }

    private func send(_ command: CourtCommand) {
        Task { [client] in await client.send(command) }
    }
}

/// A sheet the window can show.
enum CourtSheet: String, Identifiable {
    case tools
    case keptFolders

    var id: String { rawValue }
}

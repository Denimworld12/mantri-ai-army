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

    private let client: any CourtClient
    private var listening: Task<Void, Never>?

    public init(client: any CourtClient) {
        self.client = client
    }

    /// Starts listening, then asks for the court's state and the Claude Code check.
    public func start() {
        guard listening == nil else { return }
        listening = Task { [weak self, client] in
            let events = await client.events()
            await client.send(.refresh)
            await client.send(.checkClaude)
            for await event in events {
                self?.state.apply(event)
            }
        }
    }

    /// The order shown in the detail pane.
    public var selectedOrderID: String? {
        get { state.selectedOrderID }
        set { state.selectedOrderID = newValue }
    }

    public func checkClaudeAgain() {
        send(.checkClaude)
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
            state.notices.append("The folder could not be chosen: \(error.localizedDescription)")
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

    public func dismissNotice(at index: Int) {
        guard state.notices.indices.contains(index) else { return }
        state.notices.remove(at: index)
    }

    private func send(_ command: CourtCommand) {
        Task { [client] in await client.send(command) }
    }
}

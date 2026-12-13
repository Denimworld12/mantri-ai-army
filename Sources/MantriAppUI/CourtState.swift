import CourtContract
import Foundation

/// Everything the window shows, built only from court events.
///
/// A plain value with one way in, `apply`, so what the window shows for a
/// given run of events can be checked without a window.
public struct CourtState: Equatable, Sendable {
    public var court: [PersonaInfo] = []
    public var personas: [PersonaID: PersonaState] = [:]
    public var claude: ClaudeReadiness = .unknown
    public var workspacePath: String?
    /// Oldest first.
    public var records: [OrderRecord] = []
    /// The orders the court is working on, oldest first.
    public var runningOrderIDs: [String] = []
    /// Every session SARATHI has flagged as gone quiet.
    public var stalls: [StallFlag] = []
    public var notices: [String] = []
    /// The order shown in the detail pane.
    public var selectedOrderID: String?
    /// False until the first snapshot arrives.
    public var isLoaded = false

    public init() {}

    public var selectedRecord: OrderRecord? {
        records.first { $0.id == selectedOrderID }
    }

    public func isRunning(_ orderID: String) -> Bool {
        runningOrderIDs.contains(orderID)
    }

    /// The sessions SARATHI has flagged under one order.
    public func stalls(under orderID: String) -> [StallFlag] {
        stalls.filter { $0.orderID == orderID }
    }

    /// Why an order cannot be given right now, or `nil` if it can. Work
    /// already under way does not stand in the way: MANTRI hears orders in turn.
    public var orderBlocker: String? {
        if !claude.isReady { return "Claude Code is not ready." }
        if workspacePath == nil { return "Choose a working folder first." }
        return nil
    }

    public func name(_ persona: PersonaID) -> String {
        court.first { $0.id == persona }?.name ?? persona.rawValue.uppercased()
    }

    public mutating func apply(_ event: CourtEvent) {
        switch event {
        case .snapshot(let snapshot):
            court = snapshot.court
            personas = Dictionary(uniqueKeysWithValues: snapshot.personas.map { ($0.persona, $0) })
            claude = snapshot.claude
            workspacePath = snapshot.workspacePath
            records = snapshot.orders
            runningOrderIDs = snapshot.runningOrderIDs
            stalls = snapshot.stalls
            if selectedRecord == nil {
                selectedOrderID = snapshot.runningOrderIDs.last ?? snapshot.orders.last?.id
            }
            isLoaded = true

        case .claudeChanged(let readiness):
            claude = readiness

        case .workspaceChanged(let path):
            workspacePath = path

        case .personaChanged(let state):
            personas[state.persona] = state

        case .orderChanged(let order):
            if let index = records.firstIndex(where: { $0.id == order.id }) {
                records[index].order = order
            } else {
                records.append(OrderRecord(order: order))
                selectedOrderID = order.id
            }
            if order.status == .running {
                if !isRunning(order.id) { runningOrderIDs.append(order.id) }
            } else {
                runningOrderIDs.removeAll { $0 == order.id }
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
            guard let index = records.firstIndex(where: { $0.id == activity.orderID }) else { return }
            records[index].activity.append(activity)

        case .reportArrived(let report):
            guard let index = records.firstIndex(where: { $0.id == report.orderID }) else { return }
            records[index].report = report

        case .stallsChanged(let flags):
            stalls = flags

        case .notice(let text):
            // One failure can be told many times over (every write to records
            // that cannot be written, say). It is shown once while it stands.
            if !notices.contains(text) { notices.append(text) }
        }
    }
}

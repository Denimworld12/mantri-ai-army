import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

@Suite struct CourtStateTests {
    private let at = Date(timeIntervalSince1970: 1000)

    private func order(_ id: String, _ status: OrderStatus) -> Order {
        Order(id: id, text: "Order \(id)", workspacePath: "/work", status: status, createdAt: at)
    }

    private func snapshot(orders: [OrderRecord] = [], running: [String] = []) -> CourtSnapshot {
        CourtSnapshot(
            court: [PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator)],
            personas: [PersonaState(persona: .mantri, status: .idle, detail: "", since: at)],
            claude: .ready(version: "1", path: "/c"), workspacePath: "/work", orders: orders,
            runningOrderIDs: running, stalls: [])
    }

    @Test func aSnapshotLoadsEverythingAndSelectsTheNewestOrder() {
        var state = CourtState()
        #expect(!state.isLoaded)
        state.apply(.snapshot(snapshot(orders: [OrderRecord(order: order("a", .reported)), OrderRecord(order: order("b", .reported))])))
        #expect(state.isLoaded)
        #expect(state.records.map(\.id) == ["a", "b"])
        #expect(state.selectedOrderID == "b")
        #expect(state.name(.mantri) == "MANTRI")
        #expect(state.name(.doot) == "DOOT")
    }

    @Test func aLaterSnapshotKeepsTheKingsSelection() {
        var state = CourtState()
        let orders = [OrderRecord(order: order("a", .reported)), OrderRecord(order: order("b", .reported))]
        state.apply(.snapshot(snapshot(orders: orders)))
        state.selectedOrderID = "a"
        state.apply(.snapshot(snapshot(orders: orders)))
        #expect(state.selectedOrderID == "a")
    }

    @Test func aNewOrderIsSelectedAndEverythingUnderItIsCollected() {
        var state = CourtState()
        state.apply(.snapshot(snapshot(orders: [OrderRecord(order: order("a", .reported))])))
        state.apply(.orderChanged(order("b", .running)))
        #expect(state.selectedOrderID == "b")
        #expect(state.runningOrderIDs == ["b"])

        let delegation = Delegation(
            id: "d", orderID: "b", persona: .acharya, summary: "Plan", brief: "Plan it", status: .running, startedAt: at)
        state.apply(.delegationChanged(delegation))
        var finished = delegation
        finished.status = .completed
        finished.result = "The plan"
        state.apply(.delegationChanged(finished))
        state.apply(.activity(Activity(id: "x", orderID: "b", persona: .acharya, kind: .said, text: "The plan", at: at)))
        state.apply(.activity(Activity(id: "y", orderID: "gone", persona: .acharya, kind: .said, text: "lost", at: at)))
        state.apply(.reportArrived(Report(id: "r", orderID: "b", text: "My King, done.", createdAt: at)))
        state.apply(.orderChanged(order("b", .reported)))

        let record = state.records.last
        #expect(record?.delegations == [finished])
        #expect(record?.activity.map(\.text) == ["The plan"])
        #expect(record?.report?.text == "My King, done.")
        #expect(record?.order.status == .reported)
        #expect(state.runningOrderIDs.isEmpty)
        #expect(state.records.first?.activity.isEmpty == true)
    }

    @Test func aStallFlagIsShownAndDroppedWhenTheOrderEnds() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        state.apply(.orderChanged(order("a", .running)))
        let flag = StallFlag(orderID: "a", delegationID: "t1", persona: .senapati, quietSeconds: 120, flaggedAt: at)
        state.apply(.stallsChanged([flag]))
        #expect(state.stalls(under: "a") == [flag])
        #expect(state.stalls(under: "b").isEmpty)
        state.apply(.orderChanged(order("a", .stopped)))
        #expect(state.stalls.isEmpty)
        #expect(state.runningOrderIDs.isEmpty)
    }

    @Test func severalOrdersRunAtOnceAndEachEndsOnItsOwn() {
        var state = CourtState()
        state.apply(.snapshot(snapshot(orders: [OrderRecord(order: order("a", .running))], running: ["a"])))
        #expect(state.selectedOrderID == "a")
        state.apply(.orderChanged(order("b", .running)))
        // Hearing of a running order again does not list it twice.
        state.apply(.orderChanged(order("b", .running)))
        #expect(state.runningOrderIDs == ["a", "b"])
        #expect(state.isRunning("a") && state.isRunning("b"))

        let flags = [
            StallFlag(orderID: "a", delegationID: "t1", persona: .senapati, quietSeconds: 120, flaggedAt: at),
            StallFlag(orderID: "b", delegationID: nil, persona: .mantri, quietSeconds: 130, flaggedAt: at),
        ]
        state.apply(.stallsChanged(flags))
        state.apply(.orderChanged(order("a", .reported)))
        #expect(state.runningOrderIDs == ["b"])
        // Only the ended order's flags go with it.
        #expect(state.stalls == [flags[1]])
    }

    @Test func theOrderBoxExplainsWhyItIsClosed() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        #expect(state.orderBlocker == nil)

        // Work under way does not close the box: MANTRI hears orders in turn.
        state.apply(.orderChanged(order("a", .running)))
        #expect(state.orderBlocker == nil)
        state.apply(.orderChanged(order("a", .reported)))

        state.apply(.workspaceChanged(path: nil))
        #expect(state.orderBlocker == "Choose a working folder first.")
        state.apply(.claudeChanged(.notInstalled))
        #expect(state.orderBlocker == "Claude Code is not ready.")
    }

    @Test func personaChangesAndNoticesAreKept() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        let working = PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: at)
        state.apply(.personaChanged(working))
        state.apply(.notice("Something to know"))
        #expect(state.personas[.mantri] == working)
        #expect(state.notices == ["Something to know"])
    }

    @Test func aNoticeAlreadyShowingIsNotShownTwice() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        for _ in 0..<3 { state.apply(.notice("The court's records could not be used: disk full")) }
        state.apply(.notice("Something else"))
        state.apply(.notice("The court's records could not be used: disk full"))
        #expect(state.notices == ["The court's records could not be used: disk full", "Something else"])

        // Once dismissed, the same thing happening again is told again.
        state.notices.removeFirst()
        state.apply(.notice("The court's records could not be used: disk full"))
        #expect(state.notices == ["Something else", "The court's records could not be used: disk full"])
    }
}

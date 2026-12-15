import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// A court that only remembers what it was asked.
private actor RecordingClient: CourtClient {
    private(set) var commands: [CourtCommand] = []

    func send(_ command: CourtCommand) async {
        commands.append(command)
    }

    func events() async -> AsyncStream<CourtEvent> {
        AsyncStream { _ in }
    }

    func commands(after wait: Duration = .milliseconds(100)) async -> [CourtCommand] {
        try? await Task.sleep(for: wait)
        return commands
    }

    /// The commands once `count` have come, or whatever came within the
    /// time allowed. Sending is asynchronous, and a loaded machine running
    /// every suite at once can take far longer than a fixed pause.
    func commands(count: Int, within limit: Duration = .seconds(10)) async -> [CourtCommand] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while commands.count < count, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Long enough for a command sent in error to arrive as well.
        try? await Task.sleep(for: .milliseconds(50))
        return commands
    }
}

@Suite @MainActor struct CourtViewModelTests {
    @Test func aChosenFolderIsSentToTheCourt() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.folderChoiceEnded(.success(URL(fileURLWithPath: "/some/folder")))
        #expect(await client.commands(count: 1) == [.chooseWorkspace(path: "/some/folder")])
        #expect(model.state.notices.isEmpty)
    }

    @Test func aFolderDialogFailureIsShownAndNothingIsSent() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.folderChoiceEnded(.failure(CocoaError(.fileReadNoPermission)))

        #expect(model.state.notices.count == 1)
        let notice = model.state.notices.first ?? ""
        #expect(notice.hasPrefix("The folder could not be chosen: "))
        #expect(notice.count > "The folder could not be chosen: ".count, "the reason must be included")
        #expect(await client.commands().isEmpty)

        model.dismissNotice(at: 0)
        #expect(model.state.notices.isEmpty)
    }
    private static let at = Date(timeIntervalSince1970: 1000)

    private static func record(_ id: String) -> OrderRecord {
        OrderRecord(order: Order(id: id, text: id, workspacePath: "/work", status: .reported, createdAt: at))
    }

    private static func snapshot(_ ids: [String]) -> CourtSnapshot {
        CourtSnapshot(
            court: [], personas: [], readiness: .ready(version: "1", path: "/c"), workspacePath: "/work",
            orders: ids.map { record($0) }, runningOrderIDs: [], stalls: [])
    }

    @Test func theOrderOnShowHasItsActivityAskedForOnce() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.apply(.snapshot(Self.snapshot(["a", "b"])))
        model.apply(.notice("anything"))
        #expect(await client.commands(count: 1) == [.loadOrder(orderID: "b")])

        model.apply(.orderLoaded(Self.record("b")))
        model.selectedOrderID = "a"
        model.selectedOrderID = "b"
        #expect(
            await client.commands(count: 3) == [.loadOrder(orderID: "b"), .loadOrder(orderID: "a"), .loadOrder(orderID: "b")])
    }

    @Test func stoppingDeletingAndRemovingAreSentToTheCourt() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.apply(.snapshot(Self.snapshot([])))
        model.apply(.orderChanged(Order(id: "r", text: "r", workspacePath: "/work", status: .running, createdAt: Self.at)))
        model.stopTask("t1")
        // A running order is not deleted; one that has ended is.
        model.deleteOrder("r")
        model.deleteOrder("old")
        model.removeKeptWorktree("t2")
        #expect(
            await client.commands(count: 3) == [
                .stopTask(delegationID: "t1"), .deleteOrder(orderID: "old"), .removeKeptWorktree(delegationID: "t2"),
            ])
    }
}

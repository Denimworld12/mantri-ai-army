import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// A court that only remembers what it was asked.
private actor RecordingClient: CourtClient {
    private(set) var commands: [CourtCommand] = []
    private var waiting: [(count: Int, CheckedContinuation<[CourtCommand], Never>)] = []

    func send(_ command: CourtCommand) async {
        commands.append(command)
        let ready = waiting.filter { $0.count <= commands.count }
        waiting.removeAll { $0.count <= commands.count }
        for waiter in ready { waiter.1.resume(returning: Array(commands.prefix(waiter.count))) }
    }

    /// The first `count` commands, as soon as they have come and however
    /// long that takes. The model sends from the main actor, which the
    /// window suites running alongside can hold for longer than any fixed
    /// limit, so the test's own time limit is what ends a wait that never
    /// ends. Cancelled, it returns what has come.
    func commands(reaching count: Int) async -> [CourtCommand] {
        if commands.count >= count { return Array(commands.prefix(count)) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if Task.isCancelled { waiter.resume(returning: commands) } else { waiting.append((count, waiter)) }
            }
        } onCancel: {
            Task { await self.endWaits() }
        }
    }

    private func endWaits() {
        for waiter in waiting { waiter.1.resume(returning: commands) }
        waiting = []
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
    func commands(count: Int, within limit: Duration = .seconds(30)) async -> [CourtCommand] {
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

    @Test func anOrderIsKeptInTheBoxWhileEveryAccountRests() async {
        func tool(_ limits: [(BackendReadiness, Date?)]) -> CourtEvent {
            let accounts = limits.enumerated().map { index, limit in
                AccountStatus(
                    id: "claude:\(index)", backend: .claude, label: "\(index)", configPath: nil, readiness: limit.0, coolingUntil: limit.1)
            }
            return .backendsChanged(
                [
                    BackendStatus(
                        id: .claude, displayName: "Claude Code", readiness: .ready(version: "1", path: "/c"),
                        abilities: BackendAbilities(
                            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven,
                            canRemoveBuiltInTools: true, resumes: true, listsModels: false),
                        models: [], accounts: accounts, signInHint: "")
                ], BackendChoice())
        }
        let ready = BackendReadiness.ready(version: "1", path: "/c")
        let later = Date().addingTimeInterval(3600)
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.apply(.snapshot(Self.snapshot([])))
        model.draftOrder = "A long order"

        // An account nobody is signed in to is no way out.
        model.apply(tool([(ready, later), (ready, later.addingTimeInterval(60)), (.notInstalled, nil)]))
        #expect(model.state.orderBlocker?.hasPrefix("Every Claude Code account is at its usage limit.") == true)
        model.issueOrder()
        #expect(model.draftOrder == "A long order")
        model.checkBackendsAgain()
        #expect(await client.commands(count: 1) == [.checkBackendsAgain])

        // One with room, or whose rest is over, is enough.
        model.apply(tool([(ready, later), (ready, nil)]))
        #expect(model.state.orderBlocker == nil)
        model.apply(tool([(ready, later), (ready, Date().addingTimeInterval(-1))]))
        #expect(model.state.orderBlocker == nil)
        model.issueOrder()
        #expect(model.draftOrder.isEmpty)
        #expect(await client.commands(count: 2) == [.checkBackendsAgain, .issueOrder(text: "A long order")])
    }

    @Test func aRefusedOrderGoesBackInTheBoxWithTheReasonShown() async {
        let model = CourtViewModel(client: RecordingClient())
        var snapshot = Self.snapshot([])
        snapshot.workspacePath = "/gone"
        model.apply(.snapshot(snapshot))
        model.draftOrder = "A long order"
        model.issueOrder()
        #expect(model.draftOrder.isEmpty)

        model.apply(.workspaceChanged(path: nil))
        model.apply(.orderRefused(text: "A long order", reason: "The working folder is no longer at /gone."))
        #expect(model.draftOrder == "A long order")
        #expect(model.state.notices == ["The working folder is no longer at /gone."])
        // Nothing typed since is lost either.
        model.draftOrder = "More"
        model.apply(.orderRefused(text: "First", reason: "No."))
        #expect(model.draftOrder == "First\nMore")
        // The window offers the choice of a folder.
        #expect(model.state.orderBlocker == "Choose a working folder first.")
    }

    @Test func noOrderIsGivenWhileALaterCheckRuns() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.apply(.snapshot(Self.snapshot([])))
        model.draftOrder = "An order"
        model.apply(.readinessChanged(.checking))
        model.issueOrder()
        #expect(model.draftOrder == "An order")
        #expect(await client.commands().isEmpty)
        model.apply(.readinessChanged(.ready(version: "1", path: "/c")))
        model.issueOrder()
        #expect(await client.commands(count: 1) == [.issueOrder(text: "An order")])
    }

    @Test(.timeLimit(.minutes(1))) func stoppingDeletingAndRemovingAreSentToTheCourt() async {
        let client = RecordingClient()
        let model = CourtViewModel(client: client)
        model.apply(.snapshot(Self.snapshot([])))
        model.apply(.orderChanged(Order(id: "r", text: "r", workspacePath: "/work", status: .running, createdAt: Self.at)))
        model.stopTask("t1")
        // A running order is not deleted; one that has ended is.
        model.deleteOrder("r")
        model.deleteOrder("old")
        model.removeKeptWorktree("t2")
        // Sent in the order they were given, so one sent in error would be among the first three.
        #expect(
            await client.commands(reaching: 3) == [
                .stopTask(delegationID: "t1"), .deleteOrder(orderID: "old"), .removeKeptWorktree(delegationID: "t2"),
            ])
    }
}

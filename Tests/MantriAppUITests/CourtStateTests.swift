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
            readiness: .ready(version: "1", path: "/c"), workspacePath: "/work", orders: orders,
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

    @Test func toolsUsedComeWithTheRecordAndAsTheyStartAndOldOrdersHaveNone() {
        var state = CourtState()
        let first = ToolUse(orderID: "b", persona: .senapati, delegationID: "t", backend: .claude, model: "claude-opus-5-5", at: at)
        state.apply(
            .snapshot(
                snapshot(orders: [OrderRecord(order: order("a", .reported)), OrderRecord(order: order("b", .running), toolUses: [first])])))
        #expect(state.toolsUsed(in: state.records[0]).isEmpty)
        state.apply(
            .toolUsed(
                ToolUse(
                    orderID: "b", persona: .senapati, delegationID: "t", backend: .copilot, model: "gpt-6-luna",
                    switchedFrom: .codex, switchReason: .signedOut, at: at)))
        state.apply(.toolUsed(ToolUse(orderID: "gone", persona: .mantri, backend: .claude, at: at)))
        let lines = state.toolsUsed(in: state.records[1])
        #expect(lines.map(\.persona) == [.senapati])
        #expect(lines.first?.tools == "Claude Code (claude-opus-5-5), then GitHub Copilot (gpt-6-luna)")
        #expect(lines.first?.switches == ["No Codex account was signed in, so it went on on GitHub Copilot."])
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

    @Test func anOrderWaitingForMantriIsToldApartFromOneAtWork() {
        var state = CourtState()
        var first = snapshot(
            orders: [OrderRecord(order: order("a", .running)), OrderRecord(order: order("b", .running))], running: ["a", "b"])
        first.waitingOrderIDs = ["b"]
        state.apply(.snapshot(first))
        #expect(state.isRunning("b") && state.isWaiting("b"))
        #expect(!state.isWaiting("a"))

        // MANTRI takes it up.
        state.apply(.waitingOrdersChanged([]))
        #expect(!state.isWaiting("b"))

        // An order that ends is no longer waiting, whatever was last heard.
        state.apply(.orderChanged(order("c", .running)))
        state.apply(.waitingOrdersChanged(["c"]))
        state.apply(.orderChanged(order("c", .stopped)))
        #expect(state.waitingOrderIDs.isEmpty)
        state.apply(.orderChanged(order("d", .running)))
        state.apply(.waitingOrdersChanged(["d"]))
        state.apply(.orderDeleted(orderID: "d"))
        #expect(state.waitingOrderIDs.isEmpty)
    }

    @Test func onlyTheNewestFolderRefusalsStandAndAllNoticesCanBeDismissed() {
        func refusal(_ index: Int) -> String { "Cannot use /folder-\(index) as the working folder: it does not exist." }
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        for index in 1...5 { state.apply(.folderRefused(refusal(index))) }
        #expect(state.notices == [refusal(3), refusal(4), refusal(5)])
        // The same refusal again is not stacked twice.
        state.apply(.folderRefused(refusal(5)))
        #expect(state.notices == [refusal(3), refusal(4), refusal(5)])

        state.dismissAllNotices()
        #expect(state.notices.isEmpty)
    }

    @Test func folderRefusalsNeverPushOutOtherNotices() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        let others = ["A change outside the folder may not be stopped.", "Nobody is signed in yet.", "The order was not deleted.", "One more."]
        state.apply(.notice(others[0]))
        state.apply(.folderRefused("Refused 1"))
        for other in others[1...] { state.apply(.notice(other)) }
        for index in 2...5 { state.apply(.folderRefused("Refused \(index)")) }
        #expect(state.notices == others + ["Refused 3", "Refused 4", "Refused 5"])

        // Each stands until the King dismisses it.
        state.dismissNotice(at: 0)
        #expect(state.notices == others[1...] + ["Refused 3", "Refused 4", "Refused 5"])
    }

    @Test func aGitHubActionInTheFallbackWindowNamesTheMenuItemThatLeavesIt() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        let action = GitHubAction(
            id: "g1", orderID: "a", delegationID: "t1", persona: .mantri, kind: .cloneRepo,
            command: "gh repo clone o/r /work/r", summary: "Copy o/r", reason: "Asked.", folder: "/work/r",
            status: .waiting, result: nil, createdAt: at)
        state.apply(.githubActionChanged(action))
        // The menu item is the fallback window's toggle (CourtCommands), so the notice names it as the menu does.
        #expect(state.notices.count == 1)
        #expect(state.notices.first?.contains("View > Fallback Window") == true)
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
        state.apply(.readinessChanged(.notInstalled))
        #expect(state.orderBlocker == "Claude Code is not ready.")
        state.apply(.readinessChanged(.checking))
        #expect(state.orderBlocker == "Checking Claude Code…")
    }

    @Test func theOrderBoxStaysOpenWhileEveryClaudeAccountRestsIfCodexCanTakeTheOrder() {
        var state = CourtState()
        state.apply(.snapshot(snapshot()))
        let abilities = BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false)
        let ready = BackendReadiness.ready(version: "1", path: "/c")
        func tool(_ id: BackendID, _ name: String, coolingUntil: Date?) -> BackendStatus {
            BackendStatus(
                id: id, displayName: name, readiness: ready, abilities: abilities,
                accounts: [
                    AccountStatus(
                        id: "\(id.rawValue):ordinary", backend: id, label: "Ordinary", configPath: nil, readiness: ready,
                        coolingUntil: coolingUntil)
                ], signInHint: "")
        }
        let later = Date().addingTimeInterval(3600)
        let claude = tool(.claude, "Claude Code", coolingUntil: later)
        state.apply(.backendsChanged([claude, tool(.codex, "Codex", coolingUntil: nil)], BackendChoice()))
        #expect(state.orderBlocker == nil)
        state.apply(.backendsChanged([claude, tool(.codex, "Codex", coolingUntil: nil)], BackendChoice(switchesTools: false)))
        #expect(state.orderBlocker?.hasPrefix("Every Claude Code account is at its usage limit.") == true)
        state.apply(.backendsChanged([claude, tool(.codex, "Codex", coolingUntil: later)], BackendChoice()))
        #expect(state.orderBlocker?.hasPrefix("Every Claude Code account is at its usage limit.") == true)
    }

    @Test func aLaterCheckLeavesTheCourtOnShowUntilItFindsTheToolUnusable() {
        // First launch: nothing is known until the first check is over.
        var state = CourtState()
        #expect(!state.showsCourt)
        state.apply(.readinessChanged(.checking))
        #expect(!state.showsCourt)
        let ready = BackendReadiness.ready(version: "1", path: "/c")
        state.apply(.readinessChanged(ready))
        #expect(state.showsCourt)

        state.apply(.readinessChanged(.checking))
        #expect(state.showsCourt)
        #expect(state.lastKnownReadiness == ready)
        state.apply(.readinessChanged(.notSignedIn(version: "1", path: "/c")))
        #expect(!state.showsCourt)
        // Looking again from the setup screen stays there.
        state.apply(.readinessChanged(.checking))
        #expect(!state.showsCourt)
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
        state.dismissNotice(at: 0)
        state.apply(.notice("The court's records could not be used: disk full"))
        #expect(state.notices == ["Something else", "The court's records could not be used: disk full"])
    }
    private func line(_ id: String, _ orderID: String) -> Activity {
        Activity(id: id, orderID: orderID, persona: .senapati, kind: .tool, text: "Line \(id)", at: at)
    }

    @Test func activityIsHeldOnlyForTheOrderOnShowOnceItIsLoaded() {
        var state = CourtState()
        state.apply(.snapshot(snapshot(orders: [OrderRecord(order: order("a", .reported)), OrderRecord(order: order("b", .running))], running: ["b"])))
        #expect(state.selectedOrderID == "b")
        // The snapshot has no activity: the order on show needs its own.
        #expect(state.selectedOrderNeedingActivity == "b")
        #expect(!state.isLoaded("b"))
        // A line that comes before the order is loaded is in what is loaded.
        state.apply(.activity(line("1", "b")))
        #expect(state.selectedRecord?.activity.isEmpty == true)

        var full = OrderRecord(order: order("b", .running), activity: [line("1", "b")])
        state.apply(.orderLoaded(full))
        #expect(state.isLoaded("b"))
        #expect(state.selectedOrderNeedingActivity == nil)
        state.apply(.activity(line("2", "b")))
        #expect(state.selectedRecord?.activity.map(\.id) == ["1", "2"])

        // Choosing another order lets go of the first one's activity.
        state.selectedOrderID = "a"
        #expect(!state.isLoaded("b"))
        #expect(state.records.last?.activity.isEmpty == true)
        #expect(state.selectedOrderNeedingActivity == "a")
        // A load that arrives after the King has moved on is not kept.
        full.activity.append(line("2", "b"))
        state.apply(.orderLoaded(full))
        #expect(!state.isLoaded("b"))
        #expect(state.records.last?.activity.isEmpty == true)
        state.apply(.activity(line("3", "b")))
        #expect(state.records.last?.activity.isEmpty == true)

        // A new order needs nothing loaded: it has no activity yet.
        state.apply(.orderChanged(order("c", .running)))
        #expect(state.selectedOrderID == "c")
        #expect(state.isLoaded("c"))
        state.apply(.activity(line("4", "c")))
        #expect(state.selectedRecord?.activity.map(\.id) == ["4"])
    }

    @Test func aDeletedOrderGoesAndTheNewestIsShown() {
        var state = CourtState()
        let kept = KeptWorktree(
            delegationID: "t1", orderID: "b", persona: .senapati, summary: "Build", status: .failed, path: "/trees/t1",
            branch: "mantri/task-t1", endedAt: at)
        let other = KeptWorktree(
            delegationID: "t2", orderID: "a", persona: .senapati, summary: "Build", status: .stopped, path: "/trees/t2",
            branch: "mantri/task-t2", endedAt: at)
        var first = snapshot(orders: [OrderRecord(order: order("a", .reported)), OrderRecord(order: order("b", .failed))])
        first.keptWorktrees = [other, kept]
        state.apply(.snapshot(first))
        #expect(state.keptWorktrees(under: "b") == [kept])

        state.apply(.orderDeleted(orderID: "b"))
        #expect(state.records.map(\.id) == ["a"])
        #expect(state.selectedOrderID == "a")
        #expect(state.keptWorktrees == [other])

        state.apply(.keptWorktreesChanged([]))
        #expect(state.keptWorktrees.isEmpty)
    }
}

import AppKit
import CourtContract
import Foundation
import SwiftUI
import Testing

@testable import MantriAppUI

/// A court that only remembers what it was asked.
private actor AskedCourt: CourtClient {
    private(set) var commands: [CourtCommand] = []
    func send(_ command: CourtCommand) async { commands.append(command) }
    func events() async -> AsyncStream<CourtEvent> { AsyncStream { _ in } }
}

@Suite @MainActor struct CourtCommandsTests {
    private let ready = BackendReadiness.ready(version: "1", path: "/c")

    private func snapshot(readiness: BackendReadiness, running: [String] = [], kept: [KeptWorktree] = []) -> CourtEvent {
        let orders = ["a", "b"].map { id in
            OrderRecord(
                order: Order(
                    id: id, text: id, workspacePath: "/work", status: running.contains(id) ? .running : .reported,
                    createdAt: Date(timeIntervalSince1970: 1000)))
        }
        return .snapshot(
            CourtSnapshot(
                court: [], personas: [], readiness: readiness, workspacePath: "/work", orders: orders,
                runningOrderIDs: running, stalls: [], keptWorktrees: kept))
    }

    private let kept = KeptWorktree(
        delegationID: "t", orderID: "a", persona: .senapati, summary: "Build", status: .stopped, path: "/kept", branch: "b",
        endedAt: nil)

    @Test func stopOrderActsOnTheOrderOnShowAndOnlyWhileItRuns() async {
        let court = AskedCourt()
        let model = CourtViewModel(client: court)
        #expect(!model.canStopSelectedOrder)
        model.apply(snapshot(readiness: ready, running: ["a"]))
        model.selectedOrderID = "b"
        #expect(!model.canStopSelectedOrder)
        model.stopSelectedOrder()
        model.selectedOrderID = "a"
        #expect(model.canStopSelectedOrder)
        model.stopSelectedOrder()

        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while await !court.commands.contains(.stopOrder(orderID: "a")), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await court.commands.contains(.stopOrder(orderID: "a")))
        #expect(await !court.commands.contains(.stopOrder(orderID: "b")))

        model.selectedOrderID = nil
        #expect(!model.canStopSelectedOrder)
    }

    @Test func eachMenuCommandDoesWhatItsButtonDoes() {
        let model = CourtViewModel(client: AskedCourt())
        for command in MenuCommand.allCases {
            #expect(!model.canDo(command))
            model.perform(command)
        }
        #expect(model.sheet == nil && !model.isChoosingFolder && model.orderBoxRequests == 0)

        model.apply(snapshot(readiness: ready, kept: [kept]))
        model.perform(.newOrder)
        #expect(model.orderBoxRequests == 1)
        model.perform(.tools)
        #expect(model.sheet == .tools)
        model.sheet = nil
        model.perform(.keptFolders)
        #expect(model.sheet == .keptFolders)
        model.sheet = nil
        model.perform(.chooseFolder)
        #expect(model.isChoosingFolder)
    }

    @Test func aCommandIsDisabledWheneverItsButtonIs() {
        let model = CourtViewModel(client: AskedCourt())
        func enabled() -> [Bool] {
            [model.canGoToOrderBox, model.canChooseFolder, model.canShowKeptFolders, model.canShowTools]
        }
        // Nothing is on show yet.
        #expect(enabled() == [false, false, false, false])
        // The setup page has only the button for the tools.
        model.apply(snapshot(readiness: .notInstalled, kept: [kept]))
        #expect(enabled() == [false, false, false, true])
        model.apply(snapshot(readiness: ready))
        #expect(enabled() == [true, true, false, true])
        model.apply(snapshot(readiness: ready, running: ["a"], kept: [kept]))
        #expect(enabled() == [true, false, true, true])

        // A sheet, the folder dialog or the delete confirmation covers every button.
        model.apply(snapshot(readiness: ready, kept: [kept]))
        #expect(enabled() == [true, true, true, true])
        for sheet in [CourtSheet.tools, .keptFolders] {
            model.sheet = sheet
            #expect(enabled() == [false, false, false, false])
        }
        model.sheet = nil
        model.isChoosingFolder = true
        #expect(enabled() == [false, false, false, false])
        model.goToOrderBox()
        #expect(model.orderBoxRequests == 0)
        model.isChoosingFolder = false
        #expect(enabled() == [true, true, true, true])
        model.isConfirmingDelete = true
        #expect(enabled() == [false, false, false, false])
        model.isConfirmingDelete = false
        #expect(enabled() == [true, true, true, true])
    }

    @Test func newOrderGoToOrderBoxAndChooseFolderBringUpAWindowThatIsNotUp() {
        let bringUp: Set<MenuCommand> = [.newOrder, .orderBox, .chooseFolder]
        let model = CourtViewModel(client: AskedCourt())
        let page = WebCourt(client: AskedCourt())
        for target in [model, page] as [any CourtMenuTarget] {
            // A launch that left no window up: the court has not been heard yet.
            for command in MenuCommand.allCases {
                #expect(CourtCommands.isEnabled(command, target: target) == bringUp.contains(command))
            }
        }
        // Once the window is up, a command can be used exactly when its button can.
        model.isOnShow = true
        page.isOnShow = true
        for command in MenuCommand.allCases {
            #expect(!CourtCommands.isEnabled(command, target: model))
            #expect(!CourtCommands.isEnabled(command, target: page))
        }
        model.apply(snapshot(readiness: ready, running: ["a"]))
        #expect(CourtCommands.isEnabled(.newOrder, target: model))
        #expect(!CourtCommands.isEnabled(.chooseFolder, target: model))
        model.isOnShow = false
        #expect(CourtCommands.isEnabled(.chooseFolder, target: model))
        // A court that could not open has no commands.
        #expect(!CourtCommands.isEnabled(.newOrder, target: nil))
    }

    @Test func aNotificationPutsItsOrderOnShowInTheFallbackWindow() {
        let model = CourtViewModel(client: AskedCourt())
        model.apply(snapshot(readiness: ready))
        model.sheet = .tools
        #expect(model.selectedOrderID == "b")
        // An order the window does not know, deleted since, say, changes nothing.
        CourtCommands.showOrder("gone", model: model, webCourt: nil, usesFallbackWindow: true)
        #expect(model.selectedOrderID == "b")
        // The app's window is the one on show unless the fallback is turned on.
        CourtCommands.showOrder("a", model: model, webCourt: nil, usesFallbackWindow: false)
        #expect(model.selectedOrderID == "b")
        CourtCommands.showOrder("a", model: model, webCourt: nil, usesFallbackWindow: true)
        #expect(model.selectedOrderID == "a")
        // What is open over the window, and what is typed there, stays.
        #expect(model.sheet == .tools)
    }

    @Test func withTheSettingOffTheAppsWindowOpensAndTheMenuHasNoWayToTheOldOne() throws {
        // A fresh install: the setting has never been written.
        let suiteName = "CourtCommandsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let setting = AppStorage(wrappedValue: CourtWindow.isOnByDefault, CourtWindow.settingKey, store: defaults)
        #expect(!setting.wrappedValue)

        let launch = CourtLaunch.ready(CourtViewModel(client: AskedCourt()), WebCourt(client: AskedCourt()))
        guard case .app(let shown) = MainWindow.choice(launch, usesFallbackWindow: setting.wrappedValue) else {
            Issue.record("The app's window should open")
            return
        }
        #expect(shown === launch.webCourt)
        #expect(!CourtCommands.showsFallbackToggle(usesFallbackWindow: setting.wrappedValue))
    }

    @Test func withTheSettingOnTheOldWindowOpensAndTheMenuShowsTheWayBack() throws {
        let suiteName = "CourtCommandsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // What the README's `defaults write … usesFallbackWindow -bool true` writes.
        #expect(CourtWindow.settingKey == "usesFallbackWindow")
        defaults.set(true, forKey: "usesFallbackWindow")
        let setting = AppStorage(wrappedValue: CourtWindow.isOnByDefault, CourtWindow.settingKey, store: defaults)
        #expect(setting.wrappedValue)

        let launch = CourtLaunch.ready(CourtViewModel(client: AskedCourt()), WebCourt(client: AskedCourt()))
        guard case .fallback(let shown) = MainWindow.choice(launch, usesFallbackWindow: setting.wrappedValue) else {
            Issue.record("The fallback window should open")
            return
        }
        #expect(shown === launch.model)
        #expect(CourtCommands.showsFallbackToggle(usesFallbackWindow: setting.wrappedValue))
    }

    @Test func aCourtThatCouldNotOpenSaysWhyWhicheverWindowIsChosen() {
        for usesFallbackWindow in [false, true] {
            guard case .failed(let reason) = MainWindow.choice(.failed("no disk"), usesFallbackWindow: usesFallbackWindow)
            else {
                Issue.record("The failure should be shown")
                continue
            }
            #expect(reason == "no disk")
        }
    }

    @Test func newOrderPutsTheKeyboardInTheOrderBoxAndKeepsTheDraft() async throws {
        let model = CourtViewModel(client: AskedCourt())
        model.apply(snapshot(readiness: ready))
        model.draftOrder = "Half an order"
        let window = window(OrderBox(model: model), size: CGSize(width: 600, height: 120))
        defer { window.close() }
        try await wait { window.firstResponder is NSTextView }
        window.makeFirstResponder(nil)
        try await wait { !(window.firstResponder is NSTextView) }

        model.goToOrderBox()
        try await wait { window.firstResponder is NSTextView }
        #expect((window.firstResponder as? NSTextView)?.string == "Half an order")
        #expect(model.draftOrder == "Half an order")
    }

    @Test(arguments: ["\u{1b}", "\r"])
    func escapeAndReturnCloseBothSheets(key: String) async throws {
        let model = CourtViewModel(client: AskedCourt())
        model.apply(snapshot(readiness: ready, kept: [kept]))
        var closed = 0
        let sheets = [
            AnyView(BackendSettingsView(model: model) { closed += 1 }),
            AnyView(KeptWorktreeList(state: model.state, remove: { _ in }) { closed += 1 }),
        ]
        for (index, sheet) in sheets.enumerated() {
            let window = window(sheet, size: CGSize(width: 700, height: 700))
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                    keyCode: key == "\r" ? 36 : 53))
            #expect(window.performKeyEquivalent(with: event))
            try await wait { closed == index + 1 }
            #expect(closed == index + 1)
        }
    }

    /// A window that is never put on the screen.
    private func window(_ view: some View, size: CGSize) -> NSWindow {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return window
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}

import AppKit
import CourtContract
import Foundation
import SwiftUI
import Testing
import WebKit

@testable import MantriAppUI

/// The keyboard: Settings > Keyboard, where each command's keys are shown,
/// recorded, taken away and put back, and kept through a restart, with the
/// menu bar on the same keys; F6 from one part of the window to the next; the
/// arrow keys along a list of orders; and Page Up and Page Down on the card
/// while the King writes beside it. Keys are pressed as the Mac sends them,
/// into a web view in a window, wherever the key's own name matters.

// MARK: - A court with orders under way and just ended

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
/// Ended orders are listed in the Orders panel for a week, so these are recent.
private let given = Date().addingTimeInterval(-3600)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func anOrder(_ id: String, _ text: String, _ status: OrderStatus) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: given, endedAt: status == .running ? nil : given)
}

/// At work, with a task; waiting in line; and reported, with a report long enough to scroll.
private func court() -> CourtEvent {
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "")
    let long = String(repeating: "A line of the report that goes on for a while. ", count: 8)
    let report = (["# Done"] + Array(repeating: long, count: 30)).joined(separator: "\n\n")
    let task = Delegation(
        id: "t1", orderID: "a", persona: .senapati, summary: "Add the flag", brief: "Do it well.", status: .running, result: nil,
        branch: "mantri/task-t1", outcome: nil, startedAt: given)
    let orders = [
        OrderRecord(
            order: anOrder("b", "Write the README", .reported), report: Report(id: "r", orderID: "b", text: report, createdAt: given)),
        OrderRecord(order: anOrder("a", "Add a flag", .running), delegations: [task]),
        OrderRecord(order: anOrder("w", "Then rename it", .running)),
    ]
    let personas = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: personas, readiness: ready, backends: [tool], backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: orders, runningOrderIDs: ["a", "w"], waitingOrderIDs: ["w"], stalls: [],
            keptWorktrees: []))
}

// MARK: - Keys as the Mac sends them

/// The page in a window of its own, so that keys reach it as real key presses do.
@MainActor
private final class Keyboard {
    let page: OpenPage
    let window: NSWindow

    init(_ page: OpenPage) throws {
        self.page = page
        window = NSWindow(contentRect: page.web.webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.web.webView
        guard window.makeFirstResponder(page.web.webView) else { throw Late(description: "the web view to take the keys") }
    }

    func close() { window.close() }

    func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }
        // A round trip to the page's process waits for the key to be taken.
        try await page.say()
    }

    func f6(backwards: Bool = false) async throws {
        try await press(String(Character(Unicode.Scalar(UInt32(NSF6FunctionKey))!)), 97, backwards ? [.function, .shift] : .function)
    }
    func escape() async throws { try await press("\u{1b}", 53) }

    /// The part of the window the focus is in (regions.js), and what has it there.
    func whereFocus() async throws -> String {
        try await page.string("(regionHolding(document.activeElement)?.id ?? 'none') + '/' + (document.activeElement.dataset.key || document.activeElement.id)")
    }
}

extension OpenPage {
    /// What a command's keys are now, as the page has them.
    fileprivate func keys(_ id: String) async throws -> String { try await string("keyOf('\(id)')") }
    /// The keys shown on a command's row in Settings > Keyboard.
    fileprivate func shownKeys(_ id: String) async throws -> String { try await text("[data-setting=\"key-\(id)\"] .keys") }
}

// MARK: - Tests

extension WebCourtTests {
    @Test func theKeyboardSettingsShowEveryCommandWithItsKeys() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('keyboard'); draw()")

        #expect(try await page.string("$('#page-list [aria-current=true]').textContent") == "Keyboard")
        #expect(try await page.string("[...document.querySelectorAll('#page-body h2')].map((h) => h.textContent).join('|')") == "Keyboard|Giving an order|Keys that stay as they are")
        // Every command whose keys can change has a row, with the keys it came with, or none.
        let names = try await page.string("[...document.querySelectorAll('#page-body [data-setting^=key-] .words')].map((w) => w.textContent).join('|')")
        #expect(names.components(separatedBy: "|").count == 25)
        for (id, keys) in [("commandSearch", "⌘K"), ("newOrder", "⌘N"), ("terminal", "⌃`"), ("nextRegion", "F6"), ("previousRegion", "⇧F6"),
            ("toggleActivity", "⌥⌘1"), ("copyReport", "⇧⌘C"), ("nextCard", "⇧⌘]"), ("hold", "No key"), ("zoomIn", "⌃⌘="), ("zoomReset", "⌃⌘0")]
        {
            #expect(try await page.shownKeys(id) == keys, "\(id)")
        }
        // As it came, nothing can be put back, and Reset all has nothing to do.
        #expect(try await page.number("document.querySelectorAll('#page-body [data-action=restoreKeys]').length") == 0)
        #expect(try await page.bool("$('#page-body [data-action=askToResetKeys]').disabled"))
        // The keys that stay as they are are shown too.
        let fixed = try await page.string(
            "[...document.querySelectorAll('[data-setting=fixedKeys] .key-row')].map((r) => r.querySelector('.words').textContent + ': ' + [...r.querySelectorAll('kbd')].map((k) => k.textContent).join(' ')).join('\\n')"
        ).components(separatedBy: "\n")
        #expect(fixed.contains("Close what is in front: Esc"))
        #expect(fixed.contains("Scroll the card while you write: Page Up Page Down"))
        #expect(fixed.contains("Choose an answer on a card: ⌘1 ⌘2 ⌘3 ⌘4"))
        // Find a setting finds the page.
        try await page.run("ui.findQuery = 'shortcut'; draw()")
        #expect(try await page.string("$('#page-list button').ariaLabel") == "Keyboard shortcuts, in Keyboard")
        // The menu commands' keys are the menu bar's own.
        let menuKeys = try await page.string("KEY_COMMANDS.filter((c) => c.menu).map((c) => c.id + ' ' + c.keys).join('|')")
        #expect(Set(menuKeys.components(separatedBy: "|")) == Set(MenuCommand.allCases.map { "\($0.rawValue) \($0.defaultKeys)" }))
    }

    @Test func aNewKeyIsRecordedAndRunsTheCommandInPlaceOfTheOld() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('keyboard'); draw()")
        let keys = try Keyboard(page)
        defer { keys.close() }

        // Change… waits for the new keys, and says so.
        try await page.run("$('[data-key=\"recordKey:toggleActivity\"]').focus()")
        try await page.press("[data-key=\"recordKey:toggleActivity\"]")
        #expect(try await page.shownKeys("toggleActivity") == "Press the new keys")
        #expect(try await page.text("[data-key=\"recordKey:toggleActivity\"]") == "Cancel")
        try await keys.press("a", 0, [.control, .command])
        #expect(try await page.keys("toggleActivity") == "⌃⌘A")
        #expect(try await page.shownKeys("toggleActivity") == "⌃⌘A")
        #expect(try await page.string("document.activeElement.dataset.key") == "recordKey:toggleActivity")
        // The app keeps it, and it can be put back as it came.
        try await waitUntil("the app to keep the keys") { page.web.keys == ["toggleActivity": "⌃⌘A"] }
        #expect(try await page.text("[data-setting=\"key-toggleActivity\"] [data-action=restoreKeys]") == "Restore ⌥⌘1")
        #expect(try await !page.bool("$('#page-body [data-action=askToResetKeys]').disabled"))

        // Back in the court, the new keys open the panel and the old ones do nothing.
        try await keys.escape()
        #expect(try await page.string("ui.page") == "null")
        try await keys.press("1", 18, [.option, .command])
        #expect(try await !page.bool("ui.showsActivity"))
        try await keys.press("a", 0, [.control, .command])
        #expect(try await page.bool("ui.showsActivity"))
        // Find a command shows the new keys, and so does a button that names its keys.
        try await page.run("toggleSearch(); draw()")
        #expect(try await page.text("[data-found=\"command:toggleActivity\"] kbd") == "⌃⌘A")
        try await page.run("closeSearch(); draw()")

        // Keys given to a menu command are the menu bar's too, and its old keys leave the menu.
        try await page.run("ACTIONS.openPage('keyboard'); draw()")
        try await page.press("[data-key=\"recordKey:findPastWork\"]")
        try await keys.press("y", 16, [.command, .option])
        #expect(try await page.keys("findPastWork") == "⌥⌘Y")
        try await waitUntil("the menu's keys") { page.web.shortcut(for: .findPastWork) == KeyboardShortcut("y", modifiers: [.command, .option]) }
        try await page.run("ACTIONS.closePage(); draw()")
        #expect(try await page.string("$('#bar-right [data-action=findPastWork]').dataset.tip") == "Find past work (⌥⌘Y)")
        try await keys.press("y", 16, [.command, .option])
        #expect(try await page.bool("finder.isOpen"))
    }

    @Test func keysThatCannotBeUsedAreRefusedWithTheReason() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('keyboard'); draw()")
        let keys = try Keyboard(page)
        defer { keys.close() }
        let note = "[data-setting=\"key-newOrder\"] .refusal"

        try await page.press("[data-key=\"recordKey:newOrder\"]")
        // A letter alone would be typed.
        try await keys.press("j", 38)
        #expect(try await page.text(note) == "J would be typed into a box. Hold ⌘ or ⌃ with it, or use an F key.")
        // macOS's own keys, and the window's keys that stay as they are, are named.
        try await keys.press("q", 12, .command)
        #expect(try await page.text(note) == "⌘Q is Quit, which macOS keeps.")
        try await keys.press("1", 18, .command)
        #expect(try await page.text(note) == "⌘1 is kept for choosing an answer on a card.")
        // Still waiting, and nothing has changed; Escape stops the waiting and keeps the keys.
        #expect(try await page.shownKeys("newOrder") == "Press the new keys")
        try await keys.escape()
        #expect(try await page.shownKeys("newOrder") == "⌘N")
        #expect(try await page.string("ui.page") == "keyboard")
        #expect(try await page.number("document.querySelectorAll('#page-body .refusal').length") == 0)
        #expect(page.web.keys == [:])
    }

    @Test func keysAnotherCommandHasAreNamedAndMoveOnlyWhenTheKingSays() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('keyboard'); draw()")
        let keys = try Keyboard(page)
        defer { keys.close() }

        // ⇧⌘K is Kept folders'. Pressed for New order, it is named, and nothing moves yet.
        try await page.press("[data-key=\"recordKey:newOrder\"]")
        try await keys.press("k", 40, [.shift, .command])
        #expect(
            try await page.text("[data-setting=\"key-newOrder\"] .fact span")
                == "⇧⌘K is already the key for Kept folders. Use it here, and Kept folders has no key.")
        #expect(try await page.keys("newOrder") == "⌘N")
        #expect(try await page.string("document.activeElement.dataset.key") == "moveKeys:newOrder")
        // Keep as they were: nothing changes.
        try await page.press("[data-key=\"keepKeys:newOrder\"]")
        #expect(try await page.keys("newOrder") == "⌘N")
        #expect(try await page.keys("keptFolders") == "⇧⌘K")

        // Use it here: New order takes the keys, and Kept folders is left with none, in the menu bar as well.
        try await page.press("[data-key=\"recordKey:newOrder\"]")
        try await keys.press("k", 40, [.shift, .command])
        try await page.press("[data-key=\"moveKeys:newOrder\"]")
        #expect(try await page.keys("newOrder") == "⇧⌘K")
        #expect(try await page.shownKeys("keptFolders") == "No key")
        try await waitUntil("the menu's keys") { page.web.keys == ["newOrder": "⇧⌘K", "keptFolders": ""] }
        #expect(page.web.shortcut(for: .newOrder) == KeyboardShortcut("k", modifiers: [.command, .shift]))
        #expect(page.web.shortcut(for: .keptFolders) == nil)

        // Restoring Kept folders' keys asks again, since New order has them now.
        try await page.press("[data-key=\"restoreKeys:keptFolders\"]")
        #expect(try await page.text("[data-setting=\"key-keptFolders\"] .fact span").hasPrefix("⇧⌘K is already the key for New order."))
        try await page.press("[data-key=\"keepKeys:keptFolders\"]")
        // New order put back first, then Kept folders: both as they came.
        try await page.press("[data-key=\"restoreKeys:newOrder\"]")
        try await page.press("[data-key=\"restoreKeys:keptFolders\"]")
        #expect(try await page.keys("newOrder") == "⌘N")
        #expect(try await page.keys("keptFolders") == "⇧⌘K")
        try await waitUntil("nothing changed to keep") { page.web.keys == [:] }

        // Remove takes a command's keys away, here and in the menu bar.
        try await page.press("[data-key=\"removeKeys:commandSearch\"]")
        #expect(try await page.shownKeys("commandSearch") == "No key")
        try await waitUntil("the menu's keys") { page.web.shortcut(for: .commandSearch) == nil }
        #expect(try await page.string("document.activeElement.dataset.key") == "recordKey:commandSearch")

        // Reset all, after a question, puts every key back as it came.
        try await page.press("[data-key=\"recordKey:nextRegion\"]")
        try await keys.press(String(Character(Unicode.Scalar(UInt32(NSF7FunctionKey))!)), 98, .function)
        #expect(try await page.keys("nextRegion") == "F7")
        try await page.press("#page-body [data-action=askToResetKeys]")
        #expect(try await page.text("#scrim h2") == "Reset every key?")
        try await page.press("#scrim [data-action=confirm]")
        #expect(try await page.keys("nextRegion") == "F6")
        #expect(try await page.keys("commandSearch") == "⌘K")
        try await waitUntil("every key back as it came") { page.web.keys == [:] }
        #expect(page.web.shortcut(for: .commandSearch) == KeyboardShortcut("k", modifiers: .command))
    }

    @Test func changedKeysAreKeptThroughARestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mantri-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("window.json")

        let first = PretendCourt()
        let web = WebCourt(client: first, memoryFile: file, copyText: { _ in }, openURL: { _ in }, settings: PretendMac())
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitUntil("the page to ask for the court") { await first.commands.contains(.refresh) }
        _ = try await web.webView.callAsyncJavaScript("setKeys('nextRegion', 'F7'); setKeys('hold', '⌃⌘H')", contentWorld: .page)
        try await waitUntil("the keys to be kept") { WindowMemory.read(from: file).keys == ["nextRegion": "F7", "hold": "⌃⌘H"] }

        // A second launch has them before its first key, and the menu bar is on them.
        let second = PretendCourt()
        let again = WebCourt(client: second, memoryFile: file, copyText: { _ in }, openURL: { _ in }, settings: PretendMac())
        again.webView.frame = web.webView.frame
        try await waitUntil("the page to ask for the court") { await second.commands.contains(.refresh) }
        let kept = try await again.webView.callAsyncJavaScript("return [keyOf('nextRegion'), keyOf('hold'), keyOf('previousRegion')].join('|')", contentWorld: .page)
        #expect(kept as? String == "F7|⌃⌘H|⇧F6")

        // A kept key no command could have, from a hand-edited file, say, is let go.
        WindowMemory(keys: ["newOrder": "J", "nowhere": "⌘P", "stopOrder": ""]).write(to: file)
        let third = PretendCourt()
        let later = WebCourt(client: third, memoryFile: file, copyText: { _ in }, openURL: { _ in }, settings: PretendMac())
        later.webView.frame = web.webView.frame
        try await waitUntil("the page to ask for the court") { await third.commands.contains(.refresh) }
        let read = try await later.webView.callAsyncJavaScript("return JSON.stringify(keyChanges)", contentWorld: .page)
        #expect(read as? String == #"{"stopOrder":""}"#)
        // The app lets them go too, so the menu bar never has them.
        try await waitUntil("the app to let them go") { later.keys == ["stopOrder": ""] }
        #expect(later.shortcut(for: .stopOrder) == nil)
        #expect(later.shortcut(for: .newOrder) == KeyboardShortcut("n", modifiers: .command))
    }

    /// On a Dvorak keyboard the key labelled L sits where QWERTY has N (key code 45). The page and the
    /// menu bar both name it by the character typed, so ⌘ with it is ⌘L, not ⌘N.
    @Test func aLetterKeyIsNamedByTheCharacterTypedNotByItsPlaceOnTheKeyboard() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('keyboard'); draw()")
        let keys = try Keyboard(page)
        defer { keys.close() }
        try await page.run("$('[data-key=\"recordKey:toggleActivity\"]').focus()")
        try await page.press("[data-key=\"recordKey:toggleActivity\"]")
        try await keys.press("l", 45, [.control, .command])
        #expect(try await page.keys("toggleActivity") == "⌃⌘L")
    }

    @Test func keysAreWrittenTheWayTheMenuBarReadsThem() {
        #expect(WrittenKeys.shortcut("⇧⌘K") == KeyboardShortcut("k", modifiers: [.command, .shift]))
        #expect(WrittenKeys.shortcut("⌘,") == KeyboardShortcut(",", modifiers: .command))
        #expect(WrittenKeys.shortcut("⌃`") == KeyboardShortcut("`", modifiers: .control))
        #expect(WrittenKeys.shortcut("⌃⌥⇧⌘↩") == KeyboardShortcut(.return, modifiers: [.control, .option, .shift, .command]))
        #expect(WrittenKeys.shortcut("F6") == KeyboardShortcut(KeyEquivalent(Character(Unicode.Scalar(UInt32(NSF6FunctionKey))!)), modifiers: []))
        #expect(WrittenKeys.shortcut("") == nil)
        #expect(WrittenKeys.shortcut("⌘") == nil)
        #expect(WrittenKeys.shortcut("⌘Tab") == nil)
        // Each menu command comes with the key it always had.
        let came: [MenuCommand: KeyboardShortcut] = [
            .tools: KeyboardShortcut(",", modifiers: .command), .newOrder: KeyboardShortcut("n", modifiers: .command),
            .orderBox: KeyboardShortcut("l", modifiers: .command), .stopOrder: KeyboardShortcut(".", modifiers: .command),
            .chooseFolder: KeyboardShortcut("o", modifiers: .command), .keptFolders: KeyboardShortcut("k", modifiers: [.command, .shift]),
            .findPastWork: KeyboardShortcut("f", modifiers: [.command, .shift]), .terminal: KeyboardShortcut("`", modifiers: .control),
            .commandSearch: KeyboardShortcut("k", modifiers: .command),
        ]
        for command in MenuCommand.allCases { #expect(WrittenKeys.shortcut(command.defaultKeys) == came[command], "\(command)") }
    }

    @Test func f6GoesFromOnePartOfTheWindowToTheNextAndBack() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.toggleActivity(); ACTIONS.toggleOrders(); draw(); $('#order-text').focus()")
        let keys = try Keyboard(page)
        defer { keys.close() }

        // From the order box: the Activity panel, the Orders panel, round to the top bar, the figures, and the box again.
        var visited: [String] = []
        for _ in 0..<5 {
            try await keys.f6()
            visited.append(try await keys.whereFocus())
        }
        #expect(visited == ["activity/activity", "orders/openCard:a", "bar/chooseFolder:", "court/showDetails:mantri", "box/order-text"])
        // ⇧F6 goes back the same way.
        try await keys.f6(backwards: true)
        #expect(try await keys.whereFocus() == "court/showDetails:mantri")
        // Coming back to a part brings the focus back to where it was in it.
        try await page.run("$('#bar-right [data-action=hold]').focus()")
        try await keys.f6()
        try await keys.f6(backwards: true)
        #expect(try await keys.whereFocus() == "bar/hold:")

        // With a card open, the card and its thread are parts of their own, and the court behind them is not.
        try await page.run("ACTIONS.openCard('a'); draw(); $('#card-scroll').focus()")
        visited = []
        for _ in 0..<5 {
            try await keys.f6()
            visited.append(try await keys.whereFocus())
        }
        #expect(visited == ["thread/reply-text", "activity/activity", "orders/openCard:a", "bar/hold:", "card/card-scroll"])
        // Read as its chronicle, the card is still a part F6 reaches, where the chronicle is.
        try await page.run("ACTIONS.showView('chronicle'); draw(); withKey('openCard:a', $('#orders')).focus()")
        visited = []
        for _ in 0..<5 {
            try await keys.f6()
            visited.append(try await keys.whereFocus())
        }
        #expect(visited.contains("card/card-chronicle"))
        // With the proceedings folded, F6 still reaches them, at the button that opens them.
        try await page.run("ACTIONS.showView('card'); draw(); if (!ui.foldsThread) ACTIONS.toggleThread(); draw(); $('#card-scroll').focus()")
        try await keys.f6()
        #expect(try await keys.whereFocus() == "thread/toggleThread:")
        try await page.run("if (ui.foldsThread) ACTIONS.toggleThread(); draw()")

        // In the settings: the list on the left and the page.
        try await page.run("ACTIONS.closeCard(); ACTIONS.openPage('tools'); draw(); $('#page-list [aria-current=true]').focus()")
        try await keys.f6()
        #expect(try await keys.whereFocus().hasPrefix("settingsPage/"))
        #expect(try await page.bool("$('#page-body').contains(document.activeElement)"))
        try await keys.f6()
        #expect(try await keys.whereFocus() == "settingsList/openPage:tools")

        // A question in front keeps the keyboard until it is answered.
        try await page.run("ACTIONS.askToResetKeys(); draw()")
        let inDialog = try await page.string("document.activeElement.dataset.key")
        try await keys.f6()
        #expect(try await page.string("document.activeElement.dataset.key") == inDialog)
        #expect(try await page.bool("$('#scrim').contains(document.activeElement)"))
    }

    @Test func theArrowKeysGoAlongAListOfOrdersAndIntoEachRow() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.toggleOrders(); draw(); withKey('openCard:a', $('#orders')).focus()")
        func focused() async throws -> String { try await page.string("document.activeElement.dataset.key") }

        // Up and down from row to row, a group's head between them; Home and End to the ends.
        try await page.press(key: "ArrowDown")
        #expect(try await focused() == "foldGroup:waiting")
        try await page.press(key: "ArrowDown")
        #expect(try await focused() == "openCard:w")
        try await page.press(key: "ArrowUp")
        try await page.press(key: "ArrowUp")
        #expect(try await focused() == "openCard:a")
        try await page.press(key: "End")
        #expect(try await focused() == "openCard:b")
        try await page.press(key: "ArrowDown")
        #expect(try await focused() == "openCard:b")
        try await page.press(key: "Home")
        #expect(try await focused() == "foldGroup:work")

        // → reaches what a row can do: the task at work, which opens its own work; ← comes back.
        try await page.run("withKey('openCard:a', $('#orders')).focus()")
        try await page.press(key: "ArrowRight")
        #expect(try await focused() == "openTask:a|t1")
        try await page.press(key: "ArrowRight")
        #expect(try await focused() == "openTask:a|t1")
        try await page.press(key: "ArrowLeft")
        #expect(try await focused() == "openCard:a")
        // ← from a row goes to its group's head, where ← folds the group and → opens it again.
        try await page.press(key: "ArrowLeft")
        #expect(try await focused() == "foldGroup:work")
        try await page.press(key: "ArrowLeft")
        #expect(try await page.string("$('#group-work').ariaExpanded") == "false")
        #expect(try await !page.bool("withKey('openCard:a', $('#orders'))"))
        #expect(try await focused() == "foldGroup:work")
        try await page.press(key: "ArrowRight")
        #expect(try await page.string("$('#group-work').ariaExpanded") == "true")
        try await page.press(key: "ArrowRight")
        #expect(try await focused() == "openCard:a")
        // Return on the task does what a click does: its own work opens in the card.
        try await page.press(key: "ArrowRight")
        try await page.run("document.activeElement.click()")
        #expect(try await page.string("ui.card + '/' + ui.cardTask") == "a/t1")

        // In the settings' Orders page, up and down go along the rows; left and right still turn the page.
        try await page.run("ACTIONS.closeCard(); ACTIONS.openPage('orders'); draw(); withKey('openCard:w', $('#page')).focus()")
        try await page.press(key: "ArrowDown")
        #expect(try await focused() == "openCard:a")
        try await page.press(key: "ArrowUp")
        #expect(try await focused() == "openCard:w")
        try await page.press(key: "ArrowLeft")
        #expect(try await page.string("ui.page") == "saved")
    }

    @Test func pageUpAndPageDownScrollTheCardWhileTheKingWrites() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('b'); draw(); $('#reply-text').focus()")
        let scroll = "$('#card-scroll').scrollTop"
        #expect(try await page.number("$('#card-scroll').scrollHeight - $('#card-scroll').clientHeight") > 400)

        try await page.run("$('#reply-text').value = 'About the second part'; $('#reply-text').dispatchEvent(new Event('input', { bubbles: true }))")
        try await page.press(key: "PageDown")
        let page1 = try await page.number(scroll)
        #expect(page1 > 100)
        #expect(page1 == (try await page.number("Math.max(40, $('#card-scroll').clientHeight - 48)")))
        try await page.press(key: "PageDown")
        #expect(try await page.number(scroll) > page1)
        // The words and the focus stay where they are.
        #expect(try await page.string("document.activeElement.id") == "reply-text")
        #expect(try await page.string("$('#reply-text').value") == "About the second part")
        try await page.press(key: "PageUp")
        try await page.press(key: "PageUp")
        #expect(try await page.number(scroll) == 0)

        // With no card open, Page Down is left to the page.
        try await page.run("ACTIONS.closeCard(); draw(); $('#order-text').focus()")
        #expect(try await !page.bool("pageTheCard('PageDown')"))
    }
}

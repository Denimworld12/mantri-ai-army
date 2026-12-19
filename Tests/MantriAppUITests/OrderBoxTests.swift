import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The order box as a place to write (orderbox.js): it grows a line at a
/// time, undo takes back a word at a time, the line keys work in it, a slash
/// lists commands, an at-sign names one member to give the order to alone,
/// and the empty box shows its hints in turn.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date().addingTimeInterval(-600)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

/// A court with one order at work, so Stop order has an order to stop.
private func court() -> CourtEvent {
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "")
    let order = Order(id: "a", text: "Add a flag", workspacePath: "/work/almanac", status: .running, createdAt: given)
    let personas = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: personas, readiness: ready, backends: [tool], backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: [OrderRecord(order: order)], runningOrderIDs: ["a"], waitingOrderIDs: [],
            stalls: [], keptWorktrees: []))
}

/// The page in a window of its own, so keys reach it as real key presses do, and the box has them.
@MainActor
private final class BoxKeys {
    let page: OpenPage
    let window: NSWindow

    init(_ page: OpenPage) async throws {
        self.page = page
        window = NSWindow(contentRect: page.web.webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.web.webView
        guard window.makeFirstResponder(page.web.webView) else { throw Late(description: "the web view to take the keys") }
        try await page.run("$('#order-text').focus()")
    }

    func close() { window.close() }

    func press(_ characters: String, _ keyCode: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }
        try await page.say()
    }

    /// Types `words` a key at a time, as the King does.
    func type(_ words: String) async throws {
        for character in words { try await press(String(character), character == " " ? 49 : 0) }
    }

    /// Writes through an input method, as for Japanese: each of `marked` is shown underlined in turn as
    /// the King goes on typing, and then `chosen` is put in its place.
    func compose(_ marked: [String], _ chosen: String) async throws {
        let client = try #require(page.web.webView as? NSTextInputClient)
        let none = NSRange(location: NSNotFound, length: 0)
        for words in marked {
            client.setMarkedText(words, selectedRange: NSRange(location: words.utf16.count, length: 0), replacementRange: none)
            try await page.say()
        }
        client.insertText(chosen, replacementRange: none)
        try await page.say()
    }
}

extension OpenPage {
    fileprivate var box: String { get async throws { try await string("$('#order-text').value") } }
    fileprivate var caret: Double { get async throws { try await number("$('#order-text').selectionStart") } }
    /// The words of the list over the box, item by item.
    fileprivate var listed: [String] {
        get async throws {
            let all = try await string("[...document.querySelectorAll('#box-list [role=option] b')].map((b) => b.textContent).join('|')")
            return all.isEmpty ? [] : all.components(separatedBy: "|")
        }
    }
    /// Writes in the box as typing does, all at once, with the caret at the end.
    fileprivate func write(_ words: String) async throws {
        try await run(
            "const box = $('#order-text'); box.focus(); box.value = \(jsString(words)); box.setSelectionRange(box.value.length, box.value.length); box.dispatchEvent(new Event('input'))"
        )
    }
    /// A key pressed in the box, as a script makes one: macOS's own text keys never see it.
    fileprivate func boxKey(_ key: String, _ more: String = "") async throws {
        try await run(
            "$('#order-text').dispatchEvent(new KeyboardEvent('keydown', {key: \(jsString(key)), bubbles: true, cancelable: true\(more.isEmpty ? "" : ", " + more)}))")
    }
}

private func jsString(_ text: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [text])
    return String(String(data: data, encoding: .utf8)!.dropFirst().dropLast())
}

@MainActor
@Suite struct OrderBoxTests {
    @Test func theBoxGrowsALineAtATimeUpToItsLimitAndKeepsTheCaretInSight() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        var heights: [Double] = []
        var lines = "one"
        for line in 2...9 {
            heights.append(try await page.number("$('#order-text').offsetHeight"))
            lines += "\nline \(line)"
            try await page.write(lines)
        }
        heights.append(try await page.number("$('#order-text').offsetHeight"))
        // A line of 24 points each time, from one line to six, then no more.
        #expect(heights == [38, 62, 86, 110, 134, 158, 158, 158, 158])
        // The caret, on the last line, is in sight.
        #expect(try await page.bool("(() => { const t = $('#order-text'); return t.scrollTop + t.clientHeight >= t.scrollHeight - 1 })()"))
        // And on the first line, once a letter is typed there.
        try await page.run("const t = $('#order-text'); t.setRangeText('x', 0, 0, 'end'); t.dispatchEvent(new Event('input'))")
        #expect(try await page.number("$('#order-text').scrollTop") == 0)
        // ⌃A on the last line, out of sight: the box scrolls to it.
        try await page.run("const t = $('#order-text'); t.setSelectionRange(t.value.length, t.value.length); t.scrollTop = 0")
        try await page.boxKey("a", "ctrlKey: true")
        #expect(try await page.bool("(() => { const t = $('#order-text'); return t.scrollTop + t.clientHeight >= t.scrollHeight - 1 })()"))
        // The court drawn again leaves a box scrolled by hand where it is.
        try await page.run("$('#order-text').scrollTop = 24; draw()")
        #expect(try await page.number("$('#order-text').scrollTop") == 24)
        // A long order brought back whole with ↑ has the caret in sight at its end.
        try await page.run("court.records.at(-1).order.text = $('#order-text').value; ui.draft = ''; drawOrderBox(); $('#order-text').scrollTop = 0")
        try await page.boxKey("ArrowUp")
        #expect(try await page.bool("(() => { const t = $('#order-text'); return t.value.length > 40 && t.scrollTop + t.clientHeight >= t.scrollHeight - 1 })()"))
    }

    @Test func undoTakesBackAWordAtATimeAndRedoPutsItBack() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        let keys = try await BoxKeys(page)
        defer { keys.close() }

        try await keys.type("give the order")
        #expect(try await page.box == "give the order")
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "give the ")
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "give ")
        // Redo puts the word back, with the caret after it.
        try await keys.press("z", 6, [.command, .shift])
        #expect(try await page.box == "give the ")
        #expect(try await page.caret == 9)
        // Undo from the Edit menu comes to the page as the same step back.
        try await page.run("$('#order-text').dispatchEvent(new InputEvent('beforeinput', {inputType: 'historyUndo', cancelable: true, bubbles: true}))")
        #expect(try await page.box == "give ")
        // Deleting goes back a word at a time too.
        try await keys.type("all of it")
        for _ in 0..<4 { try await keys.press("\u{7f}", 51) }
        #expect(try await page.box == "give all o")
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "give all of")
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "give all of it")
        // The words kept for the box are the ones undo left.
        #expect(try await page.string("ui.draft") == "give all of it")
    }

    @Test func wordsWrittenThroughAnInputMethodAreOneStepToUndo() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        let keys = try await BoxKeys(page)
        defer { keys.close() }

        try await keys.type("make ")
        try await keys.compose(["に", "にほ", "にほん"], "日本")
        #expect(try await page.box == "make 日本")
        // One step back is the box as it was before the input method was used, and the next is the word
        // typed before that: never the letters the input method showed on the way.
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "make ")
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "")
        try await keys.press("z", 6, [.command, .shift])
        try await keys.press("z", 6, [.command, .shift])
        #expect(try await page.box == "make 日本")
    }

    @Test func anOrderGivenLeavesNothingToUndoAndTheLastOrderBroughtBackCanBeTakenBack() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        let keys = try await BoxKeys(page)
        defer { keys.close() }

        try await keys.type("ship it")
        try await keys.press("\r", 36)
        try await page.waitForCommand(.issueOrder(text: "ship it"))
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "")
        // ↑ in the empty box brings back the last order; undo takes it away again.
        try await keys.press(String(Character(Unicode.Scalar(UInt32(NSUpArrowFunctionKey))!)), 126, [.function, .numericPad])
        #expect(try await page.box == "Add a flag")
        try await keys.press("z", 6, .command)
        #expect(try await page.box == "")
    }

    @Test func theLineKeysMoveTheCaretAndCutAndPutBack() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.write("first line\nsecond line")
        try await page.run("$('#order-text').setSelectionRange(14, 14)")
        try await page.boxKey("a", "ctrlKey: true")
        #expect(try await page.caret == 11)
        try await page.boxKey("e", "ctrlKey: true")
        #expect(try await page.caret == 22)
        try await page.boxKey("b", "ctrlKey: true")
        try await page.boxKey("b", "ctrlKey: true")
        #expect(try await page.caret == 20)
        try await page.boxKey("f", "ctrlKey: true")
        #expect(try await page.caret == 21)
        // ⌃K cuts to the end of the line; at the end of a line, the line break; one straight after another adds to the cut.
        try await page.run("$('#order-text').setSelectionRange(5, 5)")
        try await page.boxKey("k", "ctrlKey: true")
        #expect(try await page.box == "first\nsecond line")
        try await page.boxKey("k", "ctrlKey: true")
        #expect(try await page.box == "firstsecond line")
        // ⌃Y puts it back where the caret is.
        try await page.run("$('#order-text').setSelectionRange(16, 16)")
        try await page.boxKey("y", "ctrlKey: true")
        #expect(try await page.box == "firstsecond line line\n")
        #expect(try await page.string("ui.draft") == "firstsecond line line\n")
        // Each cut and put back is a step that undo takes back.
        try await page.boxKey("z", "metaKey: true")
        #expect(try await page.box == "firstsecond line")
        try await page.boxKey("z", "metaKey: true")
        try await page.boxKey("z", "metaKey: true")
        #expect(try await page.box == "first line\nsecond line")
    }

    @Test func theLineKeysCannotBeGivenToACommandAndAreListedWithTheKeysThatStay() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        for keys in ["⌃A", "⌃E", "⌃B", "⌃F", "⌃K", "⌃Y"] {
            #expect(try await page.string("whyNotKeys('\(keys)')").contains("order box"), "\(keys)")
        }
        try await page.run("ACTIONS.openPage('keyboard'); draw()")
        let fixed = try await page.text("[data-setting=fixedKeys]")
        #expect(fixed.contains("Cut to the end of the line in the order box, and put it back⌃K⌃Y"))
        #expect(fixed.contains("Undo and redo in the order box, a word at a time⌘Z⇧⌘Z"))
    }

    @Test func aSlashListsTheCommandsAndReturnRunsTheOneChosen() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.write("/")
        #expect(try await page.bool("!$('#box-list').hidden"))
        let all = try await page.listed
        for command in ["/feedback", "/stop", "/list", "/card", "/chronicle"] { #expect(all.contains(command), "\(command)") }
        // Typing narrows the list; ↓ and ↑ choose in it.
        try await page.write("/c")
        #expect(try await page.listed == ["/card", "/chronicle"])
        try await page.boxKey("ArrowDown")
        #expect(try await page.string("$('#order-text').getAttribute('aria-activedescendant')") == "box-item-1")
        // Escape closes the list and leaves the words.
        try await page.boxKey("Escape")
        #expect(try await page.bool("$('#box-list').hidden"))
        #expect(try await page.box == "/c")

        // Return on /stop stops the order at work, and empties the box.
        try await page.write("/sto")
        #expect(try await page.listed == ["/stop"])
        try await page.boxKey("Enter")
        try await page.waitForCommand(.stopOrder(orderID: "a"))
        #expect(try await page.box == "")
        #expect(await !page.court.commands.contains { if case .issueOrder = $0 { true } else { false } })
    }

    @Test func theViewSwitchAndFeedbackRunFromTheBox() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.string("currentView()") == "card")
        try await page.write("/list")
        try await page.boxKey("Enter")
        #expect(try await page.string("currentView()") == "list")

        // Feedback takes the words after it, and opens MANTRI's page of issues with them written in.
        try await page.write("/feedback The arrows are slow")
        #expect(try await page.text("#box-tip").contains("opens it in your browser"))
        try await page.boxKey("Enter")
        try await waitUntil("the feedback page to open") { !page.opened.isEmpty }
        let opened = try #require(page.opened.first)
        let parts = try #require(URLComponents(url: opened, resolvingAgainstBaseURL: false))
        #expect(parts.host == "github.com" && parts.path.hasSuffix("/issues/new"))
        #expect(parts.queryItems?.first { $0.name == "title" }?.value == "Feedback: The arrows are slow")
        #expect(parts.queryItems?.first { $0.name == "body" }?.value == "The arrows are slow")
        #expect(try await page.box == "")
    }

    @Test func wordsThatOnlyStartWithASlashAreGivenAsAnOrder() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        // A path is not a command.
        try await page.write("/Users/me/notes: tidy them")
        try await page.boxKey("Enter")
        try await page.waitForCommand(.issueOrder(text: "/Users/me/notes: tidy them"))
        // Nor is a command with words after it that takes none.
        try await page.write("/stop the build from running twice")
        try await page.boxKey("Enter")
        try await page.waitForCommand(.issueOrder(text: "/stop the build from running twice"))
        #expect(await !page.court.commands.contains(.stopOrder(orderID: "a")))
    }

    @Test func anAtSignNamesOneMemberToGiveTheOrderTo() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await page.write("@")
        // Only the members that take tasks: not MANTRI, nor the court's services.
        #expect(try await page.listed == ["@ACHARYA", "@SENAPATI"])
        try await page.write("@se")
        #expect(try await page.listed == ["@SENAPATI"])
        try await page.boxKey("Tab")
        #expect(try await page.box == "@SENAPATI ")
        #expect(try await page.bool("$('#box-list').hidden"))
        #expect(try await page.text("#box-tip") == "If MANTRI gives out work for this order, only SENAPATI gets it.")
        try await page.write("@SENAPATI build it")
        try await page.boxKey("Enter")
        try await page.waitForCommand(.issueOrder(text: "@SENAPATI build it"))
        // A name in the middle of an order names no one.
        try await page.write("Ask @senapati")
        #expect(try await page.bool("$('#box-tip').hidden"))
    }

    @Test func theEmptyBoxShowsItsHintsInTurnAndAOneLetterShortcutAShortOne() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        let first = try await page.text("#order-box .hint .roomy")
        #expect(first == "Your order for MANTRI")
        var seen = [first]
        for _ in 0..<7 {
            try await page.run("turnBoxHint()")
            seen.append(try await page.text("#order-box .hint .roomy"))
        }
        // A narrow box keeps its short hint.
        #expect(try await page.text("#order-box .hint .narrow") == "Your order")
        #expect(seen.contains("Type / for commands"))
        #expect(seen.contains("⌘Z takes back a word at a time"))
        #expect(seen.last == first)
        #expect(Set(seen).count == 7)
        // With words in the box, the hint waits.
        try await page.write("a")
        try await page.run("turnBoxHint()")
        #expect(try await page.text("#order-box .hint .roomy") == first)
        // A question mark alone shows the box's keys.
        #expect(try await page.bool("$('#box-tip').hidden"))
        try await page.write("?")
        #expect(try await page.bool("!$('#box-tip').hidden"))
        #expect(try await page.text("#box-tip").contains("⌃K ⌃Y cut to the line's end, put back"))
    }
}

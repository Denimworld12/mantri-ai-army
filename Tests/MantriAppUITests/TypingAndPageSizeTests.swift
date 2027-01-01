import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The page size (⌘+ ⌘− ⌘0), ⌘L, the keyboard in the order box from launch, an
/// order typed while the court starts, words that outlast a restart, and ↑ for
/// the last order.

/// A court that remembers what it was asked and says what it is told to say.
private actor ListeningCourt: CourtClient {
    private(set) var commands: [CourtCommand] = []
    private var listeners: [AsyncStream<CourtEvent>.Continuation] = []

    func send(_ command: CourtCommand) async { commands.append(command) }

    func events() async -> AsyncStream<CourtEvent> {
        let (stream, continuation) = AsyncStream<CourtEvent>.makeStream()
        listeners.append(continuation)
        return stream
    }

    func say(_ event: CourtEvent) {
        for listener in listeners { listener.yield(event) }
    }
}

/// A folder of the test's own for the window's memory, removed when it is let go.
private final class MemoryFolder {
    let url: URL
    var file: URL { url.appendingPathComponent("window.json") }

    init() throws {
        let base = ProcessInfo.processInfo.environment["MANTRI_TEST_TEMP"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        url = base.appendingPathComponent("mantri-window-memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var kept: WindowMemory { WindowMemory.read(from: file) }
}

/// The window's page with the shipped files, fed with court events.
@MainActor
private final class TypingPage {
    let court = ListeningCourt()
    let web: WebCourt

    init(memory: URL? = nil) async throws {
        web = WebCourt(client: court, memoryFile: memory, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitFor("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitFor("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); draw()")
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
    }

    /// Types into the order box as the King would, a whole piece at once.
    func type(_ words: String) async throws {
        try await run("const box = $('#order-text'); box.value += words; box.dispatchEvent(new Event('input'))", ["words": words])
    }
    func run(_ script: String, _ arguments: [String: Any]) async throws {
        _ = try await web.webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
    }
    func press(key: String) async throws {
        try await run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', bubbles: true, cancelable: true}))")
    }
    var focused: String { get async throws { try await string("document.activeElement.id") } }
    var box: String { get async throws { try await string("$('#order-text').value") } }

    func waitForCommand(_ command: CourtCommand) async throws {
        try await waitFor("\(command)") { await self.court.commands.contains(command) }
    }

    /// Puts the page in a window that is never on the screen, so keys come to it as real key presses do.
    func inWindow() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: web.webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web.webView
        window.makeFirstResponder(web.webView)
        return window
    }

    func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) async throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(
                try #require(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }
        // The web view takes a key in its own process: a round trip there waits for it.
        try await say()
    }
}

private struct TooLate: Error, CustomStringConvertible {
    var description: String
}

@MainActor
private func waitFor(_ what: String, _ isSo: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while try await !isSo() {
        guard ContinuousClock.now < deadline else { throw TooLate(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: - A court to show

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
]

private func tool(readiness: BackendReadiness = ready) -> BackendStatus {
    BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: readiness,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "")
}

private func order(_ id: String, _ text: String, _ status: OrderStatus = .reported, at seconds: TimeInterval = 0) -> OrderRecord {
    OrderRecord(order: Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start + seconds))
}

private func snapshot(readiness: BackendReadiness = ready, folder: String? = "/work/almanac", orders: [OrderRecord] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: readiness, backends: [tool(readiness: readiness)], backendChoice: BackendChoice(), workspacePath: folder,
            orders: orders, runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [],
            stalls: [], keptWorktrees: []))
}

// MARK: - The page size

@Suite struct PageSizeTests {
    @Test func theSizesGoFrom80To150PercentAndStopAtEachEnd() {
        #expect(PageSize.steps.first == 0.8 && PageSize.steps.last == 1.5)
        #expect(PageSize.size(after: .larger, from: 1) == 1.1)
        #expect(PageSize.size(after: .smaller, from: 1) == 0.9)
        #expect(PageSize.size(after: .larger, from: 1.5) == nil)
        #expect(PageSize.size(after: .smaller, from: 0.8) == nil)
        #expect(PageSize.size(after: .actual, from: 1.3) == 1)
        #expect(PageSize.size(after: .actual, from: 1) == nil)
        // A size from elsewhere is taken as the nearest step.
        #expect(PageSize.nearest(to: 3) == 1.5)
        #expect(PageSize.size(after: .larger, from: 1.04) == 1.1)
        #expect(PageSize.words(1.2) == "120%")
    }

    @Test func theMemoryReadsWhatItCanAndStartsAfreshOnTheRest() throws {
        let folder = try MemoryFolder()
        #expect(WindowMemory.read(from: folder.file) == WindowMemory())
        WindowMemory(drafts: ["order": "Half an order"], pageSize: 1.2).write(to: folder.file)
        #expect(folder.kept == WindowMemory(drafts: ["order": "Half an order"], pageSize: 1.2))

        try Data(#"{"pageSize": 9, "drafts": 4, "later": true}"#.utf8).write(to: folder.file)
        #expect(folder.kept == WindowMemory(drafts: [:], pageSize: 1.5))
        try Data("not json".utf8).write(to: folder.file)
        #expect(folder.kept == WindowMemory())
        // With no file it is kept while the app runs, and nothing is written.
        WindowMemory(pageSize: 1.4).write(to: nil)
        #expect(WindowMemory.read(from: nil) == WindowMemory())
    }
}

@Suite(.serialized) @MainActor struct TypingAndPageSizeTests {
    @Test func thePageGrowsAndShrinksInStepsAndKeepsItsSizeForTheNextLaunch() async throws {
        let folder = try MemoryFolder()
        let page = try await TypingPage(memory: folder.file)
        try await page.say(snapshot())
        #expect(page.web.webView.pageZoom == 1)
        #expect(!page.web.canChangePageSize(.actual))

        page.web.changePageSize(.larger)
        #expect(page.web.webView.pageZoom == 1.1)
        try await waitFor("the size to be said") { try await page.text("#toast") == "Page size 110%" }
        for _ in 0..<10 { page.web.changePageSize(.larger) }
        #expect(page.web.pageSize == 1.5)
        #expect(!page.web.canChangePageSize(.larger))
        #expect(page.web.canChangePageSize(.smaller) && page.web.canChangePageSize(.actual))
        page.web.changePageSize(.actual)
        #expect(page.web.webView.pageZoom == 1)
        for _ in 0..<10 { page.web.changePageSize(.smaller) }
        #expect(page.web.webView.pageZoom == 0.8)
        #expect(!page.web.canChangePageSize(.smaller))
        page.web.changePageSize(.larger)
        #expect(folder.kept.pageSize == 0.9)

        // The page itself is laid out at the size: a larger page has less room in the same window.
        try await waitFor("the page to be laid out larger") { try await page.string("innerWidth") == "\(Int((1180 / 0.9).rounded()))" }

        let next = try await TypingPage(memory: folder.file)
        #expect(next.web.pageSize == 0.9)
        #expect(next.web.webView.pageZoom == 0.9)
    }

    @Test func commandEqualsMakesThePageLargerWithRealKeyPresses() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        let window = page.inWindow()
        defer { window.close() }
        try await page.press("=", 24, .command, in: window)
        try await waitFor("a larger page") { page.web.pageSize == 1.1 }
        // Nothing was typed.
        #expect(try await page.box == "")
    }

    // MARK: ⌘L and the keyboard at launch

    @Test func theOrderBoxHasTheKeyboardFromLaunchAndCommandLBringsItBack() async throws {
        let page = try await TypingPage()
        // Before the court is heard, so the first words typed land in the box.
        #expect(try await page.focused == "order-text")
        try await page.say(snapshot(orders: [order("a", "First")]))
        #expect(try await page.focused == "order-text")

        try await page.type("Half an ord")
        try await page.run("ACTIONS.openCard('a'); draw(); $('#card-scroll').focus()")
        try await waitFor("the menu to follow") { page.web.canDo(.orderBox) }
        page.web.perform(.orderBox)
        try await waitFor("the order box") { try await page.focused == "order-text" }
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.box == "Half an ord")

        // From the settings and a member's details, too; never past a question being asked.
        try await page.run("ACTIONS.openPage('tools'); draw()")
        page.web.perform(.orderBox)
        try await waitFor("the order box") { try await page.focused == "order-text" }
        try await page.run("ACTIONS.askToDelete('a'); draw()")
        try await waitFor("the menu to follow") { !page.web.canDo(.orderBox) }
    }

    @Test func whatIsTypedInTheOrderBoxStaysAsTypedThoughTheMacMakesDashesAndCurlsQuotes() async throws {
        let page = try await TypingPage()
        let window = page.inWindow()
        defer { window.close() }
        #expect(try await page.focused == "order-text")

        // Key by key, as the Mac types: each word is checked as it ends.
        let typed = "Add a --lines option, run \"make test\" and 'lint' as it's done "
        for character in typed { page.web.webView.insertText(String(character)) }
        try await page.say()
        try await waitFor("the words to land") { try await page.box.count >= typed.count - 1 }
        #expect(try await page.box == typed)
    }

    @Test func theFallbackWindowTakesCommandLAsItsOwnOrderBox() {
        let model = CourtViewModel(client: ListeningCourt())
        #expect(!model.canDo(.orderBox))
        model.apply(snapshot())
        model.perform(.orderBox)
        #expect(model.orderBoxRequests == 1)
    }

    // MARK: Type-ahead

    @Test func anOrderTypedWhileTheCourtStartsGoesOnceItIsReady() async throws {
        let page = try await TypingPage()
        // Typed and given before the court has even been heard.
        try await page.type("Mend line 19")
        try await page.press(key: "Enter")
        try await page.say(snapshot(readiness: .unknown))
        // The court is on show while the tool is looked for, not the setup screen.
        #expect(try await page.bool("$('#setup').hidden"))
        #expect(try await page.text("#blocker") == "Looking for Claude Code… Your order goes to MANTRI as soon as it is ready.")
        #expect(try await page.box == "Mend line 19")
        #expect(try await !page.bool("$('#give').disabled"))
        try await page.say(.readinessChanged(.checking))
        #expect(try await page.text("#blocker") == "Checking Claude Code… Your order goes to MANTRI as soon as it is ready.")
        #expect(await !page.court.commands.contains { if case .issueOrder = $0 { true } else { false } })

        try await page.say(.readinessChanged(ready))
        try await page.waitForCommand(.issueOrder(text: "Mend line 19"))
        #expect(try await page.box == "")
        #expect(try await !page.bool("$('#blocker')"))
    }

    @Test func anOrderTypedWhileTheCourtStartsStaysInItsBoxIfTheToolCannotBeUsed() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot(readiness: .checking))
        try await page.type("Mend line 19")
        try await page.press(key: "Enter")
        #expect(try await page.text("#blocker").hasSuffix("Your order goes to MANTRI as soon as it is ready."))
        try await page.say(.readinessChanged(.notInstalled))
        #expect(try await page.text("#setup h1") == "Claude Code is not installed")
        try await page.say(.readinessChanged(ready))
        // It was never sent, and it waits in the box for Return.
        #expect(try await page.box == "Mend line 19")
        #expect(try await !page.bool("ui.waitsToGo"))
        #expect(await !page.court.commands.contains { if case .issueOrder = $0 { true } else { false } })
    }

    @Test func wordsTypedAfterAnOrderWasHeldBackWaitForReturnAgain() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot(readiness: .checking))
        try await page.type("Mend line")
        try await page.press(key: "Enter")
        try await page.type(" 19")
        #expect(try await page.text("#blocker") == "Checking Claude Code…")
        try await page.say(.readinessChanged(ready))
        #expect(try await page.box == "Mend line 19")
        try await page.press(key: "Enter")
        try await page.waitForCommand(.issueOrder(text: "Mend line 19"))
        #expect(await page.court.commands.filter { if case .issueOrder = $0 { true } else { false } }.count == 1)
    }

    @Test func anOrderThatCannotGoForAReasonThatStaysIsNotHeldBack() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot(folder: nil))
        try await page.type("Mend line 19")
        try await page.press(key: "Enter")
        #expect(try await !page.bool("ui.waitsToGo"))
        try await page.say(.workspaceChanged(path: "/work/almanac"))
        #expect(try await page.box == "Mend line 19")
        #expect(await !page.court.commands.contains { if case .issueOrder = $0 { true } else { false } })
    }

    // MARK: Words that outlast a restart

    @Test func theWordsInTheOrderBoxAreThereAfterARestart() async throws {
        let folder = try MemoryFolder()
        do {
            let page = try await TypingPage(memory: folder.file)
            try await page.say(snapshot())
            try await page.type("Half an order,\nwith a second line")
            try await waitFor("the words to be kept") { folder.kept.drafts["order"] == "Half an order,\nwith a second line" }
        }
        let page = try await TypingPage(memory: folder.file)
        // There before the court is heard, and still once it is.
        #expect(try await page.box == "Half an order,\nwith a second line")
        try await page.say(snapshot())
        #expect(try await page.box == "Half an order,\nwith a second line")
        #expect(try await page.bool("$('#order-box').classList.contains('has-text')"))

        // Given, the box is empty, and so is what is kept.
        try await page.press(key: "Enter")
        try await page.waitForCommand(.issueOrder(text: "Half an order,\nwith a second line"))
        try await waitFor("the kept words to go") { folder.kept.drafts["order"] == nil }
    }

    @Test func aRefusedOrderIsKeptAsItGoesBackIntoItsBox() async throws {
        let folder = try MemoryFolder()
        let page = try await TypingPage(memory: folder.file)
        try await page.say(snapshot())
        try await page.say(.orderRefused(text: "The order", reason: "The records cannot be written."))
        try await waitFor("the words to be kept") { folder.kept.drafts["order"] == "The order" }
    }

    @Test func thePageComesBackWithTheWordsItHadWhenItWasLost() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot())
        try await page.type("Typed just now")
        try await waitFor("the words to reach the app") { page.web.keptDraft(in: "order") == "Typed just now" }
        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        try await waitFor("the court to be asked for again") { await page.court.commands.filter { $0 == .refresh }.count == 2 }
        try await page.say(snapshot())
        #expect(try await page.box == "Typed just now")
        #expect(try await page.string("LOCALE") == WebCourt.locale)
    }

    // MARK: ↑ for the last order

    @Test func upInTheEmptyBoxBringsBackTheLastOrder() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot(orders: [order("a", "First"), order("b", "Second, \"quoted\"", at: 60)]))
        try await page.run("ui.isHeld = true; setStillness()")
        let window = page.inWindow()
        defer { window.close() }
        try await page.run("$('#order-text').focus()")
        let up = (String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), UInt16(126))
        try await page.press(up.0, up.1, in: window)
        #expect(try await page.box == "Second, \"quoted\"")
        #expect(try await page.string("[$('#order-text').selectionStart, $('#order-text').selectionEnd]") == "16,16")
        // With words in the box, ↑ moves in them as it always has.
        try await page.press(up.0, up.1, in: window)
        #expect(try await page.box == "Second, \"quoted\"")
        try await page.press("\r", 36, in: window)
        try await page.waitForCommand(.issueOrder(text: "Second, \"quoted\""))
    }

    @Test func upInAnEmptyBoxWithNoOrdersYetDoesNothing() async throws {
        let page = try await TypingPage()
        try await page.say(snapshot())
        try await page.press(key: "ArrowUp")
        #expect(try await page.box == "")
    }

    // MARK: With the cards' reply boxes

    @Test func theWordsInACardsReplyBoxAreThereAfterARestart() async throws {
        let folder = try MemoryFolder()
        let orders = [order("o1", "Write the README")]
        do {
            let page = try await TypingPage(memory: folder.file)
            try await page.say(snapshot(orders: orders))
            try await page.run("ACTIONS.openCard('o1'); draw()")
            try await page.run("const box = $('#reply-text'); box.value = 'And the changelog'; box.dispatchEvent(new Event('input', {bubbles: true}))")
            try await waitFor("the reply to be kept") { folder.kept.drafts["reply:order:o1"] == "And the changelog" }
        }
        // Words kept for an order since deleted are let go.
        var memory = folder.kept
        memory.drafts["reply:order:gone"] = "Lost words"
        memory.write(to: folder.file)
        let page = try await TypingPage(memory: folder.file)
        try await page.say(snapshot(orders: orders))
        try await page.run("ACTIONS.openCard('o1'); draw()")
        #expect(try await page.string("$('#reply-text').value") == "And the changelog")
        try await waitFor("the words for the deleted order to go") { folder.kept.drafts["reply:order:gone"] == nil }
        #expect(folder.kept.drafts["reply:order:o1"] == "And the changelog")
    }

    /// Words written for a task that ends are kept under it until a follow-up can take them (the card
    /// thread). A restart in between keeps them, and once the follow-up box has them they are kept there alone.
    @Test func wordsForAnEndedTaskOutlastARestartAndAreKeptOnceInTheFollowUp() async throws {
        let folder = try MemoryFolder()
        func record(_ orderStatus: OrderStatus, _ task: DelegationStatus) -> OrderRecord {
            var record = order("o1", "Write the README", orderStatus)
            record.delegations = [
                Delegation(
                    id: "t1", orderID: "o1", persona: .senapati, summary: "Write it", brief: "Write the README.", status: task,
                    result: task == .running ? nil : "Written.", startedAt: start, endedAt: task == .running ? nil : start + 60)
            ]
            return record
        }
        do {
            let page = try await TypingPage(memory: folder.file)
            try await page.say(snapshot(orders: [record(.running, .running)]))
            try await page.run("ACTIONS.openCard('o1'); draw()")
            #expect(try await page.string("$('#reply-text').placeholder") == "Your command to SENAPATI")
            try await page.run("const box = $('#reply-text'); box.value = 'Use pnpm.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
            try await waitFor("the words to be kept") { folder.kept.drafts["reply:task:t1"] == "Use pnpm." }
        }
        // The task handed its work back while the app was closed; the order is still at work.
        let page = try await TypingPage(memory: folder.file)
        try await page.say(snapshot(orders: [record(.running, .completed)]))
        try await page.run("ACTIONS.openCard('o1'); draw()")
        #expect(try await page.text("#reply-note").contains("“Use pnpm.”"))
        #expect(folder.kept.drafts["reply:task:t1"] == "Use pnpm.")
        // The order reports: the follow-up box takes them, and they are kept there and nowhere else.
        try await page.say(.orderChanged(Order(id: "o1", text: "Write the README", workspacePath: "/work/almanac", status: .reported, createdAt: start)))
        #expect(try await page.string("$('#reply-text').value") == "Use pnpm.")
        try await waitFor("the words to move") { folder.kept.drafts["reply:order:o1"] == "Use pnpm." }
        try await waitFor("the task's copy to go") { folder.kept.drafts["reply:task:t1"] == nil }
    }
}

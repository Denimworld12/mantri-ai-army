import AppKit
import CourtContract
import Foundation
import LocalTerminal
import Testing
import WebKit

@testable import MantriAppUI

/// A court that only listens; the terminal pane never speaks to it.
private actor QuietCourt: CourtClient {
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

/// A shell that remembers what it was given and says what it is told to.
private final class FakeShell: PaneShell, @unchecked Sendable {
    let folder: URL
    let startSize: PseudoTerminal.Size
    private let events: @Sendable (PseudoTerminal.Event) -> Void
    private let lock = NSLock()
    private var typed = Data()
    private var sizesGiven: [PseudoTerminal.Size] = []
    private var holdsGiven: [Bool] = []
    private var closesGiven = 0
    private var hasEnded = false

    init(folder: URL, size: PseudoTerminal.Size, events: @escaping @Sendable (PseudoTerminal.Event) -> Void) {
        self.folder = folder
        startSize = size
        self.events = events
    }

    var written: String { lock.withLock { String(decoding: typed, as: UTF8.self) } }
    var sizes: [PseudoTerminal.Size] { lock.withLock { sizesGiven } }
    var holds: [Bool] { lock.withLock { holdsGiven } }
    var closes: Int { lock.withLock { closesGiven } }

    func write(_ data: Data) { lock.withLock { typed.append(data) } }
    func resize(_ size: PseudoTerminal.Size) { lock.withLock { sizesGiven.append(size) } }
    func holdOutput(_ isHeld: Bool) { lock.withLock { holdsGiven.append(isHeld) } }
    /// Ends at once, as a shell that takes its hang-up does. Once it has
    /// ended it says nothing more, as `PseudoTerminal` does.
    func close() {
        let isOver = lock.withLock {
            closesGiven += 1
            return hasEnded
        }
        if !isOver { say(.ended(.killed(signal: SIGHUP))) }
    }

    func say(_ event: PseudoTerminal.Event) {
        if case .ended = event { lock.withLock { hasEnded = true } }
        events(event)
    }
    func say(_ text: String) { say(.output(Data(text.utf8))) }
}

@MainActor
private final class Shells {
    var started: [FakeShell] = []
    var refuses = false

    func room(home: URL) -> TerminalRoom {
        TerminalRoom(home: home) { [unowned self] folder, size, events in
            if refuses { throw POSIXError(.EACCES) }
            let shell = FakeShell(folder: folder, size: size, events: events)
            started.append(shell)
            return shell
        }
    }
}

// `Late` and `waitUntil` are WebCourtTests' own, shared in the module.

private let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private func snapshot(folder: String?) -> CourtEvent {
    let members = [
        PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
        PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    ]
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "")
    return .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, backends: [tool], backendChoice: BackendChoice(), workspacePath: folder, orders: [],
            runningOrderIDs: [], waitingOrderIDs: [], stalls: [], keptWorktrees: []))
}

/// The page as the app shows it, with the terminal pane's shells from `room`.
@MainActor
private final class PageWithTerminal {
    let court = QuietCourt()
    let web: WebCourt

    init(room: TerminalRoom, folder: String? = folder.path) async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in }, terminals: room)
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitUntil("the page to ask for the court") { await self.court.commands.contains(.refresh) }
        await court.say(snapshot(folder: folder))
        try await waitUntil("the court") { try await self.bool("court.isLoaded") }
        try await waitUntil("the menu to offer the terminal") { self.web.canDo(.terminal) }
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }

    /// What the terminal shows, with wrapped lines joined again.
    func screen() async throws -> String {
        try await string(
            """
            (() => {
              if (!pane.term) return "";
              const b = pane.term.buffer.active;
              let out = "";
              for (let i = 0; i < b.length; i++) {
                const line = b.getLine(i);
                out += (line.isWrapped ? "" : "\\n") + line.translateToString(true);
              }
              return out;
            })()
            """)
    }

    /// Types as the King would, through xterm.
    func type(_ text: String) async throws {
        try await web.webView.callAsyncJavaScript("pane.term.input(text, true)", arguments: ["text": text], contentWorld: .page)
    }

    func waitForScreen(containing text: String) async throws {
        try await waitUntil("the terminal to show \(text)") { try await self.screen().contains(text) }
    }

    /// Gives the page a frame every sixtieth of a second, as a window on the screen has. This one is off
    /// the screen, so WebKit holds the page hidden and runs no animation frames at all, and xterm draws
    /// what the shell prints, into its rows and into the copy of them VoiceOver reads, only in a frame.
    func drawAsOnTheScreen() async throws {
        try await run("window.requestAnimationFrame = (f) => setTimeout(() => f(performance.now()), 1000 / 60); window.cancelAnimationFrame = clearTimeout")
    }
}

@Suite(.serialized) @MainActor struct TerminalPaneTests {
    @Test func itsButtonOpensTheKingsOwnShellInTheWorkingFolder() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: URL(fileURLWithPath: "/")))
        #expect(try await page.bool("$('#terminal').hidden"))
        try await page.run("document.querySelector('#bar-right [data-action=toggleTerminal]').click()")

        try await waitUntil("a shell") { shells.started.count == 1 }
        let shell = shells.started[0]
        #expect(shell.folder == folder)
        #expect(shell.startSize.columns > 20 && shell.startSize.rows > 3)
        #expect(try await !page.bool("$('#terminal').hidden"))
        #expect(try await page.bool("document.body.classList.contains('has-terminal')"))
        // The court's own parts share what is left above it.
        #expect(try await page.bool("$('#app').getBoundingClientRect().bottom <= $('#terminal').getBoundingClientRect().top + 1"))
        #expect(try await page.bool("$('#terminal').contains(document.activeElement)"))

        // Its first line says whose it is.
        try await page.waitForScreen(containing: "This is your own terminal, not the court's")
        #expect(try await page.screen().split(separator: "\n").first?.hasPrefix("This is your own terminal, not the court's") == true)
        try await waitUntil("the folder in its strip") { try await page.string("$('#terminal .where')?.textContent") == folder.lastPathComponent }
        #expect(try await page.string("$('#terminal').getAttribute('aria-label')") == "Your own terminal, not the court's")
        #expect(try await page.string("$('#bar-right [data-action=toggleTerminal]').getAttribute('aria-label')").hasPrefix("Hide"))
    }

    @Test func withNoWorkingFolderItOpensInTheHomeFolder() async throws {
        let shells = Shells()
        let home = URL(fileURLWithPath: "/")
        let page = try await PageWithTerminal(room: shells.room(home: home), folder: nil)
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        #expect(shells.started[0].folder == home)
    }

    @Test func bytesGoBothWays() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        let shell = shells.started[0]

        shell.say("$ \u{1b}[31mred\u{1b}[0m and plain, ✓ café\r\n")
        try await page.waitForScreen(containing: "$ red and plain, ✓ café")
        // Split inside a character, as a read can be.
        let bytes = Array("naïve\r\n".utf8)
        shell.say(.output(Data(bytes[..<3])))
        shell.say(.output(Data(bytes[3...])))
        try await page.waitForScreen(containing: "naïve")

        try await page.type("ls -la é\r")
        try await waitUntil("the typing to reach the shell") { shell.written == "ls -la é\r" }
        try await page.type("\u{3}")
        try await waitUntil("Control-C") { shell.written.hasSuffix("\u{3}") }
        // The court heard none of it.
        #expect(await page.court.commands.allSatisfy { [.refresh, .checkBackends, .checkGitHub].contains($0) })
    }

    @Test func itsSizeGoesToTheShell() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        try await page.run("pane.term.resize(101, 33)")
        // Any size given, not the last: the pane also fits itself to its box whenever its ResizeObserver
        // is told the box was laid out, and a web view off the screen lays out when it gets round to it,
        // which on a loaded machine can be after this resize. That fit sends its own size, rightly, after ours.
        try await waitUntil("the new size") { shells.started[0].sizes.contains(.init(columns: 101, rows: 33)) }
        // Taller pane, more rows.
        try await page.run("setTerminalHeight(200); fitTerminal()")
        let rows = try await page.run("return pane.term.rows") as? Int ?? 0
        #expect(rows > 3)
        try await page.run("setTerminalHeight(420); fitTerminal()")
        try await waitUntil("more rows") { (shells.started[0].sizes.last?.rows ?? 0) > rows }
    }

    @Test func whenTheShellEndsItSaysSoAndReturnStartsANewOne() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        shells.started[0].say("bye\r\n")
        shells.started[0].say(.ended(.exited(3)))
        try await page.waitForScreen(containing: "The shell ended (exit 3). Press Return for a new one.")
        // Its last words came first.
        let screen = try await page.screen()
        #expect(screen.range(of: "bye")!.lowerBound < screen.range(of: "The shell ended")!.lowerBound)
        try await page.type("x")
        #expect(shells.started.count == 1)
        try await page.type("\r")
        try await waitUntil("a new shell") { shells.started.count == 2 }
        #expect(shells.started[0].written.isEmpty)
    }

    @Test func hidingKeepsTheShellAndNewShellReplacesIt() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        let first = shells.started[0]

        page.web.perform(.terminal)
        try await waitUntil("the pane to hide") { try await page.bool("$('#terminal').hidden") }
        #expect(try await page.string("document.activeElement.id") == "order-text")
        #expect(first.closes == 0)
        page.web.perform(.terminal)
        try await waitUntil("the pane again") { try await !page.bool("$('#terminal').hidden") }
        #expect(shells.started.count == 1)

        try await page.run("document.querySelector('#terminal [data-action=newShell]').click()")
        try await waitUntil("a new shell") { shells.started.count == 2 }
        #expect(first.closes == 1)
        // What the old one still says goes nowhere.
        first.say("stale words\r\n")
        shells.started[1].say("fresh words\r\n")
        try await page.waitForScreen(containing: "fresh words")
        #expect(try await !page.screen().contains("stale words"))
        #expect(try await !page.screen().contains("The shell was ended"))
    }

    @Test func whileVoiceOverRunsWhatTheShellPrintsCanBeRead() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        try await page.drawAsOnTheScreen()
        page.web.screenReaderChanged(isOn: true)
        try await waitUntil("the page to hear of it") { try await page.bool("pane.screenReader") }
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        let shell = shells.started[0]

        // Its lines are kept where VoiceOver reads them, and what comes is read aloud. The copy starts
        // with the lines already on the screen, its first line among them; what the shell prints after
        // that reaches the copy only when the pane draws it.
        let lines = "[...document.querySelectorAll('#terminal .xterm-accessibility-tree > [role=listitem]')].map((row) => row.textContent).join('\\n')"
        try await waitUntil("the first line for VoiceOver") { try await page.string(lines).contains("This is your own terminal, not the court's") }
        shell.say("$ ls\r\nprinted-by-ls\r\n")
        try await waitUntil("the lines for VoiceOver") { try await page.string(lines).contains("printed-by-ls") }
        #expect(try await page.string("$('#terminal .xterm-accessibility-tree').getAttribute('role')") == "list")
        try await waitUntil("it to be read aloud") {
            try await page.string("$('#terminal .live-region[aria-live]')?.textContent").contains("printed-by-ls")
        }
        // Far more than is read aloud: it says so, in the court's own words.
        shell.say((1...30).map { "row \($0)\r\n" }.joined())
        try await waitUntil("the rest left to the lines") {
            try await page.string("$('#terminal .live-region').textContent").contains("More came than can be read aloud; move through the lines to read it.")
        }

        // Turned off, the pane keeps no copy; turned on again, it has the lines on the screen at once.
        page.web.screenReaderChanged(isOn: false)
        try await waitUntil("no copy") { try await !page.bool("$('#terminal .xterm-accessibility')") }
        page.web.screenReaderChanged(isOn: true)
        try await waitUntil("the lines again") { try await page.string(lines).contains("row 30") }

        // A page that loads again is told at once.
        page.web.webView.reload()
        try await waitUntil("the page to ask again") { await page.court.commands.filter { $0 == .refresh }.count == 2 }
        try await waitUntil("the page to hear of it again") { try await page.bool("typeof pane === 'object' && pane.screenReader") }
    }

    @Test func withNoScreenReaderThePaneKeepsNoCopyOfItsLines() async throws {
        let shells = Shells()
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        page.web.screenReaderChanged(isOn: false)
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }
        shells.started[0].say("plain\r\n")
        try await page.waitForScreen(containing: "plain")
        // Keeping one would cost time on every line drawn.
        #expect(try await page.bool("pane.term.options.screenReaderMode === false"))
        #expect(try await !page.bool("$('#terminal .xterm-accessibility')"))
    }

    @Test func aShellThatCannotStartIsSaid() async throws {
        let shells = Shells()
        shells.refuses = true
        let page = try await PageWithTerminal(room: shells.room(home: folder))
        page.web.perform(.terminal)
        try await page.waitForScreen(containing: "The shell could not be started")
        #expect(try await page.string("pane.id") == "null")
    }

    @Test func noShellOutlivesItsPageOrTheApp() async throws {
        let shells = Shells()
        let room = shells.room(home: folder)
        let page = try await PageWithTerminal(room: room)
        page.web.perform(.terminal)
        try await waitUntil("a shell") { shells.started.count == 1 }

        // The page loads again: the shell it showed is hung up.
        page.web.webView.reload()
        try await waitUntil("the first shell to go") { shells.started[0].closes == 1 }
        try await waitUntil("the room to empty") { room.isEmpty }

        try await waitUntil("the page to ask again") { await page.court.commands.filter { $0 == .refresh }.count == 2 }
        await page.court.say(snapshot(folder: folder.path))
        try await waitUntil("the page again") { try await page.bool("typeof pane === 'object' && court.isLoaded") }
        try await waitUntil("the menu") { page.web.canDo(.terminal) }
        page.web.perform(.terminal)
        try await waitUntil("another shell") { shells.started.count == 2 }
        // The app quits.
        await page.web.closeTerminals()
        #expect(shells.started[1].closes == 1)
        #expect(room.isEmpty)
    }

    @Test func quittingDoesNotWaitOnAShellThatEndedWhileItsLastOutputWasOnItsWay() async throws {
        var shell: FakeShell?
        let room = TerminalRoom(home: folder) { folder, size, events in
            let made = FakeShell(folder: folder, size: size, events: events)
            shell = made
            return made
        }
        var isSlow = true
        room.callPage = { script, _ in
            while isSlow, script.contains("terminalOutput") { try await Task.sleep(for: .milliseconds(5)) }
        }
        defer { isSlow = false }
        room.openTerminal(id: "a", folder: folder.path, size: .init(columns: 80, rows: 24))
        let fake = try #require(shell)

        // Its last words are still on their way to the page when it ends.
        fake.say("bye")
        fake.say(.ended(.exited(0)))
        // The room hears the shell on the main queue, in order: this comes after both.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }

        // The app quits before the page has taken them.
        let began = ContinuousClock.now
        await room.closeAllAndWait()
        #expect(ContinuousClock.now - began < .seconds(1))
        #expect(room.isEmpty)
    }

    @Test func theRoomHoldsAShellThePageHasNotCaughtUpWith() async throws {
        var shell: FakeShell?
        let room = TerminalRoom(home: folder) { folder, size, events in
            let made = FakeShell(folder: folder, size: size, events: events)
            shell = made
            return made
        }
        var calls: [(String, [String: Any])] = []
        var isSlow = true
        room.callPage = { script, arguments in
            calls.append((script, arguments))
            while isSlow, script.contains("terminalOutput") { try await Task.sleep(for: .milliseconds(5)) }
        }
        room.openTerminal(id: "a", folder: folder.path, size: .init(columns: 80, rows: 24))
        let fake = try #require(shell)

        // Far more than the page is taking.
        var sent = Data()
        for i in 0..<24 {
            let part = Data(repeating: UInt8(65 + i), count: 64 * 1024)
            sent.append(part)
            fake.say(.output(part))
        }
        fake.say(.ended(.exited(0)))
        try await waitUntil("the shell to be held") { fake.holds == [true] }
        isSlow = false
        try await waitUntil("the ending") { calls.last?.0.contains("terminalEnded") == true }
        #expect(fake.holds == [true, false])

        let outputs = calls.filter { $0.0.contains("terminalOutput") }
        let received = outputs.reduce(into: Data()) { $0.append(Data(base64Encoded: $1.1["data"] as! String)!) }
        #expect(received == sent)
        #expect(outputs.allSatisfy { ($0.1["data"] as! String).count <= (TerminalRoom.sendAtMost / 3 + 1) * 4 })
        #expect(calls.first?.0.contains("terminalStarted") == true)
        #expect((calls.last?.1["how"] as? [String: Any])?["code"] as? Int == 0)
        #expect(room.isEmpty)
    }

    @Test func aRealShellThroughThePage() async throws {
        // The Mac's own pseudo-terminal, with a plain sh rather than the King's login shell.
        let room = TerminalRoom(home: folder) { folder, size, events in
            try PseudoTerminal(
                shell: .init(path: "/bin/sh"), folder: folder, size: size,
                environment: PseudoTerminal.environment(from: ["PATH": "/usr/bin:/bin", "HOME": folder.path, "PS1": "$ ", "HISTFILE": ""]),
                onEvent: events)
        }
        let page = try await PageWithTerminal(room: room)
        page.web.perform(.terminal)
        try await page.type("cd . && pwd -P && echo \"real-$((6*7))\"\r")
        try await page.waitForScreen(containing: "real-42")
        #expect(try await page.screen().contains(folder.path))
        // The pane's size reaches the shell before what is typed after it. The size is the pane's own,
        // fitted to a shorter box, not one set on xterm by hand: the pane also fits itself whenever its
        // ResizeObserver is told of a layout, which off the screen can come late, and a late fit to
        // this same box changes nothing, where it would undo a size set by hand before `stty` ran.
        let rowsBefore = try await page.run("return pane.term.rows") as? Int ?? 0
        let size = try await page.run("setTerminalHeight(180); fitTerminal(); return [pane.term.rows, pane.term.cols]") as? [Int] ?? []
        try #require(size.count == 2)
        #expect(size[0] < rowsBefore)
        try await page.type("stty size\r")
        try await page.waitForScreen(containing: "\n\(size[0]) \(size[1])")

        await page.web.closeTerminals()
        #expect(room.isEmpty)
    }
}

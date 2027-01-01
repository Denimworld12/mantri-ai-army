import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A court that remembers what it was asked and says what it is told to say.
actor PretendCourt: CourtClient {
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

/// A Mac whose login items, notification permission and version the test sets.
@MainActor
final class PretendMac: MacSettings {
    var opensAtLogin = LoginItemState.off
    /// What macOS says when it will not change the login items, if it will not.
    var refusal: (any Error)?
    /// Whether macOS opens the app at login as soon as it is asked, or waits for the King to allow it.
    var approves = true
    var notifies = true
    var permission = NotificationPermission.allowed
    var version = "0.1.0 (1)"
    private(set) var askedToOpenAtLogin: [Bool] = []
    private(set) var opened: [SystemPane] = []

    func setOpensAtLogin(_ isOn: Bool) throws {
        askedToOpenAtLogin.append(isOn)
        if let refusal { throw refusal }
        opensAtLogin = isOn ? (approves ? .on : .waitingForApproval) : .off
    }
    func notificationPermission() async -> NotificationPermission { permission }
    func open(_ pane: SystemPane) { opened.append(pane) }
}

private struct Refused: LocalizedError {
    var errorDescription: String? { "Operation not permitted" }
}

/// The window's page as it runs in the app: the shipped files, in a web
/// view, fed with real court events. The page is drawn on request, because a
/// web view that is not on a screen draws nothing by itself.
@MainActor
final class OpenPage {
    let court = PretendCourt()
    let mac = PretendMac()
    let web: WebCourt
    private(set) var copied: [String] = []
    private(set) var opened: [URL] = []
    /// The sounds the app played, oldest first.
    private(set) var rung: [Chime] = []

    /// `machine` measures the Mac's disks and memory in place of the Mac itself; `notifier` takes the window's own
    /// notifications. `welcome` is where a window with no welcome on record starts: unless a test asks, as a King
    /// who has seen it all.
    init(
        memoryFile: URL? = nil, machine: MachineWatch? = nil, notifier: (any NotificationPosting)? = nil,
        welcome: WelcomeStart = .settled, version: String? = nil
    ) async throws {
        var copy: (String) -> Void = { _ in }
        var open: (URL) -> Void = { _ in }
        var ring: (Chime) -> Void = { _ in }
        if let version { mac.version = version }
        web = WebCourt(
            client: court, memoryFile: memoryFile, notifier: notifier, copyText: { copy($0) }, openURL: { open($0) }, settings: mac, machine: machine,
            ring: { ring($0) }, welcome: welcome)
        copy = { [unowned self] in copied.append($0) }
        open = { [unowned self] in opened.append($0) }
        ring = { [unowned self] in rung.append($0) }
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitUntil("the page to ask for the court") { await self.court.commands.contains(.refresh) }
    }

    /// Gives the page events and waits until it has taken them all.
    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitUntil("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        _ = try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); draw()")
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func number(_ expression: String) async throws -> Double { try await run("return Number(\(expression))") as? Double ?? .nan }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    /// What a part of the window says, with every run of spaces as one.
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
    }
    func press(_ selector: String) async throws { try await run("document.querySelector(`\(selector)`).click()") }
    /// Whether the King can see an element and press what is in it: it is drawn, nothing
    /// covers it, and it is not in a part of the window that is put away or made inert.
    func canUse(_ element: String) async throws -> Bool {
        try await bool(
            """
            (() => {
              const el = \(element);
              if (!el || !el.checkVisibility({ visibilityProperty: true }) || el.closest("[inert], #court.covered")) return false;
              const box = el.getBoundingClientRect();
              return el.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2));
            })()
            """)
    }
    func press(key: String) async throws {
        try await run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', bubbles: true, cancelable: true}))")
    }

    func waitForCommand(_ command: CourtCommand) async throws {
        try await waitUntil("\(command)") { await self.court.commands.contains(command) }
    }

    /// Runs `body` with the page's clock, `performance.now`, standing still.
    ///
    /// The page says the court's answer to a setting just changed beside that setting only when the answer
    /// comes within `ANSWER_WAIT` (8 seconds, window.js) of the change. On a loaded test machine the round
    /// trip from the test's change, through the pretend court, to the answer the test gives for it has taken
    /// longer than that, and the answer then went to the notices instead. With the clock still, the answer
    /// comes at once as far as the page can tell, whatever the machine is doing. Nothing else is held:
    /// the page still has to take the change, send the command and place the answer itself.
    func withTheClockStill(_ body: () async throws -> Void) async throws {
        try await run("window.stillAt = performance.now(); Object.defineProperty(performance, 'now', { configurable: true, value: () => stillAt })")
        do {
            try await body()
        } catch {
            _ = try? await run("delete performance.now")
            throw error
        }
        // The page's own clock again: the property set above shadowed the one every page has.
        try await run("delete performance.now")
    }
}

struct Late: Error, CustomStringConvertible {
    var description: String
}

/// The page's clock, turned by hand as if the window were on a screen: each
/// step is a sixtieth of a second, the page's timers wait for it, and the
/// pictures the court draws are counted.
extension OpenPage {
    func takeTheClock() async throws {
        try await run(
            """
            Object.defineProperty(document, "hidden", { configurable: true, get: () => window.pretendsHidden === true });
            // A Mac set to reduce motion would keep the court still whatever the test does.
            Object.defineProperty(prefersStillness, "matches", { configurable: true, get: () => window.pretendsStill === true });
            window.asked = [];
            window.requestAnimationFrame = (f) => asked.push(f);
            window.now = performance.now();
            Object.defineProperty(performance, "now", { configurable: true, value: () => now });
            const timers = [];
            window.setTimeout = (f, wait = 0) => timers.push({ at: now + wait, f });
            window.clearTimeout = (id) => { if (timers[id - 1]) timers[id - 1].f = () => {}; };
            window.painted = 0;
            const pen = $("#sky").getContext("2d");
            const clear = pen.clearRect;
            pen.clearRect = function (...rest) { painted++; return clear.apply(this, rest); };
            window.runFor = (seconds) => {
              for (let i = Math.round(seconds * 60); i > 0; i--) {
                now += 1000 / 60;
                for (const timer of timers) if (timer.at <= now && !timer.done) { timer.done = true; timer.f(); }
                for (const f of asked.splice(0)) f(now);
              }
            };
            setStillness();
            """)
    }
    func runFor(seconds: Double) async throws { try await run("runFor(\(seconds))") }
    /// How many pictures the court draws in one second of its clock.
    /// Drawing the window for events already taken comes first, so only the court's own pictures are counted.
    func picturesInASecond() async throws -> Double {
        try await number("(asked.splice(0).forEach((f) => f(now)), painted = 0, runFor(1), painted)")
    }
    /// A part of `Scene.look`, such as `mood` or `orbitSpeed`.
    func look(_ part: String) async throws -> String { try await string("Scene.look.\(part)") }
    func lookOf(body id: String) async throws -> String { try await string("Scene.look.bodies.find((b) => b.id === '\(id)')?.state") }
}

@MainActor
func waitUntil(_ what: String, _ isSo: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while try await !isSo() {
        guard ContinuousClock.now < deadline else { throw Late(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: - A court to show

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func tool(
    _ id: BackendID = .claude, name: String = "Claude Code", readiness: BackendReadiness = ready, accounts: [AccountStatus] = []
) -> BackendStatus {
    BackendStatus(
        id: id, displayName: name, readiness: readiness,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: accounts, signInHint: "In the Terminal, run: CLAUDE_CONFIG_DIR=~/.claude-work claude")
}

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running, failure: String? = nil) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start, failure: failure)
}

private func task(
    _ id: String, of orderID: String, by persona: PersonaID = .senapati, _ summary: String = "Add the flag",
    _ status: DelegationStatus = .running, result: String? = nil, outcome: String? = nil
) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: persona, summary: summary, brief: "Do it well.", status: status, result: result,
        branch: "mantri/task-\(id)", outcome: outcome, startedAt: start)
}

private func line(_ id: String, _ orderID: String, _ kind: ActivityKind, _ text: String, by persona: PersonaID = .senapati) -> Activity {
    Activity(id: id, orderID: orderID, persona: persona, kind: kind, text: text, at: start)
}

private func snapshot(
    readiness: BackendReadiness = ready, backends: [BackendStatus] = [tool()], choice: BackendChoice = BackendChoice(),
    folder: String? = "/work/almanac", orders: [OrderRecord] = [], waiting: [String] = [], stalls: [StallFlag] = [],
    kept: [KeptWorktree] = [], personas: [PersonaState] = [], asksBeforeMerging: Bool = false, merges: [WaitingMerge] = []
) -> CourtEvent {
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle.filter { state in !personas.contains { $0.persona == state.persona } } + personas,
            readiness: readiness, backends: backends, backendChoice: choice, workspacePath: folder, orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: waiting, stalls: stalls,
            keptWorktrees: kept, asksBeforeMerging: asksBeforeMerging, waitingMerges: merges))
}

private let kept = KeptWorktree(
    delegationID: "t9", orderID: "a", persona: .senapati, summary: "Write a README", status: .stopped, path: "/kept/t9",
    branch: "mantri/task-t9", endedAt: start)

// MARK: - Tests

@Suite(.serialized) @MainActor struct WebCourtTests {
    @Test func itAsksForTheCourtOnceAndShowsWhatItHears() async throws {
        let page = try await OpenPage()
        try await page.waitForCommand(.checkGitHub)
        #expect(await page.court.commands == [.refresh, .checkBackends, .checkGitHub])

        try await page.say(snapshot(readiness: .notInstalled, backends: [tool(readiness: .notInstalled)], folder: nil))
        #expect(try await page.text("#setup h1") == "Claude Code is not installed")
        #expect(try await page.bool("$('#court').inert"))

        try await page.say(.readinessChanged(ready))
        #expect(try await page.bool("$('#setup').hidden"))
        #expect(try await page.text("#lines") == "Choose a working folder to begin.Choose Folder…")
        try await page.say(.workspaceChanged(path: "/work/almanac"))
        #expect(try await page.text("#bar-left .clip") == "almanac")
        #expect(try await page.number("document.querySelectorAll('#bodies .body').length") == 5)
        #expect(try await page.string("$('#bodies [data-value=acharya]').ariaLabel") == "ACHARYA, Scholar. Idle. Show details")
    }

    @Test func everyCommandThePageSendsIsOneTheCourtKnows() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("b", "Second"), delegations: [task("t1", of: "b")])
        let ended = OrderRecord(order: order("a", "First", .stopped, failure: "Stopped before it finished."))
        let work = AccountStatus(id: "claude:work", backend: .claude, label: "Work", configPath: "/claude-work", readiness: ready)
        let backends = [tool(accounts: [work]), tool(.codex, name: "Codex", readiness: .notInstalled)]
        try await page.say(
            snapshot(
                backends: backends, choice: BackendChoice(courtDefault: .claude, overrides: [.senapati: .codex]),
                orders: [ended, running], kept: [kept]))
        try await page.waitForCommand(.loadOrder(orderID: "b"))

        // An order, by Return in its box.
        try await page.run("const box = $('#order-text'); box.focus(); box.value = '  Mend \"line 19\"\\nthen rest '; box.dispatchEvent(new Event('input'))")
        try await page.press(key: "Enter")
        try await page.waitForCommand(.issueOrder(text: "Mend \"line 19\"\nthen rest"))
        #expect(try await page.string("$('#order-text').value") == "")

        try await page.press("#lines [data-action=stopOrder]")
        try await page.waitForCommand(.stopOrder(orderID: "b"))
        try await page.press("#bodies [data-value=t1]")
        try await page.press("#details [data-action=stopTask]")
        try await page.waitForCommand(.stopTask(delegationID: "t1"))

        try await page.run("runCommand('tools')")
        #expect(try await page.string("[...document.querySelectorAll('#page select')].map((s) => s.value)") == "claude,,,codex,on")
        func choose(_ persona: String, _ value: String) async throws {
            try await page.run(
                "const s = $('#page select[data-persona=\"\(persona)\"]'); s.value = '\(value)'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        }
        try await choose("acharya", "codex")
        try await page.waitForCommand(.chooseBackend(persona: .acharya, backend: .codex))
        try await choose("senapati", "")
        try await page.waitForCommand(.chooseBackend(persona: .senapati, backend: nil))
        try await choose("", "codex")
        try await page.waitForCommand(.chooseBackend(persona: nil, backend: .codex))
        try await page.run("const s = $('#page select[data-switching]'); s.value = 'off'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        try await page.waitForCommand(.allowToolSwitching(allowed: false))
        try await page.press("#page [data-action=checkAgain]")
        try await page.waitForCommand(.checkBackendsAgain)

        try await page.press("#page nav [data-value=accounts]")
        try await page.press("#page [data-action=removeAccount]")
        try await page.waitForCommand(.removeAccount(accountID: "claude:work"))
        try await page.run("const f = $('form[data-backend=codex]'); f.label.value = 'Play'; f.folder.value = ' ~/.codex-play '; f.requestSubmit()")
        try await page.waitForCommand(.addAccount(backend: .codex, label: "Play", configPath: "~/.codex-play"))

        // What cannot be undone is asked about first.
        try await page.press("#page nav [data-value=kept]")
        try await page.press("#page [data-action=askToRemove]")
        #expect(try await page.text("#dialog-text").contains("the branch mantri/task-t9 are deleted"))
        try await page.press("#scrim [data-action=cancel]")
        #expect(await !page.court.commands.contains(.removeKeptWorktree(delegationID: "t9")))
        try await page.press("#page [data-action=askToRemove]")
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.removeKeptWorktree(delegationID: "t9"))
        try await page.press("#page nav [data-value=orders]")
        try await page.press("#page .row[data-value=a]")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        try await page.press("#card-foot [data-action=askToDelete]")
        #expect(try await page.text("#dialog-text").contains("so is the task folder it kept aside, with its branch"))
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.deleteOrder(orderID: "a"))
    }

    @Test func anOrderIsShownFromItsStartToItsReport() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(
            .orderChanged(order("a", "Add a flag")),
            .personaChanged(PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start, orderID: "a")))
        #expect(try await page.text("#lines .bubble") == "Add a flag")
        #expect(try await page.text("#lines .says") == "Considering the order…")

        // The member at rest becomes the member at work.
        try await page.say(.delegationChanged(task("t1", of: "a")))
        #expect(try await page.text("#bodies [data-value=t1] .who") == "SENAPATI")
        #expect(try await page.text("#bodies [data-value=t1] .state").hasPrefix("Working"))
        #expect(try await !page.bool("$('#bodies [data-value=senapati]')"))

        let stall = StallFlag(orderID: "a", delegationID: "t1", persona: .senapati, quietSeconds: 120, flaggedAt: start)
        try await page.say(.stallsChanged([stall]))
        #expect(try await page.text("#bodies [data-value=t1] .state").hasPrefix("Gone quiet"))
        #expect(try await page.text("#lines .red").contains("no word from SENAPATI for 120 seconds"))
        try await page.say(.stallsChanged([]))

        try await page.say(
            .delegationChanged(task("t1", of: "a", "Add the flag", .completed, result: "Done.", outcome: "Brought in.")),
            .reportArrived(Report(id: "r", orderID: "a", text: "It is **done**.", createdAt: start)),
            .orderChanged(order("a", "Add a flag", .reported)))
        #expect(try await page.text("#card-title") == "Your order: Add a flag")
        #expect(try await page.string("$('#card-body .prose').innerHTML") == "<p>It is <b>done</b>.</p>")
        #expect(try await page.text("#card-tasks summary").contains("finished"))
        #expect(try await page.bool("$('.card').contains(document.activeElement)"))
        try await page.press("#card-foot [data-action=copyReport]")
        try await page.press("#card-tasks [data-action=copyResult]")
        try await waitUntil("the copies") { page.copied.count == 2 }
        #expect(page.copied == ["It is **done**.", "Done."])
    }

    @Test func anOrderAtWorkCanBeSetAsideAndTakenUpAgainFromItsCard() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.orderChanged(order("a", "Add a flag")), .delegationChanged(task("t1", of: "a")))
        try await page.run("ACTIONS.openCard('a'); draw()")
        // At work, it can be set aside; it is not deleted.
        #expect(try await !page.bool("!!$('#card-foot [data-action=askToDelete]')"))
        try await page.press("#card-foot [data-action=setOrderAside]")
        try await page.waitForCommand(.setOrderAside(orderID: "a"))

        // Set aside, it says so, and is taken up again rather than deleted or stopped.
        try await page.say(.orderChanged(order("a", "Add a flag", .setAside)))
        try await page.run("draw()")
        #expect(try await page.text("#card-foot .outcome").contains("Set aside for later"))
        #expect(try await !page.bool("!!$('#card-foot [data-action=askToDelete]')"))
        #expect(try await !page.bool("!!$('#card-foot [data-action=stopOrder]')"))
        // Nor is its task stopped alone, or the order given again: the court would not do either.
        try await page.run("ui.card = null; ACTIONS.showDetails('t1'); draw()")
        #expect(try await page.bool("!!$('#details [data-action=openWork]')"))
        #expect(try await !page.bool("!!$('#details [data-action=stopTask]')"))
        #expect(try await page.string("giveAgainButton(recordOf('a').order)") == "")
        try await page.run("ui.member = null; ACTIONS.openCard('a'); draw()")
        try await page.press("#card-foot [data-action=takeUpOrder]")
        try await page.waitForCommand(.takeUpOrder(orderID: "a"))
    }

    @Test func theReportSaysWhichToolEachMemberUsedAndWhyItSwitched() async throws {
        let page = try await OpenPage()
        let codex = tool(.codex, name: "Codex")
        let uses = [
            ToolUse(orderID: "a", persona: .mantri, backend: .claude, model: "claude-opus-5-5", at: start),
            ToolUse(orderID: "a", persona: .senapati, delegationID: "t1", backend: .claude, model: "claude-opus-5-5", at: start),
        ]
        let old = OrderRecord(
            order: order("old", "From before", .reported),
            report: Report(id: "r0", orderID: "old", text: "Done long ago.", createdAt: start))
        let record = OrderRecord(
            order: order("a", "Add a flag", .reported), delegations: [task("t1", of: "a", "Add the flag", .completed, result: "Done.")],
            report: Report(id: "r", orderID: "a", text: "It is done.", createdAt: start), toolUses: uses)
        try await page.say(snapshot(backends: [tool(), codex], orders: [old, record]))
        try await page.run("ui.card = 'old'; draw()")
        // An order from before tools were recorded shows nothing more.
        #expect(try await page.text("#card-body") == "Done long ago.")
        #expect(try await page.string("document.querySelector('#card-tools').innerHTML") == "")

        try await page.run("ui.card = 'a'; draw()")
        try await page.say(
            .toolUsed(
                ToolUse(
                    orderID: "a", persona: .senapati, delegationID: "t1", backend: .codex, model: "gpt-5.5", switchedFrom: .claude,
                    switchReason: .limit, at: start)))
        #expect(try await page.text("#card-tools legend") == "Tools used")
        #expect(try await page.number("document.querySelectorAll('#card-tools li').length") == 2)
        #expect(try await page.text("#card-tools li:first-child") == "MANTRI Claude Code (claude-opus-5-5)")
        #expect(
            try await page.text("#card-tools li:last-child")
                == "SENAPATI Claude Code (claude-opus-5-5), then Codex (gpt-5.5) Claude Code reached its limit, so it went on on Codex.")

        // The limit freed up and the next task went back on Claude Code: the list ends where the work did.
        try await page.say(
            .toolUsed(ToolUse(orderID: "a", persona: .senapati, delegationID: "t2", backend: .claude, model: "claude-opus-5-5", at: start)))
        #expect(
            try await page.text("#card-tools li:last-child")
                == "SENAPATI Claude Code (claude-opus-5-5), then Codex (gpt-5.5), then Claude Code (claude-opus-5-5)"
                + " Claude Code reached its limit, so it went on on Codex.")

        // On a PC where Claude Code cannot be relied on to confine commands, the move says so.
        try await page.say(
            .toolUsed(
                ToolUse(
                    orderID: "a", persona: .acharya, delegationID: "t3", backend: .codex, model: "gpt-5.5", switchedFrom: .claude,
                    switchReason: .notOnThisComputer, at: start)))
        let moved = try await page.text("#card-tools li:last-child")
        #expect(moved == "ACHARYA Codex (gpt-5.5) Claude Code cannot be relied on to confine commands on this PC, so it went on on Codex.")
        // And a tool that kept failing, which the King moved the task off.
        try await page.say(
            .toolUsed(
                ToolUse(
                    orderID: "a", persona: .acharya, delegationID: "t4", backend: .claude, model: "claude-opus-5-5", switchedFrom: .codex,
                    switchReason: .keptFailing, at: start)))
        #expect(
            try await page.text("#card-tools li:last-child")
                == "ACHARYA Codex (gpt-5.5), then Claude Code (claude-opus-5-5) Claude Code cannot be relied on to confine commands on this PC,"
                + " so it went on on Codex. Codex kept failing, so it went on on Claude Code.")

        // A task's own record gives the same words for each move.
        let switches = try await page.web.webView.callAsyncJavaScript(
            """
            const uses = ["limit", "signedOut", "keptFailing", "notOnThisComputer"].map((why) =>
              ({delegationID: "t9", backend: "codex", switchedFrom: "claude", switchReason: why}));
            return taskTools({toolUses: uses}, {id: "t9", status: "completed", persona: "senapati"}).switches;
            """, arguments: [:], contentWorld: .page)
        #expect(
            switches as? [String] == [
                "Claude Code reached its limit, so it went on on Codex.",
                "No Claude Code account was signed in, so it went on on Codex.",
                "Claude Code kept failing, so it went on on Codex.",
                "Claude Code cannot be relied on to confine commands on this PC, so it went on on Codex.",
            ])
    }

    @Test func aReportWaitsQuietlyWhileTheKingIsWriting() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a", "Do it", .completed)])]))
        try await page.run("ui.isHeld = true; setStillness(); ui.draft = 'Half an ord'")
        try await page.say(
            .orderChanged(order("a", "First", .reported)),
            .reportArrived(Report(id: "r", orderID: "a", text: "Done.", createdAt: start)))
        #expect(try await !page.bool("$('.card')"))
        #expect(try await page.text("#lines .says").hasPrefix("The report is ready: First"))
        try await page.press("#lines [data-action=openCard]")
        #expect(try await page.text("#card-body") == "Done.")
        #expect(try await page.string("$('#order-text').value") == "Half an ord")
    }

    /// The King watches an order's card while MANTRI works on it: the report is put into that card when it comes.
    @Test func aReplyComesIntoItsOwnOpenCard() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness(); ui.draft = 'Next, the'; ACTIONS.openCard('a'); draw(); ui.opened.t1 = true; draw()")
        #expect(try await page.text("#card-body").contains("MANTRI's report will be here when the order ends."))
        try await page.run("$('#card-scroll').focus()")
        try await page.say(
            .delegationChanged(task("t1", of: "a", "Add the flag", .completed, result: "Done.")),
            .orderChanged(order("a", "First", .reported)),
            .reportArrived(Report(id: "r", orderID: "a", text: "It is **done**.", createdAt: start)))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("$('#card-body .prose').innerHTML") == "<p>It is <b>done</b>.</p>")
        #expect(try await page.text(".card .chip") == "Report")
        #expect(try await page.text("#card-tasks summary").contains("finished"))
        #expect(try await page.bool("$('#card-tasks details').open"))
        #expect(try await page.string("document.activeElement.id") == "card-scroll")
        #expect(try await page.string("ui.draft") == "Next, the")
        #expect(try await page.string("ui.unread") == "")
    }

    /// A report that comes while something else is open is shown where the King is, and the
    /// King keeps their place: what is open stays open, and the focus and the typing stay put.
    @Test(arguments: ["another order's card", "the settings", "a member's details"])
    func aReplyThatComesWhileSomethingIsOpenIsShownOverIt(open: String) async throws {
        let page = try await OpenPage()
        let first = OrderRecord(
            order: order("a", "First", .reported), report: Report(id: "r1", orderID: "a", text: "The first report.", createdAt: start))
        try await page.say(snapshot(orders: [first, OrderRecord(order: order("b", "Second"), delegations: [task("t1", of: "b")])]))
        try await page.run("ui.isHeld = true; setStillness(); ui.draft = 'Half an ord'")
        // How each is opened, and what is open once it is.
        let opening = [
            "another order's card": ("ACTIONS.openCard('a'); ACTIONS.resizeCard(); draw(); $('#card-scroll').focus()", "a,,"),
            "the settings": ("ACTIONS.openPage('tools'); draw(); $('#page nav [aria-current=true]').focus()", ",tools,"),
            "a member's details": ("ACTIONS.showDetails('t1'); draw(); $('#details button').focus()", ",,t1"),
        ]
        let (opens, isOpen) = opening[open]!
        try await page.run(opens)
        let focus = try await page.string("document.activeElement.dataset.key")
        try await page.say(
            .orderChanged(order("b", "Second", .reported)), .reportArrived(Report(id: "r2", orderID: "b", text: "Done.", createdAt: start)))

        // What was open is still open, as the King left it.
        #expect(try await page.string("[ui.card, ui.page, ui.member?.id]") == isOpen)
        #expect(try await page.string("document.activeElement.dataset.key") == focus)
        #expect(try await page.string("ui.draft") == "Half an ord")
        // The report is said to be ready where it can be seen and read from.
        let news = "[...document.querySelectorAll('.says')].find((s) => s.textContent.includes('The report is ready: Second'))"
        #expect(try await page.canUse(news))
        if open == "another order's card" {
            // The card makes room for it, so nothing of the card is covered.
            #expect(try await page.bool("$('.card').getBoundingClientRect().bottom <= $('#news').getBoundingClientRect().top"))
            #expect(try await page.canUse("$('#card-foot [data-action=askToDelete]')"))
        }
        if open == "the settings" {
            // The end of the page can be scrolled clear of it.
            try await page.run("const s = $('#page > .scroll'); s.scrollTop = s.scrollHeight")
            #expect(try await page.bool("$('#page > .scroll > div').getBoundingClientRect().bottom <= $('#news').getBoundingClientRect().top"))
        }
        try await page.run("\(news).querySelector('[data-action=openCard]').click()")
        #expect(try await page.string("ui.card") == "b")
        #expect(try await page.text("#card-body") == "Done.")
        #expect(try await page.bool("$('.card').contains(document.activeElement)"))
        #expect(try await page.string("ui.draft") == "Half an ord")
    }

    /// Many reports come while a card is open in the smallest window. Word of them takes only so
    /// much room: the card stays big enough to read and use, and every report can still be reached.
    @Test func manyRepliesWhileACardIsOpenLeaveTheCardRoomToBeUsed() async throws {
        let page = try await OpenPage()
        page.web.webView.frame = NSRect(x: 0, y: 0, width: 980, height: 620)
        let others = (1...12).map { "o\($0)" }
        let first = OrderRecord(
            order: order("a", "First", .reported), report: Report(id: "r", orderID: "a", text: "The first report.", createdAt: start))
        try await page.say(snapshot(orders: [first] + others.map { OrderRecord(order: order($0, "Order \($0)")) }))
        try await waitUntil("the page to take the smallest size") { try await page.number("innerHeight") == 620 }
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); ACTIONS.resizeCard(); draw()")
        for id in others {
            try await page.say(
                .orderChanged(order(id, "Order \(id)", .reported)),
                .reportArrived(Report(id: "r-\(id)", orderID: id, text: "Done.", createdAt: start)))
        }
        #expect(try await page.number("$('#news').querySelectorAll('.says').length") == 12)
        #expect(try await page.number("$('#news').getBoundingClientRect().height") <= 160)
        #expect(try await page.number("$('.card').getBoundingClientRect().height") >= 300)
        #expect(try await page.bool("$('.card').getBoundingClientRect().bottom <= $('#news').getBoundingClientRect().top"))
        #expect(try await page.canUse("$('#card-foot [data-action=askToDelete]')"))
        // The report at the far end of the list starts out of reach. Scrolling the list itself
        // brings it in, and nothing else on the page moves.
        let last = "[...$('#news').querySelectorAll('.says')].at(-1)"
        let cardTop = try await page.number("$('.card').getBoundingClientRect().top")
        #expect(try await !page.canUse(last))
        try await page.run("$('#news').scrollTop = $('#news').scrollHeight")
        #expect(try await page.number("$('#news').scrollTop") > 0)
        #expect(try await page.number("$('#app').scrollTop") == 0)
        #expect(try await page.number("$('.card').getBoundingClientRect().top") == cardTop)
        #expect(try await page.canUse(last))
    }

    /// The strip's height limit (above) holds the Awaits your word list too, and its head stays in view
    /// while the rows under it are scrolled.
    @Test func theWaitingOnYouHeadStaysInViewWhenTheShortStripScrolls() async throws {
        let page = try await OpenPage()
        page.web.webView.frame = NSRect(x: 0, y: 0, width: 980, height: 620)
        let first = OrderRecord(
            order: order("a", "First", .reported), report: Report(id: "r", orderID: "a", text: "The first report.", createdAt: start))
        let asking = (1...8).map { n in
            OrderRecord(
                order: order("o\(n)", "Order \(n)"), delegations: [task("t\(n)", of: "o\(n)")],
                questions: [choice("q\(n)", of: "o\(n)", task: "t\(n)", "Question \(n)")])
        }
        try await page.say(snapshot(orders: [first] + asking))
        try await waitUntil("the page to take the smallest size") { try await page.number("innerHeight") == 620 }
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); ACTIONS.resizeCard(); draw()")
        #expect(try await page.number("$('#news').querySelectorAll('.wait-row').length") >= 7)
        #expect(try await page.number("$('#news').getBoundingClientRect().height") <= 160)
        try await page.run("$('#news').scrollTop = $('#news').scrollHeight")
        #expect(try await page.number("$('#news').scrollTop") > 0)
        let headTop = try await page.number("$('#news .wait-head').getBoundingClientRect().top")
        let stripTop = try await page.number("$('#news').getBoundingClientRect().top")
        #expect(headTop >= stripTop)
        #expect(headTop <= stripTop + 2)
    }

    /// In the smallest window, with Awaits your word up over the settings, every entry in the
    /// settings list can still be clicked: the strip keeps to the page beside the list (#269).
    @Test func theWaitingStripLeavesEverySettingsEntryClickable() async throws {
        let page = try await OpenPage()
        page.web.webView.frame = NSRect(x: 0, y: 0, width: 760, height: 520)
        let asking = (1...2).map { n in
            OrderRecord(
                order: order("o\(n)", "Order \(n)"), delegations: [task("t\(n)", of: "o\(n)")],
                questions: [choice("q\(n)", of: "o\(n)", task: "t\(n)", "Question \(n)")])
        }
        try await page.say(snapshot(orders: asking))
        try await waitUntil("the page to take the smallest size") { try await page.number("innerHeight") == 520 }
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('general'); draw()")
        #expect(try await page.number("$('#news').querySelectorAll('.wait-row').length") == 2)
        let entries = Int(try await page.number("$('#page nav').querySelectorAll('button').length"))
        #expect(entries > 10)
        for n in 0..<entries {
            let entry = "$('#page nav').querySelectorAll('button')[\(n)]"
            try await page.run("\(entry).scrollIntoView({ block: 'nearest' })")
            let name = try await page.string("\(entry).textContent.trim()")
            #expect(try await page.canUse(entry), "\(name) is covered")
        }
    }

    /// A question being asked stays in front. What came meanwhile is there once it is answered.
    @Test func aReplyThatComesWhileAQuestionIsAskedIsThereOnceItIsAnswered() async throws {
        let page = try await OpenPage()
        let first = OrderRecord(
            order: order("a", "First", .reported), report: Report(id: "r1", orderID: "a", text: "The first report.", createdAt: start))
        try await page.say(snapshot(orders: [first, OrderRecord(order: order("b", "Second"))]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-foot [data-action=askToDelete]")
        try await page.say(
            .orderChanged(order("b", "Second", .reported)), .reportArrived(Report(id: "r2", orderID: "b", text: "Done.", createdAt: start)))
        #expect(try await page.string("ui.dialog?.kind") == "deleteOrder")
        #expect(try await page.bool("$('#scrim').contains(document.activeElement)"))
        #expect(try await page.bool("$('#news').inert"))
        try await page.press("#scrim [data-action=cancel]")
        #expect(try await page.string("ui.card") == "a")
        let news = "[...document.querySelectorAll('.says')].find((s) => s.textContent.includes('The report is ready: Second'))"
        #expect(try await page.canUse(news))
    }

    @Test func aRefusedOrderGoesBackIntoItsBox() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.draft = 'typed since'")
        try await page.say(.orderRefused(text: "The order", reason: "The records cannot be written."))
        #expect(try await page.string("$('#order-text').value") == "The order\ntyped since")
        #expect(try await page.text("#notices .notice p") == "The records cannot be written.")
        for n in 1...4 { try await page.say(.folderRefused("Refused \(n)")) }
        #expect(try await page.string("court.notices.map((n) => n.text).join()") == "The records cannot be written.,Refused 2,Refused 3,Refused 4")
    }

    @Test func anOrderIsHeldBackWhileMantriCannotTakeIt() async throws {
        let page = try await OpenPage()
        let until = Date().addingTimeInterval(3600)
        let resting = AccountStatus(
            id: "claude:ordinary", backend: .claude, label: "Ordinary", configPath: nil, readiness: ready, coolingUntil: until)
        try await page.say(snapshot(backends: [tool(accounts: [resting])]))
        #expect(try await page.text("#blocker").hasPrefix("Every Claude Code account is at its usage limit."))
        #expect(try await page.bool("$('#give').disabled"))
        try await page.run("ui.draft = 'Go'; giveOrder()")
        #expect(try await page.string("ui.draft") == "Go")

        // Codex has room, so the order can go on there, unless the King keeps MANTRI on its own tool.
        let codexAccount = AccountStatus(id: "codex:ordinary", backend: .codex, label: "Ordinary", configPath: nil, readiness: ready)
        let both = [tool(accounts: [resting]), tool(.codex, name: "Codex", accounts: [codexAccount])]
        try await page.say(.backendsChanged(both, BackendChoice()))
        #expect(try await !page.bool("$('#blocker')"))
        try await page.say(.backendsChanged(both, BackendChoice(switchesTools: false)))
        #expect(try await page.text("#blocker").hasPrefix("Every Claude Code account is at its usage limit."))

        // A later check leaves the court on show, but takes no order until it is done.
        try await page.say(.backendsChanged([tool()], BackendChoice()), .readinessChanged(.checking))
        #expect(try await page.text("#blocker") == "Checking Claude Code…")
        #expect(try await page.bool("$('#setup').hidden"))
        try await page.say(.readinessChanged(ready))
        #expect(try await !page.bool("$('#blocker')"))
        try await page.say(.readinessChanged(.notSignedIn(version: "2", path: "/bin/claude")))
        #expect(try await page.text("#setup h1") == "Claude Code is not signed in")
    }

    @Test func onlyTheOrderOnShowHoldsItsActivity() async throws {
        let page = try await OpenPage()
        let a = OrderRecord(order: order("a", "First", .reported), report: Report(id: "r", orderID: "a", text: "The report.", createdAt: start))
        let b = OrderRecord(order: order("b", "Second"))
        try await page.say(snapshot(orders: [a, b]))
        try await page.waitForCommand(.loadOrder(orderID: "b"))
        try await page.run("ui.showsActivity = true; draw()")
        #expect(try await page.text("#log") == "Fetching what happened…")
        var loaded = b
        loaded.activity = [line("1", "b", .tool, "Read: almanac.py"), line("2", "b", .said, "I **see** it.")]
        try await page.say(.orderLoaded(loaded), .activity(line("3", "b", .refused, String(repeating: "long ", count: 60))))
        #expect(try await page.string("[...document.querySelectorAll('#log .line p')].map((p) => p.textContent.slice(0, 9)).join()") == "Read: alm,I see it.,long long")
        #expect(try await page.number("document.querySelectorAll('#log [data-action=toggleLine]').length") == 1)
        try await page.press("#log [data-action=toggleLine]")
        #expect(try await page.text("#log [data-action=toggleLine]") == "Show less")

        // Opening the other order asks for its activity and lets go of this one's. Its report is not said twice.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        var other = a
        other.activity = [line("4", "a", .said, "Working on it.", by: .mantri), line("5", "a", .said, "The report.\n", by: .mantri)]
        try await page.say(.orderLoaded(other))
        #expect(try await page.text("#log").contains("Working on it."))
        #expect(try await !page.text("#log").contains("The report."))
        #expect(try await page.number("recordOf('b').activity.length") == 0)
    }

    @Test func theMenuFollowsWhatThePageCanDo() async throws {
        let page = try await OpenPage()
        func usable() -> Set<MenuCommand> { Set(MenuCommand.allCases.filter(page.web.canDo)) }
        func expectUsable(_ commands: Set<MenuCommand>) async throws {
            try await waitUntil("\(commands), not \(usable())") { usable() == commands }
        }
        #expect(usable().isEmpty)
        try await page.say(snapshot(readiness: .notInstalled))
        // The King's own terminal can be opened even before the court can work, to sign in from it.
        // What changed is told over the court, so it waits for the court too.
        try await expectUsable([.tools, .commandSearch, .terminal])
        try await page.say(snapshot(kept: [kept]))
        try await expectUsable([.tools, .commandSearch, .newOrder, .orderBox, .findPastWork, .chooseFolder, .keptFolders, .terminal, .tour, .whatChanged])
        page.web.perform(.chooseFolder)
        try await waitUntil("the folder dialog") { page.web.isChoosingFolder }
        #expect(usable().isEmpty)
        page.web.isChoosingFolder = false
        page.web.folderChoiceEnded(.success(URL(fileURLWithPath: "/work/tides")))
        try await page.waitForCommand(.chooseWorkspace(path: "/work/tides"))
        page.web.folderChoiceEnded(.failure(Late(description: "late")))
        try await waitUntil("the notice") { try await page.bool("court.notices.some((n) => n.text.startsWith('The folder could not be chosen'))") }

        // Stop Order acts on the one order at work, or the one whose card is open, and never guesses.
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"))]))
        try await expectUsable([.tools, .commandSearch, .newOrder, .orderBox, .findPastWork, .stopOrder, .terminal, .tour, .whatChanged])
        try await page.say(.orderChanged(order("b", "Second")))
        try await expectUsable([.tools, .commandSearch, .newOrder, .orderBox, .findPastWork, .terminal, .tour, .whatChanged])
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await expectUsable([.tools, .commandSearch, .newOrder, .orderBox, .findPastWork, .stopOrder, .terminal, .tour, .whatChanged])
        page.web.perform(.stopOrder)
        try await page.waitForCommand(.stopOrder(orderID: "a"))
        #expect(await !page.court.commands.contains(.stopOrder(orderID: "b")))

        page.web.perform(.newOrder)
        try await waitUntil("the order box") { try await page.string("document.activeElement.id") == "order-text" }
        page.web.perform(.tools)
        try await waitUntil("the tools") { try await page.string("ui.page") == "tools" }
    }

    @Test func aClickOnANotificationOpensItsOrder() async throws {
        let page = try await OpenPage()
        try await page.say(
            snapshot(orders: [
                OrderRecord(order: order("a", "First", .reported), report: Report(id: "r", orderID: "a", text: "Done.", createdAt: start)),
                OrderRecord(order: order("b", "Second")),
            ]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('tools'); draw()")
        // The app's window is the one on show unless the fallback is turned on.
        CourtCommands.showOrder("a", model: nil, webCourt: page.web, usesFallbackWindow: false)
        try await waitUntil("the card") { try await page.string("ui.card") == "a" }
        #expect(try await page.string("ui.page") == "null")
        #expect(try await page.bool("$('.card').contains(document.activeElement)"))
        #expect(try await page.text("#card-body") == "Done.")

        // An order deleted since changes nothing.
        page.web.showOrder("gone")
        try await page.say()
        #expect(try await page.string("ui.card") == "a")
        // A question being asked is answered first.
        try await page.run("ACTIONS.askToDelete('a'); draw()")
        page.web.showOrder("b")
        try await page.say()
        #expect(try await page.string("ui.card") == "a")
        try await page.run("ACTIONS.cancel(); draw()")
        page.web.showOrder("b")
        try await waitUntil("the other card") { try await page.string("ui.card") == "b" }
    }

    @Test func aClickOnANotificationBeforeTheCourtIsHeardOpensItsOrderOnceItIs() async throws {
        let page = try await OpenPage()
        page.web.showOrder("a")
        try await page.run("await new Promise((r) => setTimeout(r, 100))")
        #expect(try await page.string("ui.card") == "null")
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"))]))
        try await waitUntil("the card") { try await page.string("ui.card") == "a" }
    }

    @Test func theFocusGoesBackToWhereItWasAndNeverToWhatIsCovered() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        /// The part of the window the focus is in, and what has it there.
        func focused() async throws -> String {
            try await page.string("(document.activeElement.parentElement?.closest('[id]')?.id ?? '') + '/' + (document.activeElement.dataset.key || document.activeElement.id)")
        }
        func expectFocus(_ key: String) async throws {
            try await waitUntil("the focus on \(key), not \(try await focused())") { try await focused() == key }
        }

        // A card goes back to the button it was opened from: its line, or its row in Orders.
        // It goes there in one move, so a screen reader reads out one place, not two.
        try await page.run("$('#lines .bubble').focus()")
        try await page.press("#lines .bubble")
        #expect(try await page.bool("$('.card').contains(document.activeElement)"))
        try await page.run("window.moves = 0; document.addEventListener('focusin', () => moves++)")
        try await page.press(key: "Escape")
        try await expectFocus("lines/openCard:a")
        #expect(try await page.number("moves") == 1)
        try await page.run("ACTIONS.toggleOrders(); draw(); $('#orders .row').focus()")
        try await page.press("#orders .row")
        try await page.press(key: "Escape")
        try await expectFocus("orders/openCard:a")

        // A member's work goes back to the member, since the button it was opened from went with the details.
        try await page.run("$('[data-body=t1]').focus()")
        try await page.press("[data-body=t1]")
        try await page.run("$('#details [data-action=openWork]').focus()")
        try await page.press("#details [data-action=openWork]")
        #expect(try await page.string("ui.card") == "a")
        try await page.press(key: "Escape")
        try await expectFocus("bodies/showDetails:t1")

        // Escape puts the details away, and they stay away while the focus is on the member.
        try await page.press("[data-body=t1]")
        try await page.run("$('#details [data-action=openWork]').focus()")
        try await page.press(key: "Escape")
        try await expectFocus("bodies/showDetails:t1")
        #expect(try await page.bool("$('#details').hidden"))
        try await page.press("[data-body=t1]")
        try await page.press(key: "Escape")
        #expect(try await page.bool("$('#details').hidden"))
        #expect(try await page.string("$('[data-body=t1]').getAttribute('aria-expanded')") == "false")

        // Stopping a task from its details goes back to the member too.
        try await page.press("[data-body=t1]")
        try await page.run("$('#details [data-action=stopTask]').focus()")
        try await page.press("#details [data-action=stopTask]")
        try await page.waitForCommand(.stopTask(delegationID: "t1"))
        try await expectFocus("bodies/showDetails:t1")
        #expect(try await page.bool("$('#details').hidden"))

        // When the court is covered by the setup screen, the focus goes to it.
        try await page.run("$('#order-text').focus()")
        try await page.say(.readinessChanged(.notInstalled))
        try await expectFocus("setup/checkAgain:")
    }

    /// Keys as the Mac sends them: AppKit key events into the web view, which
    /// moves the focus and presses buttons by WebKit's own rules.
    @Test func theKeyboardReachesEveryControlWithRealKeyPresses() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        let window = NSWindow(contentRect: page.web.webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.web.webView
        defer { window.close() }
        #expect(window.makeFirstResponder(page.web.webView))

        func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(
                    try #require(
                        NSEvent.keyEvent(
                            with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, characters: characters,
                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
            }
            // The web view takes a key in its own process. A round trip there and
            // back waits for it, and an event on the way draws the window, as the
            // court's events do all the time while it works.
            try await page.say()
        }
        let tab = ("\t", UInt16(48)), enter = ("\r", UInt16(36)), escape = ("\u{1b}", UInt16(53))
        func focused() async throws -> String {
            try await page.string("(document.activeElement.parentElement?.closest('[id]')?.id ?? '') + '/' + (document.activeElement.dataset.key || document.activeElement.id)")
        }

        // Once round the window with Tab, from the order box. Past the last
        // control the focus leaves the page, and comes back in at the top.
        try await page.run("$('#order-text').focus()")
        // A Mac that asks for reduced motion, as some test machines do, shows a badge in the top bar
        // that the keyboard reaches too.
        let badge = try await page.bool("!!$('.still-badge')") ? ["bar-right/still-badge"] : []
        let expected =
            ["order-box/clip", "activity/toggleActivity:", "orders/orders-summary", "orders/openPage:orders", "orders/openPage:watch", "orders/toggleOrders:", "/", "bar-left/chooseFolder:"]
            + badge
            + [
                "bar-right/showView:list", "bar-right/showView:card", "bar-right/showView:chronicle", "bar-right/findCommand:", "bar-right/findPastWork:", "bar-right/hold:", "bar-right/toggleTerminal:",
                "bar-right/openPage:general", "bodies/showDetails:mantri", "bodies/showDetails:acharya", "bodies/showDetails:sarathi",
                "bodies/showDetails:t1", "bodies/showDetails:doot", "lines/stopOrder:a", "lines/openCard:a", "lines/answer:a", "order-box/order-text",
                "order-box/clip",
            ]
        var round: [String] = []
        for _ in expected.indices {
            try await press(tab.0, tab.1)
            round.append(try await focused())
        }
        #expect(round == expected)
        // Shift-Tab goes back the same way.
        try await press(tab.0, tab.1, .shift)
        #expect(try await focused() == "order-box/order-text")

        // Return on a member brings out its details with the focus on their first button; Escape takes it back.
        try await page.run("$('[data-body=t1]').focus()")
        try await press(enter.0, enter.1)
        try await waitUntil("the details' first button") { try await focused() == "details/openWork:a|t1" }
        try await press(tab.0, tab.1)
        #expect(try await focused() == "details/stopTask:t1")
        try await press(escape.0, escape.1)
        #expect(try await focused() == "bodies/showDetails:t1")
        #expect(try await page.bool("$('#details').hidden"))

        // Return on the order's line opens its card; Escape closes it and goes back to the line.
        try await page.run("$('#lines .bubble').focus()")
        try await press(enter.0, enter.1)
        #expect(try await page.bool("$('.card').contains(document.activeElement)"))
        try await press(escape.0, escape.1)
        try await waitUntil("the order's line") { try await focused() == "lines/openCard:a" }

        // Option-Return adds a line, Return gives the order.
        try await page.run("$('#order-text').focus()")
        try await page.run("document.execCommand('insertText', false, 'one')")
        try await press(enter.0, enter.1, .option)
        try await page.run("document.execCommand('insertText', false, 'two')")
        try await press(enter.0, enter.1)
        try await page.waitForCommand(.issueOrder(text: "one\ntwo"))
        #expect(try await focused() == "order-box/order-text")
    }

    @Test func aFigureThatHasNotChangedIsLeftAsItIs() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])]))
        try await page.run(
            """
            ui.isHeld = true; setStillness();
            window.doot = $('[data-body=doot]'); window.acharya = $('[data-body=acharya]');
            doot.focus();
            window.moves = 0; document.addEventListener("focusin", () => moves++);
            """)
        // Another member's change leaves the one with the focus alone, so a screen reader is not told of it again.
        try await page.say(.personaChanged(PersonaState(persona: .acharya, status: .working, detail: "Reading theme.css", since: start)))
        #expect(try await page.bool("$('[data-body=doot]') === doot && document.activeElement === doot"))
        #expect(try await page.number("moves") == 0)
        // The one that changed is changed where it stands.
        #expect(try await page.bool("$('[data-body=acharya]') === acharya"))
        #expect(try await page.string("acharya.ariaLabel") == "ACHARYA, Scholar. Working: Reading theme.css. Show details")
        #expect(try await page.text("[data-body=acharya] .about") == "Reading theme.css")
        // And so is the one with the focus, which keeps it.
        try await page.say(.personaChanged(PersonaState(persona: .doot, status: .working, detail: "Carrying the report", since: start)))
        #expect(try await page.bool("$('[data-body=doot]') === doot && document.activeElement === doot"))
        #expect(try await page.string("doot.ariaLabel") == "DOOT, Messenger. Carrying: Carrying the report. Show details")
        #expect(try await page.number("moves") == 0)
        // A figure that leaves is gone, and one that comes is added in its place among the rest.
        try await page.say(.delegationChanged(task("t2", of: "a", by: .acharya, "Read the theme")))
        #expect(try await page.string("[...$('#bodies').children].map((b) => b.dataset.value).join()") == "mantri,t2,sarathi,t1,doot")
    }

    @Test func textFromAModelIsDrawnAndNeverRun() async throws {
        let page = try await OpenPage()
        let hostile = "<img src=x onerror=\"window.ran=1\"> </p><script>window.ran=1</script> 'q' \"q\" &amp;"
        try await page.say(
            snapshot(
                orders: [
                    OrderRecord(
                        order: order("a", hostile, .reported),
                        delegations: [task("t'\">1", of: "a", hostile, .completed, result: hostile, outcome: hostile)],
                        report: Report(id: "r", orderID: "a", text: hostile, createdAt: start))
                ],
                kept: [
                    KeptWorktree(
                        delegationID: "t'\">1", orderID: "a", persona: .senapati, summary: hostile, status: .failed, path: hostile,
                        branch: hostile, endedAt: nil)
                ],
                personas: [PersonaState(persona: .mantri, status: .working, detail: hostile, since: start)]))
        try await page.run("ACTIONS.openCard('a'); ui.showsActivity = ui.showsOrders = true; draw()")
        for step in ["openPage('kept')", "openPage('orders')", "closePage()"] { try await page.run("ACTIONS.\(step); draw()") }
        #expect(try await page.text("#card-body .prose p") == hostile)
        #expect(try await page.number("document.querySelectorAll('img, #app script').length") == 0)
        #expect(try await !page.bool("window.ran"))
    }

    @Test(arguments: [
        ("# Title\n\nSome *soft* and ***both***", "<h3 class=\"h1\">Title</h3><p>Some <em>soft</em> and <b><em>both</em></b></p>"),
        ("Under\n-----\nline one\nline two", "<h4 class=\"h2\">Under</h4><p>line one\nline two</p>"),
        ("- a\n  - b\n- c", "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li><li><p>c</p></li></ul>"),
        ("3. x\n4. y", "<ol><li value=\"3\"><p>x</p></li><li value=\"4\"><p>y</p></li></ol>"),
        ("```swift\nlet a = \"<b>\"\n\n- no\n```\nafter", "<pre><code>let a = &quot;&lt;b&gt;&quot;\n\n- no</code></pre><p>after</p>"),
        ("> quoted\n> - item", "<blockquote><p>quoted</p><ul><li><p>item</p></li></ul></blockquote>"),
        ("| A | B |\n|---|:-:|\n| `x\\|y` | 2 |", "<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td><code>x|y</code></td><td>2</td></tr></tbody></table>"),
        ("a\n\n---\n\nb", "<p>a</p><hr><p>b</p>"),
        ("run `a --dry-run`", "<p>run <code>a <span class=\"no-wrap\">--dry-run</span></code></p>"),
        ("snake_case_name, 2 * 3 * 4 and \\*this\\*", "<p>snake_case_name, 2 * 3 * 4 and *this*</p>"),
        ("**open and `open", "<p>**open and `open</p>"),
        (
            "[site](https://a.b/c?d=1&e) ",
            "<p><a href=\"https://a.b/c?d=1&amp;e\" data-tip=\"https://a.b/c?d=1&amp;e\">site<span class=\"spoken\"> (https://a.b/c?d=1&amp;e)</span></a> </p>"
        ),
        ("<https://a.b/>", "<p><a href=\"https://a.b/\" data-tip=\"https://a.b/\">https://a.b/</a></p>"),
        ("[no](javascript:alert(1)) [no](file:///etc)", "<p>[no](javascript:alert(1)) [no](file:///etc)</p>"),
    ])
    func markdownIsDrawnByTheSameRulesAsTodaysWindow(text: String, html: String) async throws {
        let page = try await OpenPage()
        let drawn = try await page.web.webView.callAsyncJavaScript("return markdown(text)", arguments: ["text": text], contentWorld: .page)
        #expect(drawn as? String == html)
    }

    /// On Windows Claude Code's own sandbox is not relied on, and its row also
    /// carries a note saying it has one: the capability line must not deny it.
    @Test func aToolWithNoSandboxMantriReliesOnIsWordedAlikeInBothWindows() async throws {
        let abilities = BackendAbilities(
            steering: .whileWorking, commandConfinement: .none, editConfinement: .declared, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false, streamsReplies: true)
        let expected =
            "Takes new instructions while it works; no sandbox MANTRI relies on: personas that change files cannot run on it; "
            + "file changes kept to the folder only by the tool's own check, not by the system; continues earlier conversations; "
            + "replies appear as they are written."
        #expect(abilities.summary == expected)
        let page = try await OpenPage()
        let drawn = try await page.web.webView.callAsyncJavaScript(
            "return abilityWords({steering: 'whileWorking', commandConfinement: 'none', editConfinement: 'declared', "
                + "resumes: true, streamsReplies: true})",
            arguments: [:], contentWorld: .page)
        #expect(drawn as? String == expected)
    }

    @Test func textMadeToBeSlowOrDeepIsStillDrawn() async throws {
        let page = try await OpenPage()
        try await page.run(
            """
            const began = performance.now();
            for (const piece of ["*a ", "`a", "**a *b ", "[a](", "[", "<", "_a ", "> ", "- ", "|", "~~a ", "\\\\"]) {
                if (typeof markdown(piece.repeat(20000)) !== "string") throw piece;
            }
            markdown("- a\\n".repeat(5000));
            const took = performance.now() - began;
            if (took > 5000) throw new Error("took " + took);
            """)
    }

    @Test func aLinkOpensInTheBrowserAndThePageStaysPut() async throws {
        let page = try await OpenPage()
        try await page.say(
            snapshot(orders: [
                OrderRecord(
                    order: order("a", "First", .reported),
                    report: Report(id: "r", orderID: "a", text: "See [this](https://example.com/x).", createdAt: start))
            ]))
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-body a")
        try await waitUntil("the link") { page.opened == [URL(string: "https://example.com/x")!] }
        try await page.run("location.href = 'https://example.com/elsewhere'")
        try await page.run("post('openLink', {_0: 'file:///etc/passwd'})")
        try await page.say(.notice("still here"))
        #expect(page.web.webView.url == PageFiles.start)
        #expect(page.opened.count == 1)
    }

    @Test func thePageReachesNothingButItsOwnFiles() async throws {
        let page = try await OpenPage()
        for address in ["https://example.com/", "http://127.0.0.1/", "file:///etc/hosts", "mantri-window://court/state.js"] {
            let outcome = try await page.run("try { await fetch('\(address)'); return 'reached' } catch { return 'refused' }")
            #expect(outcome as? String == "refused", "\(address)")
        }
        #expect(PageFiles.data(at: "/index.html") != nil)
        #expect(PageFiles.data(at: "/../Web/index.html") != nil)
        #expect(PageFiles.data(at: "/../../../../../../../../../../etc/hosts") == nil)
        #expect(try await page.number("[...document.fonts].length") == 4)
        #expect(try await page.string("(await Promise.all([...document.fonts].map((f) => f.load()))).map((f) => f.status).join()") == "loaded,loaded,loaded,loaded")
    }

    @Test func theSceneDrawsNothingWhenNobodyCanSeeIt() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])]))
        // Counts the animation frames the page asks for, as if its window were on a screen.
        try await page.run(
            """
            Object.defineProperty(document, "hidden", { get: () => window.pretendsHidden === true });
            // A Mac set to reduce motion would keep the court still whatever the test does.
            Object.defineProperty(prefersStillness, "matches", { get: () => false });
            window.asked = [];
            window.requestAnimationFrame = (f) => asked.push(f);
            """)
        /// How many frames are asked for after what is already waiting has run.
        func frames(after change: String) async throws -> Double {
            try await page.run(
                "\(change); for (let i = 0; i < 3; i++) { const now = asked.splice(0); for (const f of now) f(performance.now() + 100); } Scene.redraw(); window.count = asked.length; asked.length = 0")
            return try await page.number("count")
        }
        #expect(try await frames(after: "Scene.still(true); Scene.still(false)") > 0)
        #expect(try await frames(after: "pretendsHidden = true") == 0)
        #expect(try await frames(after: "pretendsHidden = false; ACTIONS.openCard('a'); draw()") == 0)
        #expect(try await frames(after: "ACTIONS.closeCard(); ACTIONS.openPage('tools'); draw()") == 0)
        #expect(try await frames(after: "ACTIONS.closePage(); ACTIONS.hold(); draw()") == 0)
        #expect(try await page.bool("$('#app').classList.contains('still')"))
        #expect(try await frames(after: "ACTIONS.hold(); draw()") > 0)
    }

    @Test func theCourtMovesFromRestToAnOrderToItsReportAndBack() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.takeTheClock()
        try await page.runFor(seconds: 3)

        // At rest: a slow turn, a calm centre, 30 pictures a second.
        #expect(try await page.look("mood") == "calm")
        #expect(try await page.look("centre") == "idle")
        #expect(abs(try await page.number("Scene.look.orbitSpeed") - 0.06) < 0.003)
        #expect(abs(try await page.picturesInASecond() - 30) <= 1)

        // An order: a spark from the box, and the centre heats while MANTRI thinks.
        try await page.say(
            .orderChanged(order("a", "Add a flag")),
            .personaChanged(PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start)))
        #expect(try await page.look("sparks") == "box>mid")
        #expect(try await page.look("centre") == "work")
        #expect(try await page.number("Scene.look.heat") < 0.5)
        try await page.runFor(seconds: 1.2)
        #expect(try await page.number("Scene.look.heat") > 0.85)
        #expect(try await page.look("mood") == "busy")
        #expect(abs(try await page.picturesInASecond() - 60) <= 1)
        try await page.runFor(seconds: 3)
        #expect(abs(try await page.number("Scene.look.orbitSpeed") - 0.12) < 0.003)

        // Work handed out: a spark to the member, which works, and rings out from the centre the first time.
        try await page.say(.delegationChanged(task("t1", of: "a", by: .acharya)))
        #expect(try await page.look("sparks") == "mid>t1")
        #expect(try await page.number("Scene.look.ripples") == 3)
        #expect(try await page.lookOf(body: "t1") == "work")
        try await page.say(.delegationChanged(task("t2", of: "a", by: .senapati)))
        #expect(try await page.number("Scene.look.ripples") == 3)
        try await page.runFor(seconds: 3.5)
        #expect(try await page.look("sparks") == "")
        #expect(try await page.number("Scene.look.ripples") == 0)

        // Work handed back: a spark home, and the member is done.
        try await page.say(
            .delegationChanged(task("t1", of: "a", by: .acharya, "Add the flag", .completed, result: "Done.")),
            .delegationChanged(task("t2", of: "a", by: .senapati, "Add the flag", .completed, result: "Done.")),
            .personaChanged(PersonaState(persona: .mantri, status: .idle, detail: "", since: start)))
        #expect(try await page.look("sparks") == "t1>mid,t2>mid")
        #expect(try await page.lookOf(body: "t1") == "done")

        // The report: carried to DOOT, then its card covers the court, which stops drawing.
        try await page.say(
            .reportArrived(Report(id: "r", orderID: "a", text: "Done.", createdAt: start)),
            .orderChanged(order("a", "Add a flag", .reported)))
        #expect(try await page.look("sparks").hasSuffix("mid>doot"))
        #expect(try await page.bool("ui.card === null"))
        try await page.runFor(seconds: 1.4)
        #expect(try await page.bool("ui.card === 'a'"))
        #expect(try await page.look("mood") == "covered")
        #expect(try await page.look("sparks") == "")
        #expect(try await page.picturesInASecond() == 0)
        #expect(try await page.number("asked.length") == 0)

        // Closed, the court is back at rest.
        try await page.run("ACTIONS.closeCard(); draw()")
        try await page.runFor(seconds: 4)
        #expect(try await page.look("mood") == "calm")
        #expect(try await page.look("centre") == "idle")
        #expect(abs(try await page.number("Scene.look.orbitSpeed") - 0.06) < 0.003)
        #expect(abs(try await page.picturesInASecond() - 30) <= 1)
    }

    @Test func aFailedOrStoppedOrderIsSeenToEnd() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("b", "First"), delegations: [task("t2", of: "b", by: .senapati)])]))
        try await page.takeTheClock()
        try await page.runFor(seconds: 4)
        let working = try await page.number("Scene.look.orbitSpeed")
        #expect(abs(working - 0.12) < 0.003)

        // Stopped: the centre pulses grey, the path slows, and the member stands still behind a dashed ring.
        try await page.say(
            .delegationChanged(task("t2", of: "b", by: .senapati, "Add the flag", .stopped)), .orderChanged(order("b", "First", .stopped)))
        #expect(try await page.look("pulse") == "stop")
        #expect(try await page.lookOf(body: "t2") == "stop")
        #expect(try await page.number("Scene.look.orbitSpeed") < working * 0.3)
        try await page.runFor(seconds: 2)
        #expect(try await page.look("pulse") == "null")
        #expect(try await page.number("Scene.look.orbitSpeed") > 0.05)

        // Failed: a red pulse and a broken ring, then its card, which ends the pulse unseen.
        try await page.say(.orderChanged(order("a", "Second")), .delegationChanged(task("t1", of: "a", by: .acharya)))
        try await page.runFor(seconds: 2)
        try await page.say(
            .delegationChanged(task("t1", of: "a", by: .acharya, "Add the flag", .failed)),
            .orderChanged(order("a", "Second", .failed, failure: "It broke.")))
        #expect(try await page.look("pulse") == "fail")
        #expect(try await page.lookOf(body: "t1") == "fail")
        try await page.runFor(seconds: 1.4)
        #expect(try await page.bool("ui.card === 'a'"))
        #expect(try await page.look("pulse") == "null")
        #expect(try await page.picturesInASecond() == 0)
    }

    @Test func nothingMovesWhileTheCourtIsHeldStillOrUnseen() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])]))
        try await page.takeTheClock()
        #expect(try await page.picturesInASecond() == 60)

        // Reduced motion: a change is drawn once, in its final place, and nothing moves.
        try await page.run("pretendsStill = true; prefersStillness.dispatchEvent(new Event('change'))")
        #expect(try await page.look("mood") == "still")
        #expect(try await page.picturesInASecond() == 0)
        #expect(try await page.number("asked.length") == 0)
        try await page.run("painted = 0")
        try await page.say(.delegationChanged(task("t2", of: "a", by: .acharya)), .orderChanged(order("b", "Second")))
        #expect(try await page.lookOf(body: "t2") == "work")
        #expect(try await page.number("Scene.look.bodies.find((b) => b.id === 't2').shown") == 1)
        #expect(try await page.look("sparks") == "")
        #expect(try await page.number("Scene.look.ripples") == 0)
        #expect(try await page.number("painted") > 0)
        #expect(try await page.picturesInASecond() == 0)
        try await page.run("Scene.pulse('fail'); Scene.ripple(); Scene.spark('mid', 't2')")
        #expect(try await page.look("pulse") == "null")
        #expect(try await page.picturesInASecond() == 0)
        try await page.run("pretendsStill = false; prefersStillness.dispatchEvent(new Event('change'))")
        #expect(try await page.picturesInASecond() == 60)

        // The pause button does the same.
        try await page.run("ACTIONS.hold(); draw()")
        #expect(try await page.look("mood") == "still")
        #expect(try await page.picturesInASecond() == 0)
        try await page.run("ACTIONS.hold(); draw()")
        #expect(try await page.picturesInASecond() == 60)

        // A member's details stop the path, so it can be read, but the court is still drawn.
        try await page.run("ACTIONS.showDetails('t1'); draw()")
        try await page.runFor(seconds: 2)
        #expect(try await page.number("Scene.look.orbitSpeed") < 0.002)
        #expect(try await page.picturesInASecond() > 0)
        try await page.run("ACTIONS.showDetails('t1'); draw()")

        // Hidden, or behind the settings, it draws nothing and starts nothing.
        try await page.run("pretendsHidden = true; document.dispatchEvent(new Event('visibilitychange'))")
        #expect(try await page.look("mood") == "hidden")
        #expect(try await page.picturesInASecond() == 0)
        try await page.run("Scene.ripple()")
        #expect(try await page.number("Scene.look.ripples") == 0)
        try await page.run("pretendsHidden = false; document.dispatchEvent(new Event('visibilitychange')); ACTIONS.openPage('tools'); draw()")
        #expect(try await page.look("mood") == "covered")
        #expect(try await page.picturesInASecond() == 0)
        try await page.run("ACTIONS.closePage(); draw()")
        #expect(try await page.picturesInASecond() == 60)
    }

    @Test func theCourtIsReadAloudWhenItChangesAndNotAsItMoves() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])]))
        try await page.takeTheClock()
        try await page.run(
            """
            window.spoken = [];
            // What was said aloud, less the marks this test's events carry.
            window.said = () => spoken.filter((s) => s && !s.startsWith("seen "));
            new MutationObserver((changes) => {
              for (const change of changes) for (const node of change.addedNodes) spoken.push(node.textContent);
            }).observe($("#live"), { childList: true });
            window.labels = () => [...$("#bodies").querySelectorAll(".body")].map((b) => b.ariaLabel).join("|");
            window.before = labels();
            window.rewritten = 0;
            // The figures move by their style alone; the clock under a working member's name is ticked by tick(), not by the motion.
            new MutationObserver((changes) => {
              rewritten += changes.filter((c) => !(c.type === "attributes" && c.attributeName === "style") && !c.target.parentElement?.closest?.("[data-since]") && !c.target.closest?.("[data-since]")).length;
            }).observe($("#bodies"), { subtree: true, childList: true, attributes: true, characterData: true });
            """)
        try await page.runFor(seconds: 5)
        #expect(try await page.number("rewritten") == 0)
        #expect(try await page.bool("labels() === before"))
        #expect(try await page.number("said().length") == 0)

        try await page.say(.delegationChanged(task("t1", of: "a", "Add the flag", .completed, result: "Done.")))
        try await page.runFor(seconds: 0.1)
        #expect(try await page.string("said()[0]") == "SENAPATI handed the work back: Add the flag")
        #expect(try await page.string("$('#bodies [data-value=t1]').ariaLabel").hasPrefix("SENAPATI, General. Finished"))
        try await page.runFor(seconds: 3)
        #expect(try await page.number("said().length") == 1)
    }

    @Test func heldWorkIsReviewedOnItsMergeCardAndAnsweredThere() async throws {
        let page = try await OpenPage()
        let outcome = "The work is recorded as commit abc1234 on branch mantri/task-t1 and waits on a Merge card."
        let done = OrderRecord(
            order: order("a", "Greet the King", .reported),
            delegations: [task("t1", of: "a", "Write the greeting", .completed, result: "Wrote it.", outcome: outcome)])
        let merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Added **hello**.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 3, removed: 1), ChangedFile(path: "logo.png", added: nil, removed: nil)],
            checked: ["ran `swift test`"], createdAt: start)
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge]))
        #expect(try await page.text("#lines").contains("Ready to merge: Write the greeting"))

        try await page.press("#lines [data-action=openMerge]")
        #expect(try await page.text("#card-title") == "Ready to merge: Write the greeting")
        let body = try await page.text("#card-body")
        #expect(body.contains("Your orderGreet the King"))
        #expect(body.contains("WhyAdded hello."))
        #expect(body.contains("What changed 2 files · +3 −1hello.txt+3 −1"))
        #expect(body.contains("hello.txt"))
        #expect(body.contains("logo.pngnot counted in lines"))
        #expect(body.contains("Checkedran swift test"))
        #expect(body.contains("Not checkedSENAPATI did not say what it left unchecked."))
        #expect(body.contains("Commit abc1234 on branch mantri/task-t1. Nothing is merged into your folder before you choose."))

        #expect(try await page.text("#card-foot [data-action=mergeWork]") == "Seal and merge")
        try await page.press("#card-foot [data-action=mergeWork]")
        try await page.waitForCommand(.mergeWork(delegationID: "t1"))
        #expect(try await page.text("#card-foot [data-action=mergeWork]") == "Merging…")
        #expect(try await page.bool("$('#card-foot [data-action=discardWork]').hasAttribute('data-off')"))

        // It could not be merged: the card says why, and it can be tried again or left aside.
        var stuck = merge
        stuck.problem = "CONFLICT (content): Merge conflict in hello.txt"
        try await page.say(.waitingMergesChanged([stuck]))
        #expect(try await page.text("#card-body").contains("It could not be merged, and your folder was left as it was: CONFLICT"))
        #expect(try await page.text("#card-foot [data-action=mergeWork]") == "Try merging again")
        #expect(try await page.text("#lines").contains("Could not be merged: Write the greeting"))
        try await page.press("#card-foot [data-action=discardWork]")
        try await page.waitForCommand(.discardWork(delegationID: "t1"))
        try await page.say(.waitingMergesChanged([]))
        #expect(try await page.number("$('#card-room').children.length") == 0)
        #expect(try await page.text("#toast") == "Not merged; kept under Kept folders")
        #expect(try await !page.text("#lines").contains("merge"))

        // While it waits, the order's card leads to it as well.
        try await page.say(.waitingMergesChanged([merge]))
        try await page.run("ACTIONS.openCard('a'); ui.opened.t1 = true; draw()")
        try await page.press("#card-tasks [data-action=openMerge]")
        #expect(try await page.text("#card-title") == "Ready to merge: Write the greeting")
        try await page.press("#card-foot [data-action=mergeWork]")
        try await page.say(.waitingMergesChanged([]))
        #expect(try await page.text("#toast") == "Merged into your folder")

        // The setting is under the working folder.
        try await page.run("runCommand('tools')")
        try await page.press("#page nav [data-value=folder]")
        #expect(try await page.string("$('#page select[data-merging]').value") == "on")
        #expect(try await page.string("$('#page select[data-merging]').getAttribute('aria-label')") == "Hold for my seal")
        // Found by the word the King knows it by, under its old name as well.
        #expect(try await page.string("findSettings('merging').map(s => s.name).join('|')") == "Hold for my seal")
        #expect(try await page.string("findSettings('ask before merging').map(s => s.name).join('|')") == "Hold for my seal")
        try await page.run("const s = $('#page select[data-merging]'); s.value = 'off'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        try await page.waitForCommand(.setAskBeforeMerging(asks: false))
        try await page.say(.askBeforeMergingChanged(asks: false))
        #expect(try await page.string("$('#page select[data-merging]').value") == "off")
        #expect(try await page.text("#page").contains("Finished work is merged into this folder at once"))
    }

    @Test func aMergeCardNamesTheWorksRisksInWordsOrSaysInOneLineThatNoneStandsOut() async throws {
        let page = try await OpenPage()
        let done = OrderRecord(
            order: order("a", "Greet the King", .reported), delegations: [task("t1", of: "a", "Write the greeting", .completed, result: "Done.")])
        var merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 3, removed: 1)], createdAt: start)
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge]))
        try await page.press("#lines [data-action=openMerge]")
        #expect(try await page.text("#card-body .risks") == "RisksNothing stands out as a risk, by the files it changes and what SENAPATI said.")

        merge.risks = [
            MergeRisk(name: "Changes stored data", reason: "It changes db/0002_dates.sql, which shapes data already kept.", level: .high),
            MergeRisk(name: "The menu moves", reason: "People may look for it in the old place", level: .low, byMember: true),
        ]
        try await page.say(.waitingMergesChanged([merge]))
        #expect(try await page.text("#card-body .risks h3") == "Risks")
        #expect(try await page.string("[...$('#card-body .risk-list').children].map(li => li.textContent).join('|')")
            == "HighChanges stored dataIt changes db/0002_dates.sql, which shapes data already kept.|"
            + "LowThe menu moves · named by SENAPATIPeople may look for it in the old place")
        // Each weight is in its words; the colour only repeats them.
        #expect(try await page.string("[...$('#card-body .risk-list').children].map(li => li.className).join('|')") == "risk high|risk low")
    }

    @Test func workBuiltOnHeldWorkIsOneStackAndDiscardingTheEarlierAsksFirst() async throws {
        let page = try await OpenPage()
        func merge(_ id: String, _ summary: String, builtOn: String? = nil) -> WaitingMerge {
            WaitingMerge(
                delegationID: id, orderID: "a", persona: .senapati, summary: summary, orderText: "Greet the King", why: "Done.",
                workspacePath: "/work/almanac", branch: "mantri/task-\(id)", commit: "abc1234",
                files: [ChangedFile(path: "\(id).txt", added: 1, removed: 0)], createdAt: start, builtOn: builtOn)
        }
        let first = merge("t1", "Write the greeting")
        let second = merge("t2", "Test the <b>greeting</b>", builtOn: "t1")
        try await page.say(snapshot(asksBeforeMerging: true, merges: [first, second]))

        // Only the top of the stack is offered above the order box.
        let lines = try await page.text("#lines")
        #expect(lines.contains("Ready to merge: Test the <b>greeting</b>"))
        #expect(!lines.contains("Write the greeting"))

        try await page.press("#lines [data-action=openMerge]")
        #expect(try await page.text("#card-title") == "Ready to merge: Test the <b>greeting</b>")
        #expect(try await page.text("#card-body").contains("Built onThis task started from earlier work of the same order"))
        #expect(try await page.text("#card-body").contains("What changed, with the work it was built on"))
        #expect(try await page.text("#card-foot").contains("Merging brings it and the 1 earlier task it was built on into almanac"))

        // The earlier one says what is built on it, and discarding it asks first.
        try await page.press("#card-body [data-action=openMerge]")
        #expect(try await page.text("#card-title") == "Ready to merge: Write the greeting")
        #expect(try await page.text("#card-body").contains("Later work of this order was built on this"))
        // Its summary is shown as written, not read as markup.
        #expect(try await page.text("#card-body").contains("Test the <b>greeting</b>"))
        try await page.press("#card-foot [data-action=askToDiscard]")
        #expect(try await page.text("#dialog-title") == "Discard this and the work built on it?")
        #expect(try await page.text("#dialog-text").contains("\"Test the <b>greeting</b>\""))
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.discardWork(delegationID: "t1"))

        // Work with nothing built on it is discarded without a question.
        try await page.say(.waitingMergesChanged([second]))
        try await page.run("ACTIONS.openMerge('t2'); draw()")
        #expect(try await page.number("document.querySelectorAll('#card-foot [data-action=askToDiscard]').length") == 0)
        #expect(try await page.number("document.querySelectorAll('#card-foot [data-action=discardWork]').length") == 1)
    }

    @Test func keptWorkThatFinishedIsMergedFromKeptFoldersByWayOfItsMergeCard() async throws {
        let page = try await OpenPage()
        let finished = KeptWorktree(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", status: .completed, path: "/kept/t1",
            branch: "mantri/task-t1", endedAt: start, mergeable: true)
        // A stopped task's work was never committed: it can only be looked at or removed.
        try await page.say(snapshot(kept: [kept, finished]))
        try await page.run("ACTIONS.openPage('kept'); draw()")
        #expect(try await page.number("document.querySelectorAll('#page [data-action=putBackOnMergeCard]').length") == 1)
        #expect(try await page.string("$('#page [data-action=putBackOnMergeCard]').dataset.value") == "t1")
        #expect(try await page.string("$('#page [data-action=putBackOnMergeCard]').textContent") == "Merge…")
        #expect(try await page.text("#page").contains("Merge… puts it back on a Merge card"))

        try await page.press("#page [data-action=putBackOnMergeCard]")
        try await page.waitForCommand(.putBackOnMergeCard(delegationID: "t1"))
        // Nothing is merged by the click: its Merge card opens once the court has put it there, for Seal and merge.
        #expect(try await page.string("ui.page") == "kept")
        let merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 1, removed: 0)], createdAt: start)
        try await page.say(.waitingMergesChanged([merge]))
        try await page.say(.keptWorktreesChanged([kept]))
        #expect(try await page.bool("ui.page === null"))
        #expect(try await page.text("#card-title") == "Ready to merge: Write the greeting")
        try await page.press("#card-foot [data-action=mergeWork]")
        try await page.waitForCommand(.mergeWork(delegationID: "t1"))
    }

    @Test func keptWorkTheCourtDidNotPutBackDoesNotOpenItsCardLater() async throws {
        let page = try await OpenPage()
        let finished = KeptWorktree(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", status: .completed, path: "/kept/t1",
            branch: "mantri/task-t1", endedAt: start, mergeable: true)
        try await page.say(snapshot(kept: [finished]))
        try await page.run("ACTIONS.openPage('kept'); draw()")
        try await page.press("#page [data-action=putBackOnMergeCard]")
        try await page.waitForCommand(.putBackOnMergeCard(delegationID: "t1"))
        #expect(try await page.bool("ui.puttingBack.has('t1')"))

        // The court could not put it back (its branch could not be read), says so, and tells the folder as still kept.
        try await page.say(.notice("The work could not be put back on a Merge card: its branch mantri/task-t1 could not be read."))
        try await page.say(.keptWorktreesChanged([finished]))
        #expect(try await page.bool("!ui.puttingBack.has('t1')"))

        // Should it reach a card some other way later, the card does not open by itself.
        let merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 1, removed: 0)], createdAt: start)
        try await page.say(.waitingMergesChanged([merge]))
        #expect(try await page.string("ui.page") == "kept")
        #expect(try await page.bool("ui.card === null"))
    }

    @Test func heldWorkIsReadLineByLineOnItsMergeCardAndNothingInItIsRun() async throws {
        let page = try await OpenPage()
        let merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 1, removed: 1), ChangedFile(path: "logo.png", added: nil, removed: nil)],
            createdAt: start)
        let done = OrderRecord(order: order("a", "Greet the King", .reported), delegations: [task("t1", of: "a", "Work t1", .completed)])
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge]))
        try await page.run("ACTIONS.openMerge('t1'); draw()")
        #expect(try await page.number("document.querySelectorAll('#card-body .diff').length") == 0)

        // Nothing is read until the King asks.
        #expect(await !page.court.commands.contains(.readHeldChanges(delegationID: "t1")))
        try await page.press("#card-body [data-action=toggleChanges]")
        try await page.waitForCommand(.readHeldChanges(delegationID: "t1"))
        #expect(try await page.text("#card-body .held-changes") == "Reading the changes…")
        #expect(try await page.string("$('#card-body [data-action=toggleChanges]').getAttribute('aria-expanded')") == "true")

        let lines = "@@ -1 +1 @@\n-hello\n+<img src=x onerror=\"window.ran = true\"><script>window.ran = true</script>"
        try await page.say(
            .heldChangesRead(
                HeldChanges(
                    delegationID: "t1", commit: "abc1234",
                    files: [FileChanges(path: "hello.txt", lines: lines), FileChanges(path: "logo.png", lines: nil, isBinary: true)])))
        try await waitUntil("the changes") { try await page.bool("$('#card-body .diff')") }
        #expect(try await page.text("#card-body .diff .at") == "@@ -1 +1 @@")
        #expect(try await page.text("#card-body .diff .removed") == "-hello")
        #expect(try await page.text("#card-body .diff .added") == "+<img src=x onerror=\"window.ran = true\"><script>window.ran = true</script>")
        #expect(try await page.bool("!$('#card-body .diff img') && !$('#card-body .diff script') && !window.ran"))
        #expect(try await page.text("#card-body .held-changes").contains("logo.pngGit does not show this file in lines."))
        // Reading is all it does: the work still waits for the King's click.
        #expect(await !page.court.commands.contains(.mergeWork(delegationID: "t1")))

        // Told again at another commit, what was read is of work no longer held, and is read again.
        var told = merge
        told.commit = "def5678"
        try await page.say(.waitingMergesChanged([told]))
        try await waitUntil("a second reading") { await page.court.commands.filter { $0 == .readHeldChanges(delegationID: "t1") }.count == 2 }
        #expect(try await page.text("#card-body .held-changes") == "Reading the changes…")
        // An answer for the old commit is not taken for the new one.
        try await page.say(.heldChangesRead(HeldChanges(delegationID: "t1", commit: "abc1234", files: [FileChanges(path: "hello.txt", lines: lines)])))
        #expect(try await page.text("#card-body .held-changes") == "Reading the changes…")
        try await page.say(.heldChangesRead(HeldChanges(delegationID: "t1", commit: "def5678", files: [], problem: "git diff failed")))
        #expect(try await page.text("#card-body .held-changes") == "The changes could not be read: git diff failed")

        try await page.press("#card-body [data-action=toggleChanges]")
        #expect(try await page.number("document.querySelectorAll('#card-body .held-changes').length") == 0)
    }

    @Test func acharyasReviewIsAskedForOnTheMergeCardAndItsWordAndFindingsAreShownThere() async throws {
        let page = try await OpenPage()
        var merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 1, removed: 0)], createdAt: start)
        let done = OrderRecord(order: order("a", "Greet the King", .reported), delegations: [task("t1", of: "a", "Work t1", .completed)])
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge]))
        try await page.run("ACTIONS.openMerge('t1'); draw()")
        #expect(try await page.text("#card-body .review").hasPrefix("ACHARYA's reviewA second, careful reading before you decide."))
        // Nothing is asked of ACHARYA until the King presses.
        #expect(await !page.court.commands.contains(.reviewWork(delegationID: "t1")))
        try await page.press("#card-body [data-action=reviewWork]")
        try await page.waitForCommand(.reviewWork(delegationID: "t1"))
        #expect(try await page.text("#card-body .review .note") == "Asking ACHARYA to review the work…")

        merge.review = MergeReview(state: .underway, commit: "abc1234", startedAt: start)
        try await page.say(.waitingMergesChanged([merge]))
        #expect(try await page.text("#card-body .review").contains("ACHARYA is reading the work. Its word will be here"))
        #expect(try await page.text("#card-foot").contains("ACHARYA is still reading: merging now stops the review."))
        #expect(try await page.text("#lines").contains("ACHARYA is reviewing: Write the greeting"))
        try await page.press("#card-body [data-action=stopReview]")
        try await page.waitForCommand(.stopReview(delegationID: "t1"))

        // Its word comes: the card is told afresh, and the King hears of it.
        try await page.run(
            """
            window.spoken = [];
            new MutationObserver((changes) => {
              for (const change of changes) for (const node of change.addedNodes) spoken.push(node.textContent);
            }).observe($("#live"), { childList: true });
            """)
        merge.review = MergeReview(
            state: .given, commit: "abc1234", verdict: .doNotMerge,
            findings: ["hello.txt is in the wrong place", "<img src=x onerror=\"window.ran = true\">"], note: "Small, but **misplaced**.",
            startedAt: start, endedAt: start)
        try await page.say(.waitingMergesChanged([merge]))
        #expect(try await page.text("#card-body .verdict") == "Not fit to merge")
        #expect(try await page.bool("$('#card-body .verdict').classList.contains('against')"))
        #expect(try await page.string("[...document.querySelectorAll('#card-body .findings li')].map((l) => l.textContent).join('|')")
            == "hello.txt is in the wrong place|<img src=x onerror=\"window.ran = true\">")
        #expect(try await page.bool("!$('#card-body .findings img') && !window.ran"))
        #expect(try await page.text("#card-body .review .prose") == "Small, but misplaced.")
        #expect(try await page.text("#card-body .review .path").hasPrefix("Read at commit abc1234. It only advises: the choice is yours."))
        try await waitUntil("the word told aloud") { try await page.bool("spoken.includes('ACHARYA has reviewed: Write the greeting')") }
        // It only advises: the Merge button is still there, and nothing was merged.
        #expect(try await page.bool("!$('#card-foot [data-action=mergeWork]').hasAttribute('data-off')"))
        #expect(await !page.court.commands.contains(.mergeWork(delegationID: "t1")))
        try await page.press("#card-body [data-action=reviewWork]")
        try await waitUntil("a second ask") { await page.court.commands.filter { $0 == .reviewWork(delegationID: "t1") }.count == 2 }

        // A review that did not finish says why.
        merge.review = MergeReview(state: .unfinished, commit: "abc1234", problem: "You stopped the review.", startedAt: start, endedAt: start)
        try await page.say(.waitingMergesChanged([merge]))
        #expect(try await page.text("#card-body .review .fact.bad") == "The review did not finish: You stopped the review.Review again")

        // The folder's rule is beside Hold for my seal.
        try await page.run("runCommand('tools')")
        try await page.press("#page nav [data-value=folder]")
        #expect(try await page.string("$('#page select[data-reviewing]').value") == "off")
        #expect(try await page.string("findSettings('review').map(s => s.name).join('|')").contains("A second reading by ACHARYA"))
        try await page.run("const r = $('#page select[data-reviewing]'); r.value = 'on'; r.dispatchEvent(new Event('change', {bubbles: true}))")
        try await page.waitForCommand(.setReviewBeforeMerging(reviews: true))
        try await page.say(.reviewBeforeMergingChanged(reviews: true))
        #expect(try await page.string("$('#page select[data-reviewing]').value") == "on")
        #expect(try await page.text("#page").contains("ACHARYA reviews each piece of work as soon as it waits"))
    }

    @Test func workAFolderHoldsForAcharyasWordIsMergedOnlyAfterTheKingSaysToGoAheadWithoutIt() async throws {
        let page = try await OpenPage()
        var merge = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Write the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "hello.txt", added: 1, removed: 0)], createdAt: start, awaitsReview: true)
        let done = OrderRecord(order: order("a", "Greet the King", .reported), delegations: [task("t1", of: "a", "Work t1", .completed)])
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge]))
        try await page.run("ACTIONS.openMerge('t1'); draw()")
        // No plain Merge button: going ahead is a choice the King says out loud.
        #expect(try await page.bool("!$('#card-foot [data-action=mergeWork]')"))
        #expect(try await page.text("#card-foot").contains("This folder waits for ACHARYA's word before merging."))
        #expect(try await page.text("#card-foot [data-action=askToMergeWithoutReview]") == "Merge without ACHARYA's word")
        try await page.press("#card-foot [data-action=askToMergeWithoutReview]")
        #expect(try await page.text("#scrim").contains("ACHARYA has not reviewed this work"))
        try await page.press("#scrim [data-action=cancel]")
        #expect(await !page.court.commands.contains(.mergeWithoutReview(delegationID: "t1")))

        merge.review = MergeReview(state: .unfinished, commit: "abc1234", problem: "You stopped the review.", startedAt: start, endedAt: start)
        try await page.say(.waitingMergesChanged([merge]))
        try await page.press("#card-foot [data-action=askToMergeWithoutReview]")
        #expect(try await page.text("#scrim").contains("ACHARYA's review of this work did not finish"))
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.mergeWithoutReview(delegationID: "t1"))
        #expect(await !page.court.commands.contains(.mergeWork(delegationID: "t1")))

        // Once ACHARYA passes it, the Merge button is the plain one again.
        merge.review = MergeReview(state: .given, commit: "abc1234", verdict: .sound, startedAt: start, endedAt: start)
        merge.awaitsReview = false
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge]))
        try await page.run("ACTIONS.openMerge('t1'); draw()")
        #expect(try await page.bool("!!$('#card-foot [data-action=mergeWork]') && !$('#card-foot [data-action=askToMergeWithoutReview]')"))

        // Later work ACHARYA passed, built on this piece with no word, waits too, and the dialog names the earlier work.
        merge.review = nil
        merge.awaitsReview = true
        var later = WaitingMerge(
            delegationID: "t2", orderID: "a", persona: .senapati, summary: "Sign the greeting", orderText: "Greet the King",
            why: "Done.", workspacePath: "/work/almanac", branch: "mantri/task-t2", commit: "def5678", files: [], createdAt: start,
            builtOn: "t1", awaitsReview: true)
        later.review = MergeReview(state: .given, commit: "def5678", verdict: .sound, startedAt: start, endedAt: start)
        try await page.say(snapshot(orders: [done], asksBeforeMerging: true, merges: [merge, later]))
        try await page.run("ACTIONS.openMerge('t2'); draw()")
        try await page.press("#card-foot [data-action=askToMergeWithoutReview]")
        #expect(try await page.text("#scrim").contains("ACHARYA has not reviewed the earlier work it was built on, \"Write the greeting\", which comes in with it"))
    }

    @Test func besideTheMergeButtonItSaysWhetherMergingEndsTheOrderOrItCarriesOn() async throws {
        let page = try await OpenPage()
        func merge(_ id: String, of orderID: String, builtOn: String? = nil) -> WaitingMerge {
            WaitingMerge(
                delegationID: id, orderID: orderID, persona: .senapati, summary: "Work \(id)", orderText: "Order \(orderID)", why: "Done.",
                workspacePath: "/work/almanac", branch: "mantri/task-\(id)", commit: "abc1234", files: [], createdAt: start, builtOn: builtOn)
        }
        let running = OrderRecord(
            order: order("a", "Order a"), delegations: [task("t1", of: "a", "Work t1", .completed), task("t2", of: "a"), task("t3", of: "a")])
        let ended = OrderRecord(
            order: order("b", "Order b", .reported),
            delegations: [task("t4", of: "b", "Work t4", .completed), task("t5", of: "b", "Work t5", .completed), task("t6", of: "b", "Work t6", .completed)])
        let lone = OrderRecord(order: order("c", "Order c", .reported), delegations: [task("t7", of: "c", "Work t7", .completed)])
        let merges = [merge("t1", of: "a"), merge("t4", of: "b"), merge("t5", of: "b"), merge("t6", of: "b", builtOn: "t5"), merge("t7", of: "c")]
        try await page.say(snapshot(orders: [running, ended, lone], asksBeforeMerging: true, merges: merges))
        func foot(_ id: String) async throws -> String {
            try await page.run("ACTIONS.openMerge('\(id)'); draw()")
            return try await page.text("#card-foot .after-merge")
        }
        #expect(try await foot("t1") == "The order carries on: 2 tasks still at work.")
        // Merging t6 brings t5 in with it; t4 still waits.
        #expect(try await foot("t6") == "The order carries on: 1 more piece of its work waits for your word.")
        #expect(try await foot("t4") == "The order carries on: 2 more pieces of its work wait for your word.")
        #expect(try await foot("t7") == "This ends the order: nothing else of it is at work or waiting.")
        #expect(try await page.bool("$('#card-foot .after-merge').classList.contains('ends')"))
        #expect(try await page.text("#card-foot .outcome").hasPrefix("Merging brings it into almanac"))
    }

    @Test func workMergedOnItsOwnLeavesANoteWithTheSameFactsAndEveryTaskADeliveredRow() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [running]))
        #expect(try await page.number("document.querySelectorAll('#lines [data-action=openDelivery]').length") == 0)

        var finished = task("t1", of: "a", "Add the flag", .completed, result: "Added **the flag**.\n\nChecked: ran the tests", outcome: "Merged.")
        finished.delivery = Delivery(
            way: .merged, byKing: false, workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234",
            files: [ChangedFile(path: "flag.swift", added: 2, removed: 0)], checked: ["ran the tests"], at: start)
        try await page.say(.delegationChanged(finished))
        #expect(try await page.text("#lines").contains("Merged on its own: Add the flag"))

        try await page.press("#lines [data-action=openDelivery]")
        #expect(try await page.text("#card-title") == "Merged on its own: Add the flag")
        #expect(try await page.text("#card-head .kind") == "Note")
        let body = try await page.text("#card-body")
        #expect(body.contains("Your orderAdd a flag"))
        #expect(body.contains("WhyAdded the flag."))
        #expect(body.contains("What changed 1 file · +2 −0flag.swift+2 −0"))
        #expect(body.contains("Checkedran the tests"))
        #expect(body.contains("Not checkedSENAPATI did not say what it left unchecked."))
        #expect(body.contains("These are as SENAPATI stated them: the court ran no check of its own."))
        #expect(body.contains("Commit abc1234, from branch mantri/task-t1."))
        #expect(try await page.text("#card-foot .outcome") == "It went into almanac on its own: this folder does not hold work for your seal")
        // Read, it is gone from above the order box.
        try await page.press("#card-foot [data-action=closeCard]")
        #expect(try await page.number("document.querySelectorAll('#lines [data-action=openDelivery]').length") == 0)
        #expect(try await page.string("ui.card") == "null")

        // The task's delivered row says how, and what its checks rest on.
        try await page.run("ACTIONS.openCard('a'); ui.opened.t1 = true; draw()")
        #expect(try await page.text("#card-tasks .delivered").hasPrefix("Merged into almanac on its own · Checks as SENAPATI stated: 1 done, 0 not"))
        try await page.press("#card-tasks .delivered [data-action=openDelivery]")
        #expect(try await page.text("#card-title") == "Merged on its own: Add the flag")

        // Work the King merged or discarded leaves no note, as the King has just seen it; its row says so.
        var merged = finished
        merged.id = "t2"
        merged.delivery?.byKing = true
        var kept = finished
        kept.id = "t3"
        kept.delivery?.byKing = true
        kept.delivery?.way = .kept
        kept.delivery?.checked = []
        try await page.say(.delegationChanged(task("t2", of: "a")), .delegationChanged(task("t3", of: "a")), .delegationChanged(merged), .delegationChanged(kept))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.number("document.querySelectorAll('#lines [data-action=openDelivery]').length") == 0)
        try await page.run("ACTIONS.openCard('a'); ui.opened.t2 = true; ui.opened.t3 = true; draw()")
        let rows = try await page.string("[...document.querySelectorAll('#card-tasks .delivered span')].map((s) => s.textContent).join('|')")
        #expect(rows.contains("Merged into almanac by you · Checks as SENAPATI stated: 1 done, 0 not"))
        #expect(rows.contains("Not merged, at your word; kept on mantri/task-t1 · SENAPATI did not say what it checked"))

        // Work still held is not delivered yet.
        let held = WaitingMerge(
            delegationID: "t4", orderID: "a", persona: .senapati, summary: "Held", orderText: "Add a flag", why: "Done.",
            workspacePath: "/work/almanac", branch: "mantri/task-t4", commit: "abc1234", files: [], createdAt: start)
        try await page.say(.delegationChanged(task("t4", of: "a", "Held", .completed)), .waitingMergesChanged([held]))
        try await page.run("ui.opened.t4 = true; draw()")
        #expect(try await page.text("#card-tasks [data-opens=t4] .delivered") == "Not delivered yet · it waits for your word on its Merge card")
    }

    @Test func aPlanMarksTheKingsStepsAndThoseToLookAtAndChartsWhenEachStarts() async throws {
        let page = try await OpenPage()
        var shipping = plan("p1", of: "a", task: "t1")
        shipping.steps = [
            PlanStep(title: "Build"), PlanStep(title: "Write the notes", after: []),
            PlanStep(title: "Sign in to the store", detail: "Your account", byKing: true, after: [1, 2]),
            PlanStep(title: "Upload", careful: true),
        ]
        let record = OrderRecord(order: order("a", "Ship it"), delegations: [task("t1", of: "a")], questions: [shipping])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .plan-steps li')].map((l) => l.textContent).join(' | ')")
                == "Build | Write the notes | Sign in to the store Yours to doYour account | Upload Look closely before merging")
        #expect(try await page.text("#card-ask .decision-foot .count") == "4 steps · 1 yours")
        #expect(
            try await page.text("#card-ask").contains(
                "One step is yours: SENAPATI leaves it for you, and you are asked to do it once the work is merged."))
        // Steps 1 and 2 start together, step 3 waits for both, step 4 follows step 3.
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .start-chart li')].map((l) => l.textContent).join(' | ')")
                == "1BuildStarts at once | 2Write the notesStarts at once | 3Sign in to the store · yoursStarts when steps 1 and 2 are done"
                + " | 4Upload · look closelyStarts when step 3 is done")
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .start-chart .bar')].map((b) => b.style.gridColumn).join(' | ')")
                == "2 / -1 | 2 / -1 | 3 / -1 | 4 / -1")
        #expect(try await page.text("#card-ask .start-chart .note").hasSuffix("Steps in one column start together: 3 rounds in all."))

        // A plan of steps one after another, as the member gave it, is its list and no chart.
        let plain = OrderRecord(order: order("b", "Rename it"), delegations: [task("t2", of: "b")], questions: [plan("p2", of: "b", task: "t2")])
        try await page.say(snapshot(orders: [plain]))
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.number("document.querySelectorAll('#card-ask .plan-steps li').length") == 2)
        #expect(try await page.number("document.querySelectorAll('#card-ask .start-chart, #card-ask .step-mark').length") == 0)
        #expect(try await page.text("#card-ask .decision-foot .count") == "2 steps")
    }

    @Test func afterTheMergeTheKingIsAskedToDoTheStepsOnlyTheKingCanDo() async throws {
        let page = try await OpenPage()
        var approved = plan("p1", of: "a", task: "t1")
        approved.steps = [
            PlanStep(title: "Build"), PlanStep(title: "Sign in to the store", detail: "With your own account", byKing: true),
            PlanStep(title: "Upload"), PlanStep(title: "Tell the testers", byKing: true),
        ]
        approved.status = .answered
        approved.answer = QuestionAnswer(verdict: .approve, answeredAt: start.addingTimeInterval(40))
        // A plan sent back, with a step of the King's, no longer counts.
        var sentBack = plan("p0", of: "a", task: "t1")
        sentBack.steps = [PlanStep(title: "Pay for it", byKing: true)]
        sentBack.askedAt = start.addingTimeInterval(10)
        sentBack.status = .answered
        sentBack.answer = QuestionAnswer(verdict: .critique, note: "Not that.", answeredAt: start.addingTimeInterval(20))
        let record = OrderRecord(
            order: order("a", "Ship it"), delegations: [task("t1", of: "a", "Ship the app", .completed)], questions: [sentBack, approved])
        let held = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Ship the app", orderText: "Ship it", why: "Done.",
            workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234", files: [], createdAt: start)
        try await page.say(snapshot(orders: [record], asksBeforeMerging: true, merges: [held]))

        // The Merge card says what will be left for the King.
        try await page.run("ACTIONS.openMerge('t1'); draw()")
        #expect(try await page.text("#card-body .kings-steps h3") == "Yours to do once it is merged")
        #expect(
            try await page.string("[...document.querySelectorAll('#card-body .kings-steps li')].map((l) => l.textContent).join(' | ')")
                == "2Sign in to the storeWith your own account | 4Tell the testers")
        #expect(try await page.number("document.querySelectorAll('#lines .says.yours').length") == 0)

        // Merged, a row above the order box asks the King to do them, until they are done.
        var merged = task("t1", of: "a", "Ship the app", .completed, result: "Shipped.")
        merged.delivery = Delivery(
            way: .merged, byKing: true, workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234", files: [], at: start)
        try await page.say(.waitingMergesChanged([]), .delegationChanged(merged))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.text("#lines .says.yours p") == "Merged, 2 steps are yours to do: Ship the app")
        // The King merged it on its card, so there is no note of a merge on its own.
        #expect(try await page.number("document.querySelectorAll('#lines .says:not(.yours) [data-action=openDelivery]').length") == 0)

        try await page.press("#lines .says.yours [data-action=openDelivery]")
        #expect(try await page.text("#card-title") == "Merged by you: Ship the app")
        #expect(try await page.text("#card-body .kings-steps h3") == "Yours to do now")
        #expect(try await page.number("document.querySelectorAll('#card-body .kings-steps li').length") == 2)
        // Read, the row stays: it goes only when the King has done them.
        try await page.press("#card-foot [data-action=closeCard]")
        #expect(try await page.number("document.querySelectorAll('#lines .says.yours').length") == 1)
        try await page.press("#lines .says.yours [data-action=openDelivery]")
        try await page.press("#card-foot [data-action=doneKingsSteps]")
        #expect(try await page.number("document.querySelectorAll('#lines .says.yours').length") == 0)
        #expect(try await page.string("ui.card") == "null")

        // The task keeps them: its delivered row and its note still list them.
        try await page.run("ACTIONS.openCard('a'); ui.opened.t1 = true; draw()")
        #expect(try await page.text("#card-tasks .delivered").contains("SENAPATI did not say what it checked · 2 steps left for you"))

        // Work that was kept, not merged, asks nothing of the King.
        var kept = task("t2", of: "a", "Ship again", .completed)
        var again = approved
        again.id = "p2"
        again.delegationID = "t2"
        kept.delivery = Delivery(
            way: .kept, byKing: true, workspacePath: "/work/almanac", branch: "mantri/task-t2", commit: "def5678", files: [], at: start)
        try await page.say(.questionChanged(again), .delegationChanged(task("t2", of: "a", "Ship again")), .delegationChanged(kept))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.number("document.querySelectorAll('#lines .says.yours').length") == 0)
    }

    @Test func stepsOfAPlanThatWaitAreOnTheCourtWithALineToEachTaskTheyWaitFor() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Ship it"),
            delegations: [
                task("t0", of: "a", "Ship the app", .completed),
                part("t1", key: "ALM-2", "Build the API", .running),
                part("t2", key: "ALM-3", "Write the client", waitsFor: ["t1"]),
                part("t3", key: "ALM-4", "Ship it", waitsFor: ["t1", "t2"]),
            ])
        try await page.say(snapshot(orders: [record]))

        // Each waiting step is on the court, waiting, with a line to each task it waits for.
        #expect(try await page.lookOf(body: "t2") == "wait")
        #expect(try await page.lookOf(body: "t3") == "wait")
        #expect(try await page.string("Scene.look.lines.join(' | ')") == "t2>t1 | t3>t1 | t3>t2")
        // Pointing at either end names both.
        #expect(
            try await page.string("$('[data-body=t2]').dataset.tip")
                == "ALM-3 (Write the client) waits for ALM-2 (Build the API). ALM-4 (Ship it) waits for ALM-3 (Write the client)")
        #expect(
            try await page.string("$('[data-body=t1]').dataset.tip") == "ALM-3 (Write the client) and ALM-4 (Ship it) wait for ALM-2 (Build the API)")
        #expect(try await page.string("$('[data-body=t1]').getAttribute('aria-label')").contains("wait for ALM-2 (Build the API)."))
        try await page.run("$('[data-body=t1]').dispatchEvent(new PointerEvent('pointerover', { bubbles: true }))")
        #expect(try await page.look("pointed") == "t1")
        try await page.run("$('[data-body=t1]').dispatchEvent(new PointerEvent('pointerout', { bubbles: true }))")
        #expect(try await page.string("String(Scene.look.pointed)") == "null")

        // Its row says what it waits for, and it can be started now or dropped.
        try await page.run("ACTIONS.openCard('a'); ui.opened.t2 = true; draw()")
        #expect(try await page.text("#card-tasks [data-opens=t2] summary .mono:not(.key)") == "waiting to start")
        #expect(try await page.text("#card-tasks [data-opens=t2] .task-body > .note").hasPrefix("Not started yet. Waits for ALM-2 to be merged."))
        #expect(try await page.text("#card-tasks [data-opens=t2] .part-of") == "A step of t0's approved plan. It waits for ALM-2 (Build the API).")
        try await page.press("#card-tasks [data-opens=t2] [data-action=startWaitingTask]")
        try await page.waitForCommand(.startWaitingTask(delegationID: "t2"))
        try await page.press("#card-tasks [data-opens=t2] [data-action=stopTask]")
        try await page.waitForCommand(.stopTask(delegationID: "t2"))

        // Started, its line goes: it no longer waits.
        try await page.say(.delegationChanged(part("t2", key: "ALM-3", "Write the client", .running, waitsFor: ["t1"])))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.string("Scene.look.lines.join(' | ')") == "t3>t1 | t3>t2")
    }

    @Test func aStepWhoseTaskWasNotMergedPutsTheChoiceToTheKing() async throws {
        let page = try await OpenPage()
        var record = OrderRecord(
            order: order("a", "Ship it"),
            delegations: [
                task("t0", of: "a", "Ship the app", .completed), part("t1", key: "ALM-2", "Build the API", .completed),
                part("t2", key: "ALM-3", "Write the client", waitsFor: ["t1"]),
            ])
        // Held for the King's merge, the step waits for the King to merge it.
        let held = WaitingMerge(
            delegationID: "t1", orderID: "a", persona: .senapati, summary: "Build the API", orderText: "Ship it", why: "Done.",
            workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234", files: [], createdAt: start)
        try await page.say(snapshot(orders: [record], asksBeforeMerging: true, merges: [held]))
        #expect(try await page.string("orderWait(recordOf('a')).words") == "ALM-3 waits for you to merge ALM-2")
        #expect(try await page.string("Scene.look.lines.join(' | ')") == "t2>t1")
        #expect(try await page.number("document.querySelectorAll('#lines .says.choice').length") == 0)

        // Stopped instead, it will never be merged: the step does not start, and asks the King.
        record.delegations[1].status = .stopped
        try await page.say(snapshot(orders: [record]))
        #expect(try await page.lookOf(body: "t2") == "ask")
        #expect(try await page.string("Scene.look.lines.join(' | ')") == "t2>t1 dropped")
        #expect(try await page.string("orderWait(recordOf('a')).words") == "ALM-3 waits for ALM-2, which was not merged")
        #expect(try await page.bool("orderWait(recordOf('a')).needsYou"))
        #expect(try await page.text("#lines .says.choice p") == "ALM-3 waits for ALM-2, which was not merged: Write the client")
        try await page.press("#lines .says.choice [data-action=startWaitingTask]")
        try await page.waitForCommand(.startWaitingTask(delegationID: "t2"))
        try await page.press("#lines .says.choice [data-action=stopTask]")
        try await page.waitForCommand(.stopTask(delegationID: "t2"))
        try await page.run("ACTIONS.openCard('a'); ui.opened.t2 = true; draw()")
        #expect(try await page.text("#card-tasks [data-opens=t2] summary .mono:not(.key)") == "needs your choice")
        #expect(try await page.text("#card-tasks [data-opens=t2] [data-action=startWaitingTask]") == "Start anyway")
    }

    @Test func approvedAPlanWhoseStepsWaitSaysEachGoesToATaskAndTheKingsStepsComeAfterTheLast() async throws {
        let page = try await OpenPage()
        var shipping = plan("p1", of: "a", task: "t0")
        shipping.steps = [
            PlanStep(title: "Build the API"), PlanStep(title: "Write the client", after: [1]),
            PlanStep(title: "Sign in to the store", byKing: true, after: [2]),
        ]
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "Ship it"), delegations: [task("t0", of: "a")], questions: [shipping])]))
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(
            try await page.text("#card-ask .splits")
                == "Approved, its 2 steps that are not yours each go to a task of their own, and each starts by itself once the steps it waits for are merged.")
        // Steps one after another stay the member's to carry out.
        let plain = OrderRecord(order: order("b", "Rename it"), delegations: [task("t5", of: "b")], questions: [plan("p2", of: "b", task: "t5")])
        try await page.say(snapshot(orders: [plain]))
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.number("document.querySelectorAll('#card-ask .splits').length") == 0)

        // Given out, the King's step is asked for once the last step is merged, not before.
        shipping.status = .answered
        shipping.answer = QuestionAnswer(verdict: .approve, answeredAt: start.addingTimeInterval(40))
        let merged = Delivery(way: .merged, byKing: false, workspacePath: "/work/almanac", branch: "mantri/task-t1", commit: "abc1234", files: [], at: start)
        var first = part("t1", key: "ALM-2", "Build the API", .completed)
        first.delivery = merged
        let second = part("t2", key: "ALM-3", "Write the client", .running, waitsFor: ["t1"])
        // The task that proposed it may have merged work of its own: the King's step is still not asked for then.
        var proposer = task("t0", of: "a", "Ship the app", .completed)
        proposer.delivery = merged
        let record = OrderRecord(order: order("a", "Ship it"), delegations: [proposer, first, second], questions: [shipping])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.number("kingsStepsOf(taskOf('t1')).length") == 0)
        #expect(try await page.number("kingsStepsOf(taskOf('t0')).length") == 0)
        #expect(try await page.number("document.querySelectorAll('#lines .says.yours').length") == 0)
        var done = second
        done.status = .completed
        done.delivery = merged
        try await page.say(.delegationChanged(done))
        try await page.run("draw()")
        #expect(try await page.text("#lines .says.yours p") == "Merged, one step is yours to do: Write the client")
    }

    @Test func theWindowComesBackAfterItsPageIsLost() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        page.web.webViewWebContentProcessDidTerminate(page.web.webView)
        try await waitUntil("the court to be asked for again") { await page.court.commands.filter { $0 == .refresh }.count == 2 }
        try await page.say(snapshot(folder: "/work/tides"))
        #expect(try await page.text("#bar-left .clip") == "tides")
        // It still hears each event once.
        try await page.say(.orderChanged(order("a", "First")), .activity(line("1", "a", .note, "Once")))
        #expect(try await page.number("recordOf('a').activity.length") == 1)
    }

    // MARK: The way to what holds the page

    @Test func thePageInTheMacAppTakesTheMacBridge() async throws {
        let page = try await OpenPage()
        #expect(try await page.string("Transport.kind") == "mac")
        // The page posts through the transport alone, whichever way it was given.
        #expect(try await page.string("post === Transport.post") == "true")
        try await page.run("post('copy', {_0: 'by the bridge'})")
        try await waitUntil("the copy") { page.copied == ["by the bridge"] }
    }

    @Test func eachHolderOfThePageIsReachedItsOwnWay() async throws {
        let page = try await OpenPage()
        let kinds = try await page.run(
            """
            const mac = { messageHandlers: { court: { postMessage() {} } } };
            const host = { postMessage() {} };
            class WebSocket {}
            return JSON.stringify([
              Transport.kindIn({ webkit: mac }),
              Transport.kindIn({ webkit: mac, mantriHost: host, location: { protocol: "https:" }, WebSocket }),
              Transport.kindIn({ mantriHost: host, location: { protocol: "http:" }, WebSocket }),
              Transport.kindIn({ location: { protocol: "https:" }, WebSocket }),
              Transport.kindIn({ location: { protocol: "http:" }, WebSocket }),
              Transport.kindIn({ location: { protocol: "file:" }, WebSocket }),
              Transport.kindIn({ location: { protocol: "https:" } }),
              Transport.kindIn({ webkit: {}, mantriHost: {} }),
              Transport.kindIn({}),
            ])
            """) as? String
        #expect(kinds == #"["mac","mac","frame","socket","socket","none","none","none","none"]"#)
    }

    @Test func aWindowsWindowIsGivenTheSameMessagesAsTheMacApp() async throws {
        let page = try await OpenPage()
        let posted = try await page.run(
            """
            const posted = [];
            const way = Transport.connect({ mantriHost: { postMessage: (json) => posted.push(json) } }, () => {});
            way.post("ready", {});
            way.post("send", { _0: { issueOrder: { text: "Go" } } });
            way.post("titleBarPressed", { clicks: 2 });
            return JSON.stringify([way.kind, ...posted])
            """) as? String
        #expect(
            posted
                == #"["frame","{\"ready\":{}}","{\"send\":{\"_0\":{\"issueOrder\":{\"text\":\"Go\"}}}}","{\"titleBarPressed\":{\"clicks\":2}}"]"#
        )
    }

    @Test func aBrowserReachesTheCourtOverASocketThatComesBack() async throws {
        let page = try await OpenPage()
        let story = try await page.run(
            """
            const told = [], timers = [], sockets = [];
            class WebSocket extends EventTarget {
              static OPEN = 1;
              constructor(address) { super(); this.address = address; this.readyState = 0; this.sent = []; sockets.push(this); }
              send(text) { this.sent.push(text); }
              opens() { this.readyState = 1; this.dispatchEvent(new Event("open")); }
              says(data) { this.dispatchEvent(Object.assign(new Event("message"), { data })); }
              drops() { this.readyState = 3; this.dispatchEvent(new Event("close")); }
            }
            const scope = {
              location: { protocol: "https:", host: "court.example:8443" }, WebSocket,
              setTimeout: (f, ms) => timers.push(ms) && f(),
              navigator: { clipboard: { writeText: (text) => told.push(`copied ${text}`) } },
              open: (address, target) => told.push(`opened ${address} in ${target}`),
            };
            const heard = [];
            const way = Transport.connect(scope, (json) => heard.push(json));
            way.post("ready", {}); // before the socket is open, as when the page loads
            sockets[0].opens();
            way.post("send", { _0: { refresh: {} } });
            way.post("copy", { _0: "the report" });
            way.post("openLink", { _0: "https://example.com/" });
            way.post("titleBarPressed", { clicks: 1 });
            way.post("menuChanged", { _0: ["tools"] });
            sockets[0].says('{"notice":{"_0":"hi"}}');
            sockets[0].drops();
            way.post("send", { _0: { refresh: {} } }); // lost while it is down
            sockets[1].opens();
            return JSON.stringify({
              kind: way.kind, addresses: sockets.map((s) => s.address), first: sockets[0].sent, second: sockets[1].sent,
              heard, told, timers,
            })
            """) as? String ?? ""
        struct Story: Decodable, Equatable {
            var kind: String
            var addresses, first, second, heard, told: [String]
            var timers: [Int]
        }
        #expect(
            try JSONDecoder().decode(Story.self, from: Data(story.utf8))
                == Story(
                    kind: "socket", addresses: ["wss://court.example:8443/court", "wss://court.example:8443/court"],
                    first: [#"{"ready":{}}"#, #"{"send":{"_0":{"refresh":{}}}}"#], second: [#"{"ready":{}}"#],
                    heard: [#"{"notice":{"_0":"hi"}}"#],
                    told: ["copied the report", "opened https://example.com/ in _blank"], timers: [500]))
        #expect(try await page.string(#"Transport.socketAddress({ protocol: "http:", host: "192.168.1.9:7070" })"#) == "ws://192.168.1.9:7070/court")
    }

    @Test func thePageUsesTheMacsOwnClock() async throws {
        let page = try await OpenPage()
        #expect(try await page.string("LOCALE") == WebCourt.locale)
        let cycle = try await page.string("new Intl.DateTimeFormat(LOCALE, {hour: 'numeric'}).resolvedOptions().hourCycle")
        #expect(WebCourt.locale.hasSuffix(cycle))
    }

    // MARK: The card's thread

    @Test func aRunningTaskIsToldFromItsCardAndNoOtherTaskIs() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Build and read"),
            delegations: [task("t1", of: "a", by: .senapati, "Build it"), task("t2", of: "a", by: .acharya, "Read it")])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        var loaded = record
        loaded.activity = [
            line("1", "a", .said, "My King, both are at work.", by: .mantri),
            Activity(id: "2", orderID: "a", persona: .senapati, delegationID: "t1", kind: .tool, text: "Bash: npm test", at: start),
            Activity(id: "3", orderID: "a", persona: .senapati, delegationID: "t1", kind: .refused, text: "npm: not found", at: start),
            Activity(id: "4", orderID: "a", persona: .senapati, delegationID: "t1", kind: .tool, text: "Bash: pnpm test", at: start),
            Activity(id: "5", orderID: "a", persona: .acharya, delegationID: "t2", kind: .tool, text: "Read: README.md", at: start),
        ]
        try await page.say(.orderLoaded(loaded))

        // The order's thread: the order, the work given out, what MANTRI said, and a live row for each task.
        let speakers = "[...document.querySelectorAll('#thread-rows .trow .who')].map((w) => w.textContent).join()"
        #expect(try await page.string(speakers) == "King,court,court,MANTRI,at work,at work")
        #expect(try await page.text("#thread-rows .trow.is-you .msg") == "Build and read")
        // Each task's live row shows its newest steps as they are taken, with a way into its work and a way to interrupt it.
        #expect(try await page.text("#thread-rows .trow.is-working:nth-last-child(2) .msg > p") == "SENAPATI · at work")
        let senapatiSteps = "[...document.querySelectorAll('#thread-rows .trow.is-working:nth-last-child(2) .live-steps li')].map((s) => s.textContent.replace(/\\s+/g, ' ').trim()).join(' | ')"
        #expect(try await page.string(senapatiSteps) == "Bash: npm test | └ refused or failed npm: not found | Bash: pnpm test └ running…")
        #expect(try await page.text("#thread-rows .trow.is-working:last-child .live-steps") == "Read: README.md └ running…")
        #expect(try await page.string("[...document.querySelectorAll('#thread-rows .trow.is-working:last-child .live-actions button')].map((b) => b.textContent).join()") == "Open its work,Interrupt")
        // With two tasks at work, the card says how to reach one, and guesses at neither.
        #expect(try await page.bool("$('#reply-field').hidden"))
        #expect(try await page.text("#reply-note") == "2 tasks are at work. Open one's work to tell it something.")

        // Its own work: the steps as a short tree, and the box for the King's command to it.
        try await page.press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        #expect(try await page.string("ui.cardTask") == "t1")
        #expect(try await page.text(".session-top b") == "SENAPATI")
        let steps = "[...document.querySelectorAll('.work-steps .work-step')].map((s) => s.textContent.replace(/\\s+/g, ' ').trim()).join(' | ')"
        let shownSteps = try await page.string(steps)
        #expect(shownSteps == "Bash: npm test | └ refused or failed npm: not found | Bash: pnpm test └ running…")
        let report = try await page.text(".report-block")
        #expect(report.hasPrefix("Report Working."))
        #expect(try await page.string("$('#reply-text').placeholder") == "Your command to SENAPATI")
        #expect(try await page.string("[...document.querySelectorAll('#thread-rows .who')].map((w) => w.textContent).join()") == "MANTRI,at work")

        try await page.run("const box = $('#reply-text'); box.focus(); box.value = ' Use pnpm. '; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press(key: "Enter")
        try await page.waitForCommand(.tellTask(delegationID: "t1", text: "Use pnpm."))
        #expect(try await page.string("$('#reply-text').value") == "")
        try await page.say(.activity(Activity(id: "6", orderID: "a", persona: .senapati, delegationID: "t1", kind: .told, text: "Use pnpm.", at: start)))
        #expect(try await page.string("[...document.querySelectorAll('#thread-rows .who')].map((w) => w.textContent).join()") == "MANTRI,King,at work")
        #expect(try await page.text(".work-steps .work-step.is-told") == "King › Use pnpm.")

        // Back to the order, then to the other task: what is written for one task stays with it.
        try await page.run("$('#reply-text').value = 'half'; $('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press(".session-top [data-action=closeTask]")
        try await page.press("#card-tasks details[data-opens=t2] [data-action=openTask]")
        #expect(try await page.string("$('#reply-text').value") == "")
        try await page.run("$('#reply-text').value = 'Only the README.'; $('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.tellTask(delegationID: "t2", text: "Only the README."))
        let told = await page.court.commands.filter { if case .tellTask = $0 { true } else { false } }
        #expect(told == [.tellTask(delegationID: "t1", text: "Use pnpm."), .tellTask(delegationID: "t2", text: "Only the README.")])
        try await page.press(key: "Escape")
        try await page.press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        #expect(try await page.string("$('#reply-text').value") == "half")

        // The last words echo above the order box, and each opens where it was said.
        #expect(try await page.string("[...document.querySelectorAll('#lines .echo')].map((e) => e.textContent).join(' | ')") == "told SENAPATI“Use pnpm.” | told ACHARYA“Only the README.”")
        try await page.run("ACTIONS.closeCard(); draw()")
        try await page.press("#lines .echo:last-child")
        #expect(try await page.string("ui.card + '/' + ui.cardTask") == "a/t2")
    }

    @Test func aTasksLiveStepsShowInTheThreadAndItsTurnCanBeInterruptedAndTakenUpAgain() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a", by: .senapati, "Build it")])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "a"))
        func step(_ id: String, _ kind: ActivityKind, _ text: String) -> Activity {
            Activity(id: id, orderID: "a", persona: .senapati, delegationID: "t1", kind: kind, text: text, at: start)
        }
        var loaded = record
        loaded.activity = (1...6).map { step("s\($0)", .tool, "Read: file\($0).md") }
        try await page.say(.orderLoaded(loaded))
        let live = "#thread-rows .trow.is-working"
        func steps() async throws -> String {
            try await page.string("[...document.querySelectorAll('\(live) .live-steps li .cmd')].map((s) => s.textContent).join()")
        }
        // Only the newest steps; the rest are a press away, in its work.
        #expect(try await steps() == "Read: file3.md,Read: file4.md,Read: file5.md,Read: file6.md")
        #expect(try await page.text("\(live) .live-actions [data-action=openTask]") == "2 earlier steps · Open its work")

        // The King tells it something: from then on the row is its work on that word, with its heads-up first.
        try await page.say(
            .activity(step("t", .told, "Rename every file.")),
            .activity(step("h", .said, "I will rename all 40 files; this takes a few minutes.")))
        #expect(try await page.text("\(live) .msg > p") == "SENAPATI · at work on your word")
        #expect(try await page.text("\(live) .heads-up") == "I will rename all 40 files; this takes a few minutes.")
        #expect(try await page.bool("!$('\(live) .live-steps')"))
        try await page.say(.activity(step("r1", .tool, "Bash: git mv a b")))
        // A step arriving is drawn at once, without the card being opened again.
        #expect(try await steps() == "Bash: git mv a b")
        #expect(try await page.text("\(live) .live-steps") == "Bash: git mv a b └ running…")

        // Interrupt, from the live row.
        try await page.press("\(live) [data-action=interruptTask]")
        try await page.waitForCommand(.interruptTask(delegationID: "t1"))
        var held = task("t1", of: "a", by: .senapati, "Build it")
        held.interruptedAt = start.addingTimeInterval(30)
        try await page.say(.delegationChanged(held), .activity(step("i", .interrupted, "The King interrupted the work.")))
        #expect(try await page.bool("!document.querySelector('\(live)')"))
        #expect(try await page.text("#thread-rows .trow.is-held .msg > p") == "SENAPATI · waits for your word. Tell it what to do instead, or let it carry on where it stopped.")
        #expect(try await page.text("#thread-rows .trow.is-held .who") == "interrupted")
        #expect(try await page.string("[...document.querySelectorAll('#thread-rows .trow.is-you')].map((r) => (r.querySelector('.to')?.textContent ?? '') + ':' + r.querySelector('.msg p').textContent).join(' | ')") == ":Build it | to SENAPATI:Rename every file. | to SENAPATI:Interrupted the work.")
        #expect(try await page.text("#card-tasks details[data-opens=t1] summary .spacer + .mono") == "interrupted")
        // The box says what the King's words now do: take the work up again.
        #expect(try await page.string("$('#reply-text').placeholder") == "Tell SENAPATI what to do instead")
        #expect(try await page.text("#reply-label") == "Tell SENAPATI what to do instead. SENAPATI takes up its work again with your words.")
        try await page.run("const box = $('#reply-text'); box.focus(); box.value = 'Only the docs folder.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press(key: "Enter")
        try await page.waitForCommand(.tellTask(delegationID: "t1", text: "Only the docs folder."))

        // Its own work says so too, and lets it carry on with no new words.
        try await page.press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        #expect(try await page.text(".work-steps .work-step.is-told:last-child") == "King › interrupted the work")
        #expect(try await page.string("[...document.querySelectorAll('.work-steps .work-step.is-tool')].at(-1).textContent.replace(/\\s+/g, ' ').trim()") == "Bash: git mv a b └ done")
        #expect(try await page.text(".report-block").contains("Interrupted. SENAPATI waits for your word"))
        try await page.press(".session-top [data-action=carryOnTask]")
        try await page.waitForCommand(.carryOnTask(delegationID: "t1"))

        // Taken up again, it is at work once more and can be interrupted again from its work.
        try await page.say(.delegationChanged(task("t1", of: "a", by: .senapati, "Build it")))
        #expect(try await page.bool("$('.session-top [data-action=interruptTask]')"))
        #expect(try await page.string("[...document.querySelectorAll('#thread-rows .trow.is-working .live-actions button')].map((b) => b.textContent).join()") == "Interrupt")
        #expect(try await page.string("$('#reply-text').placeholder") == "Your command to SENAPATI")
    }

    @Test func aReplyOnAReportFollowsItUpAndTheAnswerComesIntoTheSameThread() async throws {
        let page = try await OpenPage()
        let reported = OrderRecord(
            order: order("a", "Add a flag", .reported), delegations: [task("t1", of: "a", "Add the flag", .completed, result: "Done.")],
            report: Report(id: "r", orderID: "a", text: "It is **done**.", createdAt: start))
        try await page.say(snapshot(orders: [reported]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.string("$('#reply-text').placeholder") == "Add to this order")
        #expect(try await page.bool("$('#reply-send').hasAttribute('data-off')"))
        try await page.run("const box = $('#reply-text'); box.focus(); box.value = 'Document it too.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Document it too."))

        // The follow-up is a new order, and the card it was written on stays open to show it.
        let followUp = Order(id: "b", text: "Document it too.", workspacePath: "/work/almanac", status: .running, createdAt: start.addingTimeInterval(60), followUpOf: "a")
        try await page.say(
            .orderChanged(followUp),
            .personaChanged(PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start, orderID: "b")))
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text("#thread-rows .trow:last-child .msg") == "MANTRI · Considering the order")
        #expect(try await page.text("#reply-note").hasPrefix("MANTRI is considering the order."))

        var ended = followUp
        ended.status = .reported
        try await page.say(
            .reportArrived(Report(id: "r2", orderID: "b", text: "The README says **how**.", createdAt: start.addingTimeInterval(90))),
            .orderChanged(ended))
        let speakers = "[...document.querySelectorAll('#thread-rows .trow .who')].map((w) => w.textContent).join()"
        #expect(try await page.string(speakers) == "King,court,SENAPATI,court,King,MANTRI")
        #expect(try await page.string("$('#thread-rows .trow:last-child .prose').innerHTML") == "<p>The README says <b>how</b>.</p>")
        // It was read where it arrived, so it is not waiting to be read again.
        #expect(try await page.string("ui.unread.join()") == "")
        // The next reply follows up the newest order of the thread.
        try await page.run("$('#reply-text').value = 'Thanks.'; $('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "b", text: "Thanks."))

        // The follow-up's own card names the order it follows up.
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.text("#thread-rows .trow:first-child .msg") == "Follows up Add a flag")
    }

    @Test func aRefusedReplyGoesBackIntoTheBoxItWasWrittenIn() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        // With one task at work, the box speaks to it, and says so.
        #expect(try await page.string("$('#reply-text').placeholder") == "Your command to SENAPATI")
        try await page.run("const box = $('#reply-text'); box.value = 'Use pnpm.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.tellTask(delegationID: "t1", text: "Use pnpm."))
        try await page.run("$('#reply-text').value = 'typed since'; $('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.say(.replyRefused(orderID: "a", delegationID: "t1", text: "Use pnpm.", reason: "SENAPATI has already finished this work."))
        #expect(try await page.string("$('#reply-text').value") == "Use pnpm.\ntyped since")
        #expect(try await page.text("#reply-error") == "SENAPATI has already finished this work.")
        #expect(try await page.number("ui.echoes.length") == 0)
        #expect(try await page.number("court.notices.length") == 0)
        // Written again, the reason goes.
        try await page.run("$('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        #expect(try await page.bool("$('#reply-error').hidden"))
        // A refusal for a card that is not open is told as a notice.
        try await page.run("ACTIONS.closeCard(); draw()")
        try await page.say(.replyRefused(orderID: "z", delegationID: nil, text: "Hi", reason: "That order is no longer in the records."))
        #expect(try await page.text("#notices .notice p") == "That order is no longer in the records.")
    }

    // MARK: The last exchange, and where a card came from

    @Test func theLastExchangeReadsAsATalkAboveTheOrderBox() async throws {
        let page = try await OpenPage()
        let first = OrderRecord(
            order: order("a", "Add a flag", .reported), report: Report(id: "r", orderID: "a", text: "Done long ago.", createdAt: start))
        let failed = OrderRecord(order: order("b", "Mend the build", .failed, failure: "Claude Code stopped answering."))
        // Work given out: its report comes on its card (MANTRI's answers to talk stay in the talk).
        let atWork = OrderRecord(order: order("c", "Write the README"), delegations: [task("t9", of: "c", "Write it")])
        try await page.say(
            snapshot(
                orders: [first, failed, atWork],
                personas: [PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start, orderID: "c")]))
        try await page.run("ui.isHeld = true; setStillness(); draw()")
        let rounds = "[...document.querySelectorAll('#lines .round')].map((r) => r.dataset.round + ':' + r.className).join()"
        let opacities = "[...document.querySelectorAll('#lines .round')].map((r) => getComputedStyle(r).opacity).join()"

        // The order at work, and the newest that ended before it: oldest first, each with MANTRI's word beside it.
        #expect(try await page.string(rounds) == "b:round ended older,c:round")
        #expect(try await page.text("#lines .round[data-round=b] .bubble") == "Mend the build")
        #expect(try await page.text("#lines .round[data-round=b] .answer") == "Claude Code stopped answering.")
        #expect(try await page.bool("$('#lines .round[data-round=b] .answer').classList.contains('red')"))
        #expect(try await page.text("#lines .round[data-round=c] .answer") == "Considering the order…")
        #expect(try await page.bool("$('#lines .round[data-round=c] .answer').classList.contains('warm')"))
        #expect(try await page.bool("$('#lines .round[data-round=c] .answer svg')"))
        // Only what is at work can be stopped from here.
        #expect(try await page.string("[...document.querySelectorAll('#lines [data-action=stopOrder]')].map((b) => b.dataset.value).join()") == "c")
        #expect(try await page.string(opacities) == "0.4,1")

        // Once it reports, the order stays, with the first line of the report as MANTRI's word on it.
        try await page.say(
            .orderChanged(order("c", "Write the README", .reported)),
            .reportArrived(Report(id: "r3", orderID: "c", text: "## Wrote the [README](https://example.com) **in full**\n\nIt has three parts.", createdAt: start)))
        #expect(try await page.string("ui.card") == "c")
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.string(rounds) == "b:round ended older,c:round ended")
        #expect(try await page.text("#lines .round[data-round=c] .answer") == "Wrote the README in full")
        #expect(try await page.string("$('#lines .round[data-round=c] .answer .answer-line').dataset.tip") == "Wrote the README in full")
        #expect(try await page.number("document.querySelectorAll('#lines [data-action=stopOrder]').length") == 0)
        // What has ended rests dim, the older dimmer still, until the pointer or the focus comes to it.
        // A web view off the screen never has the focus, so the rule that lifts the dim is read from the page's style.
        #expect(try await page.string(opacities) == "0.4,0.62")
        let lifts = "[...document.styleSheets].flatMap((s) => [...s.cssRules]).find((r) => r.selectorText === '#lines:is(:hover, :focus-within) .round')?.style.opacity"
        #expect(try await page.string(lifts) == "1")
        try await page.press("#lines .round[data-round=b] .bubble")
        #expect(try await page.string("ui.card") == "b")
        try await page.run("ACTIONS.closeCard(); draw()")

        // A report waiting to be read has its own row, and its order is not shown twice.
        try await page.run("ui.draft = 'Half an ord'; draw()")
        try await page.say(
            .orderChanged(order("d", "Count the tests")),
            .orderChanged(order("d", "Count the tests", .stopped, failure: "Stopped before it finished.")))
        #expect(try await page.string(rounds) == "c:round ended older,d:round ended")
        #expect(try await page.text("#lines .round[data-round=d] .answer") == "Stopped before it finished.")
        try await page.say(
            .orderChanged(order("e", "Count them again")),
            .delegationChanged(task("t8", of: "e", "Count them", .completed)),
            .orderChanged(order("e", "Count them again", .reported)),
            .reportArrived(Report(id: "r5", orderID: "e", text: "There are 40.", createdAt: start)))
        #expect(try await page.string("ui.unread.join()") == "e")
        #expect(try await page.text("#lines .says").hasPrefix("The report is ready: Count them again"))
        #expect(try await page.string(rounds) == "c:round ended older,d:round ended")
    }

    @Test func ordersAtWorkComeFirstAndTheRestAreCounted() async throws {
        let page = try await OpenPage()
        let ended = OrderRecord(
            order: order("a", "First", .reported), report: Report(id: "r", orderID: "a", text: "Done.", createdAt: start))
        try await page.say(
            snapshot(
                orders: [ended, OrderRecord(order: order("b", "Second")), OrderRecord(order: order("c", "Third")), OrderRecord(order: order("d", "Fourth"))],
                waiting: ["c", "d"]))
        try await page.run("ui.isHeld = true; setStillness(); draw()")
        // The one MANTRI is on, and the newest still waiting for it; the other is counted, and the ended one gives way.
        #expect(try await page.string("[...document.querySelectorAll('#lines .round')].map((r) => r.dataset.round).join()") == "b,d")
        #expect(try await page.text("#lines .round[data-round=b] .answer") == "MANTRI has the order")
        #expect(try await page.text("#lines .round[data-round=d] .answer") == "Waiting for MANTRI, who hears one order at a time.")
        #expect(try await page.text("#lines .round[data-round=d] .asked .mono") == "waiting")
        #expect(try await page.text("#lines [data-action=toggleOrders]") == "1 more under way")
    }

    @Test func aReportsFirstLineIsReadAsPlainWords() async throws {
        let page = try await OpenPage()
        let cases: [(String, String)] = [
            ("# The flag is in", "The flag is in"),
            ("\n\n> Quoted **strongly**", "Quoted strongly"),
            ("- [x] Ran `swift test` and _all_ passed", "Ran swift test and all passed"),
            ("1. First [step](https://example.com)\n2. Second", "First step"),
            ("---\n| a | b |\nA line after a rule", "A line after a rule"),
            ("snake_case_names stay", "snake_case_names stay"),
            ("", ""),
        ]
        for (text, words) in cases {
            let json = String(data: try JSONEncoder().encode(text), encoding: .utf8)!
            #expect(try await page.string("firstLine(\(json))") == words)
        }
    }

    @Test func mantrisLiveLineShowsOnlyOnTheOrderItsTurnIsOn() async throws {
        let page = try await OpenPage()
        let delegated = OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a")])
        let heard = OrderRecord(order: order("b", "Write the README"))
        try await page.say(
            snapshot(
                orders: [delegated, heard],
                personas: [PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start, orderID: "b")]))
        let answers = "[...document.querySelectorAll('#lines .round')].map((r) => r.dataset.round + '=' + r.querySelector('.answer').textContent.trim()).join('|')"
        // The order whose work is with SENAPATI says so; only the other carries MANTRI's live line.
        #expect(try await page.string(answers) == "a=With SENAPATI|b=Considering the order…")
        #expect(try await page.bool("$('#lines .round[data-round=b] .answer').classList.contains('warm')"))
        #expect(try await page.bool("!$('#lines .round[data-round=a] .answer').classList.contains('warm')"))

        // Between turns MANTRI's line is on no order, so no order claims it.
        try await page.say(
            .delegationChanged(task("t1", of: "a", "Add the flag", .completed, result: "Done.")),
            .personaChanged(PersonaState(persona: .mantri, status: .waiting, detail: "Waiting", since: start)))
        #expect(try await page.string(answers) == "a=MANTRI has the order|b=MANTRI has the order")
    }

    /// MANTRI reads one task's result while a sibling task is still at work, and another order's result waits.
    @Test func mantrisLiveLineFollowsItsTurnWhileASiblingTaskRuns() async throws {
        let page = try await OpenPage()
        let reading = OrderRecord(
            order: order("a", "Add a flag"),
            delegations: [task("t1", of: "a", "Add the flag", .completed, result: "Done."), task("t2", of: "a", "Test the flag")])
        let handedBack = OrderRecord(
            order: order("b", "Write the README"), delegations: [task("t3", of: "b", "Write it", .completed, result: "Written.")])
        try await page.say(
            snapshot(
                orders: [reading, handedBack],
                personas: [
                    PersonaState(persona: .mantri, status: .working, detail: "Reading what the court handed back", since: start, orderID: "a")
                ]))
        let answers = "[...document.querySelectorAll('#lines .round')].map((r) => r.dataset.round + '=' + r.querySelector('.answer').textContent.trim()).join('|')"
        #expect(try await page.string(answers) == "a=Reading what the court handed back…|b=MANTRI has the order")
        #expect(try await page.bool("$('#lines .round[data-round=a] .answer').classList.contains('warm')"))
        #expect(try await page.bool("!$('#lines .round[data-round=b] .answer').classList.contains('warm')"))

        // When MANTRI's next turn takes up the other order, the line moves to it.
        let onA = PersonaState(persona: .mantri, status: .working, detail: "Reading what the court handed back", since: start, orderID: "a")
        var onB = onA
        onB.orderID = "b"
        try await page.say(.personaChanged(onB))
        #expect(try await page.string(answers) == "a=With SENAPATI|b=Reading what the court handed back…")

        // A card carries MANTRI's line only while MANTRI's turn is on its order.
        try await page.say(.personaChanged(onA))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('b'); draw()")
        #expect(try await page.text("#thread-rows .trow:last-child .msg") == "MANTRI · Has the order")
        try await page.say(.personaChanged(onB))
        #expect(try await page.text("#thread-rows .trow:last-child .msg") == "MANTRI · Reading what the court handed back")
    }

    @Test func aCardSaysWhenItWasAskedForOrWhichCardItWasAReplyOn() async throws {
        let page = try await OpenPage()
        let first = OrderRecord(
            order: order("a", "Add a flag", .reported), report: Report(id: "r", orderID: "a", text: "It is done.", createdAt: start))
        let followUp = Order(
            id: "b", text: "Document it too.", workspacePath: "/work/almanac", status: .reported, createdAt: start.addingTimeInterval(60),
            followUpOf: "a")
        let second = OrderRecord(order: followUp, report: Report(id: "r2", orderID: "b", text: "Documented.", createdAt: start))
        try await page.say(snapshot(orders: [first, second]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")

        // Under the title, when the King asked; the day and the folder stay above it.
        #expect(try await page.text("#card-title") == "Your order: Add a flag")
        #expect(try await page.text("#card-asked") == (try await page.string("('Your order · ' + clock(toDate(recordOf('a').order.createdAt))).replace(/\\s+/g, ' ')")))
        #expect(try await page.text(".card-top .mono") == (try await page.string("(dayName(toDate(recordOf('a').order.createdAt)) + ' · almanac').replace(/\\s+/g, ' ')")))
        #expect(try await page.string("$('.card').getAttribute('aria-describedby')") == "card-asked")

        // A reply on another card says which card, with a way back to it.
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.text("#card-asked") == (try await page.string("('A follow-up on Add a flag · ' + clock(toDate(recordOf('b').order.createdAt))).replace(/\\s+/g, ' ')")))
        #expect(try await page.string("$('#card-asked [data-action=openCard]').ariaLabel") == "A follow-up on: Add a flag. Open it")
        try await page.press("#card-asked [data-action=openCard]")
        #expect(try await page.string("ui.card") == "a")

        // Once that card is deleted, it says so, and links nowhere.
        try await page.say(.orderDeleted(orderID: "a"))
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.text("#card-asked").hasPrefix("A follow-up on an order since deleted · "))
        #expect(try await !page.bool("$('#card-asked button')"))
    }

    @Test func aFollowUpShownAboveTheBoxIsNotEchoedAgain() async throws {
        let page = try await OpenPage()
        let reported = OrderRecord(
            order: order("a", "Add a flag", .reported), report: Report(id: "r", orderID: "a", text: "It is done.", createdAt: start))
        try await page.say(snapshot(orders: [reported]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.run("const box = $('#reply-text'); box.focus(); box.value = 'Document it too.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Document it too."))
        // Until the court has it as an order, the chip is the only sign of it.
        #expect(try await page.text("#lines .echo") == "followed up“Document it too.”")

        let followUp = Order(
            id: "b", text: "Document it too.", workspacePath: "/work/almanac", status: .running, createdAt: start.addingTimeInterval(60),
            followUpOf: "a")
        try await page.say(.orderChanged(followUp))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.string("[...document.querySelectorAll('#lines .round')].map((r) => r.dataset.round).join()") == "a,b")
        #expect(try await page.text("#lines .round[data-round=b] .bubble") == "Document it too.")
        #expect(try await page.number("document.querySelectorAll('#lines .echo').length") == 0)
        // What was told to a task is still echoed: it is not an order of its own.
        try await page.run("ui.echoes.push({ text: 'Use pnpm.', to: 'SENAPATI', orderID: 'a', taskID: null }); draw()")
        #expect(try await page.text("#lines .echo") == "told SENAPATI“Use pnpm.”")
    }
}

// MARK: - Questions and plans on cards

private func choice(
    _ id: String, of orderID: String, task taskID: String, by persona: PersonaID = .senapati, _ title: String = "How to install",
    items: [QuestionItem]? = nil, _ status: QuestionStatus = .open, answer: QuestionAnswer? = nil
) -> CourtQuestion {
    let standard = [
        QuestionItem(
            prompt: "Which package manager?",
            options: [
                QuestionOption(label: "npm", detail: "What the folder uses now", isDefault: true),
                QuestionOption(label: "pnpm", detail: "Faster", isRecommended: true), QuestionOption(label: "yarn"),
            ],
            tradeoff: Tradeoff(columns: ["Option", "Speed"], rows: [["npm", "slow"], ["pnpm", "fast"], ["yarn", "fast"]])),
        QuestionItem(prompt: "Keep the lock file?", options: [QuestionOption(label: "Yes"), QuestionOption(label: "No")]),
    ]
    return CourtQuestion(
        id: id, orderID: orderID, delegationID: taskID, persona: persona, kind: .choice, title: title, context: "The brief does not say.",
        items: items ?? standard, status: status, answer: answer, askedAt: start.addingTimeInterval(30))
}

/// A step of task t0's approved plan, given out as a task of its own.
private func part(
    _ id: String, key: String, _ summary: String, _ status: DelegationStatus = .waiting, waitsFor: [String] = []
) -> Delegation {
    var step = task(id, of: "a", summary, status)
    step.key = key
    step.partOf = "t0"
    step.waitsFor = waitsFor
    return step
}

private func plan(_ id: String, of orderID: String, task taskID: String) -> CourtQuestion {
    CourtQuestion(
        id: id, orderID: orderID, delegationID: taskID, persona: .senapati, kind: .plan, title: "Rename the module", context: "It clashes.",
        steps: [PlanStep(title: "Rename", detail: "git mv"), PlanStep(title: "Fix the imports")], askedAt: start.addingTimeInterval(30))
}

extension OpenPage {
    /// A key with ⌘ (and ⇧ when asked), as the window's keys hear it.
    func command(_ key: String, code: String, shift: Bool = false) async throws {
        try await run(
            "document.dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', code: '\(code)', metaKey: true, shiftKey: \(shift), bubbles: true, cancelable: true}))"
        )
    }
    func type(_ text: String, into selector: String) async throws {
        try await run("const box = $('\(selector)'); box.value = '\(text)'; box.dispatchEvent(new Event('input', {bubbles: true}))")
    }
}

extension WebCourtTests {
    @Test func theRecommendedOptionIsShownFirstAndPickedWithCommandOne() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record]))
        let items = [
            QuestionItem(prompt: "Which?", options: [
                QuestionOption(label: "one"), QuestionOption(label: "two"), QuestionOption(label: "three", isRecommended: true),
            ])
        ]
        try await page.say(.questionChanged(choice("q1", of: "a", task: "t1", items: items)))
        do {
            let value = try await page.text("#card-ask .tile:first-child")
            #expect(value == "three ⌘1 Recommended")
        }
        do {
            let value = try await page.text("#card-ask .tile:nth-child(2)")
            #expect(value == "one ⌘2")
        }
        try await page.command("1", code: "Digit1")
        do {
            let value = try await page.text("#card-ask .tile.picked b")
            #expect(value == "three")
        }
        try await page.command("Enter", code: "Enter")
        try await page.waitForCommand(
            .answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 2)], verdict: nil, note: nil))
    }

    @Test func aQuestionIsAnsweredOnItsOwnCardWithTilesAndKeysWhileTheRestWorks() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a"), task("t2", of: "a", by: .acharya, "Read it")])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness()")

        // Asked while the King is free, it comes to the front on its order's card.
        try await page.say(.questionChanged(choice("q1", of: "a", task: "t1")))
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }
        do {
            let value = try await page.text(".card-top .kind")
            #expect(value == "Decision")
        }
        do {
            let value = try await page.text("#card-ask .decision h3")
            #expect(value == "How to install")
        }
        do {
            let value = try await page.text("#card-ask .decision-top")
            #expect(value.hasPrefix("Decision SENAPATI asks you"))
        }
        #expect(try await page.number("document.querySelectorAll('#card-ask .ask-item:first-child .tile').length") == 4)
        do {
            let value = try await page.text("#card-ask .ask-item:first-child .tile.recommended")
            #expect(value == "pnpm ⌘1 Recommended Faster")
        }
        // The member's default is chosen to begin with, and the counter says so.
        do {
            let value = try await page.text("#card-ask .tile.picked")
            #expect(value == "npm ⌘2 Default What the folder uses now")
        }
        do {
            let value = try await page.text("#card-ask .count")
            #expect(value == "1 of 2 chosen, 1 as the member set it, 0 changed")
        }
        do {
            let value = try await page.text("#card-ask .tradeoff summary")
            #expect(value == "The trade-offs")
        }
        // Its member waits on the King; the other works on.
        do {
            let value = try await page.string("cast.find((x) => x.id === 't1').word")
            #expect(value == "Awaits your word")
        }
        do {
            let value = try await page.string("cast.find((x) => x.id === 't2').word")
            #expect(value == "Working")
        }
        do {
            let value = try await page.text("#card-tasks details summary")
            #expect(value.contains("awaits your word"))
        }
        do {
            let value = try await page.text("#thread-rows .trow.is-ask .msg")
            #expect(value.hasPrefix("Decision How to install"))
        }
        do {
            let value = try await page.text("#thread-rows .trow.is-waits .msg")
            #expect(value == "SENAPATI · waits for your answer; the rest of the court works on")
        }

        // ⌘1 picks the recommended pnpm and moves to the following question; ⌘1 there picks Yes.
        try await page.command("1", code: "Digit1")
        do {
            let value = try await page.text("#card-ask .ask-item:first-child .tile.picked b")
            #expect(value == "pnpm")
        }
        #expect(try await page.bool("$('#card-ask .ask-item:last-child').classList.contains('active')"))
        try await page.command("1", code: "Digit1")
        do {
            let value = try await page.text("#card-ask .ask-item:last-child .tile.picked b")
            #expect(value == "Yes")
        }
        do {
            let value = try await page.text("#card-ask .count")
            #expect(value == "2 of 2 chosen, 0 as the member set it, 2 changed")
        }

        // ⌘Return sends it.
        try await page.command("Enter", code: "Enter")
        try await page.waitForCommand(
            .answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 1), QuestionChoice(option: 0)], verdict: nil, note: nil))
        do {
            let value = try await page.text("#card-ask [data-action=sendAnswer]")
            #expect(value == "Sending…")
        }

        // Once taken, the card is the order's again and the thread has the answer.
        let answered = choice(
            "q1", of: "a", task: "t1", "How to install", .answered,
            answer: QuestionAnswer(choices: [QuestionChoice(option: 1), QuestionChoice(option: 0)], answeredAt: start.addingTimeInterval(60)))
        try await page.say(.questionChanged(answered))
        do {
            let value = try await page.string("$('#card-ask').innerHTML")
            #expect(value == "")
        }
        do {
            let value = try await page.text("#thread-rows [data-row=\"answered:q1\"] .msg")
            #expect(value == "to SENAPATIPicked “pnpm”, “Yes”")
        }
        do {
            let value = try await page.string("cast.find((x) => x.id === 't1').word")
            #expect(value == "Working")
        }
    }

    @Test func somethingElseAndTheThreadTakeTheKingsOwnWords() async throws {
        let page = try await OpenPage()
        let one = [QuestionItem(prompt: "Which runner?", options: [QuestionOption(label: "jest", isDefault: true), QuestionOption(label: "vitest")])]
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")], questions: [choice("q1", of: "a", task: "t1", items: one)])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness()")
        // From the records, it waits in the list above the box; ⌘1 opens it.
        do {
            let value = try await page.text("#lines .wait-row")
            #expect(value.hasPrefix("Decision SENAPATI How to install ⌘1 "))
        }
        try await page.command("1", code: "Digit1")
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }
        do {
            let value = try await page.string("$('#reply-text').placeholder")
            #expect(value == "Answer SENAPATI in your own words")
        }

        // Written in the thread, it answers the question the King has not chosen for.
        try await page.type("Use the runner node ships with.", into: "#reply-text")
        try await page.press("#reply-send")
        try await page.waitForCommand(
            .answerQuestion(questionID: "q1", choices: [QuestionChoice(other: "Use the runner node ships with.")], verdict: nil, note: nil))
        do {
            let value = try await page.text("#lines .echo")
            #expect(value == "told SENAPATI“Use the runner node ships with.”")
        }

        // Refused, the words go back where they were written, and the reason is on the card.
        try await page.say(.answerRefused(questionID: "q1", reason: "SENAPATI's task is no longer at work, so it cannot be answered."))
        do {
            let value = try await page.string("$('#reply-text').value")
            #expect(value == "Use the runner node ships with.")
        }
        do {
            let value = try await page.text("#card-ask [role=alert]")
            #expect(value == "SENAPATI's task is no longer at work, so it cannot be answered.")
        }

        // Something else, written on the card, with a choice made: Return sends it.
        try await page.press("#card-ask [data-action=pickOther]")
        try await page.type("tap", into: "#card-ask .other-text")
        try await page.run("$('#card-ask .other-text').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true}))")
        try await page.waitForCommand(.answerQuestion(questionID: "q1", choices: [QuestionChoice(other: "tap")], verdict: nil, note: nil))
    }

    @Test func aPlanIsApprovedSentBackOrLetGoFromItsCard() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")], questions: [plan("p1", of: "a", task: "t1")])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.press("#lines .wait-row")
        do {
            let value = try await page.text(".card-top .kind")
            #expect(value == "Plan")
        }
        do {
            let value = try await page.text("#card-ask .decision-top")
            #expect(value.hasPrefix("Plan SENAPATI proposes a plan"))
        }
        do {
            let value = try await page.string("[...document.querySelectorAll('#card-ask .plan-steps li')].map((l) => l.textContent).join(' | ')")
            #expect(value == "Renamegit mv | Fix the imports")
        }
        #expect(
            try await page.string("[...document.querySelectorAll('#card-ask .decision-foot button')].map((b) => b.textContent).join(' | ')")
                == "Let it go ⌘3 | Set aside for later ⌘4 | Send back ⌘2 | Approve and carry out ⌘1")
        do {
            let value = try await page.string("$('#reply-text').placeholder")
            #expect(value == "What should change in SENAPATI's plan?")
        }

        // Sending it back needs words, from the box below the thread.
        try await page.command("2", code: "Digit2")
        do {
            let value = try await page.text("#card-ask [role=alert]")
            #expect(value == "Say in the box below what should change, then send it back.")
        }
        #expect(await !page.court.commands.contains { if case .answerQuestion = $0 { true } else { false } })
        try await page.type("Keep an alias.", into: "#reply-text")
        try await page.command("2", code: "Digit2")
        try await page.waitForCommand(.answerQuestion(questionID: "p1", choices: [], verdict: .critique, note: "Keep an alias."))
        do {
            let value = try await page.string("$('#reply-text').value")
            #expect(value == "")
        }
        try await page.say(.answerRefused(questionID: "p1", reason: "The answer could not be recorded. Try again."))
        do {
            let value = try await page.string("$('#reply-text').value")
            #expect(value == "Keep an alias.")
        }

        try await page.command("1", code: "Digit1")
        try await page.waitForCommand(.answerQuestion(questionID: "p1", choices: [], verdict: .approve, note: nil))

        // The thread tells each answer in the court's words, as the court records it.
        let line = { (verdict: String, note: String) in "answerLine({ kind: 'plan', answer: { verdict: '\(verdict)', note: \(note) } })" }
        #expect(try await page.string(line("critique", "'Keep an alias.'")) == "Sent the plan back: Keep an alias.")
        #expect(try await page.string(line("abandon", "null")) == "Let the plan go")
        #expect(try await page.string(line("approve", "'Go.'")) == "Approved the plan. Go.")
    }

    @Test func whatWaitsOnTheKingIsOneStackWithAPagerAnUnseenPillAndCardsKeptForLater() async throws {
        let page = try await OpenPage()
        let first = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        let second = OrderRecord(order: order("b", "Read it"), delegations: [task("t2", of: "b", by: .acharya, "Read it")])
        try await page.say(snapshot(orders: [first, second]))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.questionChanged(choice("q1", of: "a", task: "t1")))
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }

        // A second, asked while a card is open, waits in front of the card, and is counted new.
        try await page.say(.questionChanged(choice("q2", of: "b", task: "t2", by: .acharya, "Which sources")))
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }
        do {
            let value = try await page.text(".card-top .pager")
            #expect(value == "1 / 2")
        }
        do {
            let value = try await page.text(".card-top .new-pill")
            #expect(value == "1 unseen")
        }
        #expect(try await page.bool("$('.card').classList.contains('stacked')"))
        do {
            let value = try await page.text("#news .wait-row")
            #expect(value.hasPrefix("Decision ACHARYA Which sources"))
        }
        #expect(try await page.bool("$('#news .wait-row .dot').classList.contains('unread')"))
        #expect(try await page.canUse("$('#news .wait-row')"))

        // ⇧⌘] pages to it, and it is seen.
        try await page.command("]", code: "BracketRight", shift: true)
        do {
            let value = try await page.string("ui.card")
            #expect(value == "b")
        }
        do {
            let value = try await page.text(".card-top .pager")
            #expect(value == "2 / 2")
        }
        #expect(try await page.bool("!$('.card-top .new-pill')"))
        #expect(try await page.bool("$('.card').classList.contains('slides-next')"))
        try await page.command("[", code: "BracketLeft", shift: true)
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }
        try await page.command("]", code: "BracketRight", shift: true)

        // ⇧⌘M puts it aside; the next card comes to the front.
        try await page.command("M", code: "KeyM", shift: true)
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }
        #expect(try await page.bool("!$('.card-top .pager')"))
        do {
            let value = try await page.text("#news .wait-head")
            #expect(value == "Awaits your word 1 1 set aside for later")
        }
        // When it changes, it comes back by itself.
        try await page.say(
            .questionChanged(choice("q2", of: "b", task: "t2", by: .acharya, "Which sources", .withdrawn)),
            .questionChanged(choice("q3", of: "b", task: "t2", by: .acharya, "Which sources, again")))
        do {
            let value = try await page.text(".card-top .pager")
            #expect(value == "1 / 2")
        }
        do {
            let value = try await page.text("#news .wait-row")
            #expect(value.contains("Which sources, again"))
        }

        // With no card open, the list is above the order box, and ⌘2 opens the second.
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.number("document.querySelectorAll('#lines .wait-row').length") == 2)
        do {
            let value = try await page.string("[...document.querySelectorAll('#lines .wait-row kbd')].map((k) => k.textContent).join()")
            #expect(value == "⌘1,⌘2")
        }
        try await page.command("2", code: "Digit2")
        do {
            let value = try await page.string("ui.card")
            #expect(value == "b")
        }
        do {
            let value = try await page.text("#card-ask .decision h3")
            #expect(value == "Which sources, again")
        }
    }

    @Test func aReportReadFromTheStackIsANoteWithGotIt() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [running, OrderRecord(order: order("b", "Read it"), delegations: [task("t2", of: "b", "Read", .completed)])]))
        try await page.run("ui.isHeld = true; setStillness(); ui.draft = 'Half'")
        try await page.say(
            .orderChanged(order("b", "Read it", .reported)), .reportArrived(Report(id: "r", orderID: "b", text: "Read.", createdAt: start)),
            .questionChanged(choice("q1", of: "a", task: "t1")))
        // Both wait: the decision first, then the report.
        do {
            let value = try await page.text("#lines .wait-row")
            #expect(value.hasPrefix("Decision SENAPATI"))
        }
        do {
            let value = try await page.text("#lines .says")
            #expect(value.hasPrefix("The report is ready: Read it"))
        }
        try await page.run("ui.draft = ''; draw()")
        try await page.command("2", code: "Digit2")
        do {
            let value = try await page.string("ui.card")
            #expect(value == "b")
        }
        do {
            let value = try await page.text(".card-top .kind")
            #expect(value == "Note")
        }
        do {
            let value = try await page.text("#card-foot [data-action=gotIt]")
            #expect(value == "Got it ⌘1")
        }
        // Got it goes on to what is next.
        try await page.command("1", code: "Digit1")
        do {
            let value = try await page.string("ui.card")
            #expect(value == "a")
        }
        do {
            let value = try await page.string("ui.unread.join()")
            #expect(value == "")
        }
    }
}

// MARK: - GitHub actions and sign-ins

private func githubAction(
    _ id: String, _ status: GitHubAction.Status = .waiting, kind: GitHubAction.Kind = .cloneRepo, result: String? = nil
) -> GitHubAction {
    GitHubAction(
        id: id, orderID: "a", delegationID: "t1", persona: .senapati, kind: kind,
        command: kind == .createRepo ? "gh repo create finder --private" : "gh repo clone Denimworld12/finder /work/almanac/finder",
        summary: kind == .createRepo ? "Make a new, empty private repository finder on GitHub" : "Copy Denimworld12/finder into your working folder, as finder",
        reason: "The King asked for a local copy.", folder: "/work/almanac/finder", status: status, result: result, createdAt: start)
}

private let signedIn = GitHubStatus(
    state: .signedIn, version: "2.96.0", path: "/opt/homebrew/bin/gh",
    logins: [
        GitHubStatus.Login(host: "github.com", login: "Denimworld12", isActive: true, works: true, scopes: "repo"),
        GitHubStatus.Login(host: "github.com", login: "other-account", isActive: false, works: false),
    ])

extension WebCourtTests {
    @Test func aGitHubActionWaitsForTheKingsClickWhereverTheKingIs() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("a", "Copy finder here"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [running]), .githubChanged(signedIn), .githubActionChanged(githubAction("g1")))

        // Above the order box, with the exact command, and nothing sent.
        let ask = try await page.text("#lines .ask")
        #expect(ask.contains("SENAPATI asks you to run, on GitHub"))
        #expect(ask.contains("Copy Denimworld12/finder into your working folder, as finder"))
        #expect(ask.contains("The King asked for a local copy."))
        #expect(ask.contains("gh repo clone Denimworld12/finder /work/almanac/finder"))
        #expect(ask.contains("Nothing is run before your click. The app runs it once, as you, with your own GitHub sign-in, Denimworld12"))
        #expect(ask.contains("No token is given to any model."))
        #expect(await !page.court.commands.contains { if case .runGitHubAction = $0 { true } else { false } })
        try await page.press("#lines .ask [data-action=runGitHubAction]")
        try await page.waitForCommand(.runGitHubAction(actionID: "g1"))

        // On the order's card too, where it can be declined.
        try await page.say(.githubActionChanged(githubAction("g2", kind: .createRepo)))
        #expect(try await page.text("#lines .ask.writes").contains("Your click changes GitHub, once"))
        try await page.press("#lines .ask.writes [data-action=openCard]")
        #expect(try await page.text("#card-asks").contains("gh repo create finder --private"))
        #expect(try await page.text("#card-asks [data-action=runGitHubAction][data-value=g2]") == "Make it on GitHub")
        try await page.press("#card-asks [data-action=declineGitHubAction][data-value=g2]")
        try await page.waitForCommand(.declineGitHubAction(actionID: "g2"))

        // Once ended, it leaves the box and stays under its task with what gh said.
        try await page.say(
            .githubActionChanged(githubAction("g1", .done, result: "Cloning into '/work/almanac/finder'...")),
            .githubActionChanged(githubAction("g2", .declined, kind: .createRepo, result: "You chose not to run it. Nothing was run.")))
        #expect(try await !page.bool("$('#lines .ask')"))
        #expect(try await page.text("#card-asks") == "")
        try await page.press("#card-tasks summary")
        let facts = try await page.text("#card-tasks .task-body")
        #expect(facts.contains("GitHub · Copy Denimworld12/finder into your working folder, as finder done"))
        #expect(facts.contains("not run"))
    }

    /// A reading step's card offers a click that reaches further: for the rest of the task, and, only in a
    /// trusted folder, as a standing word for the folder. A copy or a make offers only the one click.
    @Test func aReadingStepsCardOffersForThisTaskAndAStandingWord() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("a", "Look at acme/leads"), delegations: [task("t1", of: "a")])
        let view = GitHubAction(
            id: "v1", orderID: "a", delegationID: "t1", persona: .senapati, kind: .viewRepo, command: "gh repo view acme/leads",
            summary: "Show acme/leads and its README", reason: "To read it.", createdAt: start)
        try await page.say(snapshot(orders: [running]), .githubChanged(signedIn), .githubActionChanged(view))
        #expect(try await page.text("#lines .ask [data-action=runGitHubActionForTask]") == "Run for this task")
        // Not trusted: no standing word is offered.
        #expect(try await !page.bool("$('#lines .ask [data-action=runGitHubActionStanding]')"))
        try await page.say(.standingChanged(Standing(folderRules: FolderRules(given: true, isDecided: true, checkedAt: start))))
        #expect(try await page.text("#lines .ask [data-action=runGitHubActionStanding]") == "Make it standing")
        try await page.press("#lines .ask [data-action=runGitHubActionForTask]")
        try await page.waitForCommand(.runGitHubAction(actionID: "v1", scope: .thisTask))
        try await page.press("#lines .ask [data-action=runGitHubActionStanding]")
        try await page.waitForCommand(.runGitHubAction(actionID: "v1", scope: .thisFolder))

        // A copy has only the one click.
        try await page.say(.githubActionChanged(githubAction("g1")))
        #expect(try await !page.bool("$('[data-key=\"ask:g1\"] [data-action=runGitHubActionForTask]')"))
        #expect(try await !page.bool("$('[data-key=\"ask:g1\"] [data-action=runGitHubActionStanding]')"))
        #expect(try await page.bool("$('[data-key=\"ask:g1\"] [data-action=runGitHubAction]')"))

        // What let a step run by itself is said as it runs.
        var ran = view
        ran.id = "v2"
        ran.ranByItself = true
        ran.ranBecause = "your standing word for this folder"
        ran.status = .running
        try await page.run("window.toldWords = []; tell = (words) => toldWords.push(words)")
        try await page.say(.githubActionChanged(ran))
        #expect(
            try await page.string("toldWords.join('|')").contains("Running by itself (your standing word for this folder): Show acme/leads and its README"))
    }

    /// A step that ran by itself (Auto for safe steps) is never a card to click: it shows under its task,
    /// marked as having run by itself. One that still waits in such a folder says why.
    @Test func aStepThatRanByItselfIsShownUnderItsTaskNotAsAClick() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("a", "Copy Denimworld12/finder here"), delegations: [task("t1", of: "a")])
        var auto = githubAction("g1", .running)
        auto.ranByItself = true
        try await page.say(snapshot(orders: [running]), .githubChanged(signedIn), .githubActionChanged(auto))
        #expect(try await !page.bool("$('#lines .ask')"))
        auto.status = .done
        auto.result = "Cloning into '/work/almanac/finder'..."
        var waits = githubAction("g2", kind: .createRepo)
        waits.whyItWaits = "It makes something on GitHub, and that always waits for your click."
        try await page.say(.githubActionChanged(auto), .githubActionChanged(waits))
        #expect(
            try await page.text("#lines .ask.writes").contains(
                "Auto for safe steps is on here. It makes something on GitHub, and that always waits for your click."))
        try await page.press("#lines .ask.writes [data-action=openCard]")
        #expect(try await !page.text("#card-asks").contains("finder /work"))
        try await page.press("#card-tasks summary")
        #expect(
            try await page.text("#card-tasks .task-body").contains(
                "GitHub · Copy Denimworld12/finder into your working folder, as finder done, by itself"))
    }

    @Test func aWarningShowsWhenGitHubCannotRunTheAction() async throws {
        let page = try await OpenPage()
        let running = OrderRecord(order: order("a", "Copy finder here"), delegations: [task("t1", of: "a")])
        try await page.say(
            snapshot(orders: [running]), .githubChanged(GitHubStatus(state: .signedOut, version: "2.96.0")),
            .githubActionChanged(githubAction("g1")))
        #expect(try await page.text("#lines .ask .fact").contains("Nobody is signed in to GitHub on this Mac"))
        try await page.press("#lines .ask .fact [data-action=signInToGitHub]")
        try await page.waitForCommand(.signInToGitHub)
    }

    @Test func theIntegrationsPageSignsInToEveryToolAndToGitHub() async throws {
        let page = try await OpenPage()
        let claude = AccountStatus(
            id: "claude:ordinary", backend: .claude, label: "Ordinary sign-in", configPath: nil,
            readiness: .notSignedIn(version: "2.1.351", path: "/bin/claude"), signInCommand: "claude auth login")
        let codex = AccountStatus(
            id: "codex:ordinary", backend: .codex, label: "Ordinary sign-in", configPath: nil, readiness: ready,
            signInCommand: "codex login", signsInFromApp: true)
        try await page.say(
            snapshot(backends: [tool(accounts: [claude]), tool(.codex, name: "Codex", accounts: [codex])]), .githubChanged(signedIn))
        try await page.run("ACTIONS.openPage('integrations'); draw()")

        let github = try await page.text("#page .group:first-of-type")
        #expect(github.contains("GitHub CLI (gh) 2.96.0"))
        #expect(github.contains("Signed in"))
        #expect(github.contains("Denimworld12 on github.com · in use"))
        #expect(github.contains("other-account on github.com · failed its check"))
        #expect(github.contains("No token is given to any model."))
        try await page.press("#page [data-action=signInToGitHub]")
        try await page.waitForCommand(.signInToGitHub)
        try await page.press("#page [data-action=checkGitHub]")
        try await page.waitForCommand(.checkGitHub)

        let tools = try await page.text("#page .group:last-of-type")
        #expect(tools.contains("Sign in opens the Terminal with claude auth login"))
        #expect(tools.contains("Sign in opens the sign-in page in your browser"))
        #expect(try await page.text("#page [data-value='claude:ordinary']") == "Sign in")
        #expect(try await page.text("#page [data-value='codex:ordinary']") == "Sign in again")
        try await page.press("#page [data-value='claude:ordinary']")
        try await page.waitForCommand(.signIn(accountID: "claude:ordinary"))
        try await page.say(
            .signInChanged(
                SignInProgress(
                    id: "claude:ordinary", stage: .inTerminal, command: "claude auth login",
                    detail: "Finish signing in in the Terminal window that opened, then choose Check again.", at: start)))
        #expect(try await page.text("#page .sign-in").contains("Finish signing in in the Terminal window that opened"))

        // The Accounts page has the same button beside every account.
        try await page.press("#page nav [data-value=accounts]")
        try await page.press("#page [data-value='codex:ordinary']")
        try await page.waitForCommand(.signIn(accountID: "codex:ordinary"))
    }
}

// MARK: - The command search (⌘K)

extension WebCourtTests {
    /// What the search lists, as "name | keys | why or detail", one per row.
    private func foundRows(_ page: OpenPage) async throws -> [String] {
        let rows = try await page.string(
            """
            [...document.querySelectorAll('#search-list [data-found]')].map((row) =>
              [row.querySelector('.clip').textContent, row.querySelector('kbd')?.textContent ?? '',
               row.querySelector('.why, .detail')?.textContent ?? ''].join(' | ')).join('\\n')
            """)
        return rows.isEmpty ? [] : rows.components(separatedBy: "\n")
    }

    private func type(_ text: String, into page: OpenPage) async throws {
        try await page.run("const box = $('#search-text'); box.value = \(String(reflecting: text)); box.dispatchEvent(new Event('input'))")
    }

    @Test func theCommandSearchListsEveryCommandWithItsKeysAndSaysWhyOneCannotRun() async throws {
        let page = try await OpenPage()
        let ended = OrderRecord(
            order: order("b", "Mend the README’s intro", .reported), report: Report(id: "r", orderID: "b", text: "Mended.", createdAt: start))
        try await page.say(snapshot(orders: [ended, OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness(); $('#order-text').focus()")

        // The menu bar's ⌘K opens it, in front of everything, with the focus in its box.
        page.web.perform(.commandSearch)
        try await waitUntil("the search") { try await page.bool("$('#search').open") }
        #expect(try await page.string("document.activeElement.id") == "search-text")
        let rows = try await foundRows(page)
        #expect(
            Array(rows.prefix(18)) == [
                "New order | ⌘N | ",
                "Go to the order box | ⌘L | ",
                "Find past work… | ⇧⌘F | ",
                "Open your terminal | ⌃` | ",
                "Stop order | ⌘. | ",
                "Copy report | ⇧⌘C | No card is open. Open an order's card first.",
                "Show the list | ⌃⌘1 | ",
                "Show the card | ⌃⌘2 | ",
                "Read the chronicle | ⌃⌘3 | ",
                "Choose folder… | ⌘O | The working folder cannot change while an order is running.",
                "Kept folders… | ⇧⌘K | No task folder is kept aside.",
                "Show the Activity panel | ⌥⌘1 | ",
                "Show the Orders panel | ⌥⌘2 | ",
                "Let the court move |  | ",
                "Draw the court larger | ⌃⌘= | ",
                "Draw the court smaller | ⌃⌘- | ",
                "The whole court in view again | ⌃⌘0 | ",
                "Check the tools again |  | ",
            ])
        #expect(rows.contains("Settings… | ⌘, | "))
        #expect(rows.contains("Settings: Accounts |  | "))
        // The latest orders come last, newest first.
        #expect(rows.suffix(2).map { $0.components(separatedBy: " | ")[0] } == ["Add a flag", "Mend the README’s intro"])
        #expect(try await page.text("#search-list [role=group]:last-child .caps") == "Recent orders")
        // A screen reader hears the keys, whether a row can be used, and which row is chosen.
        #expect(try await page.string("$('[data-found=\"command:newOrder\"]').getAttribute('aria-keyshortcuts')") == "Meta+N")
        #expect(try await page.string("$('[data-found=\"command:keptFolders\"]').getAttribute('aria-keyshortcuts')") == "Shift+Meta+K")
        #expect(try await page.string("$('[data-found=\"command:copyReport\"]').ariaDisabled") == "true")
        #expect(try await page.string("$('#search-text').getAttribute('aria-activedescendant')") == "found-0")
        // While it is open the rest of the window and the menu bar wait for it.
        #expect(try await !page.canUse("$('#bar [data-action=hold]')"))
        try await waitUntil("only the search's own command") { Set(MenuCommand.allCases.filter(page.web.canDo)) == [.commandSearch] }
        try await page.run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {code: 'Digit1', key: '1', metaKey: true, altKey: true, bubbles: true, cancelable: true}))")
        #expect(try await !page.bool("ui.showsActivity"))

        // Words find commands, settings and orders, with any style of quote.
        try await type("kept", into: page)
        #expect(try await foundRows(page).map { $0.components(separatedBy: " | ")[0] } == ["Kept folders…", "Settings: Kept folders"])
        try await type("readme's", into: page)
        let when = try await page.string("orderState(recordOf('b')).word + ' · ' + dayAndClock(toDate(recordOf('b').order.createdAt))")
        #expect(try await foundRows(page) == ["Mend the README’s intro |  | \(when)"])
        #expect(try await page.text("#search-said") == "1 result")
        try await type("no such thing", into: page)
        #expect(try await foundRows(page).isEmpty)
        #expect(try await page.text("#search-list") == "Nothing matches “no such thing”.")

        // ⌘K again closes it, and the focus is back where it was.
        page.web.perform(.commandSearch)
        try await waitUntil("the search to close") { try await !page.bool("$('#search').open") }
        #expect(try await page.string("document.activeElement.id") == "order-text")
        #expect(try await page.string("ui.search") == "null")
    }

    /// The search's commands are the menu bar's: one can be used from the search exactly when its menu item can.
    @Test func aCommandInTheSearchIsUsableExactlyWhenItsMenuItemIs() async throws {
        let page = try await OpenPage()
        let menu = MenuCommand.allCases.filter { $0 != .commandSearch }.map { "'\($0.rawValue)'" }.joined(separator: ", ")
        func agrees() async throws -> Bool {
            try await page.bool(
                "COMMANDS.filter((c) => [\(menu)].includes(c.id)).every((c) => (c.why() === null) === usableCommands().includes(c.id))")
        }
        let running = OrderRecord(order: order("a", "First"), delegations: [task("t1", of: "a")])
        let states: [(String, CourtEvent)] = [
            ("the setup screen", snapshot(readiness: .notInstalled, kept: [kept])),
            ("a quiet court", snapshot(kept: [kept])),
            ("one order at work", snapshot(orders: [running])),
            ("two orders at work", snapshot(orders: [running, OrderRecord(order: order("b", "Second"))])),
        ]
        for (name, state) in states {
            try await page.say(state)
            #expect(try await agrees(), "\(name)")
        }
        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await agrees())
        try await page.run("ACTIONS.openPage('tools'); draw()")
        #expect(try await agrees())
        #expect(try await page.string("stopOrderBlocker()") == "Settings is open. Go back to the court to stop an order.")
        try await page.run("ACTIONS.closePage(); ACTIONS.closeCard(); draw()")
        #expect(try await page.string("stopOrderBlocker()") == "2 orders are running. Open the card of the one to stop.")
    }

    @Test func whatIsChosenInTheSearchIsDoneAndWhatCannotBeIsExplained() async throws {
        let page = try await OpenPage()
        let ended = OrderRecord(
            order: order("b", "Write the notes", .reported), report: Report(id: "r", orderID: "b", text: "Written.", createdAt: start))
        try await page.say(snapshot(orders: [ended, OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness(); $('#order-text').focus()")

        // Return does the chosen command, and the focus goes back where it was.
        try await page.run("toggleSearch(); draw()")
        try await type("activity", into: page)
        try await page.press(key: "Enter")
        #expect(try await page.bool("ui.showsActivity"))
        #expect(try await !page.bool("$('#search').open"))
        #expect(try await page.string("document.activeElement.id") == "order-text")

        // One that cannot be done now stays chosen and says why, and nothing is done.
        try await page.run("toggleSearch(); draw()")
        try await type("choose folder", into: page)
        try await page.press(key: "Enter")
        #expect(try await page.bool("$('#search').open"))
        #expect(try await page.text("#search-said") == "The working folder cannot change while an order is running.")
        #expect(!page.web.isChoosingFolder)

        // The arrows move the choice, round from the end; Return on an order opens its card.
        try await type("", into: page)
        try await page.press(key: "ArrowUp")
        #expect(try await page.string("ui.search.chosen") == "order:b")
        try await page.press(key: "ArrowDown")
        #expect(try await page.string("ui.search.chosen") == "command:newOrder")
        try await type("notes", into: page)
        try await page.press(key: "Enter")
        #expect(try await page.string("ui.card") == "b")
        #expect(try await page.bool("$('.card').contains(document.activeElement)"))
        #expect(try await page.text("#card-body") == "Written.")
        // With a card open, the search has the card's own commands.
        try await page.run("toggleSearch(); draw()")
        #expect(try await foundRows(page).contains("Close the card | Esc | "))
        #expect(try await foundRows(page).contains("Copy report | ⇧⌘C | "))
        try await type("copy report", into: page)
        try await page.press(key: "Enter")
        try await waitUntil("the copy") { page.copied == ["Written."] }

        // A click does the same as Return; Escape closes the search, and only the search.
        try await page.run("toggleSearch(); draw()")
        try await type("accounts", into: page)
        try await page.press("#search-list [data-found='page:accounts']")
        #expect(try await page.string("ui.page") == "accounts")
        try await page.run("toggleSearch(); draw()")
        try await page.press(key: "Escape")
        #expect(try await !page.bool("$('#search').open"))
        #expect(try await page.string("ui.page") == "accounts")
        #expect(try await page.string("document.activeElement.textContent") == "Accounts")

        // A report that comes while the search is open waits for it to close.
        try await page.run("ACTIONS.closePage(); ACTIONS.closeCard(); draw(); toggleSearch(); draw()")
        try await page.say(
            .orderChanged(order("a", "Add a flag", .reported)), .reportArrived(Report(id: "r2", orderID: "a", text: "Done.", createdAt: start)))
        #expect(try await page.bool("$('#search').open"))
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("ui.unread") == "a")
        // A click on its notification is a choice: the search gives way to the card.
        page.web.showOrder("a")
        try await waitUntil("the card") { try await page.string("ui.card") == "a" }
        #expect(try await !page.bool("$('#search').open"))
    }

    /// ⌘K as the Mac sends it, into the web view: it opens the search from anywhere and closes it again.
    @Test func commandKOpensTheSearchWithARealKeyPress() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        let window = NSWindow(contentRect: page.web.webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.web.webView
        defer { window.close() }
        #expect(window.makeFirstResponder(page.web.webView))
        func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async throws {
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
        try await page.run("$('#order-text').focus()")
        try await press("k", 40, .command)
        try await waitUntil("the search") { try await page.string("document.activeElement.id") == "search-text" }
        #expect(try await page.bool("$('#search').open"))
        try await press("\u{1b}", 53)
        try await waitUntil("the order box") { try await page.string("document.activeElement.id") == "order-text" }
        #expect(try await !page.bool("$('#search').open"))

        // From the settings too; and ⌘K again closes it.
        try await page.run("ACTIONS.openPage('tools'); draw()")
        try await press("k", 40, .command)
        try await waitUntil("the search") { try await page.string("document.activeElement.id") == "search-text" }
        try await press("k", 40, .command)
        try await waitUntil("the search to close") { try await !page.bool("$('#search').open") }
        #expect(try await page.string("ui.page") == "tools")
    }

    // MARK: - Settings

    /// What the list down the left of the settings says, one entry to a line.
    private static let pageList = "[...document.querySelectorAll('#page-list button')].map((b) => b.textContent.trim()).join('|')"

    @Test func theSettingsAreAListDownTheLeftThatOpensOnGeneral() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.press("#bar-right [data-action=openPage]")
        #expect(try await page.string(Self.pageList) == "General|Appearance|Working folder|Directions|Tools|Accounts|Integrations|Keyboard|Kept folders|Saved orders|Orders|Records|At work")
        #expect(try await page.string("ui.page") == "general")
        #expect(try await page.string("document.activeElement.dataset.key") == "openPage:general")
        // Each entry has its own picture, and the list sits to the left of the page it opens.
        #expect(try await page.number("document.querySelectorAll('#page-list button svg').length") == 13)
        #expect(try await page.bool("$('#page-list').getBoundingClientRect().right <= $('#page-body').getBoundingClientRect().left"))
        #expect(try await page.string("$('#page-list [aria-current=true]').textContent") == "General")
        try await page.press("#page-list [data-value=accounts]")
        #expect(try await page.string("$('#page-list [aria-current=true]').textContent") == "Accounts")
        #expect(try await page.text("#page-body h2") == "Accounts")
        // The menu's Tools and Accounts still opens Tools.
        try await page.run("ACTIONS.closePage(); draw(); runCommand('tools')")
        #expect(try await page.text("#page-body h2").hasPrefix("Who runs on which tool"))
    }

    @Test func findASettingGoesStraightToIt() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(backends: [tool(), tool(.codex, name: "Codex")]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('general'); draw()")
        func find(_ text: String) async throws -> String {
            try await page.run(
                "const f = $('#find-setting'); f.focus(); f.value = '\(text)'; f.dispatchEvent(new Event('input', {bubbles: true}))")
            return try await page.string(Self.pageList)
        }
        // By its name, by a word it does not show, whatever the case, accents or quotes.
        #expect(try await find("login") == "Open at loginGeneral|AccountsAccounts|GitHub sign-inIntegrations|Sign in to the toolsIntegrations")
        #expect(try await find("STARTUP") == "Open at loginGeneral")
        #expect(try await find("member\u{2019}s") == "Each member's toolTools")
        #expect(try await find("modèl") == "ModelTools")
        #expect(try await page.string("$('#page-list button').ariaLabel") == "Model, in Tools")
        // Those whose name starts with what is typed come first.
        #expect(try await find("acc").hasPrefix("AccountsAccounts|Add another accountAccounts"))
        #expect(try await find("zebra") == "")
        #expect(try await page.text("#page-list") == "No setting matches \u{201C}zebra\u{201D}.")
        // What is typed stays as it was while the list is drawn again.
        #expect(try await page.string("$('#find-setting').value") == "zebra")
        #expect(try await page.string("document.activeElement.id") == "find-setting")

        // Return goes to the first one found: its page opens with the focus on it.
        _ = try await find("when a tool runs")
        try await page.press(key: "Enter")
        #expect(try await page.string("ui.page") == "tools")
        #expect(try await page.string("document.activeElement.dataset.key") == "switching")
        #expect(try await page.bool("document.activeElement.closest('[data-setting=switching]').classList.contains('sought')"))
        #expect(try await page.string(Self.pageList) == "General|Appearance|Working folder|Directions|Tools|Accounts|Integrations|Keyboard|Kept folders|Saved orders|Orders|Records|At work")
        #expect(try await page.string("$('#find-setting').value") == "")

        // A click on one found does the same; one with no control of its own takes the focus itself.
        _ = try await find("version")
        try await page.press("#page-list [data-action=goToSetting]")
        #expect(try await page.string("ui.page") == "general")
        #expect(try await page.string("document.activeElement.dataset.setting") == "version")

        // Down goes from the field into what was found; the first Escape empties the field and the next leaves.
        _ = try await find("tool")
        try await page.press(key: "ArrowDown")
        #expect(try await page.string("document.activeElement.dataset.value") == "tools/courtDefault")
        try await page.press(key: "ArrowDown")
        #expect(try await page.string("document.activeElement.dataset.value") == "tools/memberTools")
        try await page.press(key: "ArrowUp")
        try await page.press(key: "ArrowUp")
        #expect(try await page.string("document.activeElement.id") == "find-setting")
        try await page.press(key: "Escape")
        #expect(try await page.string("$('#find-setting').value") == "")
        #expect(try await page.string("ui.page") == "general")
        try await page.press(key: "Escape")
        #expect(try await page.bool("$('#page').hidden"))
    }

    @Test func generalOpensAtLoginAndTurnsNotificationsOnAndOff() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('general'); draw()")
        func switchOf(_ setting: String) -> String { "[data-setting=\(setting)] [role=switch]" }
        func isOn(_ setting: String) async throws -> Bool { try await page.string("$('\(switchOf(setting))').ariaChecked") == "true" }
        try await waitUntil("the Mac's settings") { try await page.bool("ui.general") }
        #expect(try await isOn("opensAtLogin") == false)
        #expect(try await isOn("notifies"))
        #expect(try await page.text("[data-setting=version] .mono") == "0.1.0 (1)")

        // Opening at login is asked of macOS, and the switch shows what macOS made of it.
        try await page.press("\(switchOf("opensAtLogin"))")
        try await waitUntil("macOS to be asked") { page.mac.askedToOpenAtLogin == [true] }
        try await waitUntil("the switch on") { try await isOn("opensAtLogin") }
        try await page.press("\(switchOf("opensAtLogin"))")
        try await waitUntil("the switch off") { page.mac.opensAtLogin == .off }
        try await waitUntil("the switch off") { try await !isOn("opensAtLogin") }

        // When macOS waits for the King to allow it, the window says where.
        page.mac.approves = false
        try await page.press("\(switchOf("opensAtLogin"))")
        try await waitUntil("the wait to be shown") { try await page.text("[data-setting=opensAtLogin]").contains("macOS is waiting for you to allow it") }
        #expect(try await isOn("opensAtLogin"))
        try await page.press("[data-setting=opensAtLogin] [data-action=openSystemSettings]")
        try await waitUntil("Login Items to open") { page.mac.opened == [.loginItems] }

        // A refusal is said beside the switch, which goes back to what macOS has.
        page.mac.opensAtLogin = .off
        page.mac.refusal = Refused()
        try await page.run("post('loadGeneral')")
        try await waitUntil("the switch off") { try await !isOn("opensAtLogin") }
        try await page.press("\(switchOf("opensAtLogin"))")
        try await waitUntil("the refusal") { try await page.bool("$('[data-setting=opensAtLogin] .refusal')") }
        #expect(
            try await page.text("[data-setting=opensAtLogin] .refusal")
                == "macOS did not add MANTRI AI Army to the apps that open at login: Operation not permitted.")
        #expect(try await !isOn("opensAtLogin"))
        #expect(try await page.string("court.notices.length") == "0")

        // Opening the page afresh does not bring back a refusal whose cause may be gone.
        page.mac.refusal = nil
        try await page.run("post('loadGeneral')")
        try await waitUntil("the refusal gone") { try await !page.bool("$('[data-setting=opensAtLogin] .refusal')") }

        // Notifications are DOOT's, and the app keeps the choice.
        try await page.press("\(switchOf("notifies"))")
        try await waitUntil("notifications off") { !page.mac.notifies }
        #expect(try await !isOn("notifies"))
        try await page.press("\(switchOf("notifies"))")
        try await waitUntil("notifications on") { page.mac.notifies }
        // macOS may have them turned off for the app, whatever the switch says.
        page.mac.permission = .refused
        try await page.run("window.dispatchEvent(new Event('focus'))")
        try await waitUntil("the word from macOS") { try await page.text("[data-setting=notifies]").contains("macOS does not let MANTRI AI Army post notifications") }
        try await page.press("[data-setting=notifies] [data-action=openSystemSettings]")
        try await waitUntil("Notifications to open") { page.mac.opened == [.loginItems, .notifications] }

        // A copy that is not the installed app cannot open at login, and says so.
        page.mac.opensAtLogin = .unavailable
        try await page.run("post('loadGeneral')")
        try await waitUntil("the switch to be put out of use") { try await page.bool("$('\(switchOf("opensAtLogin"))').disabled") }
        #expect(try await page.text("[data-setting=opensAtLogin]").contains("Only the installed app can open at login"))
    }

    @Test func aSettingTheCourtRefusesSaysWhyBesideIt() async throws {
        let page = try await OpenPage()
        let models = BackendStatus(
            id: .codex, displayName: "Codex", readiness: ready,
            abilities: BackendAbilities(
                steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
                resumes: true, listsModels: true),
            models: [ModelChoice(id: "gpt-5", displayName: "GPT-5")], defaultModel: "gpt-5")
        try await page.say(snapshot(backends: [tool(), models]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('tools'); draw()")
        func choose(_ selector: String, _ value: String) async throws {
            try await page.run("const s = $(`\(selector)`); s.value = '\(value)'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        }

        // The court refuses a member's tool: why is said under that member, not behind the settings.
        try await page.withTheClockStill {
            try await choose("select[data-persona=senapati]", "codex")
            try await page.waitForCommand(.chooseBackend(persona: .senapati, backend: .codex))
            try await page.say(.settingRefused("Codex cannot confine SENAPATI's changes to the working folder."))
        }
        #expect(
            try await page.text(".item:has([data-key='tool:senapati']) .refusal") == "Codex cannot confine SENAPATI's changes to the working folder.")
        #expect(try await page.string("court.notices.length") == "0")
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 1)

        // A field that is typed in and left is not a setting changed.
        try await page.run("$('#find-setting').dispatchEvent(new Event('change', {bubbles: true}))")
        #expect(try await page.bool("ui.saving === null"))

        // An order failing in the same moment is not the answer to the setting: it goes to the notice list.
        try await choose("select[data-switching]", "off")
        try await page.say(.notice("The order could not be written."))
        #expect(try await page.string("court.notices.map((n) => n.text).join()") == "The order could not be written.")
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 1)
        try await page.run("court.notices = []")

        // Once the court has answered, a later notice is the court's own again.
        try await choose("select[data-switching]", "off")
        try await page.say(.backendsChanged([tool(), models], BackendChoice(switchesTools: false)))
        try await page.say(.settingRefused("Something else entirely."))
        #expect(try await page.string("court.notices.map((n) => n.text).join()") == "Something else entirely.")
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 1)

        // Changing the setting again clears what was said of it.
        try await page.run("court.notices = []")
        try await choose("select[data-persona=senapati]", "")
        try await page.say(.backendsChanged([tool(), models], BackendChoice()))
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 0)

        // An account is answered after it is checked, which can take a while.
        try await page.press("#page-list [data-value=accounts]")
        try await page.run("const f = $('form[data-backend=codex]'); f.folder.value = '~/.codex-play'; f.requestSubmit()")
        try await page.waitForCommand(.addAccount(backend: .codex, label: "", configPath: "~/.codex-play"))
        let checking = AccountStatus(id: "codex:play", backend: .codex, label: "Play", configPath: "/p", readiness: .checking)
        var withPlay = models
        withPlay.accounts = [checking]
        // Every notice is its until the check ends, so the page is not told the usual way that it has heard them.
        await page.court.say(.backendsChanged([tool(), withPlay], BackendChoice()))
        await page.court.say(.settingRefused("Play is added but nobody is signed in to it yet."))
        try await waitUntil("the word beside the account") {
            try await page.text(".item:has(form[data-backend=codex]) .refusal") == "Play is added but nobody is signed in to it yet."
        }
        withPlay.accounts = [AccountStatus(id: "codex:play", backend: .codex, label: "Play", configPath: "/p", readiness: .notInstalled)]
        try await page.say(.backendsChanged([tool(), withPlay], BackendChoice()))
        #expect(try await page.bool("ui.saving === null"))

        // Leaving the settings forgets it all.
        try await page.run("ACTIONS.closePage(); draw(); ACTIONS.openPage('accounts'); draw()")
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 0)
    }

    @Test func aRefusalOfTheCourtDefaultIsSaidOnceUnderItsOwnRow() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(backends: [tool(), tool(.codex, name: "Codex")]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('tools'); draw()")
        func choose(_ selector: String, _ value: String) async throws {
            try await page.run("const s = $(`\(selector)`); s.value = '\(value)'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        }

        // The court default's menu is not MANTRI's: its refusal is said under it, and only there.
        try await page.withTheClockStill {
            try await choose("select[data-persona='']", "codex")
            try await page.waitForCommand(.chooseBackend(persona: nil, backend: .codex))
            try await page.say(.settingRefused("MANTRI_BACKEND is set, so every persona runs on claude until it is removed."))
        }
        #expect(
            try await page.text(".item:has([data-key='tool:']) .refusal")
                == "MANTRI_BACKEND is set, so every persona runs on claude until it is removed.")
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 1)
        #expect(try await page.number("document.querySelectorAll('.item:has([data-key=\"tool:mantri\"]) .refusal').length") == 0)

        // MANTRI's own tool is refused under MANTRI's row alone.
        try await page.say(.backendsChanged([tool(), tool(.codex, name: "Codex")], BackendChoice()))
        try await page.withTheClockStill {
            try await choose("select[data-persona=mantri]", "codex")
            try await page.waitForCommand(.chooseBackend(persona: .mantri, backend: .codex))
            try await page.say(.settingRefused("Codex cannot run MANTRI."))
        }
        // The court default's refusal stays until its own menu changes again, so the page now says two things, one under each row.
        #expect(try await page.text(".item:has([data-key='tool:mantri']) .refusal") == "Codex cannot run MANTRI.")
        #expect(try await page.number("document.querySelectorAll('.item:has([data-key=\"tool:mantri\"]) .refusal').length") == 1)
        #expect(try await page.number("document.querySelectorAll('.item:has([data-key=\"tool:\"]) .refusal').length") == 1)
        #expect(try await page.number("document.querySelectorAll('#page .refusal').length") == 2)
    }

    @Test func arrowKeysMoveBetweenSettingsPages() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openPage('general'); draw(); $('#page-list [aria-current=true]').focus()")
        func focusedPage() async throws -> String { try await page.string("ui.page + '/' + document.activeElement.dataset.key") }

        // Up and down along the list, with the focus going too.
        try await page.press(key: "ArrowDown")
        #expect(try await focusedPage() == "appearance/openPage:appearance")
        try await page.press(key: "ArrowDown")
        #expect(try await focusedPage() == "folder/openPage:folder")
        try await page.press(key: "ArrowUp")
        #expect(try await focusedPage() == "appearance/openPage:appearance")
        // Right and left too, and the ends of the list are ends.
        try await page.press(key: "ArrowLeft")
        try await page.press(key: "ArrowLeft")
        #expect(try await focusedPage() == "general/openPage:general")
        try await page.press(key: "ArrowRight")
        #expect(try await focusedPage() == "appearance/openPage:appearance")
        try await page.run("for (let i = 0; i < 12; i++) arrowInPage('ArrowRight'); draw()")
        #expect(try await page.string("ui.page") == "watch")

        // From a button on the page, right and left still turn it, and the focus stays in the settings.
        try await page.run("ACTIONS.openPage('tools'); draw(); $('#page-body [data-action=checkAgain]').focus()")
        try await page.press(key: "ArrowRight")
        #expect(try await page.string("ui.page") == "accounts")
        #expect(try await page.bool("$('#page').contains(document.activeElement)"))
        // A field keeps its arrows for its own caret, and a menu for its own choices.
        try await page.run("ui.opened['add-claude'] = true; draw(); $('#page-body form input').focus()")
        #expect(try await page.string("document.activeElement.tagName") == "INPUT")
        try await page.press(key: "ArrowLeft")
        #expect(try await page.string("ui.page") == "accounts")
        try await page.run("ACTIONS.openPage('tools'); draw(); $('#page-body select').focus()")
        try await page.press(key: "ArrowRight")
        #expect(try await page.string("ui.page") == "tools")
        // With a modifier it is not the window's.
        try await page.run("$('#page-list [aria-current=true]').focus()")
        try await page.run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowDown', metaKey: true, bubbles: true, cancelable: true}))")
        #expect(try await page.string("ui.page") == "tools")
    }

    @Test func wordsForATaskThatEndsAreKeptAndGoToTheFollowUp() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.run("const box = $('#reply-text'); box.value = 'Use pnpm.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.tellTask(delegationID: "t1", text: "Use pnpm."))
        // The court refuses it because the task has just handed its work back, and then the task ends.
        try await page.say(
            .replyRefused(orderID: "a", delegationID: "t1", text: "Use pnpm.", reason: "SENAPATI has already handed this work back."),
            .delegationChanged(task("t1", of: "a", "Add the flag", .completed, result: "Done.")))
        // While MANTRI considers, nothing can be told, but the words stay in view, with why they came back.
        #expect(try await page.bool("$('#reply-field').hidden"))
        #expect(try await page.text("#reply-note").hasSuffix("“Use pnpm.”"))
        #expect(try await page.text("#reply-error") == "SENAPATI has already handed this work back.")
        // Once the order reports, the box takes them over, to go to MANTRI as a follow-up.
        try await page.say(
            .reportArrived(Report(id: "r", orderID: "a", text: "It is done.", createdAt: start)),
            .orderChanged(order("a", "Build it", .reported)))
        #expect(try await page.string("$('#reply-text').placeholder") == "Add to this order")
        #expect(try await page.string("$('#reply-text').value") == "Use pnpm.")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Use pnpm."))
    }

    @Test func whatIsSaidOnAFollowUpShowsInTheThreadOfTheCardItWasWrittenOn() async throws {
        let page = try await OpenPage()
        let reported = OrderRecord(
            order: order("a", "Add a flag", .reported), delegations: [task("t1", of: "a", "Add the flag", .completed, result: "Done.")],
            report: Report(id: "r", orderID: "a", text: "It is done.", createdAt: start))
        try await page.say(snapshot(orders: [reported]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.run("const box = $('#reply-text'); box.value = 'Document it too.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Document it too."))

        // The follow-up gives out one task, and MANTRI says so before it reports.
        let later = start.addingTimeInterval(60)
        try await page.say(
            .orderChanged(Order(id: "b", text: "Document it too.", workspacePath: "/work/almanac", status: .running, createdAt: later, followUpOf: "a")),
            .delegationChanged(task("t2", of: "b", "Write the docs")),
            .activity(Activity(id: "m1", orderID: "b", persona: .mantri, kind: .said, text: "My King, SENAPATI writes the docs.", at: later)))
        #expect(try await page.string("$('#reply-text').placeholder") == "Your command to SENAPATI")
        try await page.run("const box = $('#reply-text'); box.value = 'Keep it short.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.tellTask(delegationID: "t2", text: "Keep it short."))
        try await page.say(.activity(Activity(id: "m2", orderID: "b", persona: .senapati, delegationID: "t2", kind: .told, text: "Keep it short.", at: later)))

        let rows = "[...document.querySelectorAll('#thread-rows .trow')].map((r) => r.querySelector('.who').textContent + ':' + r.querySelector('.msg p')?.textContent).join(' | ')"
        let shown = try await page.string(rows)
        #expect(shown.contains("MANTRI:My King, SENAPATI writes the docs."))
        #expect(shown.contains("King:Keep it short."))
        #expect(try await page.text("#thread-rows .trow.is-you .to") == "to SENAPATI")

        // Another card holds its own activity, and the follow-up's lets go.
        try await page.say(.orderChanged(order("c", "Something else")))
        #expect(try await page.number("recordOf('b').activity.length") == 0)

        // Reopened, the card asks for the follow-up's activity too, and what was said on it is back in its thread.
        try await page.run("ACTIONS.openCard('c'); draw(); ACTIONS.openCard('a'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "b"))
        var followUp = OrderRecord(
            order: Order(id: "b", text: "Document it too.", workspacePath: "/work/almanac", status: .running, createdAt: later, followUpOf: "a"),
            delegations: [task("t2", of: "b", "Write the docs")])
        followUp.activity = [
            Activity(id: "m1", orderID: "b", persona: .mantri, kind: .said, text: "My King, SENAPATI writes the docs.", at: later),
            Activity(id: "m2", orderID: "b", persona: .senapati, delegationID: "t2", kind: .told, text: "Keep it short.", at: later),
        ]
        try await page.say(.orderLoaded(followUp), .orderLoaded(reported))
        let reopened = try await page.string(rows)
        #expect(reopened.contains("MANTRI:My King, SENAPATI writes the docs."))
        #expect(reopened.contains("King:Keep it short."))
        #expect(try await page.text("#thread-rows .trow.is-you .to") == "to SENAPATI")
    }

    @Test func wordsWrittenForOneMemberAreNeverGivenToAnother() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(
            order: order("a", "Build and read"),
            delegations: [task("t1", of: "a", by: .senapati, "Build it"), task("t2", of: "a", by: .acharya, "Read it")])
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        try await page.press("#card-tasks details[data-opens=t1] [data-action=openTask]")
        #expect(try await page.string("$('#reply-text').placeholder") == "Your command to SENAPATI")
        try await page.run("const box = $('#reply-text'); box.focus(); box.value = 'Use pnpm.'; box.dispatchEvent(new Event('input', {bubbles: true}))")

        // SENAPATI hands its work back while the King is writing. ACHARYA is now the only one at work,
        // so the box speaks to ACHARYA, but what was written for SENAPATI does not move into it.
        try await page.say(.delegationChanged(task("t1", of: "a", by: .senapati, "Build it", .completed, result: "Done.")))
        #expect(try await page.string("$('#reply-text').placeholder") == "Your command to ACHARYA")
        #expect(try await page.string("$('#reply-text').value") == "")
        #expect(try await page.bool("!$('#reply-note').hidden"))
        #expect(try await page.text("#reply-note") == "What you wrote for SENAPATI is kept until it can be given: “Use pnpm.”")
        try await page.run("$('#reply-text').focus()")
        try await page.press(key: "Enter")
        // What the King then writes for ACHARYA goes to ACHARYA, and nothing else ever did.
        try await page.run("const box = $('#reply-text'); box.value = 'Only the README.'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press(key: "Enter")
        try await page.waitForCommand(.tellTask(delegationID: "t2", text: "Only the README."))
        let told = await page.court.commands.filter { if case .tellTask = $0 { true } else { false } }
        #expect(told == [.tellTask(delegationID: "t2", text: "Only the README.")])

        // Once the order reports, the words go to MANTRI as a follow-up, which MANTRI reads and decides on.
        try await page.say(
            .reportArrived(Report(id: "r", orderID: "a", text: "It is done.", createdAt: start)),
            .orderChanged(order("a", "Build and read", .reported)))
        #expect(try await page.string("$('#reply-text').placeholder") == "Add to this order")
        #expect(try await page.string("$('#reply-text').value") == "Use pnpm.")
        // The King is told, in plain words, that the box now speaks to MANTRI.
        #expect(try await page.bool("!$('#reply-note').hidden"))
        #expect(try await page.text("#reply-note") == "What you wrote for SENAPATI is in the box. Give sends it to MANTRI as a follow-up.")
        // Once the King changes the words, they are the King's own for MANTRI, and the line goes.
        try await page.run("const box = $('#reply-text'); box.value = 'Use pnpm!'; box.dispatchEvent(new Event('input', {bubbles: true}))")
        #expect(try await page.bool("$('#reply-note').hidden"))
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Use pnpm!"))
    }
}

// MARK: - Finishing the proceedings: fold, keep the King's place, read a whole word, give again

extension WebCourtTests {
    /// Opens order `id`'s card and gives it its records, so the thread holds its activity.
    private func openLoaded(_ record: OrderRecord, on page: OpenPage) async throws {
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('\(record.id)'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: record.id))
        try await page.say(.orderLoaded(record))
    }

    private func said(_ id: String, _ text: String, at seconds: Double = 0) -> Activity {
        Activity(id: id, orderID: "a", persona: .mantri, kind: .said, text: text, at: start.addingTimeInterval(seconds))
    }

    @Test func theProceedingsFoldIntoTheCardAndOpenAgainOnANewWord() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a", "Add the flag")])
        try await page.say(snapshot(orders: [record]))
        try await openLoaded(record, on: page)
        #expect(try await page.bool("!$('#card-thread').classList.contains('is-folded')"))
        #expect(try await page.string("$('#thread-head [data-action=toggleThread]').ariaLabel") == "Fold the proceedings (⌥⌘3)")

        // Folded, the proceedings are one line: how many entries, and the newest of them.
        try await page.run("$('#thread-head [data-action=toggleThread]').focus()")
        try await page.press("#thread-head [data-action=toggleThread]")
        #expect(try await page.bool("ui.foldsThread && $('.card-main').classList.contains('is-folded')"))
        #expect(try await page.bool("$('#thread-rows').hidden && $('#card-reply').hidden"))
        #expect(try await page.text("#thread-head .thread-fold .count") == "2 entries")
        #expect(try await page.text("#thread-head .thread-fold .who") == "at work")
        #expect(try await page.text("#thread-head .thread-fold .clip") == "SENAPATI · Add the flag")
        #expect(try await page.string("$('#thread-head .thread-fold').getAttribute('aria-expanded')") == "false")
        // The focus stays on the head that opens it again.
        #expect(try await page.string("document.activeElement.dataset.key") == "toggleThread:")
        // It stays folded on another card, and in the command search under its own name.
        #expect(try await page.string("COMMANDS.find((c) => c.id === 'toggleThread').name()") == "Open the proceedings")

        // ⌥⌘3 opens it and folds it again.
        let optionCommandThree =
            "document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {code: 'Digit3', key: '3', metaKey: true, altKey: true, bubbles: true, cancelable: true}))"
        try await page.run(optionCommandThree)
        #expect(try await page.bool("!ui.foldsThread && !$('#thread-rows').hidden && !$('#card-reply').hidden"))
        // Folded from the reply box, the focus is not lost under the fold.
        try await page.run("$('#reply-text').focus()")
        try await page.run(optionCommandThree)
        #expect(try await page.bool("ui.foldsThread"))
        #expect(try await page.string("document.activeElement.dataset.key") == "toggleThread:")

        // A live row changing is not a new word: it stays folded, its line following along.
        try await page.say(.personaChanged(PersonaState(persona: .senapati, status: .working, detail: "Bash: npm test", since: start, orderID: "a")))
        #expect(try await page.bool("ui.foldsThread"))
        // Something new said in it opens it, with the new word in view.
        try await page.say(.activity(said("m1", "My King, the flag is half done.", at: 30)))
        #expect(try await page.bool("!ui.foldsThread && !$('#thread-rows').hidden"))
        #expect(try await page.text("#thread-rows .trow[data-row=m1] .msg") == "My King, the flag is half done.")

        // With no card open there is nothing to fold, and the key does nothing.
        try await page.run("ACTIONS.closeCard(); draw()")
        try await page.run(optionCommandThree)
        #expect(try await page.bool("!ui.foldsThread"))
        #expect(try await page.bool("!COMMANDS.find((c) => c.id === 'toggleThread').isShown()"))
    }

    @Test func aFoldedThreadStaysFoldedWhenACardsRecordsComeIn() async throws {
        let page = try await OpenPage()
        let a = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a", "Add the flag")])
        var b = OrderRecord(order: order("b", "Write the notes", .reported), report: Report(id: "r", orderID: "b", text: "Done.", createdAt: start))
        b.activity = [
            Activity(id: "x1", orderID: "b", persona: .mantri, kind: .said, text: "Looking at the notes.", at: start.addingTimeInterval(5)),
            Activity(id: "x2", orderID: "b", persona: .mantri, kind: .said, text: "Writing them now.", at: start.addingTimeInterval(9)),
        ]
        try await page.say(snapshot(orders: [a, b]))
        try await openLoaded(a, on: page)
        try await page.press("#thread-head [data-action=toggleThread]")
        #expect(try await page.bool("ui.foldsThread"))

        // Another card opens folded, and its records coming in say nothing new: it stays folded.
        try await page.run("ACTIONS.openCard('b'); draw()")
        try await page.waitForCommand(.loadOrder(orderID: "b"))
        #expect(try await page.bool("ui.foldsThread"))
        try await page.say(.orderLoaded(b))
        #expect(try await page.bool("ui.foldsThread && $('#thread-rows').hidden"))
        #expect(try await page.text("#thread-head .thread-fold .count") == "4 entries")
        // Something new said after that still opens it.
        try await page.say(.activity(Activity(id: "x3", orderID: "b", persona: .mantri, kind: .said, text: "The notes are written.", at: start.addingTimeInterval(20))))
        #expect(try await page.bool("!ui.foldsThread && !$('#thread-rows').hidden"))
    }

    @Test func theProceedingsKeepTheKingsPlaceAndAMarkGoesToWhatIsNew() async throws {
        let page = try await OpenPage()
        var record = OrderRecord(order: order("a", "Build it"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [record]))
        record.activity = (1...40).map { said("old\($0)", "Line \($0): the court weighs the matter at some length, as courts do.", at: Double($0)) }
        try await openLoaded(record, on: page)
        let isAtFoot = "(() => { const l = $('#thread-rows'); return l.scrollTop + l.clientHeight >= l.scrollHeight - 24; })()"
        #expect(try await page.bool("$('#thread-rows').scrollHeight > $('#thread-rows').clientHeight * 2"))
        #expect(try await page.bool(isAtFoot))

        // At the foot, the thread follows what is said, and there is no mark.
        try await page.say(.activity(said("new0", "Still at it.", at: 50)))
        #expect(try await page.bool(isAtFoot))
        #expect(try await page.bool("$('#thread-new').hidden"))

        // Read further up, the King's place is kept, and the mark counts what came below.
        try await page.run("$('#thread-rows').scrollTop = 0")
        try await page.say(.activity(said("new1", "The flag is in.", at: 60)), .activity(said("new2", "Tests pass.", at: 61)))
        #expect(try await page.number("$('#thread-rows').scrollTop") == 0)
        #expect(try await page.bool("!$('#thread-new').hidden"))
        #expect(try await page.text("#thread-new") == "2 new entries below")
        #expect(try await page.string("$('#thread-new').ariaLabel") == "2 new entries below. Go to the first")
        // A live row changing is not new.
        try await page.say(.personaChanged(PersonaState(persona: .senapati, status: .working, detail: "Bash: ls", since: start, orderID: "a")))
        #expect(try await page.text("#thread-new") == "2 new entries below")

        // The mark goes to the first new entry, and is gone.
        try await page.press("#thread-new")
        #expect(try await page.bool("$('#thread-new').hidden"))
        #expect(try await page.bool(
            """
            (() => {
              const log = $('#thread-rows').getBoundingClientRect(), row = $('#thread-rows [data-row=new1]').getBoundingClientRect();
              return row.top >= log.top && row.bottom <= log.bottom;
            })()
            """))
        #expect(try await page.string("document.activeElement.id") == "thread-rows")

        // Scrolling down to the foot by hand reads what was new too.
        try await page.run("$('#thread-rows').scrollTop = 0")
        try await page.say(.activity(said("new3", "Done.", at: 70)))
        #expect(try await page.text("#thread-new") == "1 new entry below")
        try await page.run("const l = $('#thread-rows'); l.scrollTop = l.scrollHeight; l.dispatchEvent(new Event('scroll'))")
        #expect(try await page.bool("$('#thread-new').hidden"))
    }

    @Test func mantrisLineOnAnEndedOrderOpensToTheWholeOfIt() async throws {
        let page = try await OpenPage()
        let report = "## Wrote the README\n\nIt has **three** parts:\n\n- setup\n- use\n- limits"
        let reported = OrderRecord(
            order: order("a", "Write the README", .reported), report: Report(id: "r", orderID: "a", text: report, createdAt: start))
        let failure = "Claude Code stopped answering: the service said it was overloaded, and three tries later it still was."
        let failed = OrderRecord(order: order("b", "Mend the build", .failed, failure: failure))
        try await page.say(snapshot(orders: [reported, failed]))
        try await page.run("ui.isHeld = true; setStillness(); draw()")

        // The line on the report is its first line, and pressing it opens the whole report under it.
        let line = "#lines .round[data-round=a] .answer-line"
        #expect(try await page.text(line) == "Wrote the README")
        #expect(try await page.string("$('\(line)').getAttribute('aria-expanded')") == "false")
        #expect(try await page.bool("!$('#lines .whole')"))
        try await page.press(line)
        #expect(try await page.string("ui.readsWhole") == "a")
        #expect(try await page.string("$('\(line)').getAttribute('aria-expanded')") == "true")
        #expect(try await page.string("$('#lines .round[data-round=a] .whole .prose').innerHTML").contains("It has <b>three</b> parts:"))
        #expect(try await page.number("document.querySelectorAll('#lines .round[data-round=a] .whole li').length") == 3)
        // Open, it is not dimmed with what has ended.
        #expect(try await page.string("getComputedStyle($('#lines .round[data-round=a]')).opacity") == "1")
        // Pressed again, it folds away.
        try await page.press(line)
        #expect(try await page.bool("!$('#lines .whole') && ui.readsWhole === null"))

        // A failure is read whole the same way; opening one closes the other.
        try await page.press(line)
        try await page.press("#lines .round[data-round=b] .answer-line")
        #expect(try await page.text("#lines .round[data-round=b] .whole") == failure)
        #expect(try await page.number("document.querySelectorAll('#lines .whole').length") == 1)

        // An order at work, or one stopped with nothing more to say, keeps a plain line.
        try await page.say(
            .orderChanged(order("c", "Count the tests")),
            .orderChanged(order("c", "Count the tests", .stopped)))
        #expect(try await page.text("#lines .round[data-round=c] .answer") == "Stopped by you.")
        #expect(try await page.bool("!$('#lines .round[data-round=c] .answer-line') && $('#lines .round[data-round=c] .answer p')"))
    }

    /// Read whole and MANTRI's closing question together: an ended order's line opens to the whole of its
    /// word with the question after it, and an answer to talk, already there in full, has no line to press.
    @Test func aWholeWordComesBeforeItsQuestionAndTalkIsReadWholeWithNothingToPress() async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(
            order: order("a", "Copy it here", .reported), delegations: [task("t1", of: "a", "Clone it", .completed)],
            report: Report(id: "r1", orderID: "a", text: goAheadReport, createdAt: start))
        try await page.say(snapshot(orders: [asking]))
        try await page.run("ui.isHeld = true; setStillness(); draw()")

        // Work given out is not talk: its line opens to the whole report, and the question follows that.
        let round = "#lines .round[data-round=a]"
        #expect(try await page.bool("!$('\(round)').classList.contains('talk') && !!$('\(round) .ask.closing')"))
        try await page.press("\(round) .answer-line")
        #expect(try await page.string("ui.readsWhole") == "a")
        #expect(try await page.string("[...$('\(round)').children].map((c) => c.classList[0]).join()") == "asked,says,whole,ask")
        #expect(try await page.string("$('\(round) .whole').textContent").contains("Please confirm this is the right repo."))
        #expect(try await page.everyOneCanBePressed("\(round) .ask.closing"))

        // Talk that ends on a question: the answer is in full, with no line to press and nothing under it to open,
        // and its question still comes after it.
        var talk = order("q", "is that done")
        talk.createdAt = start.addingTimeInterval(60)
        try await page.say(.orderChanged(talk))
        talk.status = .reported
        let answer = "My King, the copy is done, but the review hasn't started yet.\n\nSay \"go\" and ACHARYA will start reviewing the code."
        try await page.say(.reportArrived(Report(id: "r2", orderID: "q", text: answer, createdAt: start)), .orderChanged(talk))
        let said = "#lines .round[data-round=q]"
        #expect(try await page.bool("$('\(said)').classList.contains('talk')"))
        #expect(try await page.bool("!$('\(said) .answer-line') && !$('\(said) .whole') && !$('\(said) [data-action=readWhole]')"))
        #expect(try await page.string("[...$('\(said)').children].map((c) => c.classList[0]).join()") == "asked,says,ask")
        #expect(try await page.text("\(said) .ask.closing .ask-what") == "Say \"go\" and ACHARYA will start reviewing the code.")
        // Even told to read it whole, the talk answer is shown once, as it is.
        try await page.run("ui.readsWhole = 'q'; draw()")
        #expect(try await page.bool("!$('\(said) .whole') && !$('\(said)').classList.contains('reads-whole')"))
        // The order before it, now the older one, still opens to the whole of its word.
        try await page.press("\(round) .answer-line")
        #expect(try await page.bool("!!$('\(round) .whole') && !$('\(round) .ask.closing')"))
    }

    @Test func anOrderThatCameToNothingCanBeGivenAgain() async throws {
        let page = try await OpenPage()
        let failed = OrderRecord(order: order("a", "Mend the build", .failed, failure: "Claude Code stopped answering."))
        let stopped = OrderRecord(order: order("c", "Count the tests", .stopped))
        let reported = OrderRecord(
            order: order("d", "Add a flag", .reported), report: Report(id: "r", orderID: "d", text: "Done.", createdAt: start))
        try await page.say(snapshot(orders: [failed, stopped, reported]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")

        // The thread says why it ended, with a way to give it again, which goes once.
        let again = "#thread-rows [data-action=giveAgain]"
        let ending = "#thread-rows .trow[data-row=\"end:a\"]"
        #expect(try await page.text("\(ending) .msg").hasPrefix("Claude Code stopped answering."))
        #expect(try await page.string("$('\(again)').ariaLabel") == "Give the order again: Mend the build")
        try await page.press(again)
        try await page.waitForCommand(.followUp(orderID: "a", text: "Mend the build"))
        #expect(try await page.bool("!$('\(again)')"))
        #expect(try await page.text("\(ending) .note") == "Given again. MANTRI takes it up as a follow-up.")
        try await page.run("ACTIONS.giveAgain('a'); draw()")
        #expect(await page.court.commands.filter { $0 == .followUp(orderID: "a", text: "Mend the build") }.count == 1)

        // Once the follow-up comes, it is the newest order of the thread, and the offer goes.
        let followUp = Order(
            id: "b", text: "Mend the build", workspacePath: "/work/almanac", status: .running, createdAt: start.addingTimeInterval(60), followUpOf: "a")
        try await page.say(.orderChanged(followUp))
        #expect(try await page.number("document.querySelectorAll('\(again)').length") == 0)
        #expect(try await page.bool("$('#thread-rows .trow[data-row=\"order:b\"]') && !$('\(ending) .note')"))

        // A stopped order can be given again too; an order that reported cannot.
        try await page.run("ACTIONS.openCard('c'); draw()")
        #expect(try await page.bool("$('\(again)')"))
        try await page.run("ACTIONS.openCard('d'); draw()")
        #expect(try await page.bool("!$('\(again)')"))

        // Refused, the order's words come back into the box, and the offer with them.
        try await page.run("ACTIONS.openCard('c'); draw()")
        try await page.press(again)
        try await page.waitForCommand(.followUp(orderID: "c", text: "Count the tests"))
        try await page.say(.replyRefused(orderID: "c", delegationID: nil, text: "Count the tests", reason: "Choose that folder again to follow it up."))
        #expect(try await page.bool("$('\(again)')"))
        #expect(try await page.string("$('#reply-text').value") == "Count the tests")
        #expect(try await page.text("#reply-error") == "Choose that folder again to follow it up.")

        // A failure that came while the King was busy is told above the order box, and given again from there.
        try await page.run("ACTIONS.closeCard(); ui.draft = 'Half an ord'; draw()")
        try await page.say(
            .orderChanged(order("e", "Write the notes")),
            .orderChanged(order("e", "Write the notes", .failed, failure: "Copilot ended without a report (exit code 1).")))
        #expect(try await page.string("ui.unread.join()") == "e")
        try await page.press("#lines [data-action=giveAgain][data-value=e]")
        try await page.waitForCommand(.followUp(orderID: "e", text: "Write the notes"))
        #expect(try await page.string("ui.unread.join()") == "")
    }

    @Test func whenMantriHasGoneQuietOnAnOrderTheThreadSaysItMayHaveLostIt() async throws {
        let page = try await OpenPage()
        let record = OrderRecord(order: order("a", "Build it"))
        let quiet = StallFlag(orderID: "a", delegationID: nil, persona: .mantri, quietSeconds: 180, flaggedAt: start)
        try await page.say(snapshot(orders: [record]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#thread-rows .trow:last-child .who") == "at work")

        try await page.say(.stallsChanged([quiet]))
        #expect(try await page.text("#thread-rows .trow:last-child .who") == "SARATHI")
        #expect(try await page.text("#thread-rows .trow:last-child .msg p").hasPrefix(
            "No word from MANTRI on this order for 180 seconds. It may have lost hold of it. You can wait, or stop the order and give it again."))
        #expect(try await page.bool("$('#thread-rows .trow:last-child').classList.contains('bad')"))
        try await page.press("#thread-rows .trow:last-child [data-action=stopOrder]")
        try await page.waitForCommand(.stopOrder(orderID: "a"))

        // A task gone quiet is told on the task, not here.
        try await page.say(.stallsChanged([StallFlag(orderID: "a", delegationID: "t1", persona: .senapati, quietSeconds: 90, flaggedAt: start)]))
        #expect(try await page.text("#thread-rows .trow:last-child .who") == "at work")
    }
}

// MARK: - What asks the King always has a way to answer, bound to what it asks

/// MANTRI's report on the King's order to copy leads, as it ended (the owner's records, 2026-12-17).
private let goAheadReport = """
    My King, `leads` is now on your machine, but it's in the folder **`leads-repo/`**.

    **Please confirm this is the right repo.** GitHub describes it as notes and lists.

    **Next step:** tell me to go ahead and ACHARYA will review this code as planned.
    """

extension OpenPage {
    /// Whether every one of `selector` has something the King can press now. The selector must find at least one.
    func everyOneCanBePressed(_ selector: String) async throws -> Bool {
        try await bool("(\(WebCourtTestsWords.everyOneCanBePressed))(`\(selector)`)")
    }
}

enum WebCourtTestsWords {
    static let everyOneCanBePressed = """
        (selector) => {
          const all = [...document.querySelectorAll(selector)];
          return all.length > 0 && all.every((el) => !!el.querySelector("button:not([disabled]):not([data-off]), input:not([disabled]), textarea:not([disabled])"));
        }
        """
}

extension WebCourtTests {
    /// The owner's report: the card that rises by itself shows MANTRI's go-ahead question first, with
    /// Type a reply, and what the King writes goes to MANTRI on that very order. No Go ahead is guessed for it.
    @Test func aReportThatEndsOnAQuestionRisesWithThatQuestionAndItsAnswers() async throws {
        let page = try await OpenPage()
        let given = order("a", "Now lets then put that leads project put in local")
        try await page.say(snapshot(orders: [OrderRecord(order: given, delegations: [task("t1", of: "a")])]))
        try await page.run("ui.isHeld = true; setStillness()")
        var ended = given
        ended.status = .reported
        try await page.say(
            .delegationChanged(task("t1", of: "a", "Clone it", .completed, result: "Cloned.")),
            .reportArrived(Report(id: "r1", orderID: "a", text: goAheadReport, createdAt: start)), .orderChanged(ended))

        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.text(".card-top .kind") == "MANTRI asks")
        let asks = try await page.text("#card-ask .ask.closing .ask-what")
        #expect(asks.hasPrefix("Please confirm this is the right repo."))
        #expect(asks.hasSuffix("tell me to go ahead and ACHARYA will review this code as planned."))
        #expect(try await page.string("$('#card-ask .ask.closing').dataset.report") == "r1")
        #expect(try await page.string("[...document.querySelectorAll('#card-ask .ask.closing button')].map((b) => b.textContent).join('|')") == "Type a reply")
        #expect(try await page.everyOneCanBePressed("#card-ask .ask.closing"))
        #expect(try await page.text("#card-foot [data-action=gotIt]") == "Answer later ⌘1")

        // A typed reply still works: Type a reply goes to the box, which answers MANTRI.
        try await page.press("#card-ask [data-action=answerAsk][data-value='a|r1|type']")
        try await waitUntil("the box to take the focus") { try await page.string("document.activeElement.id") == "reply-text" }
        #expect(try await page.string("$('#reply-text').placeholder") == "Answer MANTRI in your own words")
        try await page.run("$('#reply-text').value = 'Not this repo.'; $('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Not this repo."))

        // Typing "Go ahead" works the same way, and the question can still be answered meanwhile.
        try await page.run("$('#reply-text').value = 'Go ahead.'; $('#reply-text').dispatchEvent(new Event('input', {bubbles: true}))")
        try await page.press("#reply-send")
        try await page.waitForCommand(.followUp(orderID: "a", text: "Go ahead."))
        #expect(try await page.everyOneCanBePressed("#card-ask .ask.closing"))

        // Once MANTRI takes it up, the question is answered and leaves the card.
        let followUp = Order(
            id: "b", text: "Go ahead.", workspacePath: "/work/almanac", status: .running, createdAt: start.addingTimeInterval(60), followUpOf: "a")
        try await page.say(.orderChanged(followUp))
        #expect(try await !page.bool("$('#card-ask .ask.closing')"))
    }

    /// Type a reply acts only on the question it was pressed on, never on a newer or older one.
    @Test func typeAReplyActsOnlyOnTheQuestionItWasPressedOn() async throws {
        let page = try await OpenPage()
        let first = OrderRecord(
            order: order("a", "Copy it here", .reported), delegations: [task("t1", of: "a", "Clone it", .completed)],
            report: Report(id: "r1", orderID: "a", text: goAheadReport, createdAt: start))
        try await page.say(snapshot(orders: [first]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.string("$('#card-ask .ask.closing').dataset.report") == "r1")

        // The thread moves on to a newer question before the King presses.
        let later = Order(
            id: "b", text: "Which one?", workspacePath: "/work/almanac", status: .reported, createdAt: start.addingTimeInterval(60), followUpOf: "a")
        try await page.say(
            .orderChanged(later), .reportArrived(Report(id: "r2", orderID: "b", text: "Shall I copy the other one?", createdAt: start)))
        try await page.run("document.activeElement?.blur(); ACTIONS.answerAsk('a|r1|type'); draw()")
        #expect(try await page.text("#notices").contains("That question is no longer the one waiting. Answer the newest one."))
        // The card shows the newer question, bound to its own report, and answers it.
        #expect(try await page.text("#card-ask .ask.closing .ask-what") == "Shall I copy the other one?")
        try await page.press("#card-ask [data-action=answerAsk][data-value='b|r2|type']")
        try await waitUntil("the box to take the focus") { try await page.string("document.activeElement.id") == "reply-text" }
        #expect(await !page.court.commands.contains { if case .followUp = $0 { true } else { false } })
    }

    /// The owner's addition: a plain question in the order box is answered in the talk above it, in
    /// full, and no card rises for it. A question it ends on can be answered there too.
    @Test func aPlainQuestionIsAnsweredInTheTalkAndNoCardRises() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.orderChanged(order("q", "is that done")))
        let answer = "My King, the copy is done, but the review hasn't started yet.\n\nSay \"go\" and ACHARYA will start reviewing the code."
        try await page.say(
            .reportArrived(Report(id: "r", orderID: "q", text: answer, createdAt: start)), .orderChanged(order("q", "is that done", .reported)))

        #expect(try await page.string("ui.card") == "null")
        #expect(try await !page.bool("$('.card')"))
        #expect(try await page.string("ui.unread.join()") == "")
        let talk = try await page.string("[...$('#lines .round.talk .says.talk .prose').children].map((p) => p.textContent).join('|')")
        #expect(talk == "My King, the copy is done, but the review hasn't started yet.|Say \"go\" and ACHARYA will start reviewing the code.")
        #expect(try await page.text("#lines .ask.closing .ask-what") == "Say \"go\" and ACHARYA will start reviewing the code.")
        #expect(try await page.everyOneCanBePressed("#lines .ask.closing"))

        // Type a reply goes to the order box, and what is typed there still goes to MANTRI.
        try await page.press("#lines [data-action=answerAsk][data-value='q|r|type']")
        try await waitUntil("the order box to take the focus") { try await page.string("document.activeElement.id") == "order-text" }
        #expect(try await page.string("[...document.querySelectorAll('#lines .ask.closing button')].map((b) => b.textContent).join('|')") == "Type a reply")
        try await page.run("ui.draft = 'Go ahead.'; giveOrder()")
        try await page.waitForCommand(.issueOrder(text: "Go ahead."))
    }

    /// Work that MANTRI gave out still comes back on its card, and talk answered while a card is
    /// open is said to be ready over it, so it is not missed.
    @Test func onlyTalkStaysInTheTalk() async throws {
        let page = try await OpenPage()
        let other = OrderRecord(
            order: order("o", "Earlier", .reported), report: Report(id: "r0", orderID: "o", text: "Earlier.", createdAt: start))
        try await page.say(snapshot(orders: [other, OrderRecord(order: order("q", "where are we"))]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('o'); draw()")
        try await page.say(
            .reportArrived(Report(id: "r", orderID: "q", text: "We are here.", createdAt: start)),
            .orderChanged(order("q", "where are we", .reported)))
        #expect(try await page.string("ui.card") == "o")
        #expect(try await page.text("#news .says").hasPrefix("The report is ready: where are we"))
    }

    /// The render test: every approval or ask, wherever it is shown, has at least one enabled control,
    /// as does the foot of every card of an order.
    @Test func everyAskAndApprovalHasSomethingToPress() async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(order: order("a", "Install it"), delegations: [task("t1", of: "a"), task("t2", of: "a")])
        let failed = OrderRecord(order: order("f", "Break it", .failed, failure: "It broke."), delegations: [task("t3", of: "f", "Break it", .failed)])
        let reported = OrderRecord(
            order: order("r", "Copy it", .reported), delegations: [task("t4", of: "r", "Clone it", .completed)],
            report: Report(id: "rr", orderID: "r", text: goAheadReport, createdAt: start))
        let plain = OrderRecord(
            order: order("p", "Plain", .reported), delegations: [task("t5", of: "p", "Do it", .completed)],
            report: Report(id: "rp", orderID: "p", text: "Done.", createdAt: start))
        let done = OrderRecord(
            order: order("m", "Greet", .reported), delegations: [task("t6", of: "m", "Write the greeting", .completed, result: "Wrote it.")])
        let merge = WaitingMerge(
            delegationID: "t6", orderID: "m", persona: .senapati, summary: "Write the greeting", orderText: "Greet", why: "Added it.",
            workspacePath: "/work/almanac", branch: "mantri/task-t6", commit: "abc1234", files: [], checked: [], createdAt: start)
        try await page.say(
            snapshot(orders: [asking, failed, reported, plain, done], asksBeforeMerging: true, merges: [merge]),
            .githubChanged(signedIn), .questionChanged(choice("q1", of: "a", task: "t1")), .questionChanged(plan("q2", of: "a", task: "t2")))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.closeCard(); draw()")

        // GitHub actions above the order box, waiting and running.
        try await page.say(.githubActionChanged(githubAction("g1")), .githubActionChanged(githubAction("g2", .running)))
        #expect(try await page.everyOneCanBePressed("#lines .ask"))
        #expect(try await page.everyOneCanBePressed("#lines .waiting"))

        // The order's card: both questions and both actions, before and after an answer is sent.
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.everyOneCanBePressed("#card-ask .decision"))
        #expect(try await page.everyOneCanBePressed("#card-asks .ask"))
        try await page.run("CARD_ACTIONS.pickOption('q1|1|0'); sendChoices(openQuestions().find((q) => q.id === 'q1')); draw()")
        #expect(try await page.bool("$('#card-ask [data-action=sendAnswer]').hasAttribute('data-off')"))
        try await page.press("#card-ask [data-action=judgePlan][data-value='q2|approve']")
        #expect(try await page.everyOneCanBePressed("#card-ask .decision"))
        #expect(try await page.everyOneCanBePressed("#card-foot"))

        // Every ended order's card can be answered or put down, whatever brought it.
        for id in ["r", "p", "f"] {
            try await page.run("ACTIONS.closeCard(); ACTIONS.openCard('\(id)'); draw()")
            #expect(try await page.canUse("$('#card-foot [data-action=gotIt]')"), "card \(id)")
        }
        try await page.run("ACTIONS.closeCard(); ACTIONS.openCard('r'); draw()")
        #expect(try await page.everyOneCanBePressed("#card-ask .ask.closing"))

        // Held work waiting to be merged.
        try await page.run("ACTIONS.closeCard(); ACTIONS.openMerge('t6'); draw()")
        #expect(try await page.everyOneCanBePressed("#card-foot"))
    }

    /// A question read from MANTRI's report never gets a guessed Go ahead or No, whatever its form, on the card
    /// and in the talk: only Type a reply. A pressed "yes" sends nothing.
    @Test(arguments: [
        "Two repos match.\n\nWhich one should ACHARYA review, leads or web?",
        "It is cloned.\n\nShall I start the review?",
        "It is cloned.\n\nMay I ask which branch you would like me to use?",
        "It is cloned.\n\nPlease confirm the branch you want me to use.",
    ])
    func aQuestionReadFromAReportHasOnlyTypeAReply(text: String) async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(
            order: order("a", "Copy it here", .reported), delegations: [task("t1", of: "a", "Clone it", .completed)],
            report: Report(id: "r1", orderID: "a", text: text, createdAt: start))
        try await page.say(snapshot(orders: [asking]))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        #expect(try await page.text("#card-ask .ask.closing .ask-what") == text.components(separatedBy: "\n\n").last)
        #expect(try await page.string("[...document.querySelectorAll('#card-ask .ask.closing button')].map((b) => b.textContent).join('|')") == "Type a reply")
        #expect(try await page.everyOneCanBePressed("#card-ask .ask.closing"))
        try await page.run("ACTIONS.answerAsk('a|r1|yes'); draw()")
        #expect(await !page.court.commands.contains { if case .followUp = $0 { true } else { false } })

        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.string("[...document.querySelectorAll('#lines .ask.closing button')].map((b) => b.textContent).join('|')") == "Type a reply")
        try await page.press("#lines [data-action=answerAsk][data-value='a|r1|type']")
        try await waitUntil("the order box to take the focus") { try await page.string("document.activeElement.id") == "order-text" }
    }

    /// A court member's ask is where quick answers come from: every option it gives, such as Go ahead and
    /// Not this repo, is a button the King can press, and pressing one and sending answers that very question.
    @Test func anAsksOptionsAreAlwaysButtonsToPress() async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(order: order("a", "Put leads in local"), delegations: [task("t1", of: "a", by: .acharya, "Review it")])
        let items = [
            QuestionItem(
                prompt: "Is acme/leads the repo you meant? GitHub calls it a notes tool.",
                options: [QuestionOption(label: "Go ahead", isRecommended: true), QuestionOption(label: "Not this repo")])
        ]
        try await page.say(snapshot(orders: [asking]), .questionChanged(choice("q1", of: "a", task: "t1", by: .acharya, "The right repo?", items: items)))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")
        let tiles = "[...document.querySelectorAll('#card-ask .decision [data-action=pickOption]')]"
        #expect(try await page.string("\(tiles).map((b) => b.querySelector('b').textContent).join('|')") == "Go ahead|Not this repo")
        #expect(try await page.bool("\(tiles).every((b) => !b.disabled && !b.hasAttribute('data-off'))"))
        #expect(try await page.everyOneCanBePressed("#card-ask .decision"))
        try await page.press("#card-ask [data-action=pickOption][data-value='q1|0|1']")
        try await page.press("#card-ask [data-action=sendAnswer]")
        try await page.waitForCommand(.answerQuestion(questionID: "q1", choices: [QuestionChoice(option: 1)], verdict: nil, note: nil))
    }

    /// MANTRI's answer to a reply the King gave in the talk is talk too: it stays above the order box and
    /// no card rises for it, while it gives out no work. Work given out on such a reply still rises.
    @Test func aReplyGivenInTheTalkIsAnsweredInTheTalk() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(.orderChanged(order("q", "is that done")))
        try await page.say(
            .reportArrived(Report(id: "r", orderID: "q", text: "Not yet.\n\nShall I start the review?", createdAt: start)),
            .orderChanged(order("q", "is that done", .reported)))
        #expect(try await page.string("ui.card") == "null")
        // The King's reply on that order, as it comes back from the court.
        var reply = Order(
            id: "f", text: "No, don't go ahead.", workspacePath: "/work/almanac", status: .running, createdAt: start.addingTimeInterval(60), followUpOf: "q")
        try await page.say(.orderChanged(reply))
        reply.status = .reported
        try await page.say(.reportArrived(Report(id: "rf", orderID: "f", text: "Understood, I will leave it.", createdAt: start)), .orderChanged(reply))
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("ui.unread.join()") == "")
        #expect(try await page.text("#lines .round.talk .says.talk .prose") == "Understood, I will leave it.")

        // A reply on which MANTRI gives out work is no longer talk: its card rises.
        var work = Order(
            id: "w", text: "Go ahead.", workspacePath: "/work/almanac", status: .running, createdAt: start.addingTimeInterval(120), followUpOf: "f")
        try await page.say(.orderChanged(work), .delegationChanged(task("t1", of: "w", "Review it")))
        work.status = .reported
        try await page.say(
            .delegationChanged(task("t1", of: "w", "Review it", .completed, result: "Reviewed.")),
            .reportArrived(Report(id: "rw", orderID: "w", text: "Reviewed.", createdAt: start)), .orderChanged(work))
        #expect(try await page.string("ui.card") == "w")
    }

    /// After Answer later, the question still waits above the order box with Type a reply, even while a later
    /// order is at work, and the list of what waits calls it a question, not a note.
    @Test func notNowLeavesTheQuestionAboveTheOrderBox() async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(
            order: order("a", "Copy it here", .reported), delegations: [task("t1", of: "a", "Clone it", .completed)],
            report: Report(id: "r1", orderID: "a", text: goAheadReport, createdAt: start))
        var laterOrder = order("b", "Write the README")
        laterOrder.createdAt = start.addingTimeInterval(60)
        let later = OrderRecord(order: laterOrder, delegations: [task("t2", of: "b", "Write it")])
        try await page.say(snapshot(orders: [asking, later]))
        try await page.run("ui.isHeld = true; setStillness(); ui.unread = ['a']; draw()")
        #expect(try await page.string("waitingItems().find((i) => i.orderID === 'a').pill") == "MANTRI asks")

        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-foot [data-action=gotIt]")
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("$('#lines .ask.closing').dataset.report") == "r1")
        try await page.press("#lines [data-action=answerAsk][data-value='a|r1|type']")
        try await waitUntil("the order box to take the focus") { try await page.string("document.activeElement.id") == "order-text" }
    }

    /// After Answer later, the question stays above the order box however many later orders are at work or
    /// waiting for MANTRI: it is shown right after the order MANTRI is on, not after all of them.
    @Test(arguments: [false, true])
    func notNowKeepsTheQuestionInSightBesideTwoLaterOrders(isLastWaiting: Bool) async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(
            order: order("a", "Copy it here", .reported), delegations: [task("t1", of: "a", "Clone it", .completed)],
            report: Report(id: "r1", orderID: "a", text: goAheadReport, createdAt: start))
        var b = order("b", "Write the README")
        b.createdAt = start.addingTimeInterval(60)
        var c = order("c", "Fix the tests")
        c.createdAt = start.addingTimeInterval(120)
        let later = OrderRecord(order: b, delegations: [task("t2", of: "b", "Write it")])
        let latest = OrderRecord(order: c, delegations: isLastWaiting ? [] : [task("t3", of: "c", "Fix them")])
        try await page.say(snapshot(orders: [asking, later, latest], waiting: isLastWaiting ? ["c"] : []))
        try await page.run("ui.isHeld = true; setStillness(); ui.unread = ['a']; draw()")
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-foot [data-action=gotIt]")
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("$('#lines .ask.closing')?.dataset.report") == "r1")
    }

    /// An ask that cannot show its buttons fails where it can be seen, with a way on, and never as an empty card.
    @Test func anAskThatCannotShowItsButtonsSaysSoWithAWayOn() async throws {
        let page = try await OpenPage()
        let asking = OrderRecord(order: order("a", "Install it"), delegations: [task("t1", of: "a")])
        try await page.say(snapshot(orders: [asking]), .questionChanged(choice("q1", of: "a", task: "t1")))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('a'); draw()")

        // A question whose card cannot be drawn.
        try await page.run("const real = choiceCard; choiceCard = () => { throw new Error('no options'); }; draw(); window.realChoiceCard = real")
        #expect(try await page.text("#card-ask .ask.broken").hasPrefix("This could not show its buttons: no options"))
        #expect(try await page.canUse("$('#card-ask .ask.broken [data-action=closeCard]')"))
        #expect(try await page.text("#card-foot").contains("Stop order"))

        // A question drawn with nothing on it that can be pressed.
        try await page.run("choiceCard = () => '<section class=\"decision\"><p>Nothing here</p><button disabled>Send</button></section>'; draw()")
        #expect(try await page.text("#card-ask .ask.broken").hasPrefix("This could not show its buttons: nothing on it can be pressed now"))
        try await page.run("choiceCard = window.realChoiceCard; draw()")
        #expect(try await !page.bool("$('#card-ask .ask.broken')"))
    }
}

// MARK: - The chronicle and the view switch

extension OpenPage {
    /// ⌃⌘ and a digit: the view switch's keys.
    func controlCommand(_ digit: Int) async throws {
        try await run(
            "document.dispatchEvent(new KeyboardEvent('keydown', {key: '\(digit)', code: 'Digit\(digit)', metaKey: true, ctrlKey: true, bubbles: true, cancelable: true}))"
        )
    }
    /// The entries the chronicle shows, by id, in the order it shows them.
    func chronicleRows() async throws -> String {
        try await string("[...document.querySelectorAll('#card-chronicle .chron-row')].map((r) => r.dataset.row).join(' ')")
    }
}

extension WebCourtTests {
    @Test func theChronicleReadsAnOrdersWholeExchangeInFullByDay() async throws {
        let page = try await OpenPage()
        let long = String(repeating: "Use the long flag, and keep the old one working. ", count: 6).trimmingCharacters(in: .whitespaces)
        let answered = choice(
            "q1", of: "a", task: "t1", "How to install", .answered,
            answer: QuestionAnswer(choices: [QuestionChoice(option: 1), QuestionChoice(option: 0)], answeredAt: start.addingTimeInterval(60)))
        let report = "The flag is in.\n\nEvery test of it passes, and the README says how to use it."
        var first = OrderRecord(
            order: order("a", "Build it", .reported), delegations: [task("t1", of: "a", "Add the flag", .completed, result: "Added.")],
            report: Report(id: "r1", orderID: "a", text: report, createdAt: start.addingTimeInterval(120)), questions: [answered])
        first.activity = [
            Activity(id: "told1", orderID: "a", persona: .senapati, delegationID: "t1", kind: .told, text: long, at: start.addingTimeInterval(40))
        ]
        let nextDay = start.addingTimeInterval(86_400)
        let next = OrderRecord(
            order: Order(
                id: "b", text: "Now the notes", workspacePath: "/work/almanac", status: .reported, createdAt: nextDay, followUpOf: "a"),
            report: Report(id: "r2", orderID: "b", text: "The notes are written.", createdAt: nextDay.addingTimeInterval(30)))
        try await page.say(snapshot(orders: [first, next]))
        try await openLoaded(first, on: page)
        try await page.waitForCommand(.loadOrder(orderID: "b"))
        try await page.say(.orderLoaded(next))

        // On the card, the proceedings point to the report and cut a long word short.
        #expect(try await page.string("currentView()") == "card")
        #expect(try await page.text("#thread-rows [data-row='report:a'] .msg") == "MANTRI reported. The report is on this card.")
        #expect(try await page.bool("$('#thread-rows [data-row=told1] [data-action=toggleRow]')"))
        #expect(try await page.string("$('#bar-right [data-value=card]').getAttribute('aria-pressed')") == "true")

        // The switch in the bar turns the card into its chronicle, in place of the report and the proceedings.
        try await page.press("#bar-right [data-action=showView][data-value=chronicle]")
        #expect(try await page.string("currentView()") == "chronicle")
        #expect(try await page.canUse("$('#card-chronicle')"))
        #expect(try await page.bool("!$('#card-scroll').checkVisibility() && !$('#card-thread').checkVisibility()"))
        #expect(try await page.string("$('#bar-right [data-value=chronicle]').getAttribute('aria-pressed')") == "true")
        #expect(try await page.string("$('#bar-right [data-value=card]').getAttribute('aria-pressed')") == "false")

        // Every entry, by day: the order, the work, the decision and its answer, the report in full, then the next day's follow-up.
        #expect(try await page.number("document.querySelectorAll('#card-chronicle .chron-day').length") == 2)
        let days = try await page.string("[...document.querySelectorAll('#card-chronicle .chron-day h3')].map((h) => h.textContent).join('|')")
        let named = try await page.string("[dayName(toDate(\(start.timeIntervalSinceReferenceDate))), dayName(toDate(\(nextDay.timeIntervalSinceReferenceDate)))].join('|')")
        #expect(days == named)
        #expect(
            try await page.chronicleRows()
                == "order:a given:t1 result:t1 asked:q1 told1 answered:q1 report:a order:b report:b")
        #expect(try await page.text("#card-chronicle [data-row='report:a'] .who") == "MANTRI")
        #expect(try await page.text("#card-chronicle [data-row='report:a'] .prose p:last-child") == "Every test of it passes, and the README says how to use it.")
        // Nothing is cut short, so nothing needs opening.
        #expect(try await page.text("#card-chronicle [data-row=told1] .to") == "to SENAPATI")
        #expect(try await page.text("#card-chronicle [data-row=told1] .msg p") == long)
        #expect(try await page.bool("!$('#card-chronicle [data-action=toggleRow]') && !$('#card-chronicle .cut')"))
        #expect(try await page.text("#card-chronicle [data-row='answered:q1'] .who") == "King")

        // Only the decisions, and back to every entry.
        #expect(try await page.text("#card-chronicle [data-action=toggleDecisionsOnly]") == "Only your decisions 1")
        try await page.press("#card-chronicle [data-action=toggleDecisionsOnly]")
        #expect(try await page.chronicleRows() == "asked:q1 answered:q1")
        #expect(try await page.string("$('#card-chronicle [data-action=toggleDecisionsOnly]').getAttribute('aria-pressed')") == "true")
        try await page.press("#card-chronicle [data-action=toggleDecisionsOnly]")
        #expect(try await page.number("document.querySelectorAll('#card-chronicle .chron-row').length") == 9)

        // ⌃⌘2 is the card again, with its proceedings; ⌃⌘3 the chronicle.
        try await page.controlCommand(2)
        #expect(try await page.string("currentView()") == "card")
        #expect(try await page.bool("$('#card-thread').checkVisibility() && $('#card-scroll').checkVisibility() && !$('#card-chronicle').checkVisibility()"))
        try await page.controlCommand(3)
        #expect(try await page.string("currentView()") == "chronicle")

        // Escape goes back to the list, and a card opened after that is a card.
        try await page.press(key: "Escape")
        #expect(try await page.string("currentView()") == "list")
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.string("currentView()") == "card")

        // With no card open and nothing waiting, the chronicle opens the newest order's thread from its start.
        try await page.controlCommand(1)
        try await page.controlCommand(3)
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("currentView()") == "chronicle")
    }

    @Test func theViewSwitchGoesBetweenTheListTheCardAndTheChronicleWithKeys() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        // With no order on record there is no card to show: only the list.
        #expect(try await page.string("$('#bar-right [data-value=list]').getAttribute('aria-pressed')") == "true")
        #expect(try await page.string("$('#bar-right [data-value=chronicle]').getAttribute('aria-disabled')") == "true")
        try await page.controlCommand(3)
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("COMMANDS.find((c) => c.id === 'view-chronicle').why()") == "There is no order to show yet.")

        // A decision waits on the King, on an order at work; another order has ended.
        // The newest order is not the one that asks, so the stack, not the newest, decides what opens.
        var given = order("a", "Build it")
        given.createdAt = start.addingTimeInterval(-60)
        let asking = OrderRecord(order: given, delegations: [task("t1", of: "a", "Add the flag")], questions: [choice("q1", of: "a", task: "t1")])
        let newest = OrderRecord(order: order("b", "Write the notes", .reported), report: Report(id: "r", orderID: "b", text: "Written.", createdAt: start))
        try await page.say(snapshot(orders: [asking, newest]))
        try await page.run("ui.isHeld = true; setStillness(); draw()")
        #expect(try await page.string("ui.card") == "null")

        // ⌃⌘3 opens the first card of the stack as its chronicle; what it asks is one press from the card.
        try await page.controlCommand(3)
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("currentView()") == "chronicle")
        #expect(try await page.text("#card-chronicle .chron-waits") == "1 decision awaits your word on the card. Answer on the card (⌃⌘2)")
        try await page.press("#card-chronicle .chron-waits [data-action=showView]")
        #expect(try await page.string("currentView()") == "card")
        #expect(try await page.canUse("$('#card-ask .decision')"))

        // ⌃⌘1 is the list: the card is put away.
        try await page.controlCommand(1)
        #expect(try await page.string("ui.card") == "null")
        #expect(try await page.string("currentView()") == "list")
        // ⌃⌘2 brings the first card of the stack back.
        try await page.controlCommand(2)
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("currentView()") == "card")

        // A task's work opened from the chronicle is shown on the card; back from it, the chronicle again.
        try await page.controlCommand(3)
        try await page.press("#card-chronicle [data-action=openTask]")
        #expect(try await page.string("currentView()") == "card")
        #expect(try await page.bool("$('#card-body .session')?.checkVisibility()"))
        try await page.press("#card-body [data-action=closeTask]")
        #expect(try await page.string("currentView()") == "chronicle")

        // The command search knows the three, with their keys.
        #expect(
            try await page.string("['view-list', 'view-card', 'view-chronicle'].map((id) => COMMANDS.find((c) => c.id === id)).map((c) => `${c.name()} ${c.keys}`).join('|')")
                == "Show the list ⌃⌘1|Show the card ⌃⌘2|Read the chronicle ⌃⌘3")
        try await page.run("COMMANDS.find((c) => c.id === 'view-list').run(); draw()")
        #expect(try await page.string("currentView()") == "list")
    }
}

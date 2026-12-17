import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// A court that remembers what it was asked and says what it is told to say.
private actor PretendCourt: CourtClient {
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

/// The window's page as it runs in the app: the shipped files, in a web
/// view, fed with real court events. The page is drawn on request, because a
/// web view that is not on a screen draws nothing by itself.
@MainActor
private final class OpenPage {
    let court = PretendCourt()
    let web: WebCourt
    private(set) var copied: [String] = []
    private(set) var opened: [URL] = []

    init() async throws {
        var copy: (String) -> Void = { _ in }
        var open: (URL) -> Void = { _ in }
        web = WebCourt(client: court, copyText: { copy($0) }, openURL: { open($0) })
        copy = { [unowned self] in copied.append($0) }
        open = { [unowned self] in opened.append($0) }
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
}

private struct Late: Error, CustomStringConvertible {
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
private func waitUntil(_ what: String, _ isSo: () async throws -> Bool) async throws {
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
    kept: [KeptWorktree] = [], personas: [PersonaState] = []
) -> CourtEvent {
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle.filter { state in !personas.contains { $0.persona == state.persona } } + personas,
            readiness: readiness, backends: backends, backendChoice: choice, workspacePath: folder, orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: waiting, stalls: stalls,
            keptWorktrees: kept))
}

private let kept = KeptWorktree(
    delegationID: "t9", orderID: "a", persona: .senapati, summary: "Write a README", status: .stopped, path: "/kept/t9",
    branch: "mantri/task-t9", endedAt: start)

// MARK: - Tests

@Suite(.serialized) @MainActor struct WebCourtTests {
    @Test func itAsksForTheCourtOnceAndShowsWhatItHears() async throws {
        let page = try await OpenPage()
        try await page.waitForCommand(.checkBackends)
        #expect(await page.court.commands == [.refresh, .checkBackends])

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
            .personaChanged(PersonaState(persona: .mantri, status: .working, detail: "Considering the order", since: start)))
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
    }

    @Test func aReportWaitsQuietlyWhileTheKingIsWriting() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(orders: [OrderRecord(order: order("a", "First"))]))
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
        try await expectUsable([.tools, .commandSearch])
        try await page.say(snapshot(kept: [kept]))
        try await expectUsable([.tools, .commandSearch, .newOrder, .chooseFolder, .keptFolders])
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
        try await expectUsable([.tools, .commandSearch, .newOrder, .stopOrder])
        try await page.say(.orderChanged(order("b", "Second")))
        try await expectUsable([.tools, .commandSearch, .newOrder])
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await expectUsable([.tools, .commandSearch, .newOrder, .stopOrder])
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
        var round: [String] = []
        for _ in 0..<17 {
            try await press(tab.0, tab.1)
            round.append(try await focused())
        }
        #expect(
            round == [
                "activity/toggleActivity:", "orders/openPage:orders", "orders/toggleOrders:", "/", "bar-left/chooseFolder:", "bar-right/findCommand:",
                "bar-right/hold:", "bar-right/openPage:folder", "bodies/showDetails:mantri", "bodies/showDetails:acharya", "bodies/showDetails:sarathi",
                "bodies/showDetails:t1", "bodies/showDetails:doot", "lines/stopOrder:a", "lines/openCard:a", "order-box/order-text",
                "activity/toggleActivity:",
            ])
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
        ("[site](https://a.b/c?d=1&e) ", "<p><a href=\"https://a.b/c?d=1&amp;e\" title=\"https://a.b/c?d=1&amp;e\">site</a> </p>"),
        ("[no](javascript:alert(1)) [no](file:///etc)", "<p>[no](javascript:alert(1)) [no](file:///etc)</p>"),
    ])
    func markdownIsDrawnByTheSameRulesAsTodaysWindow(text: String, html: String) async throws {
        let page = try await OpenPage()
        let drawn = try await page.web.webView.callAsyncJavaScript("return markdown(text)", arguments: ["text": text], contentWorld: .page)
        #expect(drawn as? String == html)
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

    @Test func thePageUsesTheMacsOwnClock() async throws {
        let page = try await OpenPage()
        #expect(try await page.string("LOCALE") == WebCourt.locale)
        let cycle = try await page.string("new Intl.DateTimeFormat(LOCALE, {hour: 'numeric'}).resolvedOptions().hourCycle")
        #expect(WebCourt.locale.hasSuffix(cycle))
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
            Array(rows.prefix(9)) == [
                "New order | ⌘N | ",
                "Stop order | ⌘. | ",
                "Copy report | ⇧⌘C | No card is open. Open an order's card first.",
                "Choose folder… | ⌘O | The working folder cannot change while an order is running.",
                "Kept folders… | ⇧⌘K | No task folder is kept aside.",
                "Show the Activity panel | ⌥⌘1 | ",
                "Show the Orders panel | ⌥⌘2 | ",
                "Let the court move |  | ",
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
}

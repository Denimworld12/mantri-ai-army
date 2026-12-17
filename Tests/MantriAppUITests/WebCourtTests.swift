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

/// The new window's page as it runs in the app: the shipped files, in a web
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
        try await expectUsable([.tools])
        try await page.say(snapshot(kept: [kept]))
        try await expectUsable([.tools, .newOrder, .chooseFolder, .keptFolders])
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
        try await expectUsable([.tools, .newOrder, .stopOrder])
        try await page.say(.orderChanged(order("b", "Second")))
        try await expectUsable([.tools, .newOrder])
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await expectUsable([.tools, .newOrder, .stopOrder])
        page.web.perform(.stopOrder)
        try await page.waitForCommand(.stopOrder(orderID: "a"))
        #expect(await !page.court.commands.contains(.stopOrder(orderID: "b")))

        page.web.perform(.newOrder)
        try await waitUntil("the order box") { try await page.string("document.activeElement.id") == "order-text" }
        page.web.perform(.tools)
        try await waitUntil("the tools") { try await page.string("ui.page") == "tools" }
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
}

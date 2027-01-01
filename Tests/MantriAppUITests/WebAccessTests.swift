import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The window without a mouse and without colour: every fact shown on hover is
/// reached by Tab and read out, the focus ring is never cut off, Escape closes
/// the thing in front first, and every state has a shape as well as a colour.
/// Keys are pressed as the Mac sends them, into a web view in a window.

// MARK: - A court with an order in every state

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date(timeIntervalSince1970: 1_790_000_000)

private func anOrder(_ id: String, _ text: String, _ status: OrderStatus, failure: String? = nil) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: given, failure: failure)
}

private func aTask(_ id: String, of orderID: String, _ status: DelegationStatus, by persona: PersonaID = .senapati) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: persona, summary: "Add the flag \(id)", brief: "Do it well.", status: status,
        result: status == .completed ? "Done, see [the notes](https://example.com/notes)." : nil, branch: "mantri/task-\(id)",
        outcome: nil, startedAt: given)
}

/// Orders at work, waiting, reported, failed and stopped, and older ones enough to scroll; with activity, notices and a kept folder.
/// `olderAt` dates the older orders: the orders panel shows ended orders of the last 7 days only.
private func everyState(older: Int = 0, failed: String? = nil, olderAt: Date = given) -> CourtEvent {
    let members = [
        PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
        PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
        PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
        PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
        PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
    ]
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "In the Terminal, run: CLAUDE_CONFIG_DIR=~/.claude-work claude")
    let long = String(repeating: "A line of the report that goes on for a while. ", count: 6)
    let report = (["# Done", "See [the change](https://example.com/change) and <https://example.com/>."] + Array(repeating: long, count: 12))
        .joined(separator: "\n\n")
    let lines = (0..<30).map { i in
        Activity(id: "l\(i)", orderID: "a", persona: .senapati, kind: .said, text: i % 3 == 0 ? long : "Line \(i)", at: given)
    }
    let orders =
        (0..<older).map {
            var old = anOrder("old\($0)", "An older order \($0)", "old\($0)" == failed ? .failed : .reported)
            old.createdAt = olderAt
            return OrderRecord(order: old)
        } + [
            OrderRecord(
                order: anOrder("b", "Write the README", .reported), delegations: [aTask("t2", of: "b", .completed, by: .acharya)],
                report: Report(id: "r", orderID: "b", text: report, createdAt: given)),
            OrderRecord(order: anOrder("c", "Fix the build", .failed, failure: "The tool stopped answering.")),
            OrderRecord(order: anOrder("d", "Tidy the tests", .stopped)),
            OrderRecord(order: anOrder("a", "Add a flag", .running), delegations: [aTask("t1", of: "a", .running)], activity: lines),
            OrderRecord(order: anOrder("w", "Then rename it", .running)),
        ]
    let kept = KeptWorktree(
        delegationID: "t9", orderID: "d", persona: .senapati, summary: "Tidy the tests", status: .stopped, path: "/kept/t9",
        branch: "mantri/task-t9", endedAt: given)
    let personas = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: personas, readiness: ready, backends: [tool], backendChoice: BackendChoice(),
            workspacePath: "/work/almanac", orders: orders, runningOrderIDs: ["a", "w"], waitingOrderIDs: ["w"], stalls: [],
            keptWorktrees: [kept]))
}

// MARK: - Real keys, and what the page can say of itself

/// The page in a window of its own, so that keys reach it as the Mac sends them.
@MainActor
private final class Keys {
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
    func tab(backwards: Bool = false) async throws { try await press("\t", 48, backwards ? .shift : []) }
    func escape() async throws { try await press("\u{1b}", 53) }

    /// The part of the window the focus is in, and what has it there.
    func focused() async throws -> String {
        try await page.string(
            "(document.activeElement.parentElement?.closest('[id]')?.id ?? '') + '/' + (document.activeElement.dataset.key || document.activeElement.id)")
    }
}

/// Checks the page can run on itself. Each returns an empty string when all is well, or the problems, one to a line.
private let checks = """
    const normal = (text) => text.replace(/\\s+/g, " ").trim().toLowerCase();
    const nameOfElement = (el) =>
      (el.parentElement?.closest("[id]")?.id ?? "") + "/" + (el.dataset.key || el.id || `${el.tagName} ${[...document.querySelectorAll(el.tagName)].indexOf(el)}`);
    window.where = () => nameOfElement(document.activeElement);

    // A window that is not in front, as this one is not, shows no focus: :focus and :focus-visible match
    // nothing. Each of their rules is copied for [data-focused], which the check puts on what has the focus.
    for (const sheet of document.styleSheets) {
      for (let i = sheet.cssRules.length - 1; i >= 0; i--) {
        const rule = sheet.cssRules[i];
        if (rule instanceof CSSStyleRule && /:focus(?!-within)/.test(rule.selectorText)) {
          sheet.insertRule(rule.cssText.replace(/:focus-visible|:focus(?![-\\w])/g, "[data-focused]"), i + 1);
        }
      }
    }

    /** Every fact shown on hover is on something Tab reaches, or in a long list Tab reaches whose arrow keys
        reach it (access.js, data-roves), and its name or its words say it too. */
    const isRoved = (el) => {
      const list = el.closest("[data-roves]");
      return !!list && list.tabIndex >= 0 && el.matches(list.dataset.roves);
    };
    window.tipProblems = () => {
      const problems = [...document.querySelectorAll("#app [title]")].map((el) => `${nameOfElement(el)}: a title, which only a pointer finds`);
      for (const el of document.querySelectorAll("#app [data-tip]")) {
        if (!el.checkVisibility({ visibilityProperty: true, opacityProperty: true }) || el.closest("[inert]")) continue;
        if ((el.tabIndex < 0 && !isRoved(el)) || el.disabled) problems.push(`${nameOfElement(el)}: Tab does not reach it`);
        const said = normal(el.getAttribute("aria-label") || el.textContent);
        for (const line of el.dataset.tip.split("\\n")) if (!said.includes(normal(line))) problems.push(`${nameOfElement(el)}: "${line}" is not read out`);
      }
      return problems.join("\\n");
    };

    /** The focused control shows a ring, and nothing it is inside cuts the ring off. */
    window.ringProblem = () => {
      const el = document.activeElement;
      if (!el || el === document.body) return "";
      const name = nameOfElement(el);
      for (const before of document.querySelectorAll("[data-focused]")) before.removeAttribute("data-focused");
      el.setAttribute("data-focused", "");
      // A member is ringed by corners of its own, and the order box by its edge.
      if (el.matches(".body")) return /7cd9ff/i.test(getComputedStyle(el, "::before").getPropertyValue("--b")) ? "" : `${name}: no corners`;
      if (el.id === "order-text") return getComputedStyle($("#order-box")).borderTopColor === "rgb(124, 217, 255)" ? "" : `${name}: the box is not lit`;
      // A card's reply box, beside its thread, the same way.
      if (el.id === "reply-text") return getComputedStyle($("#reply-field")).borderTopColor === "rgb(124, 217, 255)" ? "" : `${name}: the box is not lit`;
      const style = getComputedStyle(el);
      if (style.outlineStyle === "none" || parseFloat(style.outlineWidth) < 2) return `${name}: no ring`;
      const reach = parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth);
      const box = el.getBoundingClientRect();
      const ring = { left: box.left - reach, top: box.top - reach, right: box.right + reach, bottom: box.bottom + reach };
      for (let around = el.parentElement; around; around = around.parentElement) {
        const s = getComputedStyle(around);
        const cuts = s.overflowX !== "visible" || s.overflowY !== "visible" || /paint|content|strict/.test(s.contain) || s.contentVisibility === "auto";
        if (!cuts) continue;
        const outer = around.getBoundingClientRect();
        const left = outer.left + around.clientLeft;
        const top = outer.top + around.clientTop;
        const right = left + (around === document.documentElement ? innerWidth : around.clientWidth);
        const bottom = top + (around === document.documentElement ? innerHeight : around.clientHeight);
        if (ring.left < left - 0.5 || ring.top < top - 0.5 || ring.right > right + 0.5 || ring.bottom > bottom + 0.5) {
          const at = [ring.left, ring.top, ring.right, ring.bottom].map(Math.round).join(" ");
          return `${name}: its ring (${at}) is cut off by ${around.id || around.className || around.tagName} (${[left, top, right, bottom].map(Math.round).join(" ")})`;
        }
      }
      return "";
    };
    """

// MARK: - Tests

extension WebCourtTests {
    @Test func everyFactShownOnHoverIsReachedByTabAndReadOut() async throws {
        let page = try await OpenPage()
        try await page.say(everyState(older: 32))
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.run(checks)
        let steps = [
            "ACTIONS.toggleActivity(); ACTIONS.toggleOrders()", "ACTIONS.openCard('b')", "ACTIONS.openCard('c')", "ACTIONS.openCard('a')",
            "ACTIONS.openPage('folder')", "ACTIONS.openPage('tools')", "ACTIONS.openPage('accounts')", "ACTIONS.openPage('kept')",
            "ACTIONS.openPage('orders')", "ACTIONS.openPage('keyboard')", "ACTIONS.closePage(); ACTIONS.closeCard(); ui.draft = 'Rename it'",
        ]
        for step in steps {
            try await page.run("\(step); draw()")
            let problems = try await page.string("tipProblems()")
            #expect(problems == "", "after \(step)")
        }
        // Facts that were there: a busy folder says why it cannot change, a row its whole order and when it was given.
        #expect(try await page.string("$('#bar-left button').dataset.tip") == "The working folder cannot change while an order is running.")
        // (The Orders panel lists orders under way and those ended in the last week; these ended long ago, so take one under way.)
        // A row says them in its summary (record.js), which is its description, and which its focus brings.
        try await page.run("withKey('openCard:a', $('#orders')).focus()")
        #expect(try await page.string("withKey('openCard:a', $('#orders')).getAttribute('aria-describedby')") == "row-facts")
        #expect(try await page.text("#row-facts dd") == "Add a flag")
        #expect(try await page.text("#row-facts dl").contains("Given\(try await page.string("exactTime(new Date(\(given.timeIntervalSince1970 * 1000)))"))"))
    }

    @Test func aFactComesWithTheKeyboardsFocusAndEscapePutsItAwayFirst() async throws {
        let page = try await OpenPage()
        try await page.say(everyState())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.openCard('b'); draw()")
        let keys = try Keys(page)
        defer { keys.close() }
        let tip = "($('#tip') && !$('#tip').hidden ? $('#tip').textContent : '')"

        // Tab onto a button whose fact a pointer would find: the fact is shown at once.
        try await page.run("$('#bar-right [data-action=findPastWork]').focus()")
        try await keys.tab()
        #expect(try await keys.focused() == "bar-right/hold:")
        #expect(try await page.string(tip) == "Let the court move")
        // It sits inside the window, clear of the button.
        #expect(try await page.bool("$('#tip').getBoundingClientRect().top >= $('#bar-right [data-action=hold]').getBoundingClientRect().bottom"))
        // Tab on: the next button's fact takes its place (past the terminal's button, to Settings).
        try await keys.tab()
        try await keys.tab()
        #expect(try await page.string(tip) == "Settings")
        // Escape puts the fact away and nothing else: the card stays, and so does the focus.
        try await keys.escape()
        #expect(try await page.string(tip) == "")
        #expect(try await page.string("ui.card") == "b")
        #expect(try await keys.focused() == "bar-right/openPage:general")
        // The card's own facts: when and where it was given, to the second and in full.
        // (Its key comes before it, and Find in this card after it.)
        try await page.run("$('#card-head [data-action=openFind]').focus()")
        try await keys.tab(backwards: true)
        #expect(try await keys.focused() == "card-head/card-when")
        #expect(try await page.string(tip).hasPrefix("Given "))
        #expect(try await page.string(tip).hasSuffix("\nin /work/almanac"))
        try await keys.escape()
        #expect(try await page.string(tip) == "")
        #expect(try await page.string("ui.card") == "b")
        // A click puts the focus somewhere without showing a fact; a pointer resting on a button does.
        try await page.run("$('#bar-right [data-action=openPage]').dispatchEvent(new PointerEvent('pointerover', { bubbles: true }))")
        try await waitUntil("the fact under the pointer") { try await page.string(tip) == "Settings" }
        try await page.run("$('#card-scroll').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }))")
        #expect(try await page.string(tip) == "")
    }

    @Test func escapeClosesTheThingInFrontFirst() async throws {
        let page = try await OpenPage()
        try await page.say(everyState())
        try await page.run("ui.isHeld = true; setStillness()")
        let keys = try Keys(page)
        defer { keys.close() }
        func open() async throws -> String {
            try await page.string("[ui.card, ui.page, ui.dialog?.kind, ui.showsActivity && 'activity', ui.showsOrders && 'orders'].filter(Boolean).join()")
        }

        // A card, the settings over it, and a question over them: one at a time, the one in front first.
        try await page.run("ACTIONS.openCard('d'); draw(); ACTIONS.openPage('kept'); draw()")
        try await page.press("#page [data-action=askToRemove]")
        #expect(try await open() == "d,kept,removeKept")
        try await keys.escape()
        #expect(try await open() == "d,kept")
        try await keys.escape()
        #expect(try await open() == "d")
        try await keys.escape()
        #expect(try await open() == "")
        // With nothing in front, Escape is left alone.
        #expect(try await !page.bool("escapeKey()"))

        // A corner panel the focus is in closes before the card beside it, and the focus goes to its head.
        try await page.run("ACTIONS.openCard('a'); ACTIONS.toggleActivity(); ACTIONS.toggleOrders(); draw()")
        try await page.run("$('#log').focus()")
        try await keys.escape()
        #expect(try await open() == "a,orders")
        #expect(try await keys.focused() == "activity/toggleActivity:")
        // The focus brings out the row's summary (record.js), which goes first.
        try await page.run("$('#orders .row').focus()")
        #expect(try await page.bool("!$('#row-facts').hidden"))
        try await keys.escape()
        #expect(try await page.bool("$('#row-facts').hidden"))
        #expect(try await open() == "a,orders")
        try await keys.escape()
        #expect(try await open() == "a")
        #expect(try await keys.focused() == "orders/toggleOrders:")
        // Back in the card, Escape closes it.
        try await page.run("$('#card-scroll').focus()")
        try await keys.escape()
        #expect(try await open() == "")

        // A member's details go before anything behind them.
        try await page.run("ACTIONS.toggleOrders(); draw(); $('[data-body=t1]').focus()")
        try await keys.press("\r", 36)
        try await waitUntil("the details") { try await !page.bool("$('#details').hidden") }
        try await keys.escape()
        #expect(try await page.bool("$('#details').hidden"))
        #expect(try await open() == "orders")
    }

    @Test func everyControlShowsItsWholeFocusRing() async throws {
        let page = try await OpenPage()
        try await page.say(everyState(older: 32), .notice("The folder was changed."), .notice("A second notice."))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.toggleActivity(); ACTIONS.toggleOrders(); draw()")
        try await page.run(checks)
        let keys = try Keys(page)
        defer { keys.close() }

        /// Goes once round with Tab from `start`, and back the same way, checking the ring at each stop.
        func goRound(from start: String, in place: String) async throws -> [String] {
            try await page.run("\(start).focus()")
            var problems: [String] = []
            var seen: [String] = []
            for backwards in [false, true] {
                for _ in 0..<90 {
                    try await keys.tab(backwards: backwards)
                    let here = try await page.string("where()")
                    let problem = try await page.string("ringProblem()")
                    if !problem.isEmpty { problems.append("\(place): \(problem)") }
                    if !backwards { seen.append(here) }
                    if seen.count > 1 && here == seen[0] { break }
                }
            }
            #expect(seen.count > 2, "\(place): Tab went nowhere")
            return problems
        }

        var problems = try await goRound(from: "$('#order-text')", in: "the court")
        try await page.run("ACTIONS.openCard('b'); ui.opened.t2 = true; draw()")
        problems += try await goRound(from: "$('#card-scroll')", in: "a report")
        for name in ["folder", "tools", "accounts", "keyboard", "kept", "orders"] {
            try await page.run("ACTIONS.openPage('\(name)'); draw()")
            problems += try await goRound(from: "$('#page nav [aria-current=true]')", in: "settings, \(name)")
        }
        try await page.run("ACTIONS.closePage(); draw()")
        try await page.press("#card-foot [data-action=askToDelete]")
        problems += try await goRound(from: "$('#scrim button')", in: "a question")
        #expect(problems == [])
    }

    @Test func aStateIsShownByShapeAsWellAsColour() async throws {
        let page = try await OpenPage()
        try await page.say(everyState())
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.toggleOrders(); draw()")

        // The Orders panel marks each row by the group it is in, each group with its own shape (tasks.js);
        // it lists orders under way and those ended in the last week, and these ended long ago.
        let rowsIn = { (place: String) in
            "[...$('\(place)').querySelectorAll('.row')].map((r) => r.dataset.value + ':' + r.querySelector('[data-mark]').dataset.mark).sort().join()"
        }
        #expect(try await page.string(rowsIn("#orders")) == "a:work,w:wait")
        // The Orders page lists them all: each order's row has its own shape, even where two states share a colour (waiting and reported).
        try await page.run("ACTIONS.openPage('orders'); draw()")
        #expect(try await page.string(rowsIn("#page")) == "a:dot,b:check,c:cross,d:square,w:ring")
        #expect(try await page.string("$('#page [data-value=w] .mark').getAttribute('class')") == "mark cyan")
        #expect(try await page.string("$('#page [data-value=b] .mark').getAttribute('class')") == "mark cyan")
        try await page.run("ACTIONS.closePage(); draw()")
        // Every look the court gives a member has its own shape, too.
        #expect(try await page.number("new Set(['work', 'wait', 'done', 'fail', 'flag', 'stop'].map((l) => LOOK_MARKS[l])).size") == 6)

        // Nowhere is a state left to a coloured dot alone: not in the court, a member's details, a card or the settings.
        let noDots = "document.querySelectorAll('#app .dot').length === 0"
        #expect(try await page.bool(noDots))
        try await page.run("ACTIONS.showDetails('t1'); draw()")
        #expect(try await page.string("$('#details [data-mark]').dataset.mark") == "dot")
        #expect(try await page.bool(noDots))
        for (id, shape) in [("a", "dot"), ("w", "ring"), ("b", "check"), ("c", "cross"), ("d", "square")] {
            try await page.run("ACTIONS.openCard('\(id)'); draw()")
            #expect(try await page.string("$('#card-head .chip [data-mark]').dataset.mark") == shape)
            #expect(try await page.string("$('#card-foot .outcome [data-mark]').dataset.mark") == shape)
            #expect(try await page.bool(noDots))
        }
        try await page.run("ACTIONS.openPage('orders'); draw()")
        #expect(try await page.bool(noDots))
    }

    @Test func aListTheFocusIsInStaysPutWhenItIsDrawnAgain() async throws {
        let page = try await OpenPage()
        // Ended today, so the panel lists them all (it keeps ended orders of the last 7 days).
        let today = Date()
        try await page.say(everyState(older: 40, olderAt: today))
        try await page.run("ui.isHeld = true; setStillness(); ACTIONS.toggleOrders(); draw()")
        // The King Tabs onto the top row, then scrolls the list down with the trackpad. The page shows the
        // focus ring whole once more on a timer after a focus (access.js), which scrolls back up to the row:
        // the King's scroll comes after it, as a hand's always does. A timer of the test's own, set after the
        // page's, fires after it; without it a loaded machine could run the scroll first (the test's next
        // call need not wait for the page's timers) and the page then rightly put the row back in sight.
        try await page.run("usesKeys = true; $('#orders .row').focus(); await new Promise((done) => setTimeout(done, 0))")
        // The list is read where it is now, never through an element a redraw may have taken off the page,
        // which reads as scrolled to the top. On GitHub's loaded runner the list once read as not scrolled at
        // all: the scroll is given again until the list has been laid out and has somewhere to scroll to.
        let ordersList = "$('#orders .row').closest('.scroll')"
        try await waitUntil("the list to scroll down") {
            try await page.number("(() => { const list = \(ordersList); list.scrollTop = list.scrollHeight; return list.scrollTop })()") > 0
        }
        let before = try await page.number("\(ordersList).scrollTop")
        #expect(before > 0)
        // An order changes state and the list is drawn again, with the focus put back on its row. Anything
        // that focus sets off on a timer, as the ring's second look does, has run by the time the test's own
        // timer fires.
        try await page.say(everyState(older: 40, failed: "old20", olderAt: today))
        try await page.run("draw(); await new Promise((done) => setTimeout(done, 0))")
        #expect(try await page.number("\(ordersList).scrollTop") == before)
    }

    @Test func aFactAPointerBroughtOutStillComesWithTheKeyboardsFocus() async throws {
        let page = try await OpenPage()
        try await page.say(everyState())
        try await page.run("ui.isHeld = true; setStillness(); draw(); $('#order-text').focus()")
        let tip = "($('#tip') && !$('#tip').hidden ? $('#tip').textContent : '')"
        // The pointer rests on Settings, and Escape puts its fact away while the focus is elsewhere.
        try await page.run("$('#bar-right [data-action=openPage]').dispatchEvent(new PointerEvent('pointerover', { bubbles: true }))")
        try await waitUntil("the fact under the pointer") { try await page.string(tip) == "Settings" }
        #expect(try await page.bool("escapeKey()"))
        #expect(try await page.string(tip) == "")
        // Tab then reaches that same button: its fact comes with the focus.
        try await page.run("usesKeys = true; $('#bar-right [data-action=openPage]').focus()")
        #expect(try await page.string(tip) == "Settings")
    }
}

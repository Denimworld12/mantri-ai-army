import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The court in a small window and with many tasks at once (scene.js, draw.js, window.css), in the shipped
/// page fed with real court events: the smallest window, corner panels that fold when the room runs out,
/// the rule for where a crowded court sits, and dragging the court about and drawing it larger or smaller.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let given = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

/// A court with one order at work and `tasks` tasks under it, every fifth one finished, and a kept folder.
private func crowd(_ tasks: Int, order text: String = "Build many things at once", folder: String = "/work/almanac") -> CourtEvent {
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [])
    let order = Order(id: "a", text: text, workspacePath: folder, status: .running, createdAt: given)
    let work = (1...tasks).map { n in
        Delegation(
            id: "t\(n)", orderID: "a", persona: n % 2 == 0 ? .acharya : .senapati, summary: "Task number \(n) of the many",
            brief: "Do it.", status: n % 5 == 0 ? .completed : .running, branch: "mantri/task-t\(n)", startedAt: given)
    }
    let kept = KeptWorktree(
        delegationID: "k1", orderID: "a", persona: .senapati, summary: "An older task", status: .stopped, path: "/kept/k1",
        branch: "mantri/task-k1", endedAt: given)
    let idle = members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) }
    return .snapshot(
        CourtSnapshot(
            court: members, personas: idle, readiness: ready, backends: [tool], backendChoice: BackendChoice(),
            workspacePath: folder, orders: [OrderRecord(order: order, delegations: work)], runningOrderIDs: ["a"],
            waitingOrderIDs: [], stalls: [], keptWorktrees: [kept]))
}

/// Measures the court as the King sees it. `seats()` gives each figure's box with the words over and under it;
/// `meeting(boxes)` names each two boxes that overlap; `reachable()` names the figures a click at their middle misses.
private let measures = """
    window.boxOf = (el) => { const r = el.getBoundingClientRect(); return { left: r.left, right: r.right, top: r.top, bottom: r.bottom }; };
    window.union = (a, b) => ({ left: Math.min(a.left, b.left), right: Math.max(a.right, b.right), top: Math.min(a.top, b.top), bottom: Math.max(a.bottom, b.bottom) });
    window.overlap = (a, b) => a.left < b.right - 0.5 && b.left < a.right - 0.5 && a.top < b.bottom - 0.5 && b.top < a.bottom - 0.5;
    window.seats = () => [...document.querySelectorAll('#bodies .body')].map((body) => {
      const words = [...body.querySelectorAll('span')].filter((s) => s.checkVisibility() && s.textContent.trim() && s.getBoundingClientRect().width > 0);
      return { id: body.dataset.value, box: words.map(boxOf).reduce(union, boxOf(body)) };
    });
    window.meeting = (boxes) => {
      const met = [];
      for (let i = 0; i < boxes.length; i++)
        for (let j = i + 1; j < boxes.length; j++) if (overlap(boxes[i].box, boxes[j].box)) met.push(boxes[i].id + ' meets ' + boxes[j].id);
      return met;
    };
    window.outOfRoom = () => {
      const a = Scene.area;
      return seats().filter(({ box }) => box.left < a.x - 0.5 || box.right > a.x + a.w + 0.5 || box.top < a.y - 0.5 || box.bottom > a.y + a.h + 0.5).map((s) => s.id);
    };
    window.reachable = () => [...document.querySelectorAll('#bodies .body')].filter((b) => {
      const r = b.getBoundingClientRect();
      return !b.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2));
    }).map((b) => b.dataset.value);
    window.outOfWindow = () => [...document.querySelectorAll('button, a, input')]
      .filter((e) => e.checkVisibility() && !e.closest('[inert]') && e.getBoundingClientRect().width > 0)
      .filter((e) => {
        // A row scrolled out of a list that scrolls up and down is reached by scrolling: then the list is what must be in the window.
        let box = boxOf(e);
        for (let a = e.parentElement; a; a = a.parentElement) {
          if (!['auto', 'scroll'].includes(getComputedStyle(a).overflowY) || a.scrollHeight <= a.clientHeight) continue;
          const list = boxOf(a);
          if (box.top < list.top - 1 || box.bottom > list.bottom + 1) box = list;
        }
        return box.left < -1 || box.right > innerWidth + 1 || box.top < -1 || box.bottom > innerHeight + 1;
      })
      .map((e) => (e.getAttribute('aria-label') || e.dataset.action || e.textContent).trim());
    window.sideways = () => [...document.querySelectorAll('*')]
      .filter((e) => e.checkVisibility() && !e.closest('[inert]') && ['auto', 'scroll'].includes(getComputedStyle(e).overflowX)
        && e.scrollWidth > e.clientWidth + 1)
      .map((e) => (e.id ? '#' + e.id : e.className));
    """

@MainActor
private func openCourt(
    tasks: Int, width: Int, height: Int, panels: String = "", order: String = "Build many things at once",
    folder: String = "/work/almanac"
) async throws -> OpenPage {
    let page = try await OpenPage()
    page.web.webView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    try await page.say(crowd(tasks, order: order, folder: folder))
    try await waitUntil("the page to take its size") {
        try await page.string("[innerWidth, innerHeight].join()") == "\(width),\(height)"
    }
    try await page.run(measures)
    // A page that is not on a screen counts as hidden, and the court draws nothing: its clock is turned by hand.
    try await page.takeTheClock()
    try await page.run(
        "ui.isHeld = true; setStillness(); ui.showsActivity = \(panels.contains("activity")); ui.showsOrders = \(panels.contains("orders")); draw()")
    return page
}

/// A court with more in its talk than a short window holds: three pieces of work ready to merge, an order at
/// work, and a long report on an ended order.
private func talkative() -> CourtEvent {
    let work = (1...3).map { n in
        Delegation(
            id: "t\(n)", orderID: "a", persona: .senapati, summary: "Task number \(n)", brief: "Do it.", status: .completed,
            branch: "mantri/task-t\(n)", startedAt: given)
    }
    let merges = work.map {
        WaitingMerge(
            delegationID: $0.id, orderID: "a", persona: .senapati, summary: $0.summary, orderText: "Build many things at once",
            why: "Done.", workspacePath: "/work/almanac", branch: $0.branch ?? "", commit: "abc1234", files: [], createdAt: given)
    }
    let running = Order(id: "a", text: "Build many things at once", workspacePath: "/work/almanac", status: .running, createdAt: given)
    let ended = Order(
        id: "b", text: "Where do my projects stand?", workspacePath: "/work/almanac", status: .reported, createdAt: given,
        endedAt: given.addingTimeInterval(60))
    let report = (1...12).map { "Line \($0) of what MANTRI found." }.joined(separator: "\n\n")
    return .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) },
            readiness: ready, workspacePath: "/work/almanac",
            orders: [
                OrderRecord(order: ended, delegations: [], report: Report(id: "r", orderID: "b", text: report, createdAt: given)),
                OrderRecord(order: running, delegations: work),
            ],
            runningOrderIDs: ["a"], stalls: [], waitingMerges: merges))
}

/// A court with something on every main surface: an order waiting on ACHARYA's decision, one waiting on its plan,
/// two pieces of work ready to merge, and a long report on an ended order, so the talk is longer than a short window.
private func everySurface(folder: String = "/work/almanac") -> CourtEvent {
    func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
        Order(
            id: id, text: text, workspacePath: folder, status: status, createdAt: given,
            endedAt: status == .running ? nil : given.addingTimeInterval(60))
    }
    func task(_ id: String, of orderID: String, _ persona: PersonaID, _ summary: String, _ status: DelegationStatus = .running) -> Delegation {
        Delegation(
            id: id, orderID: orderID, persona: persona, summary: summary, brief: "Do it.", status: status,
            result: status == .running ? nil : "Done.", branch: "mantri/task-\(id)", startedAt: given)
    }
    let budget = order("a", "Add a monthly budget screen to the Budget App: categories, a spending chart, and a warning when I overspend.")
    let game = order("b", "Add a daily challenge to the mobile game, and fix the jump that fails on level 4.")
    let cakes = order("c", "Let customers order birthday cakes online, with a pickup time.")
    let ended = order("d", "Where do my projects stand?", .reported)
    let choose = task("t1", of: "a", .acharya, "Choose how overspending is shown")
    let plan = task("t2", of: "b", .acharya, "Plan the daily challenge")
    let built = [task("t3", of: "c", .senapati, "Build the cake order form", .completed), task("t4", of: "c", .senapati, "Add the pickup times", .completed)]
    let decision = CourtQuestion(
        id: "q1", orderID: "a", delegationID: "t1", persona: .acharya, kind: .choice, title: "How should overspending be shown?",
        context: "The brief does not say.",
        items: [
            QuestionItem(
                prompt: "Which warning?",
                options: [
                    QuestionOption(label: "Turn the bar red", isRecommended: true), QuestionOption(label: "Send a notification"),
                    QuestionOption(label: "Both"),
                ])
        ], askedAt: given)
    let steps = CourtQuestion(
        id: "q2", orderID: "b", delegationID: "t2", persona: .acharya, kind: .plan, title: "Daily challenge: the plan",
        context: "One challenge a day, the same for every player.",
        steps: [PlanStep(title: "Pick a challenge each day"), PlanStep(title: "Show it on the menu"), PlanStep(title: "Reward a win")],
        askedAt: given)
    let merges = built.map {
        WaitingMerge(
            delegationID: $0.id, orderID: "c", persona: .senapati, summary: $0.summary, orderText: cakes.text, why: "Done.",
            workspacePath: folder, branch: $0.branch ?? "", commit: "abc1234", files: [], createdAt: given)
    }
    let report = (1...12).map { "Line \($0) of what MANTRI found." }.joined(separator: "\n\n")
    return .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: given) },
            readiness: ready, workspacePath: folder,
            orders: [
                OrderRecord(order: ended, delegations: [], report: Report(id: "r", orderID: "d", text: report, createdAt: given)),
                OrderRecord(order: budget, delegations: [choose], questions: [decision]),
                OrderRecord(order: game, delegations: [plan], questions: [steps]),
                OrderRecord(order: cakes, delegations: built),
            ],
            runningOrderIDs: ["a", "b", "c"], stalls: [], waitingMerges: merges))
}

@MainActor
private func resize(_ page: OpenPage, to width: Int, _ height: Int) async throws {
    page.web.webView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    try await waitUntil("the page to take its size") {
        try await page.string("[innerWidth, innerHeight].join()") == "\(width),\(height)"
    }
    try await page.run("draw()")
}

extension WebCourtTests {
    /// A talk with more in it than a short window holds stops below the court's figures and scrolls, newest at the
    /// bottom, so the first line's Review button can still be scrolled to and clicked (#266).
    @Test func aLongTalkStopsBelowTheCourtAndScrolls() async throws {
        for (width, height) in [(760, 520), (1120, 811)] {
            let page = try await openCourt(tasks: 3, width: width, height: height)
            try await page.say(talkative())
            try await page.run("ui.unread = []; ui.readsWhole = 'b'; draw()")
            let size = "at \(width)×\(height)"
            #expect(try await page.number("$('#lines').scrollHeight - $('#lines').clientHeight") > 0, "\(size): the talk is long enough to scroll")
            #expect(try await page.string("JSON.stringify(meeting([{ id: '#talk', box: boxOf($('#talk')) }].concat(seats())))") == "[]", "\(size)")
            #expect(try await page.number("boxOf($('#talk')).top") >= 40, "\(size)")
            #expect(try await page.number("boxOf($('#order-box')).bottom") <= Double(height), "\(size)")
            let lines = "$('#lines')"
            #expect(try await page.bool("\(lines).scrollTop + \(lines).clientHeight >= \(lines).scrollHeight - 1"), "\(size): newest in sight")
            try await page.run("\(lines).scrollTop = 0")
            let review = "$('#lines [data-action=openMerge]')"
            #expect(try await page.number("boxOf(\(review)).top") >= 40, "\(size)")
            #expect(
                try await page.bool(
                    "(() => { const r = boxOf(\(review)); return \(review).contains(document.elementFromPoint((r.left + r.right) / 2, (r.top + r.bottom) / 2)); })()"),
                "\(size): Review can be clicked")
        }
    }

    /// The window can be made as small as 760 by 520, and at that size the parts of the window keep clear of
    /// each other: the top strip, the corner panels, the talk and the order box, and the court between them.
    @Test func theSmallestWindowIs760By520AndNothingInItOverlaps() async throws {
        #expect(WebCourtWindow.smallest == CGSize(width: 760, height: 520))

        for panels in ["", "activity", "orders", "activity orders"] {
            let page = try await openCourt(tasks: 3, width: 760, height: 520, panels: panels)
            let parts = try await page.string(
                """
                JSON.stringify(meeting(['#bar-left', '#bar-right', '#talk', '#activity', '#orders']
                  .map((id) => ({ id, box: boxOf($(id)) })).filter(({ box }) => box.right > box.left)
                  .concat(seats())))
                """)
            #expect(parts == "[]", "with \(panels.isEmpty ? "no panel" : panels) open")
            #expect(try await page.string("JSON.stringify(outOfRoom())") == "[]", "with \(panels.isEmpty ? "no panel" : panels) open")
            // The order box's hint keeps clear of its button for files.
            let hint = "[...$('#order-box .hint').children].find((s) => s.checkVisibility())"
            #expect(try await page.bool("!overlap(boxOf(\(hint)), boxOf($('#clip')))"), "with \(panels.isEmpty ? "no panel" : panels) open")
            // So does every hint the empty box turns to, whole and on one line, and none meets the button that gives.
            let everyHintClear = """
                BOX_HINTS.every(() => {
                  turnBoxHint();
                  const shown = \(hint);
                  return !overlap(boxOf(shown), boxOf($('#clip'))) && !overlap(boxOf(shown), boxOf($('#give')))
                    && shown.scrollWidth <= shown.clientWidth;
                })
                """
            #expect(try await page.bool(everyHintClear), "with \(panels.isEmpty ? "no panel" : panels) open")
        }
    }

    /// A working folder with a long name gives way in the top bar: its name is cut short, and every button on the
    /// right of the bar, Settings last, stays inside a narrow window (#270).
    @Test func aLongFolderNameLeavesTheBarButtonsInTheWindow() async throws {
        let folder = "/Users/king/Projects/acme-corporation-website-redesign-2026-frontend-application-monorepo"
        for width in [760, 1000] {
            let page = try await openCourt(tasks: 3, width: width, height: 640, folder: folder)
            #expect(try await page.text("#bar-left .folder .clip") == "acme-corporation-website-redesign-2026-frontend-application-monorepo")
            let outside = try await page.string(
                "JSON.stringify([...$('#bar-right').querySelectorAll('button')].filter((b) => boxOf(b).right > innerWidth).map((b) => b.dataset.action))")
            #expect(outside == "[]", "at \(width) wide")
            #expect(try await page.canUse("$('#bar-right [data-action=openPage]')"), "at \(width) wide")
            #expect(try await page.bool("!overlap(boxOf($('#bar-left')), boxOf($('#bar-right')))"), "at \(width) wide")
        }
        let page = try await openCourt(tasks: 3, width: 760, height: 640, folder: folder)
        #expect(try await page.bool("(() => { const c = $('#bar-left .folder .clip'); return c.scrollWidth > c.clientWidth; })()"))
    }

    /// The Allowance panel at the top right keeps clear of the court's figures and their words. Without room for
    /// the court beside it, the panel folds to its heading and the court sits below it; opened there anyway, the
    /// court sits below the open panel; and with room beside it, it stays open and the court keeps to the middle (#275).
    @Test func theAllowancePanelKeepsClearOfTheCourt() async throws {
        let signedIn = AccountStatus(id: "claude:Work", backend: .claude, label: "Work", configPath: nil, readiness: ready)
        let tool = BackendStatus(
            id: .claude, displayName: "Claude Code", readiness: ready,
            abilities: BackendAbilities(
                steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
                resumes: true, listsModels: false),
            accounts: [signedIn])
        let clear = "JSON.stringify(meeting([{ id: '#allowance', box: boxOf($('#allowance')) }].concat(seats())))"
        let expanded = "$('#allowance .panel-head').getAttribute('aria-expanded')"
        for (width, height, isOpen) in [(760, 520, false), (900, 640, false), (1180, 760, true)] {
            let page = try await openCourt(tasks: 3, width: width, height: height)
            try await page.say(.backendsChanged([tool], BackendChoice()))
            try await page.run("draw()")
            let size = "at \(width)×\(height)"
            #expect(try await page.bool("!$('#allowance').hidden"), "\(size)")
            #expect(try await page.string(expanded) == "\(isOpen)", "\(size)")
            #expect(try await page.string(clear) == "[]", "\(size)")
            #expect(try await page.string("JSON.stringify(outOfRoom())") == "[]", "\(size)")
            if isOpen { continue }
            try await page.press("#allowance [data-action=toggleAllowance]")
            try await page.run("draw()")
            #expect(try await page.string(expanded) == "true", "\(size), opened by the King")
            #expect(try await page.string(clear) == "[]", "\(size), opened by the King")
            #expect(try await page.string("JSON.stringify(outOfRoom())") == "[]", "\(size), opened by the King")
        }
    }

    /// An open card is never wider than the room it is given. In the smallest window, and with an order that
    /// is one unbroken link longer than the window, the card and every button on it stay inside the window.
    @Test func anOpenCardAndItsButtonsStayInsideTheWindow() async throws {
        let link = "https://example.com/" + String(repeating: "verylongpathsegmentwithoutanybreaks", count: 6)
        for (width, height) in [(760, 520), (900, 640), (1180, 760)] {
            let page = try await openCourt(tasks: 3, width: width, height: height, order: "Look at \(link) and copy it")
            try await page.run("ACTIONS.openCard('a'); draw()")
            let outside = try await page.string(
                """
                JSON.stringify([$('.card'), ...$('.card').querySelectorAll('button')].filter((e) => e.checkVisibility())
                  .map((e) => [e.getAttribute('aria-label') || e.className, boxOf(e)])
                  .filter(([, box]) => box.left < -0.5 || box.right > innerWidth + 0.5).map(([name]) => name))
                """)
            #expect(outside == "[]", "at \(width) by \(height)")
        }
    }

    /// Settings fit their column in a narrow window: no page scrolls sideways, and on Orders a long order is cut
    /// short on its row, which ends inside the column (#267).
    @Test func settingsPagesFitANarrowWindow() async throws {
        let long = "Add a monthly budget screen to the Budget App: categories, a spending chart, and a warning when I overspend, "
            + "with a summary for each month that the bakers can read at a glance."
        for width in [760, 1000, 1120] {
            let page = try await openCourt(tasks: 3, width: width, height: 640, order: long)
            let sideways = try await page.string(
                """
                JSON.stringify(Object.keys(PAGES).filter((name) => {
                  ACTIONS.openPage(name); draw();
                  const scroll = $('#page > .scroll');
                  return scroll && scroll.scrollWidth > scroll.clientWidth;
                }))
                """)
            #expect(sideways == "[]", "at \(width)")
            try await page.run("ACTIONS.openPage('orders'); draw()")
            let row = "withKey('openCard:a', $('#page'))"
            #expect(try await page.number("boxOf(\(row)).right") <= (try await page.number("boxOf($('#page > .scroll')).right")), "at \(width)")
            #expect(try await page.bool("(() => { const c = \(row).querySelector('.clip'); return c.scrollWidth > c.clientWidth; })()"), "at \(width)")
        }
    }

    /// Every main surface fits the smallest window and the next size up (#274): an open decision, plan or merge
    /// card, the General and Orders pages of Settings, a talk with two pieces of work to merge, and a long working
    /// folder's name. Every button, link and field that can be seen and used is inside the window, or inside a list
    /// that is and scrolls to it, nothing scrolls sideways, and with the court on show the talk keeps clear of it.
    @Test(arguments: ["decision card", "plan card", "merge card", "Settings General", "Settings Orders", "talk with two merges", "long folder"])
    func everySurfaceFitsASmallWindow(surface: String) async throws {
        let folder = surface == "long folder"
            ? "/Users/king/Projects/acme-corporation-website-redesign-2026-frontend-application-monorepo" : "/work/almanac"
        let open = switch surface {
        case "decision card": "ACTIONS.openCard('a')"
        case "plan card": "ACTIONS.openCard('b')"
        case "merge card": "ACTIONS.openMerge('t3')"
        case "Settings General": "ACTIONS.openPage('general')"
        case "Settings Orders": "ACTIONS.openPage('orders')"
        default: "ui.unread = []; ui.readsWhole = 'd'"
        }
        for (width, height) in [(760, 520), (900, 640)] {
            let page = try await openCourt(tasks: 3, width: width, height: height, folder: folder)
            try await page.say(everySurface(folder: folder))
            try await page.run("\(open); draw()")
            let size = "\(surface) at \(width)×\(height)"
            #expect(try await page.string("JSON.stringify(outOfWindow())") == "[]", "\(size)")
            #expect(try await page.string("JSON.stringify(sideways())") == "[]", "\(size)")
            if surface == "talk with two merges" || surface == "long folder" {
                #expect(try await page.string("JSON.stringify(meeting([{ id: '#talk', box: boxOf($('#talk')) }].concat(seats())))") == "[]", "\(size)")
            }
        }
    }

    /// Where a crowded court sits: a few on the path round MANTRI, more on a second path round it, and a court
    /// too large for both close in rows. In the smallest window, with 12, 24 and 48 tasks, no figure or its words
    /// meets another's, every one is inside the court, and a click at its middle reaches it.
    @Test(arguments: [12, 24, 48])
    func aCrowdedCourtKeepsEveryFigureClearAndWithinReach(tasks: Int) async throws {
        for panels in ["", "activity"] {
            let page = try await openCourt(tasks: tasks, width: 760, height: 520, panels: panels)
            let shown = try await page.number("document.querySelectorAll('#bodies .body:not(.centre)').length")
            #expect(shown >= Double(tasks) * 0.8)
            #expect(try await page.string("Scene.view.seating") == "rows")
            #expect(try await page.string("JSON.stringify(meeting(seats()))") == "[]", "\(tasks) tasks, \(panels.isEmpty ? "no panel" : panels)")
            #expect(try await page.string("JSON.stringify(outOfRoom())") == "[]", "\(tasks) tasks, \(panels.isEmpty ? "no panel" : panels)")
            #expect(try await page.string("JSON.stringify(reachable())") == "[]", "\(tasks) tasks, \(panels.isEmpty ? "no panel" : panels)")
            // Close in rows, a figure has only its name under it: what it is doing is in its name for the screen reader.
            #expect(try await !page.bool("[...document.querySelectorAll('#bodies .body .state')].some((s) => s.checkVisibility())"))
            #expect(try await page.string("$('#bodies [data-value=t1]').ariaLabel").contains("Working"))
        }
    }

    /// A few sit on the path, and on a second path when it is full; both turn round MANTRI and their figures stay
    /// clear of each other however far round they have turned.
    @Test func theFirstPathThenASecondOneTurnWithEveryFigureClear() async throws {
        for (tasks, width, height, seating) in [(3, 760, 520, "path"), (6, 1180, 760, "path"), (16, 1600, 1000, "rings")] {
            let page = try await openCourt(tasks: tasks, width: width, height: height)
            try await page.run("ui.isHeld = false; setStillness(); draw()")
            try await page.runFor(seconds: 2)
            #expect(try await page.string("Scene.view.seating") == seating, "\(tasks) tasks in \(width) by \(height)")
            for turn in 0..<6 {
                try await page.runFor(seconds: 4)
                try await page.run("Scene.placeLabels()")
                #expect(try await page.string("JSON.stringify(meeting(seats()))") == "[]", "\(tasks) tasks, turn \(turn)")
                #expect(try await page.string("JSON.stringify(outOfRoom())") == "[]", "\(tasks) tasks, turn \(turn)")
            }
        }
    }

    /// Without room for both corner panels, the one opened longer ago folds to its heading, and it opens again
    /// by itself when the room comes back. Pressing a folded panel's heading opens it, and folds the other.
    /// Narrower still, or short, the Kept folders row joins the Orders heading in one row.
    @Test func cornerPanelsFoldToTheirHeadingsAndOpenAgainWithRoom() async throws {
        let page = try await openCourt(tasks: 2, width: 1180, height: 760)
        try await page.run("ACTIONS.toggleActivity(); ACTIONS.toggleOrders(); draw()")
        let open = "[$('#activity').classList.contains('open'), $('#orders').classList.contains('open')].join()"
        #expect(try await page.string(open) == "true,true")
        #expect(try await page.bool("$('#orders > .kept')"))
        #expect(try await !page.bool("$('#orders .kept-in-head')"))

        try await resize(page, to: 900, 760)
        #expect(try await page.string(open) == "false,true")
        #expect(try await page.bool("ui.showsActivity && ui.showsOrders"))
        // Folded, the Activity panel is its heading, which opens it.
        #expect(try await page.string("$('#activity > .panel-head').getAttribute('aria-expanded')") == "false")
        // The Kept folders are in the Orders heading, in the same row.
        #expect(try await !page.bool("$('#orders > .kept')"))
        let head = "boxOf($('#orders .panel > .panel-head'))"
        #expect(try await page.bool("(() => { const k = boxOf($('#orders .kept-in-head')), h = \(head); return k.top >= h.top && k.bottom <= h.bottom; })()"))
        try await page.press("#orders .kept-in-head")
        #expect(try await page.string("ui.page") == "kept")
        try await page.run("ACTIONS.closePage(); draw()")

        try await page.press("#activity > .panel-head")
        #expect(try await page.string(open) == "true,false")
        #expect(try await page.bool("ui.showsActivity && ui.showsOrders"))

        try await resize(page, to: 1180, 760)
        #expect(try await page.string(open) == "true,true")
        #expect(try await page.bool("$('#orders > .kept')"))

        // A short window folds the Kept folders into the heading too.
        try await resize(page, to: 1180, 600)
        #expect(try await page.bool("$('#orders .kept-in-head')"))
        #expect(try await !page.bool("$('#orders > .kept')"))
    }

    /// A narrow order box says less: "Your order", and only the key that gives it.
    @Test func aNarrowOrderBoxHasShorterHints() async throws {
        // The hint shows in an empty box; the keys under a box of more than one line.
        let page = try await openCourt(tasks: 1, width: 1180, height: 760)
        let shown = "[...document.querySelectorAll('#order-box .hint > span, #order-box .keys')].filter((s) => s.checkVisibility()).map((s) => s.innerText.replace(/\\s+/g, ' ').trim()).join(' | ')"
        func hints() async throws -> [String] {
            try await page.run("ui.draft = ''; draw()")
            let empty = try await page.string(shown)
            try await page.run("ui.draft = 'First line\\nSecond line\\nThird line'; draw()")
            let long = try await page.string(shown)
            return [empty, long]
        }
        #expect(try await hints() == ["Your order for MANTRI", "⏎ give · ⌥⏎ new line"])
        try await resize(page, to: 760, 520)
        try await page.run("ACTIONS.toggleActivity(); draw()")
        #expect(try await page.number("$('#talk').getBoundingClientRect().width") < 460)
        #expect(try await hints() == ["Your order", "⏎ give"])
    }

    /// The court is dragged by its empty part, and drawn larger or smaller by a pinch, by Control and the scroll
    /// wheel, and by keys, with a key to put the whole court back in view.
    @Test func theCourtIsDraggedAboutAndDrawnLargerOrSmaller() async throws {
        let page = try await openCourt(tasks: 12, width: 1180, height: 760)
        let at = "(() => { const r = $('#bodies [data-value=t1]').getBoundingClientRect(); return JSON.stringify([Math.round(r.left), Math.round(r.top), Math.round(r.width)]); })()"
        func place() async throws -> [Double] {
            let found = try await page.string(at)
            return try JSONDecoder().decode([Double].self, from: Data(found.utf8))
        }
        let start = try await place()

        // Dragged by the empty part of the court.
        try await page.run(
            """
            const sky = $('#sky');
            sky.setPointerCapture = () => {};
            const at = (type, x, y) => sky.dispatchEvent(new PointerEvent(type, { clientX: x, clientY: y, button: 0, pointerId: 1, bubbles: true }));
            at('pointerdown', 600, 300); at('pointermove', 640, 320); at('pointermove', 660, 330); at('pointerup', 660, 330);
            """)
        let dragged = try await place()
        #expect(abs(dragged[0] - start[0] - 60) <= 1)
        #expect(abs(dragged[1] - start[1] - 30) <= 1)
        // The top strip stays the window's title bar: a drag there does not move the court.
        try await page.run(
            "const at = (type, x, y) => $('#sky').dispatchEvent(new PointerEvent(type, { clientX: x, clientY: y, button: 0, pointerId: 1, bubbles: true })); at('pointerdown', 600, 20); at('pointermove', 700, 30); at('pointerup', 700, 30)")
        #expect(try await place() == dragged)

        // By keys: larger, smaller, and back as it came.
        func keys(_ key: String, _ code: String) async throws {
            try await page.run(
                "document.activeElement.blur(); document.body.dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', code: '\(code)', ctrlKey: true, metaKey: true, bubbles: true, cancelable: true }))")
        }
        try await keys("=", "Equal")
        #expect(try await page.number("Scene.view.zoom") == 1.25)
        #expect(try await place()[2] > start[2])
        try await keys("-", "Minus")
        try await keys("-", "Minus")
        #expect(try await page.number("Scene.view.zoom") == 0.8)
        #expect(try await place()[2] < start[2])
        try await keys("0", "Digit0")
        #expect(try await page.string("JSON.stringify([Scene.view.zoom, Scene.view.x, Scene.view.y])") == "[1,0,0]")
        #expect(try await place() == start)

        // A pinch on the trackpad, and Control with the scroll wheel.
        try await page.run(
            "const e = new Event('gesturechange', { bubbles: true, cancelable: true }); Object.assign(e, { scale: 1.5, clientX: 590, clientY: 300 }); $('#sky').dispatchEvent(e)")
        #expect(try await page.number("Scene.view.zoom") == 1.5)
        try await page.run("$('#sky').dispatchEvent(new WheelEvent('wheel', { deltaY: 100 * Math.log(1.5), ctrlKey: true, clientX: 590, clientY: 300, bubbles: true, cancelable: true }))")
        #expect(try await abs(page.number("Scene.view.zoom") - 1) < 0.001)
        // Two fingers moving on the trackpad drag it.
        let before = try await page.string("JSON.stringify([Math.round(Scene.view.x + 20), Math.round(Scene.view.y - 10)])")
        try await page.run("$('#sky').dispatchEvent(new WheelEvent('wheel', { deltaX: -20, deltaY: 10, clientX: 590, clientY: 300, bubbles: true, cancelable: true }))")
        #expect(try await page.string("JSON.stringify([Math.round(Scene.view.x), Math.round(Scene.view.y)])") == before)

        // Drawn large, a figure out of sight is brought into the room when the keyboard reaches it.
        try await page.run("Scene.resetView(); Scene.zoomBy(3)")
        let far = "[...document.querySelectorAll('#bodies .body:not(.centre)')].find((b) => { const r = boxOf(b), a = Scene.area; return r.right < a.x || r.left > a.x + a.w || r.bottom < a.y || r.top > a.y + a.h; })"
        #expect(try await page.bool(far))
        let id = try await page.string("\(far).dataset.value")
        try await page.run("$('#bodies [data-value=\(id)]').focus()")
        let inRoom = "(() => { const b = boxOf($('#bodies [data-value=\(id)]')), a = Scene.area; return b.left >= a.x - 0.5 && b.right <= a.x + a.w + 0.5 && b.top >= a.y - 0.5 && b.bottom <= a.y + a.h + 0.5; })()"
        #expect(try await page.bool(inRoom))

        // Every way in is listed with its key.
        #expect(try await page.string("['zoomIn', 'zoomOut', 'zoomReset'].map(keyOf).join(' ')") == "⌃⌘= ⌃⌘- ⌃⌘0")
    }

    /// Find a Command draws the court larger or smaller only while the court itself is on show, as its keys do:
    /// with a card open over it, the command is greyed with the reason, and choosing it changes nothing.
    @Test func findACommandZoomsOnlyWhileTheCourtIsOnShow() async throws {
        let page = try await openCourt(tasks: 2, width: 1180, height: 760)
        let why = "$('[data-found=\"command:zoomIn\"] .why')?.textContent ?? ''"
        func search(_ text: String) async throws {
            page.web.perform(.commandSearch)
            try await waitUntil("the search") { try await page.bool("$('#search').open") }
            try await page.run("const box = $('#search-text'); box.value = \(String(reflecting: text)); box.dispatchEvent(new Event('input'))")
        }
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.string("ui.card") == "a")
        try await search("court larger")
        #expect(try await page.string(why) == "A card is open over the court. Close it first.")
        try await page.run("runFound('command:zoomIn')")
        #expect(try await page.number("Scene.view.zoom") == 1)
        try await page.run("closeSearch(); ACTIONS.closeCard(); draw()")

        try await search("court larger")
        #expect(try await page.string(why) == "")
        try await page.run("runFound('command:zoomIn')")
        #expect(try await page.number("Scene.view.zoom") == 1.25)
    }

    /// However many there are, every figure has a seat in the rows: 880 tasks at work, more than a fixed grid would hold.
    @Test func everyFigureOfAVeryLargeCourtHasASeat() async throws {
        let page = try await openCourt(tasks: 1100, width: 760, height: 520)
        #expect(try await page.string("Scene.view.seating") == "rows")
        #expect(try await page.number("document.querySelectorAll('#bodies .body:not(.centre)').length") >= 880)
        #expect(try await page.bool("!!$('#bodies [data-value=t1099]')"))
        #expect(try await !page.bool("[...document.querySelectorAll('#bodies .body')].some((b) => b.style.transform.includes('NaN'))"))
    }
}

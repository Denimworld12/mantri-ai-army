import AppKit
import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// Welcoming a new King, in the shipped page fed with real court events
/// (welcome.js): the court tour, the note when a member first takes work, the
/// later features that wait for a few finished tasks, and the note of what
/// changed after an update. What the King has seen is kept in the window's memory.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func claude() -> BackendStatus {
    BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "")
}

private func order(_ id: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: "Order \(id)", workspacePath: "/work/almanac", status: status, createdAt: start)
}

private func task(_ id: String, of orderID: String, _ status: DelegationStatus = .running, _ summary: String = "Add the flag") -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: .senapati, summary: summary, brief: "Do it well.", status: status,
        branch: "mantri/task-\(id)", startedAt: start)
}

/// A court whose orders are `orders`, each with its tasks.
private func court(_ readiness: BackendReadiness = ready, orders: [OrderRecord] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: readiness, backends: [claude()], backendChoice: BackendChoice(), workspacePath: "/work/almanac",
            orders: orders, runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [],
            stalls: [], keptWorktrees: []))
}

/// An ended order with `count` finished tasks.
private func finished(_ count: Int, id: String = "done") -> OrderRecord {
    OrderRecord(order: order(id, .reported), delegations: (0..<count).map { task("\(id)-\($0)", of: id, .completed) })
}

/// A memory file in a folder of its own, holding `welcome` if there is one.
private func memoryFile(_ welcome: WelcomeMemory? = nil) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("welcome-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("window.json")
    if let welcome { WindowMemory(welcome: welcome).write(to: file) }
    return file
}

private func kept(_ file: URL) -> WelcomeMemory? { WindowMemory.read(from: file).welcome }

private let version = "0.1.0 (1)"
/// A King who has taken the tour and read every note, but whose later features are still to come.
private let beforeFeatures = WelcomeMemory(tourSeen: true, firstWorkSeen: true, introduced: [], seenVersion: version)

@Suite(.serialized) @MainActor struct WelcomeTests {
    /// Where each step of the tour shines, in order.
    private static let tourParts = [
        "#bodies", "#order-box", "#orders .panel-head", "#activity .panel-head", "#bar .view-switch",
        "#bar [data-key='findCommand:']", "#bar [data-key='openPage:general']",
    ]

    /// Whether the tour's light is round the part `selector`, and the part is on show.
    private func lights(_ page: OpenPage, _ selector: String) async throws -> Bool {
        try await page.bool(
            """
            (() => {
              const part = document.querySelector(`\(selector)`);
              const spot = $('#scrim .tour-spot');
              if (!part?.checkVisibility() || !spot || spot.classList.contains('none')) return false;
              const p = part.getBoundingClientRect(), s = spot.getBoundingClientRect();
              return s.left <= p.left && s.top <= p.top && s.right >= p.right && s.bottom >= p.bottom && s.width < p.width + 20;
            })()
            """)
    }

    @Test func aNewKingIsTakenRoundTheCourtOnceItIsOnShowStepByStep() async throws {
        let file = try memoryFile()
        let page = try await OpenPage(memoryFile: file, welcome: .newKing)
        try await page.listen()
        // Kept at once, so a file written later for another reason does not make the King look like an old one.
        #expect(kept(file) == WelcomeMemory(tourSeen: false, firstWorkSeen: false, introduced: [], seenVersion: version))
        try await page.run("ui.isHeld = true; setStillness()")
        // Not over the setup screen: the tour is of the court.
        try await page.say(court(.notInstalled))
        #expect(try await page.string("ui.dialog") == "null")
        try await page.say(court())
        try await waitUntil("the tour") { try await page.bool("ui.dialog?.kind === 'tour'") }
        #expect(try await page.bool("$('#scrim .tour').getAttribute('role') === 'dialog' && $('#scrim .tour').getAttribute('aria-modal') === 'true'"))
        // Nothing behind it can be reached while it stands in front.
        #expect(try await page.bool("$('#court').inert && $('#bar').inert"))
        try await waitUntil("the menu bar to wait") { page.usableMenu().isEmpty }
        for (at, part) in Self.tourParts.enumerated() {
            #expect(try await page.text("#tour-count") == "Court tour · \(at + 1) of \(Self.tourParts.count)")
            #expect(try await lights(page, part), "step \(at + 1) lights \(part)")
            // The focus is on the way on, and the step is said aloud.
            #expect(try await page.bool("document.activeElement.closest('#scrim .tour footer') && document.activeElement.classList.contains('main')"))
            let title = try await page.text("#tour-title")
            try await waitUntil("step \(at + 1) said aloud") { try await page.said("Court tour, \(at + 1) of \(Self.tourParts.count). \(title).") }
            if at > 0 {
                // Back goes back a step, and Next comes forward again.
                try await page.press("#scrim [data-action=tourStep]:not(.main)")
                #expect(try await page.number("ui.dialog.step") == Double(at - 1))
                try await page.press("#scrim .tour .main")
                #expect(try await page.number("ui.dialog.step") == Double(at))
            }
            #expect(try await page.text("#scrim .tour .main") == (at == Self.tourParts.count - 1 ? "Done" : "Next"))
            try await page.press("#scrim .tour .main")
        }
        #expect(try await page.string("ui.dialog") == "null")
        #expect(try await page.bool("!$('#scrim').classList.contains('touring')"))
        try await waitUntil("the tour kept as seen") { kept(file)?.tourSeen == true }
        #expect(try await page.string("document.activeElement.id") == "order-text")
    }

    @Test func theTourCanBeSkippedAndTakenAgainFromHelp() async throws {
        let file = try memoryFile()
        let page = try await OpenPage(memoryFile: file, welcome: .newKing)
        try await page.run("ui.isHeld = true; setStillness()")
        try await page.say(court(orders: [finished(1, id: "a")]))
        try await waitUntil("the tour") { try await page.bool("ui.dialog?.kind === 'tour'") }
        // Escape puts it by, as Skip does.
        try await page.press(key: "Escape")
        #expect(try await page.string("ui.dialog") == "null")
        try await waitUntil("the tour kept as seen") { kept(file)?.tourSeen == true }

        // It does not come again by itself, in this page or the next.
        try await page.run("draw()")
        #expect(try await page.string("ui.dialog") == "null")
        let next = try await OpenPage(memoryFile: file)
        try await next.say(court())
        #expect(try await next.string("ui.dialog") == "null")

        // Help > Court Tour takes it again from the start, even from an open card.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await waitUntil("Court Tour in the menu") { page.web.canDo(.tour) }
        page.web.perform(.tour)
        try await waitUntil("the tour again") { try await page.bool("ui.dialog?.kind === 'tour' && ui.dialog.step === 0") }
        #expect(try await page.string("ui.card") == "null")
        #expect(try await lights(page, Self.tourParts[0]))
        try await page.press("#scrim [data-action=skipTour]")
        #expect(try await page.string("ui.dialog") == "null")
    }

    @Test func theFirstTimeAMemberTakesWorkANoteSaysWhatIsHappeningOnce() async throws {
        let file = try memoryFile(WelcomeMemory(tourSeen: true, firstWorkSeen: false, introduced: WelcomeMemory.laterFeatures, seenVersion: version))
        let page = try await OpenPage(memoryFile: file)
        try await page.listen()
        // An order with no task given out yet: nobody has taken work.
        try await page.say(court(orders: [OrderRecord(order: order("a"))]))
        #expect(try await page.bool("$('#welcome').hidden"))
        // A task that ended while the King was elsewhere is not being taken up: the note waits for one at work.
        try await page.say(court(orders: [OrderRecord(order: order("z", .reported), delegations: [task("t0", of: "z", .completed, "Read the old notes")])]))
        #expect(try await page.bool("$('#welcome').hidden"))
        try await page.say(court(orders: [OrderRecord(order: order("a"), delegations: [task("t1", of: "a", .running, "Mend the almanac")])]))
        try await waitUntil("the note") { try await page.bool("$('#welcome [data-note=firstWork]')") }
        #expect(try await page.text("#welcome [data-note=firstWork] h2") == "A member of the court is at work")
        #expect(try await page.text("#welcome [data-note=firstWork] p").hasPrefix("SENAPATI has taken up \"Mend the almanac\"."))
        // Said aloud as it comes, and named by its heading.
        try await waitUntil("the note said aloud") { try await page.said("A member of the court is at work. SENAPATI has taken up") }
        #expect(try await page.bool("$('#welcome').getAttribute('role') === 'region' && $('#welcome [data-note=firstWork]').getAttribute('aria-labelledby') === 'note-firstWork'"))
        // F6 reaches it, from the top bar.
        try await page.run("firstStop($('#bar')).focus(); moveRegion(1)")
        #expect(try await page.bool("$('#welcome').contains(document.activeElement)"))
        try await page.run("document.activeElement.blur()")

        try await page.press("#welcome [data-action=noteRead]")
        #expect(try await page.bool("$('#welcome').hidden"))
        try await waitUntil("the note kept as read") { kept(file)?.firstWorkSeen == true }
        // Never again: not for the next task, nor after a restart.
        try await page.say(court(orders: [OrderRecord(order: order("b"), delegations: [task("t2", of: "b")])]))
        #expect(try await page.bool("$('#welcome').hidden"))
        let next = try await OpenPage(memoryFile: file)
        try await next.say(court(orders: [OrderRecord(order: order("b"), delegations: [task("t2", of: "b")])]))
        #expect(try await next.bool("$('#welcome').hidden"))
    }

    @Test func theNoteOpensTheWorkItSpeaksOf() async throws {
        let file = try memoryFile(WelcomeMemory(tourSeen: true, firstWorkSeen: false, introduced: WelcomeMemory.laterFeatures, seenVersion: version))
        let page = try await OpenPage(memoryFile: file)
        try await page.say(court(orders: [OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])]))
        try await waitUntil("the note") { try await page.bool("$('#welcome [data-note=firstWork]')") }
        try await page.press("#welcome [data-action=openFirstWork]")
        #expect(try await page.string("ui.card") == "a")
        #expect(try await page.string("ui.cardTask") == "t1")
        try await waitUntil("the note kept as read") { kept(file)?.firstWorkSeen == true }
    }

    @Test func laterFeaturesStayOutOfSightUntilTasksAreFinishedAndAreThenIntroducedOnce() async throws {
        let file = try memoryFile(beforeFeatures)
        let page = try await OpenPage(memoryFile: file)
        try await page.listen()
        try await page.say(court(orders: [finished(2)]))
        // Find past work: not in the bar, the menu bar, the search or on its keys.
        #expect(try await !page.bool("$('#bar [data-action=findPastWork]')"))
        try await waitUntil("the menu without Find Past Work") { !page.web.isShown(.findPastWork) && page.web.canDo(.newOrder) }
        #expect(!page.web.canDo(.findPastWork))
        #expect(try await page.bool("!COMMANDS.find((c) => c.id === 'findPastWork').isShown()"))
        // The chronicle: not on the switch, in the search or on ⌃⌘3.
        #expect(try await page.string("[...$('#bar .view-switch').querySelectorAll('button')].map((b) => b.textContent).join(',')") == "List,Card")
        #expect(try await page.bool("!COMMANDS.find((c) => c.id === 'view-chronicle').isShown()"))
        try await page.run(
            "document.dispatchEvent(new KeyboardEvent('keydown', { key: '3', code: 'Digit3', metaKey: true, ctrlKey: true, bubbles: true }))")
        #expect(try await page.bool("!ui.reads"))
        #expect(try await page.bool("$('#welcome').hidden"))
        // Nor in Settings, Keyboard.
        try await page.run("ACTIONS.openPage('keyboard'); draw()")
        #expect(try await !page.bool("$('#page-body [data-setting=key-findPastWork]')"))
        #expect(try await page.fixedKeys().contains("Show the list or the card: ⌃⌘1 ⌃⌘2"))
        #expect(try await !page.fixedKeys().joined().contains("⌃⌘3"))
        try await page.run("ACTIONS.closePage(); draw()")
        // Nor after a slash in the order box; typed whole, it says it is not here yet.
        let slashedBefore = try await page.slashListed()
        #expect(slashedBefore.contains("/list") && !slashedBefore.contains("/find") && !slashedBefore.contains("/chronicle"))
        #expect(try await page.bool("slashWhy(SLASH_COMMANDS.find((c) => c.word === 'chronicle')) === NOT_YET"))

        // The third finished task brings them out, with a note that introduces them.
        try await page.say(court(orders: [finished(3)]))
        try await waitUntil("the note") { try await page.bool("$('#welcome [data-note=features]')") }
        #expect(try await page.text("#welcome [data-note=features] h2") == "New for you, now the court has finished 3 tasks")
        let introduced = try await page.text("#welcome [data-note=features] ul")
        #expect(introduced.contains("Find past work ⇧⌘F.") && introduced.contains("The chronicle ⌃⌘3."))
        try await waitUntil("the note said aloud") { try await page.said("New for you, now the court has finished 3 tasks. Find past work, ⇧⌘F.") }
        #expect(try await page.bool("$('#bar [data-action=findPastWork]')"))
        #expect(try await page.string("[...$('#bar .view-switch').querySelectorAll('button')].map((b) => b.textContent).join(',')") == "List,Card,Chronicle")
        try await waitUntil("Find Past Work in the menu") { page.web.isShown(.findPastWork) && page.web.canDo(.findPastWork) }
        try await page.run("ACTIONS.openPage('keyboard'); draw()")
        #expect(try await page.bool("$('#page-body [data-setting=key-findPastWork]')"))
        #expect(try await page.fixedKeys().contains("Show the list, the card or the chronicle: ⌃⌘1 ⌃⌘2 ⌃⌘3"))
        try await page.run("ACTIONS.closePage(); draw()")
        let slashedAfter = try await page.slashListed()
        #expect(slashedAfter.contains("/find") && slashedAfter.contains("/chronicle"))

        try await page.press("#welcome [data-action=noteRead]")
        #expect(try await page.bool("$('#welcome').hidden"))
        try await waitUntil("the features kept as introduced") { Set(kept(file)?.introduced ?? []) == Set(WelcomeMemory.laterFeatures) }
        // Once out, they stay out, even when the finished work is deleted; and the note is not said again.
        try await page.say(court())
        #expect(try await page.bool("$('#bar [data-action=findPastWork]') && $('#welcome').hidden"))
        let next = try await OpenPage(memoryFile: file)
        try await next.say(court(orders: [finished(5)]))
        #expect(try await next.bool("$('#bar [data-action=findPastWork]') && $('#welcome').hidden"))
    }

    @Test func afterAnUpdateANoteSaysWhatChangedOnceAndHelpShowsItAgain() async throws {
        let file = try memoryFile(WelcomeMemory(tourSeen: true, firstWorkSeen: true, introduced: WelcomeMemory.laterFeatures, seenVersion: "0.0.9 (1)"))
        let page = try await OpenPage(memoryFile: file, version: "0.1.0 (2)")
        try await page.listen()
        try await page.say(court())
        try await waitUntil("the note") { try await page.bool("$('#welcome [data-note=whatChanged]')") }
        #expect(try await page.text("#welcome [data-note=whatChanged] h2") == "What changed in 0.1.0 (2)")
        #expect(try await page.number("$('#welcome [data-note=whatChanged]').querySelectorAll('li').length") > 0)
        try await waitUntil("the note said aloud") { try await page.said("What changed in 0.1.0 (2). A short tour") }
        try await page.press("#welcome [data-action=noteRead]")
        #expect(try await page.bool("$('#welcome').hidden"))
        try await waitUntil("the version kept as read") { kept(file)?.seenVersion == "0.1.0 (2)" }

        // Not again on the same version.
        let next = try await OpenPage(memoryFile: file, version: "0.1.0 (2)")
        try await next.say(court())
        #expect(try await next.bool("$('#welcome').hidden"))
        // Help > What Changed shows it again, with the focus on it, even from the settings.
        try await next.run("ACTIONS.openPage('general'); draw()")
        try await waitUntil("What Changed in the menu") { next.web.canDo(.whatChanged) }
        next.web.perform(.whatChanged)
        try await waitUntil("the note again") { try await next.bool("$('#welcome [data-note=whatChanged]') && !$('#welcome').hidden") }
        #expect(try await next.string("ui.page") == "null")
        #expect(try await next.bool("document.activeElement === $('#welcome [data-note=whatChanged] [data-action=noteRead]')"))
        // Got it, from the keyboard.
        try await next.run("document.activeElement.click()")
        #expect(try await next.bool("$('#welcome').hidden"))
    }

    @Test func aNewKingIsNotToldWhatChangedAndAnOldOneIsNotToldWhatTheyKnow() async throws {
        // A new King has the tour, and nothing yet to compare.
        let freshFile = try memoryFile()
        let fresh = try await OpenPage(memoryFile: freshFile, welcome: .newKing)
        try await fresh.say(court())
        try await waitUntil("the tour") { try await fresh.bool("ui.dialog?.kind === 'tour'") }
        // Skip, at the first step, puts the tour by for good.
        try await fresh.press("#scrim [data-action=skipTour]")
        try await waitUntil("the tour kept as seen") { kept(freshFile)?.tourSeen == true }
        #expect(try await fresh.bool("$('#welcome').hidden"))

        // A King whose window kept its memory before there was a welcome knows the court and its features,
        // and is told what changed.
        let file = try memoryFile()
        WindowMemory(pageSize: 1.2).write(to: file)
        #expect(WelcomeStart.of(memoryFile: file) == .fromEarlierBuild)
        let old = try await OpenPage(memoryFile: file, welcome: WelcomeStart.of(memoryFile: file))
        try await old.say(court(orders: [OrderRecord(order: order("a"), delegations: [task("t1", of: "a")])]))
        try await waitUntil("what changed") { try await old.bool("$('#welcome [data-note=whatChanged]')") }
        #expect(try await old.string("ui.dialog") == "null")
        #expect(try await old.number("$('#welcome').querySelectorAll('.welcome-note').length") == 1)
        #expect(try await old.bool("$('#bar [data-action=findPastWork]')"))
        #expect(WindowMemory.read(from: file).pageSize == 1.2)
    }

    @Test func aWindowStartsAsANewKingsOnlyWhenNothingWasKeptBefore() throws {
        #expect(WelcomeStart.of(memoryFile: nil) == .settled)
        let file = try memoryFile()
        #expect(WelcomeStart.of(memoryFile: file) == .newKing)
        WindowMemory().write(to: file)
        #expect(WelcomeStart.of(memoryFile: file) == .fromEarlierBuild)
        // A welcome kept by a later build with parts this one cannot read counts them as done.
        let later = Data(#"{"welcome":{"tourSeen":false,"introduced":7}}"#.utf8)
        let read = try JSONDecoder().decode(WindowMemory.self, from: later).welcome
        #expect(read == WelcomeMemory(tourSeen: false, firstWorkSeen: true, introduced: WelcomeMemory.laterFeatures, seenVersion: nil))
    }

    @Test func aCopyBuiltFromSourceHasNoVersionToTellChangesBy() async throws {
        // A King whose window kept its memory before there was a welcome, on a copy run from a build folder.
        let file = try memoryFile(WelcomeStart.fromEarlierBuild.memory(version: "0.1.0 (1)"))
        let page = try await OpenPage(memoryFile: file, version: SystemMacSettings.builtFromSource)
        try await page.say(court())
        #expect(try await page.bool("$('#welcome').hidden"))
        // Help > What Changed still shows the list, under no version.
        try await waitUntil("What Changed in the menu") { page.web.canDo(.whatChanged) }
        page.web.perform(.whatChanged)
        try await waitUntil("the note") { try await page.bool("$('#welcome [data-note=whatChanged]')") }
        #expect(try await page.text("#welcome [data-note=whatChanged] h2") == "What changed")
        try await page.press("#welcome [data-action=noteRead]")
        #expect(try await page.bool("$('#welcome').hidden"))
        // Nothing is kept as read, so the next released version still tells its changes.
        #expect(kept(file)?.seenVersion == nil)
    }

    @Test func theTourNamesTheKeysTheKingGaveThePanels() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        #expect(try await page.string("TOUR[2].text()").hasSuffix("Open it from its head, or with ⌥⌘2."))
        try await page.run("keyChanges.toggleOrders = '⌃⌥O'; keyChanges.toggleActivity = ''")
        #expect(try await page.string("TOUR[2].text()").hasSuffix("Open it from its head, or with ⌃⌥O."))
        #expect(try await page.string("TOUR[3].text()").hasSuffix("Open it from its head."))
    }

    @Test func theLaterFeaturesAreTheSameOnBothSides() async throws {
        let page = try await OpenPage()
        #expect(try await page.string("FEATURES.map((f) => f.id).join(',')") == WelcomeMemory.laterFeatures.joined(separator: ","))
    }
}

extension OpenPage {
    /// The menu bar's commands that can be used now.
    func usableMenu() -> Set<MenuCommand> { Set(MenuCommand.allCases.filter(web.canDo)) }

    /// Keeps everything the page says to a screen reader from now on: the live region holds only the last.
    func listen() async throws {
        try await run("window.saidAloud = []; const tellAlone = tell; tell = (text) => { saidAloud.push(text); tellAlone(text); }")
    }

    /// The rows of Settings, Keyboard's keys that stay as they are: "what: keys".
    func fixedKeys() async throws -> [String] {
        try await string(
            "[...document.querySelectorAll('[data-setting=fixedKeys] .key-row')].map((r) => r.querySelector('.words').textContent + ': ' + [...r.querySelectorAll('kbd')].map((k) => k.textContent).join(' ')).join('\\n')"
        ).components(separatedBy: "\n")
    }

    /// The commands listed over the order box once a slash is typed in it, and the box left empty.
    func slashListed() async throws -> [String] {
        let all = try await string(
            "(() => { orderText.value = '/'; orderText.setSelectionRange(1, 1); boxChanged(); const all = [...document.querySelectorAll('#box-list [role=option] b')].map((b) => b.textContent).join('|'); orderText.value = ''; boxChanged(); return all })()"
        )
        return all.isEmpty ? [] : all.components(separatedBy: "|")
    }

    /// Whether the page has said something aloud that begins with `start`, since `listen`.
    func said(_ start: String) async throws -> Bool {
        try await bool("saidAloud.some((t) => t.startsWith(\(String(decoding: try JSONEncoder().encode(start), as: UTF8.self))))")
    }
}

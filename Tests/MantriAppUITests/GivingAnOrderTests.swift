import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The order box: an order just given taken back, or taken back to be
/// changed; a folder dropped on the window offered as the working folder;
/// and the key that gives an order, chosen in Settings > Keyboard.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
]

private func running(_ id: String, _ text: String, givenAgo seconds: TimeInterval = 0, followUpOf: String? = nil) -> Order {
    Order(
        id: id, text: text, workspacePath: "/Users/me/almanac", status: .running, createdAt: Date().addingTimeInterval(-seconds),
        followUpOf: followUpOf)
}

private func court(_ orders: [OrderRecord] = []) -> CourtEvent {
    let tool = BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: [], signInHint: "")
    return .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: Date()) },
            readiness: ready, backends: [tool], backendChoice: BackendChoice(), workspacePath: "/Users/me/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [], stalls: [],
            keptWorktrees: []))
}

@MainActor private func type(_ words: String, on page: OpenPage) async throws {
    try await page.run("const box = $('#order-text'); box.value += \(String(reflecting: words)); box.dispatchEvent(new Event('input'))")
}

/// Presses Return in the order box, with ⌘ when `command` is set, as a key event the page takes.
@MainActor private func pressReturn(on page: OpenPage, command: Bool = false) async throws {
    try await page.run(
        "$('#order-text').focus(); $('#order-text').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', metaKey: \(command), bubbles: true, cancelable: true}))"
    )
}

/// The keys that stay as they are, as Settings > Keyboard lists them: "what it does keys; …".
@MainActor private func fixedKeys(on page: OpenPage) async throws -> String {
    try await page.string(
        "[...document.querySelectorAll('[data-setting=fixedKeys] .key-row')].map((r) => r.querySelector('.words').textContent + ' ' + [...r.querySelectorAll('kbd')].map((k) => k.textContent).join(' ') + ';').join(' ')"
    )
}

@MainActor private func issued(_ page: OpenPage) async -> [String] {
    await page.court.commands.compactMap { if case .issueOrder(let text, _) = $0 { text } else { nil } }
}

@Suite(.serialized) @MainActor struct GivingAnOrderTests {
    // MARK: Taking an order back

    @Test func anOrderJustGivenCanBeTakenBackAndLeavesTheBoxAsItWas() async throws {
        let page = try await OpenPage()
        try await page.say(court([OrderRecord(order: running("o1", "Paint the gate red"))]))
        #expect(try await page.string("[...$(\"[data-round='o1'] .take-back\").querySelectorAll('button')].map((b) => b.textContent).join()") == "Take back,Change")
        #expect(try await page.text("[data-round='o1'] .take-back .mono").hasSuffix("s"))
        try await type("Oil the hinges", on: page)

        try await page.press("[data-key='takeBack:o1']")
        try await page.waitForCommand(.takeBackOrder(orderID: "o1"))
        #expect(try await page.text("[data-round='o1'] .take-back") == "Taking it back…")
        try await page.say(.orderDeleted(orderID: "o1"))
        #expect(try await !page.bool("$(\"[data-round='o1']\")"))
        #expect(try await page.string("$('#order-text').value") == "Oil the hinges")
        #expect(try await page.text("#toast") == "Order taken back")
    }

    @Test func anOrderTakenBackToChangeComesBackIntoTheBoxWithItsFiles() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        try await type("Paint the gate red", on: page)
        try await page.run("addPastedText('a long note '.repeat(300))")
        try await pressReturn(on: page)
        try await waitUntil("the order") { await issued(page) == ["Paint the gate red"] }
        #expect(await page.court.commands.contains { if case .issueOrder(_, let files?) = $0 { files.count == 1 } else { false } })
        #expect(try await page.string("$('#order-text').value") == "")
        try await page.say(.orderChanged(running("o1", "Paint the gate red")))
        try await type("and blue", on: page)

        try await page.press("[data-key='changeOrder:o1']")
        try await page.waitForCommand(.takeBackOrder(orderID: "o1"))
        try await page.say(.orderDeleted(orderID: "o1"))
        #expect(try await page.string("$('#order-text').value") == "Paint the gate red\nand blue")
        #expect(try await page.string("attached.items.map((i) => i.name).join()") == "Pasted text")
        #expect(try await page.string("document.activeElement.id") == "order-text")
        // Put back as one edit of the box's: ⌘Z takes it out again, and leaves what was being written.
        try await page.run(
            "$('#order-text').dispatchEvent(new KeyboardEvent('keydown', {key: 'z', metaKey: true, bubbles: true, cancelable: true}))")
        #expect(try await page.string("$('#order-text').value") == "and blue")
    }

    @Test func theTimeLeftCountsDownWithoutDrawingTheButtonsAgainAndTheFocusIsNotLostWhenItEnds() async throws {
        let page = try await OpenPage()
        #expect(try await page.number("TAKE_BACK_SECONDS") == CourtContract.takeBackSeconds)
        try await page.say(court([OrderRecord(order: running("o1", "Paint the gate red"))]))
        // The name says how long, once, and does not change with each second.
        #expect(
            try await page.string("$(\"[data-key='takeBack:o1']\").ariaLabel")
                == "Take back your order: Paint the gate red (for 10 seconds after giving it)")
        try await page.run("$(\"[data-key='takeBack:o1']\").focus(); window.heldButton = document.activeElement")
        let before = try await page.text("[data-round='o1'] [data-until]")
        try await Task.sleep(for: .milliseconds(1200))
        try await page.run("tick(); draw()")
        #expect(try await page.bool("document.activeElement === window.heldButton && heldButton.isConnected"))
        #expect(try await page.text("[data-round='o1'] [data-until]") != before)

        // The time ends under the focus: the focus goes to the order box, and the reason is said.
        try await page.run("window.realNow = Date.now; Date.now = () => realNow() + 11000; draw()")
        #expect(try await page.string("document.activeElement.id") == "order-text")
        try await waitUntil("the reason to be said") {
            try await page.text("#live") == "Too late to take back: it was given more than 10 seconds ago."
        }
        try await page.run("Date.now = realNow")
    }

    @Test func afterItsTimeOrOnceWorkIsGivenOutTheLineSaysWhyItCannotBeTakenBack() async throws {
        let page = try await OpenPage()
        let task = Delegation(
            id: "t1", orderID: "busy", persona: .senapati, summary: "Paint it", brief: "Paint it.", status: .running, startedAt: Date())
        try await page.say(
            court([
                OrderRecord(order: running("late", "Count the spoons", givenAgo: 12)),
                OrderRecord(order: running("busy", "Paint the gate"), delegations: [task]),
            ]))
        #expect(
            try await page.text("[data-round='late'] .take-back")
                == "Too late to take back: it was given more than 10 seconds ago. Stop it instead.")
        #expect(
            try await page.text("[data-round='busy'] .take-back") == "Too late to take back: MANTRI has given out work for it. Stop it instead.")
        #expect(try await !page.bool("document.querySelector('[data-action=takeBack]')"))

        // Long after, nothing more is said; and a follow-up is not taken back from here.
        try await page.say(
            court([
                OrderRecord(order: running("old", "Count the spoons", givenAgo: 25)),
                OrderRecord(order: running("more", "And the forks", followUpOf: "old")),
            ]))
        #expect(try await !page.bool("document.querySelector('.take-back')"))
    }

    // MARK: A folder dropped on the window

    @Test func aDroppedFolderIsOfferedAsTheWorkingFolder() async throws {
        let page = try await OpenPage()
        try await page.say(court())
        page.web.folderDropped(URL(fileURLWithPath: "/Users/me/acme"), files: 2)
        try await waitUntil("the offer") { try await page.bool("document.querySelector('.folder-offer')") }
        #expect(
            try await page.text(".folder-offer p")
                == "Make acme the working folder? /Users/me/acme The 2 files dropped with it were not added: drop files on their own to send them.")
        try await page.press("[data-key='useDroppedFolder:']")
        try await page.waitForCommand(.chooseWorkspace(path: "/Users/me/acme"))
        #expect(try await !page.bool("document.querySelector('.folder-offer')"))

        // While an order is at work the folder cannot change, and the offer says so.
        try await page.say(court([OrderRecord(order: running("o1", "Paint the gate", givenAgo: 60))]))
        page.web.folderDropped(URL(fileURLWithPath: "/Users/me/acme"), files: 0)
        try await waitUntil("the offer") { try await page.bool("document.querySelector('.folder-offer')") }
        #expect(try await page.text(".folder-offer p") == "acme can be the working folder once the orders at work have ended. /Users/me/acme")
        #expect(try await !page.bool("document.querySelector('[data-action=useDroppedFolder]')"))
        try await page.press("[data-key='dropFolderOffer:']")
        #expect(try await !page.bool("document.querySelector('.folder-offer')"))
    }

    @Test func whatIsDroppedIsToldApartIntoFoldersAndFiles() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("mantri-drop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("acme")
        let file = base.appendingPathComponent("notes.txt")
        // An app is a folder on disk, but a file as Finder shows it, and as the order box takes it.
        let app = base.appendingPathComponent("Tool.app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: file)
        let dropped = DroppedItems([file, folder, app])
        #expect(dropped.folders.map(\.lastPathComponent) == ["acme"])
        #expect(dropped.files.map(\.lastPathComponent) == ["notes.txt", "Tool.app"])
        #expect(DroppedItems([file]).folders.isEmpty)
    }

    // MARK: The key that gives an order

    @Test func theKeyThatGivesAnOrderIsChosenKeptAndShown() async throws {
        let memory = FileManager.default.temporaryDirectory.appendingPathComponent("mantri-send-key-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: memory) }
        let page = try await OpenPage(memoryFile: memory)
        try await page.say(court())
        #expect(try await page.text("#order-box .keys") == "⏎ give · ⌥⏎ new line")
        #expect(try await page.string("$('#give').ariaLabel") == "Give Order (Return)")
        try await type("First", on: page)
        try await pressReturn(on: page)
        try await waitUntil("the order") { await issued(page) == ["First"] }

        try await page.run("ACTIONS.openPage('keyboard'); draw()")
        #expect(try await fixedKeys(on: page).contains("Give the order ⏎; A new line in the order box ⌥⏎;"))
        try await page.run(
            "const s = document.querySelector('select[data-send-key]'); s.value = 'command'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        try await waitUntil("the choice to be kept") { WindowMemory.read(from: memory).sendKey == .commandReturn }
        #expect(try await fixedKeys(on: page).contains("Give the order ⌘⏎; A new line in the order box ⏎ ⌥⏎;"))
        #expect(try await page.text("[data-setting=sendKey] .note") == "In the order box. Return makes a new line.")
        try await page.run("ACTIONS.closePage(); draw()")
        #expect(try await page.text("#order-box .keys") == "⌘⏎ give · ⏎ new line")
        #expect(try await page.string("$('#give').ariaLabel") == "Give Order (Command-Return)")

        // Return alone no longer gives the order; ⌘Return does.
        try await type("Second", on: page)
        try await pressReturn(on: page)
        try await page.say()
        #expect(await issued(page) == ["First"])
        try await pressReturn(on: page, command: true)
        try await waitUntil("the order") { await issued(page) == ["First", "Second"] }

        // A command at the start of the box runs on the same key: Return alone leaves it there to go on writing.
        try await type("?", on: page)
        #expect(try await page.text("#box-tip").hasPrefix("⌘⏎ give · ⏎ new line · ↑ last order"))
        try await page.run("const box = $('#order-text'); box.value = ''; box.dispatchEvent(new Event('input'))")
        try await type("/feedback The arrows are slow", on: page)
        #expect(try await page.text("#box-tip").contains("⌘⏎ opens it in your browser"))
        try await pressReturn(on: page)
        try await page.say()
        #expect(page.opened.isEmpty)
        #expect(try await page.string("$('#order-text').value") == "/feedback The arrows are slow")
        try await pressReturn(on: page, command: true)
        try await waitUntil("the feedback page to open") { !page.opened.isEmpty }
        #expect(try await page.string("$('#order-text').value") == "")
        #expect(await issued(page) == ["First", "Second"])

        // The next launch keeps the choice.
        let next = try await OpenPage(memoryFile: memory)
        try await next.say(court())
        #expect(try await next.text("#order-box .keys") == "⌘⏎ give · ⏎ new line")
    }
}

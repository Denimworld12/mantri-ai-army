import AppKit
import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// Settings > Appearance: the letters for the window, for reading and for
/// code; the width a card opens at, and keeping cards large; and the key to
/// what each state's colour and mark mean, on the page and in the README.

// MARK: - A court to show

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
]

private let claude = BackendStatus(
    id: .claude, displayName: "Claude Code", readiness: ready,
    abilities: BackendAbilities(
        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true, resumes: true,
        listsModels: false),
    accounts: [], signInHint: "In the Terminal, run: claude")

private func reported(_ id: String, _ text: String) -> OrderRecord {
    OrderRecord(
        order: Order(id: id, text: text, workspacePath: "/work/almanac", status: .reported, createdAt: start),
        report: Report(id: "r\(id)", orderID: id, text: "Done: `swift test` passes.", createdAt: start))
}

private func snapshot(_ orders: [OrderRecord] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, backends: [claude], backendChoice: BackendChoice(), workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: [], waitingOrderIDs: [], stalls: []))
}

/// A folder of its own for the window's memory, gone when the test ends.
private final class MemoryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mantri-appearance-\(UUID().uuidString)")
    var file: URL { url.appendingPathComponent("window.json") }

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    var kept: WindowMemory { WindowMemory.read(from: file) }
}

extension OpenPage {
    /// Chooses from a menu on the Appearance page, as the King does, and goes back to the court.
    fileprivate func chooseOnAppearance(_ select: String, _ value: String) async throws {
        try await run(
            "ACTIONS.openPage('appearance'); draw(); const s = $(`#page select[\(select)]`); s.value = '\(value)'; s.dispatchEvent(new Event('change', {bubbles: true})); ACTIONS.closePage(); draw()"
        )
    }
    /// The letters an element is drawn in, as the page works them out, without quotes: one WebKit
    /// gives back `"MANTRI Sans", …` and another `MANTRI Sans, …` for the same letters.
    fileprivate func letters(_ selector: String) async throws -> String {
        try await string("getComputedStyle(document.querySelector(`\(selector)`)).fontFamily.replaceAll('\"', '')")
    }
    /// Whether the open card fills the window.
    fileprivate var cardIsFull: Bool {
        get async throws { try await bool("$('#card-room').classList.contains('full') && ui.isCardFull") }
    }
    /// How wide the open card may be, and whether it is one with its thread beside it, as "1180px thread".
    fileprivate func cardMaxWidth() async throws -> String {
        try await string("getComputedStyle($('.card')).maxWidth + ($('.card').classList.contains('has-thread') ? ' thread' : '')")
    }
}

// MARK: - Kept between launches

@Suite struct KeptAppearanceTests {
    @Test func theCourtsOwnLettersAndStandardCardsUntilTheKingChoosesOtherwise() throws {
        let folder = try MemoryFolder()
        #expect(WindowMemory().fonts == Fonts(app: .court, reading: .app, code: .court))
        #expect(WindowMemory().cardSize == .standard)
        #expect(!WindowMemory().keepsCardsLarge)
        // A file from before these choices were kept reads as the defaults.
        try Data(#"{"pageSize":1.2,"sounds":false}"#.utf8).write(to: folder.file)
        #expect(folder.kept == WindowMemory(pageSize: 1.2, sounds: false))
        // A choice a later app made that this one does not know falls back alone; the rest is kept.
        try Data(#"{"fonts":{"app":"serif","reading":"handwriting","code":"menlo"},"cardSize":"huge","keepsCardsLarge":true}"#.utf8)
            .write(to: folder.file)
        #expect(folder.kept == WindowMemory(fonts: Fonts(app: .serif, reading: .app, code: .menlo), keepsCardsLarge: true))
        let chosen = WindowMemory(fonts: Fonts(app: .system, reading: .serif, code: .system), cardSize: .wide, keepsCardsLarge: true)
        chosen.write(to: folder.file)
        #expect(folder.kept == chosen)
    }
}

// MARK: - The window

@Suite(.serialized) @MainActor struct AppearanceTests {
    @Test func eachOfTheThreeLettersShowsAtOnceAndIsKeptThroughARestart() async throws {
        let folder = try MemoryFolder()
        do {
            let page = try await OpenPage(memoryFile: folder.file)
            try await page.say(snapshot([reported("a", "Run the tests")]))
            try await page.run("ACTIONS.openCard('a'); draw()")
            // As the window always was: its own letters everywhere, and reading in the window's.
            let body = try await page.letters("body"), prose = try await page.letters(".card .prose")
            let code = try await page.letters(".card .prose code")
            #expect(body.hasPrefix("MANTRI Sans"), "\(body)")
            #expect(prose.hasPrefix("MANTRI Sans"), "\(prose)")
            #expect(code.hasPrefix("MANTRI Mono"), "\(code)")

            // The window's letters: reading follows them, as it is set to.
            try await page.chooseOnAppearance("data-font=app", "serif")
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.letters("body").hasPrefix("ui-serif"))
            #expect(try await page.letters(".card .prose").hasPrefix("ui-serif"))
            // Reading on its own.
            try await page.chooseOnAppearance("data-font=reading", "rounded")
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.letters("body").hasPrefix("ui-serif"))
            #expect(try await page.letters(".card .prose").hasPrefix("ui-rounded"))
            // Code.
            try await page.chooseOnAppearance("data-font=code", "menlo")
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.letters(".card .prose code").hasPrefix("Menlo"))
            // A choice the page does not know changes nothing.
            try await page.run("chooseFont('code', 'comic'); chooseFont('size', 'court')")
            #expect(try await page.string("looks.fonts.code") == "menlo")
            try await waitUntil("the letters to be kept") {
                folder.kept.fonts == Fonts(app: .serif, reading: .rounded, code: .menlo)
            }
        }
        // After a restart the window is drawn in them from the start, and the menus say so.
        let page = try await OpenPage(memoryFile: folder.file)
        try await page.say(snapshot([reported("a", "Run the tests")]))
        #expect(try await page.letters("body").hasPrefix("ui-serif"))
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.letters(".card .prose").hasPrefix("ui-rounded"))
        #expect(try await page.letters(".card .prose code").hasPrefix("Menlo"))
        try await page.run("ACTIONS.closeCard(); ACTIONS.openPage('appearance'); draw()")
        #expect(try await page.string("$('#page select[data-font=app]').value") == "serif")
        #expect(try await page.string("$('#page select[data-font=reading]').value") == "rounded")
        #expect(try await page.string("$('#page select[data-font=code]').value") == "menlo")
        // Find a setting knows them.
        #expect(try await page.string("findSettings('font').map((s) => s.id).join()") == "appFont,readingFont,codeFont")
    }

    @Test func cardsOpenAtTheChosenSizeAndCanStayLargeAndBothAreKept() async throws {
        let folder = try MemoryFolder()
        let orders = [reported("a", "Run the tests"), reported("b", "Tidy the docs")]
        do {
            let page = try await OpenPage(memoryFile: folder.file)
            try await page.say(snapshot(orders))
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.cardMaxWidth() == "1180px thread")
            #expect(try await !page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); draw()")

            try await page.chooseOnAppearance("data-card-size", "narrow")
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.cardMaxWidth() == "920px thread")
            try await page.run("ACTIONS.closeCard(); draw()")

            try await page.chooseOnAppearance("data-card-size", "wide")
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.cardMaxWidth() == "1520px thread")
            // Made to fill the window, it does, whatever it opened at; the next one opens as chosen.
            try await page.run("ACTIONS.resizeCard(); draw()")
            #expect(try await page.cardIsFull)
            #expect(try await page.cardMaxWidth() == "none thread")
            try await page.run("ACTIONS.closeCard(); ACTIONS.openCard('b'); draw()")
            #expect(try await !page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); draw()")

            // Filling the window: every card opens so, even after one was made smaller.
            try await page.chooseOnAppearance("data-card-size", "full")
            try await page.run("ACTIONS.openCard('a'); draw()")
            #expect(try await page.cardIsFull)
            try await page.run("ACTIONS.resizeCard(); draw()")
            #expect(try await !page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); ACTIONS.openCard('b'); draw()")
            #expect(try await page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); draw()")

            // Keep cards large: a card made to fill the window leaves the next one filling it, until one is made smaller.
            try await page.chooseOnAppearance("data-card-size", "standard")
            try await page.run("ACTIONS.openPage('appearance'); draw()")
            #expect(try await page.string("$('#page [data-action=toggleKeepsCardsLarge]').getAttribute('aria-checked')") == "false")
            try await page.press("#page [data-action=toggleKeepsCardsLarge]")
            #expect(try await page.string("$('#page [data-action=toggleKeepsCardsLarge]').getAttribute('aria-checked')") == "true")
            try await page.run("ACTIONS.closePage(); ACTIONS.openCard('a'); draw()")
            #expect(try await !page.cardIsFull)
            try await page.run("ACTIONS.resizeCard(); ACTIONS.closeCard(); ACTIONS.openCard('b'); draw()")
            #expect(try await page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); ACTIONS.openCard('a'); draw()")
            #expect(try await page.cardIsFull)
            try await page.run("ACTIONS.resizeCard(); ACTIONS.closeCard(); ACTIONS.openCard('b'); draw()")
            #expect(try await !page.cardIsFull)
            try await waitUntil("both to be kept") { folder.kept.cardSize == .standard && folder.kept.keepsCardsLarge }

            // Without it, a card made to fill the window is the only one that does.
            try await page.run("ACTIONS.closeCard(); ACTIONS.toggleKeepsCardsLarge(); ACTIONS.openCard('a'); ACTIONS.resizeCard(); draw()")
            #expect(try await page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); ACTIONS.openCard('b'); draw()")
            #expect(try await !page.cardIsFull)
            try await page.run("ACTIONS.closeCard(); ACTIONS.toggleKeepsCardsLarge(); draw()")
            try await page.chooseOnAppearance("data-card-size", "narrow")
            try await waitUntil("the last choices to be kept") { folder.kept.cardSize == .narrow && folder.kept.keepsCardsLarge }
        }
        // After a restart cards open as they were left, and the page says so.
        let page = try await OpenPage(memoryFile: folder.file)
        try await page.say(snapshot(orders))
        try await page.run("ACTIONS.openCard('a'); draw()")
        #expect(try await page.cardMaxWidth() == "920px thread")
        try await page.run("ACTIONS.resizeCard(); ACTIONS.closeCard(); ACTIONS.openCard('b'); draw()")
        #expect(try await page.cardIsFull)
        try await page.run("ACTIONS.closeCard(); ACTIONS.openPage('appearance'); draw()")
        #expect(try await page.string("$('#page select[data-card-size]').value") == "narrow")
        #expect(try await page.string("$('#page [data-action=toggleKeepsCardsLarge]').getAttribute('aria-checked')") == "true")
        #expect(try await page.string("findSettings('maximise').map((s) => s.id).join()") == "cardSize,keepsCardsLarge")
    }

    /// The key is drawn from the values the court's marks are drawn with; this holds it to the states
    /// the window shows, and the README's key to the page's.
    @Test func theKeyOnThePageAndInTheReadmeSaysWhatTheCodeShows() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())

        // Every look a figure or a row is drawn in is in the key, once; `off` is the court not yet started.
        #expect(
            try await page.string(
                "Object.keys(LOOK_MARKS).filter((l) => l !== 'off').sort().join() === STATE_KEY.map((r) => r.look).sort().join()")
                == "true")
        // Each task's state is shown in the colour and mark its look has in the key.
        #expect(
            try await page.string(
                "Object.entries(TASK_STATES).filter(([, s]) => LOOK_COLOURS[s.look] !== s.colour).map(([k]) => k).join()") == "")
        // Each order's state is shown as one of the key's pairs of colour and mark.
        #expect(
            try await page.string(
                "Object.entries(ORDER_STATES).filter(([k, s]) => !stateKey().some((r) => r.colour === s.colour && r.shape === ORDER_MARKS[k])).map(([k]) => k).join()"
            ) == "")
        // Waiting and needing the King's word differ in colour and in mark, so neither is told by one alone.
        #expect(try await page.bool("LOOK_COLOURS.wait !== LOOK_COLOURS.ask && LOOK_MARKS.wait !== LOOK_MARKS.ask"))
        // A figure's details are coloured by the same table.
        #expect(try await page.bool("['work', 'fail', 'flag', 'wait', 'ask', 'done', 'stop', 'idle'].every((l) => LOOK_COLOURS[l])"))

        // The page draws the key, each row with its mark in its colour.
        try await page.run("ACTIONS.openPage('appearance'); draw()")
        #expect(try await page.number("document.querySelectorAll('#page .state-key li').length") == 8)
        #expect(
            try await page.string(
                "stateKey().filter((r) => { const li = $(`#page .state-key li[data-look=${r.look}]`); const mark = li?.querySelector('svg.mark'); return !mark || mark.dataset.mark !== r.shape || !mark.classList.contains(r.colour) || !li.textContent.includes(r.meaning); }).map((r) => r.look).join()"
            ) == "")
        #expect(try await page.text("#page .state-key li[data-look=fail] .key-colour") == "Red cross")
        #expect(try await page.string("findSettings('legend')[0].id") == "stateKey")

        // The README's key is the page's, row for row: colour, its value, mark and meaning.
        let rows = try await page.string(
            "stateKey().map((r) => `| ${r.name} | ${r.colourName} (\\`${r.hex}\\`) | ${statusMarkName(r.shape)} | ${r.meaning} |`).join('\\n')")
        #expect(rows.contains("| Failed | Red (`#ff7f6e`) | cross | Ended with an error. |"))
        let readme = try String(contentsOf: Self.root.appendingPathComponent("README.md"), encoding: .utf8)
        let table = readme.components(separatedBy: "<!-- state-key:").dropFirst().first?
            .components(separatedBy: "\n").dropFirst(3).prefix { $0.hasPrefix("|") }.joined(separator: "\n")
        #expect(table == rows)
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

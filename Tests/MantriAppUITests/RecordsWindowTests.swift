import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// The Records page of the settings, and the account menus on the Accounts
/// page, in the window's page as it runs in the app: the shipped files in a
/// web view, fed with real court events.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func account(_ id: String, _ label: String) -> AccountStatus {
    AccountStatus(id: id, backend: .claude, label: label, configPath: id == "claude:ordinary" ? nil : "/Users/me/.claude-\(label)", readiness: ready)
}

private func tool(accounts: [AccountStatus], forMantri: String? = nil, forMembers: String? = nil) -> BackendStatus {
    BackendStatus(
        id: .claude, displayName: "Claude Code", readiness: ready,
        abilities: BackendAbilities(
            steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
            resumes: true, listsModels: false),
        accounts: accounts, accountForMantri: forMantri, accountForMembers: forMembers)
}

private func snapshot(keepForDays: Int? = nil, backends: [BackendStatus] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, backends: backends, workspacePath: "/work/almanac", orders: [], runningOrderIDs: [], stalls: [],
            keepForDays: keepForDays))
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
}

extension OpenPage {
    /// Chooses `value` in the settings page's menu found by `selector`, as a person does.
    fileprivate func choose(_ selector: String, _ value: String) async throws {
        try await run("const s = $('#page \(selector)'); s.value = '\(value)'; s.dispatchEvent(new Event('change', {bubbles: true}))")
    }
}

@Suite(.serialized) @MainActor struct RecordsWindowTests {
    @Test func howLongOrdersAreKeptIsShownAndChosen() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ACTIONS.openPage('records'); draw()")
        #expect(try await page.string("$('#page select[data-keep-for]').value") == "")
        #expect(try await page.text("#page [data-setting=keepFor]").contains("Every ended order stays until you delete it"))

        try await page.choose("select[data-keep-for]", "30")
        try await page.waitForCommand(.setKeepFor(days: 30))
        try await page.say(.keepForChanged(days: 30))
        #expect(try await page.string("$('#page select[data-keep-for]').value") == "30")
        #expect(try await page.text("#page [data-setting=keepFor]").contains("older than 30 days are removed each time MANTRI opens"))

        try await page.choose("select[data-keep-for]", "")
        try await page.waitForCommand(.setKeepFor(days: nil))
        try await page.say(.keepForChanged(days: nil))
        #expect(try await page.string("$('#page select[data-keep-for]').value") == "")

        // A span the menu does not offer, set by another app, is shown as it is.
        try await page.say(snapshot(keepForDays: 14))
        #expect(try await page.string("$('#page select[data-keep-for]').value") == "14")
        // Found by what the King may call it.
        try await page.run("ui.findQuery = 'retention'; draw()")
        #expect(try await page.text("#page-list").contains("Keep ended orders"))
    }

    @Test func deletingEveryOrderAndResettingEachAskFirst() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ACTIONS.openPage('records'); draw()")

        try await page.press("#page [data-action=askToClear][data-value=deleteAllContent]")
        #expect(try await page.text("#dialog-title") == "Delete every order?")
        #expect(try await page.text("#dialog-text").contains("Settings, accounts, directions and saved orders stay"))
        try await page.press("#scrim [data-action=cancel]")
        #expect(try await page.bool("$('#scrim').hidden"))

        try await page.press("#page [data-action=askToClear][data-value=resetEverything]")
        #expect(try await page.text("#dialog-title") == "Reset MANTRI?")
        try await page.press("#scrim [data-action=cancel]")
        // Nothing was sent while the King only looked.
        #expect(await !page.court.commands.contains(.deleteAllContent))
        #expect(await !page.court.commands.contains(.resetEverything))

        try await page.press("#page [data-action=askToClear][data-value=deleteAllContent]")
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.deleteAllContent)
        try await page.press("#page [data-action=askToClear][data-value=resetEverything]")
        try await page.press("#scrim [data-action=confirm]")
        try await page.waitForCommand(.resetEverything)
    }

    @Test func whatGoesOutFromThisMacIsListedAsTheReadmeSaysIt() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.run("ACTIONS.openPage('records'); draw()")
        let shown = try await page.string("JSON.stringify(GOES_OUT.map((r) => [r.what, r.to, r.when]))")
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(shown.utf8)) as? [[String]])
        #expect(rows.count >= 5)
        #expect(try await page.number("document.querySelectorAll('#page ul.goes-out li').length") == Double(rows.count))
        #expect(try await page.text("#page ul.goes-out").contains("GitHub, through your own gh and its sign-in"))

        // The README's table, under its heading, row for row.
        let readme = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        let section = try #require(text.components(separatedBy: "#### What goes out from this Mac").dropFirst().first)
        let table = section.components(separatedBy: "\n").drop { !$0.hasPrefix("| What") }.dropFirst(2).prefix { $0.hasPrefix("|") }
        let written = table.map { row in
            row.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
        }
        #expect(written == rows)
    }

    @Test func aToolWithSeveralAccountsChoosesTheOneForMantriAndForTheMembers() async throws {
        let page = try await OpenPage()
        let one = [account("claude:ordinary", "Ordinary")]
        try await page.say(snapshot(backends: [tool(accounts: one)]))
        try await page.run("ACTIONS.openPage('accounts'); draw()")
        // One account leaves nothing to choose.
        #expect(try await page.number("document.querySelectorAll('#page select[data-account-for]').length") == 0)

        let two = one + [account("claude:work", "Work")]
        try await page.say(snapshot(backends: [tool(accounts: two, forMantri: "claude:work")]))
        #expect(try await page.string("$('#page select[data-account-for=mantri]').value") == "claude:work")
        #expect(try await page.string("$('#page select[data-account-for=members]').value") == "")
        #expect(try await page.text("#page [data-setting=accountChoice]").contains("MANTRI's own account"))

        try await page.choose("select[data-account-for=members]", "claude:work")
        try await page.waitForCommand(.chooseAccount(backend: .claude, use: .members, accountID: "claude:work"))
        try await page.choose("select[data-account-for=mantri]", "")
        try await page.waitForCommand(.chooseAccount(backend: .claude, use: .mantri, accountID: nil))
    }

    @Test func aResetCourtLeavesTheWindowWithNothingItKept() async throws {
        let folder = try MemoryFolder()
        WindowMemory(drafts: ["order": "Half an order"], pageSize: 1.2, sounds: false, figureLabel: .nothing, keys: ["give": "⇧⌘G"])
            .write(to: folder.file)
        let page = try await OpenPage(memoryFile: folder.file)
        try await page.say(snapshot())
        #expect(page.web.pageSize == 1.2)
        let asked = await page.court.commands.filter { $0 == .refresh }.count

        await page.court.say(.courtReset)
        try await waitUntil("the window to forget what it kept") { WindowMemory.read(from: folder.file) == WindowMemory() }
        #expect(page.web.keys.isEmpty)
        #expect(page.web.pageSize == 1)
        // The page is loaded again, and asks the court for everything afresh.
        try await waitUntil("the page to ask again") { await page.court.commands.filter { $0 == .refresh }.count > asked }
    }
}

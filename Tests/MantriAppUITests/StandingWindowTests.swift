import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// Directions, the folder's own rules and saved orders, in the window's page
/// as it runs in the app: the shipped files in a web view, fed with real
/// court events.

private let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
private let start = Date(timeIntervalSince1970: 1_790_000_000)

private let members = [
    PersonaInfo(id: .mantri, name: "MANTRI", title: "Chief minister", kind: .orchestrator),
    PersonaInfo(id: .acharya, name: "ACHARYA", title: "Scholar", kind: .agent),
    PersonaInfo(id: .senapati, name: "SENAPATI", title: "General", kind: .agent),
    PersonaInfo(id: .sarathi, name: "SARATHI", title: "Charioteer", kind: .service),
    PersonaInfo(id: .doot, name: "DOOT", title: "Messenger", kind: .service),
]

private func snapshot(orders: [OrderRecord] = [], standing: Standing? = Standing()) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), stalls: [], standing: standing))
}

private func direction(_ id: String, _ text: String, minutes: Double = 0) -> Direction {
    Direction(id: id, text: text, createdAt: start.addingTimeInterval(minutes * 60), changedAt: start.addingTimeInterval(minutes * 60))
}

private func saved(_ id: String, _ name: String, _ text: String) -> OrderTemplate {
    OrderTemplate(id: id, name: name, text: text, createdAt: start, changedAt: start)
}

private let rules = FolderRules(
    files: [RulesFile(path: "AGENTS.md", characters: 1_200, text: "Run the tests with make check.\n<b>Never</b> edit generated/.")],
    skills: [FolderSkill(name: "release", summary: "Cut a release.", path: ".claude/skills/release/SKILL.md")], given: true,
    isDecided: true, checkedAt: start)

extension OpenPage {
    /// Types into a box of the settings page as a person does: the box changes and says so.
    func typeInSetting(_ words: String, into key: String) async throws {
        let json = String(decoding: try JSONEncoder().encode(words), as: UTF8.self)
        try await run(
            "const box = withKey('\(key)'); box.focus(); box.value = \(json); box.dispatchEvent(new Event('input', {bubbles: true}))")
    }
    func value(of key: String) async throws -> String { try await string("withKey('\(key)')?.value ?? 'missing'") }
    func submit(_ key: String) async throws { try await run("withKey('\(key)').closest('form').requestSubmit()") }
    func openPage(_ page: String) async throws { try await run("ACTIONS.openPage('\(page)'); draw()") }
}

@Suite(.serialized) @MainActor struct StandingWindowTests {
    @Test func directionsAreAddedChangedAndRemovedFromTheirPage() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot())
        try await page.openPage("directions")
        #expect(try await page.text("#page-body [data-setting=directions] > header .mono") == "0 in force")
        #expect(try await page.text("#page-body .none").hasPrefix("None yet."))

        // What is typed outlasts a drawing for an event that changes the page.
        try await page.typeInSetting("Use pnpm, never npm.", into: "new-direction")
        let old = DirectionChange(directionID: "d0", kind: .removed, text: "Use yarn.", at: start)
        try await page.say(.standingChanged(Standing(history: [old], folderRules: rules)))
        #expect(try await page.text("#page-body [data-setting=directionHistory] > header .mono") == "1 change")
        #expect(try await page.value(of: "new-direction") == "Use pnpm, never npm.")
        try await page.submit("new-direction")
        try await page.waitForCommand(.addDirection(text: "Use pnpm, never npm."))
        #expect(try await page.value(of: "new-direction") == "")

        let pnpm = direction("d1", "Use pnpm, never npm.")
        let english = direction("d2", "Write British English.", minutes: 5)
        let history = [
            DirectionChange(directionID: "d1", kind: .added, text: pnpm.text, at: start),
            DirectionChange(directionID: "d2", kind: .added, text: english.text, at: english.createdAt),
            DirectionChange(directionID: "d3", kind: .added, text: "Ask before deleting.", at: english.createdAt),
            DirectionChange(directionID: "d3", kind: .removed, text: "Ask before deleting.", at: english.createdAt),
        ]
        try await page.say(.standingChanged(Standing(directions: [pnpm, english], history: history)))
        #expect(try await page.text("#page-body [data-setting=directions] > header .mono") == "2 in force")
        #expect(
            try await page.string("[...document.querySelectorAll('.direction .said')].map((s) => s.textContent).join(' | ')")
                == "Use pnpm, never npm. | Write British English.")

        // Changing one: its words in a box, sent with ⌘⏎.
        try await page.press(".direction [data-action=editDirection][data-value=d2]")
        #expect(try await page.value(of: "edit-direction") == "Write British English.")
        try await page.typeInSetting("Write British English, with -ise.", into: "edit-direction")
        try await page.run(
            "withKey('edit-direction').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', metaKey: true, bubbles: true, cancelable: true}))")
        try await page.waitForCommand(.changeDirection(id: "d2", text: "Write British English, with -ise."))
        #expect(try await page.bool("!withKey('edit-direction')"))

        // Escape leaves a change unsaved, and Settings open.
        try await page.press(".direction [data-action=editDirection][data-value=d1]")
        try await page.typeInSetting("Use yarn.", into: "edit-direction")
        try await page.press(key: "Escape")
        #expect(try await page.bool("!withKey('edit-direction') && ui.page === 'directions'"))
        #expect(await !page.court.commands.contains(.changeDirection(id: "d1", text: "Use yarn.")))

        try await page.press(".direction [data-action=removeDirection][data-value=d1]")
        try await page.waitForCommand(.removeDirection(id: "d1"))

        // The history, newest first, can put back what was removed.
        #expect(
            try await page.string("[...document.querySelectorAll('.history .change .chip')].map((c) => c.textContent).join(' ')")
                == "Removed Added Added Added")
        try await page.press(".history [data-action=putBackDirection]")
        try await page.waitForCommand(.addDirection(text: "Ask before deleting."))

        // A refusal is said beside the directions.
        try await page.withTheClockStill {
            try await page.typeInSetting("Use pnpm, never npm.", into: "new-direction")
            try await page.submit("new-direction")
            try await page.say(.settingRefused("That direction is already in force here."))
            #expect(try await page.text("#page-body [data-setting=directions] .refusal") == "That direction is already in force here.")
        }
    }

    @Test func theWorkingFolderPageShowsTheFoldersOwnRules() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(standing: Standing(folderRules: rules)))
        try await page.openPage("folder")
        #expect(try await page.text("[data-setting=rules] .item-row .note") == "Found AGENTS.md and 1 skill; each task is given them")
        #expect(try await page.text("[data-setting=rules] .found-rules").contains("Cut a release."))
        #expect(try await page.text("[data-setting=rules] .found-rules li .note").contains("1,200 characters"))
        // The words a task would be given can be read, as words.
        #expect(try await page.string("$('[data-setting=rules] .found-rules .rules-text').textContent") == "Run the tests with make check.\n<b>Never</b> edit generated/.")
        #expect(try await page.string("$('[data-setting=rules] [role=switch]').ariaChecked") == "true")

        try await page.press("[data-setting=rules] [data-action=giveFolderRules]")
        try await page.waitForCommand(.giveFolderRules(gives: false))
        try await page.press("[data-setting=rules] [data-action=checkFolderRules]")
        try await page.waitForCommand(.checkFolderRules)

        var off = rules
        off.given = false
        try await page.say(.standingChanged(Standing(folderRules: off)))
        #expect(try await page.text("[data-setting=rules] .item-row .note") == "Found AGENTS.md and 1 skill; tasks are not given them")
        var unasked = off
        unasked.isDecided = false
        try await page.say(.standingChanged(Standing(folderRules: unasked)))
        #expect(try await page.text("[data-setting=rules] .item-row .note") == "Found AGENTS.md and 1 skill; not given until you trust this folder")
        try await page.say(.standingChanged(Standing(folderRules: FolderRules(checkedAt: start))))
        #expect(try await page.text("[data-setting=rules] .item-row .note") == "No rules file or skill at the top of this folder")

        // Find a setting finds it by the file's name.
        try await page.run("const f = $('#find-setting'); f.value = 'agents.md'; f.dispatchEvent(new Event('input', {bubbles: true}))")
        #expect(try await page.text("#page-list") == "The folder's own rulesWorking folder")
    }

    /// The folder's switch for steps the app runs for the court: Ask every time, or Auto for safe steps,
    /// which can be chosen only in a folder the King trusts.
    @Test func theWorkingFolderPageOffersAutoForSafeStepsOnlyInATrustedFolder() async throws {
        let page = try await OpenPage()
        var untrusted = rules
        untrusted.given = false
        try await page.say(snapshot(standing: Standing(folderRules: untrusted)))
        try await page.openPage("folder")
        #expect(try await page.text("[data-setting=steps] .item-row .note") == "Every step waits for your click")
        #expect(try await page.value(of: "steps") == "askEveryTime")
        #expect(try await page.bool("$('[data-setting=steps] option[value=autoForSafeSteps]').disabled"))
        #expect(try await page.text("#page").contains("Auto for safe steps works only in a folder you trust."))

        try await page.say(.standingChanged(Standing(folderRules: rules)))
        #expect(try await !page.bool("$('[data-setting=steps] option[value=autoForSafeSteps]').disabled"))
        try await page.run(
            "const s = withKey('steps'); s.value = 'autoForSafeSteps'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        try await page.waitForCommand(.setStepMode(mode: .autoForSafeSteps))
        try await page.say(.standingChanged(Standing(folderRules: rules, stepMode: .autoForSafeSteps)))
        #expect(
            try await page.text("[data-setting=steps] .item-row .note") == "Safe steps run without a click; each one is written in the task's activity")
        // Trust taken back: still set, but it says nothing runs by itself.
        try await page.say(.standingChanged(Standing(folderRules: untrusted, stepMode: .autoForSafeSteps)))
        #expect(try await page.text("[data-setting=steps] .item-row .note") == "Set to Auto, but nothing runs by itself until you trust this folder")
        // A refusal is said beside the switch.
        try await page.withTheClockStill {
            try await page.run("const s = withKey('steps'); s.value = 'askEveryTime'; s.dispatchEvent(new Event('change', {bubbles: true}))")
            try await page.waitForCommand(.setStepMode(mode: .askEveryTime))
            try await page.say(.settingRefused("The choice could not be written to the court's records."))
            #expect(try await page.text("[data-setting=steps] .refusal") == "The choice could not be written to the court's records.")
        }
    }

    /// A switch for each step on the Working folder page: Asks, Off, and Runs without asking for a step that
    /// only reads, offered only in a trusted folder. A standing word shows here and is taken back here.
    @Test func eachStepHasItsOwnSwitchOnTheWorkingFolderPage() async throws {
        let page = try await OpenPage()
        var untrusted = rules
        untrusted.given = false
        try await page.say(snapshot(standing: Standing(folderRules: untrusted)))
        try await page.openPage("folder")
        #expect(try await page.value(of: "step:view_repo") == "asks")
        #expect(try await page.text("[data-setting=\"step:view_repo\"] .item-row .note") == "Waits for your click, unless Auto for safe steps lets it")
        #expect(try await page.bool("$('[data-setting=\"step:view_repo\"] option[value=runs]').disabled"))
        // A copy or a make can only ask or be off.
        #expect(try await !page.bool("$('[data-setting=\"step:clone_repo\"] option[value=runs]')"))
        #expect(try await page.text("[data-setting=\"step:create_repo\"] .item-row .note") == "Always waits for your click")

        try await page.run(
            "const s = withKey('step:create_repo'); s.value = 'off'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        try await page.waitForCommand(.setStepRule(kind: .createRepo, rule: .off))
        try await page.say(.standingChanged(Standing(folderRules: rules, stepRules: ["create_repo": .off, "view_repo": .runs])))
        #expect(try await page.text("[data-setting=\"step:create_repo\"] .item-row .note") == "Switched off: a member that asks is refused")
        #expect(try await page.value(of: "step:view_repo") == "runs")
        #expect(
            try await page.text("[data-setting=\"step:view_repo\"] .item-row .note") == "Runs without your click; each one is written in the task's activity")
        // Trust taken back: still set, and it says it asks.
        try await page.say(.standingChanged(Standing(folderRules: untrusted, stepRules: ["view_repo": .runs])))
        #expect(try await page.text("[data-setting=\"step:view_repo\"] .item-row .note") == "Set to run, but it asks until you trust this folder")
        // Taken back, and what the court says of it is said beside the switch.
        try await page.withTheClockStill {
            try await page.run("const s = withKey('step:view_repo'); s.value = 'asks'; s.dispatchEvent(new Event('change', {bubbles: true}))")
            try await page.waitForCommand(.setStepRule(kind: .viewRepo, rule: .asks))
            try await page.say(.settingRefused("Only a step that reads from GitHub can run without your click."))
            #expect(
                try await page.text("[data-setting=\"step:view_repo\"] .refusal") == "Only a step that reads from GitHub can run without your click.")
        }
    }

    /// How the court's questions are answered in the working folder, chosen on its page; an answer the
    /// court took by itself reads as the court's in the thread, not the King's.
    @Test func theWorkingFolderPageChoosesHowQuestionsAreAnswered() async throws {
        let page = try await OpenPage()
        try await page.say(snapshot(standing: Standing(folderRules: rules)))
        try await page.openPage("folder")
        #expect(try await page.value(of: "decisions") == "bringToKing")
        #expect(try await page.text("[data-setting=decisions] .item-row .note") == "Every question waits for your answer")
        try await page.run(
            "const s = withKey('decisions'); s.value = 'takeRecommended'; s.dispatchEvent(new Event('change', {bubbles: true}))")
        try await page.waitForCommand(.setDecisionMode(mode: .takeRecommended))
        try await page.say(.standingChanged(Standing(folderRules: rules, decisionMode: .leaveToMember)))
        #expect(try await page.value(of: "decisions") == "leaveToMember")
        #expect(try await page.text("[data-setting=decisions] .item-row .note") == "The member chooses and says in its report what it chose")
        #expect(try await page.text("#page").contains("A plan to approve always waits for you, in every mode."))

        let line = """
            answerLine({ kind: 'choice', items: [{ prompt: 'Which?', options: [{ label: 'pnpm' }] }],
              answer: { byItself: true, choices: [{ option: 0 }] } })
            """
        #expect(try await page.string(line) == "Took the recommended answer by itself: “pnpm”")
    }

    @Test func aFolderWithRulesAsksOnceWhetherToTrustThem() async throws {
        let page = try await OpenPage()
        var unasked = rules
        unasked.given = false
        unasked.isDecided = false
        try await page.say(snapshot(standing: Standing(folderRules: unasked)))
        // Above the order box: what the rules say, plainly, and the question.
        #expect(try await page.text("#lines .rules-ask .ask-what") == "almanac keeps rules of its own for the members who work in it")
        #expect(try await page.text("#lines .rules-ask .rules-file .mono") == "AGENTS.md")
        #expect(try await page.string("$('#lines .rules-ask .rules-text').textContent") == "Run the tests with make check.\n<b>Never</b> edit generated/.")
        #expect(try await page.number("document.querySelectorAll('#lines .rules-ask b').length") == 1)
        #expect(try await page.text("#lines .rules-ask").contains("release (Cut a release.)"))
        #expect(try await page.text("#lines .rules-ask .ask-why").contains("tasks are not given them until you trust it"))

        try await page.press("#lines .rules-ask [data-action=trustFolderRules][data-value=on]")
        try await page.waitForCommand(.giveFolderRules(gives: true))
        // Answered, it is not asked again.
        var trusted = rules
        trusted.isDecided = true
        try await page.say(.standingChanged(Standing(folderRules: trusted)))
        #expect(try await page.number("document.querySelectorAll('#lines .rules-ask').length") == 0)

        // Kept back is an answer too.
        try await page.say(.standingChanged(Standing(folderRules: unasked)))
        try await page.press("#lines .rules-ask [data-action=trustFolderRules][data-value=off]")
        try await page.waitForCommand(.giveFolderRules(gives: false))
        var declined = unasked
        declined.isDecided = true
        try await page.say(.standingChanged(Standing(folderRules: declined)))
        #expect(try await page.number("document.querySelectorAll('#lines .rules-ask').length") == 0)

        // A folder with nothing of its own asks nothing.
        try await page.say(.standingChanged(Standing(folderRules: FolderRules(checkedAt: start))))
        #expect(try await page.number("document.querySelectorAll('#lines .rules-ask').length") == 0)
    }

    @Test func aSavedOrderComesBackWithOneClick() async throws {
        let page = try await OpenPage()
        let tidy = saved("t1", "Weekly tidy", "Tidy the README.\n\nThen run the tests.")
        let ended = OrderRecord(
            order: Order(id: "a", text: "Find the slow test and speed it up", workspacePath: "/work/almanac", status: .reported, createdAt: start),
            report: Report(id: "r", orderID: "a", text: "My King, done.", createdAt: start))
        try await page.say(snapshot(orders: [ended], standing: Standing(templates: [tidy])))

        // From the greeting, with nothing under way.
        try await page.press("#lines [data-action=useSaved][data-value=t1]")
        try await waitUntil("the box to have the saved order") { try await page.string("$('#order-text').value") == tidy.text }

        // From ⌘K, after what is in the box already.
        try await page.run("toggleSearch(); draw()")
        try await page.run("const s = $('#search-text'); s.value = 'tidy'; s.dispatchEvent(new Event('input', {bubbles: true}))")
        #expect(try await page.text("#search-list").contains("Use saved order: Weekly tidy"))
        try await page.run("runFound('saved:t1'); draw()")
        try await waitUntil("the box to have it twice") {
            try await page.string("$('#order-text').value") == "\(tidy.text)\n\n\(tidy.text)"
        }
        try await page.run("ui.draft = ''; draw()")

        // From an order's card: Use again, or save it.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.press("#card-foot [data-action=useAgain]")
        try await waitUntil("the order's words in the box") { try await page.string("$('#order-text').value") == ended.order.text }
        #expect(try await page.bool("!ui.card"))
        try await page.run("ui.draft = ''; ACTIONS.openCard('a'); draw()")
        try await page.press("#card-foot [data-action=saveOrder]")
        #expect(try await page.string("ui.page") == "saved")
        #expect(try await page.value(of: "new-saved-name") == "Find the slow test and speed it up")
        #expect(try await page.value(of: "new-saved-text") == ended.order.text)
        try await page.typeInSetting("Slow test", into: "new-saved-name")
        try await page.submit("new-saved-name")
        try await page.waitForCommand(.saveTemplate(name: "Slow test", text: ended.order.text))

        // On its page: change, use and remove.
        try await page.press("#page-body [data-action=editSaved][data-value=t1]")
        #expect(try await page.value(of: "edit-saved-text") == tidy.text)
        try await page.typeInSetting("Weekly tidy-up", into: "edit-saved-name")
        try await page.submit("edit-saved-name")
        try await page.waitForCommand(.changeTemplate(id: "t1", name: "Weekly tidy-up", text: tidy.text))
        try await page.press("#page-body [data-action=removeSaved][data-value=t1]")
        try await page.waitForCommand(.removeTemplate(id: "t1"))
        try await page.press("#page-body [data-action=useSaved][data-value=t1]")
        try await waitUntil("the page to close with the order in the box") {
            try await page.bool("!ui.page && $('#order-text').value === \(String(decoding: try JSONEncoder().encode(tidy.text), as: UTF8.self))")
        }
    }
}

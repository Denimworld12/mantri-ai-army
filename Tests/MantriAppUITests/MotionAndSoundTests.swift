import AppKit
import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

/// Motion and sound around the court: what shows under each figure, the
/// captions over MANTRI, the two chimes and their switch, a card dropping away
/// and easing to the next one's height, and the badge for reduced motion.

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

private let claude = BackendStatus(
    id: .claude, displayName: "Claude Code", readiness: ready,
    abilities: BackendAbilities(
        steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true, resumes: true,
        listsModels: false),
    accounts: [], signInHint: "In the Terminal, run: claude")

private func order(_ id: String, _ text: String, _ status: OrderStatus = .running) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start)
}

private func task(
    _ id: String, of orderID: String, by persona: PersonaID = .senapati, _ summary: String = "Add the flag",
    _ status: DelegationStatus = .running
) -> Delegation {
    Delegation(
        id: id, orderID: orderID, persona: persona, summary: summary, brief: "Do it well.", status: status,
        result: status == .completed ? "Done." : nil, branch: "mantri/task-\(id)", outcome: nil, startedAt: start)
}

private func question(_ id: String, of orderID: String, task taskID: String, by persona: PersonaID = .senapati) -> CourtQuestion {
    CourtQuestion(
        id: id, orderID: orderID, delegationID: taskID, persona: persona, kind: .choice, title: "Which one \(id)",
        items: [QuestionItem(prompt: "Which?", options: [QuestionOption(label: "This"), QuestionOption(label: "That")])],
        askedAt: start)
}

private func merge(_ taskID: String, of orderID: String) -> WaitingMerge {
    WaitingMerge(
        delegationID: taskID, orderID: orderID, persona: .senapati, summary: "Add the flag", orderText: "Add a flag", why: "Added it.",
        workspacePath: "/work/almanac", branch: "mantri/task-\(taskID)", commit: "abc1234", files: [], createdAt: start)
}

private func snapshot(_ orders: [OrderRecord] = []) -> CourtEvent {
    .snapshot(
        CourtSnapshot(
            court: members, personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
            readiness: ready, backends: [claude], backendChoice: BackendChoice(), workspacePath: "/work/almanac", orders: orders,
            runningOrderIDs: orders.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [], stalls: []))
}

/// A folder of its own for the window's memory, gone when the test ends.
private final class MemoryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mantri-motion-\(UUID().uuidString)")
    var file: URL { url.appendingPathComponent("window.json") }

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    var kept: WindowMemory { WindowMemory.read(from: file) }
}

extension OpenPage {
    /// Chooses what shows under each figure, from the menu on the General page.
    func chooseUnderFigure(_ value: String) async throws {
        try await run(
            "ACTIONS.openPage('general'); draw(); const s = $('#page select[data-figure-label]'); s.value = '\(value)'; s.dispatchEvent(new Event('change', {bubbles: true})); ACTIONS.closePage(); draw()"
        )
    }
    /// What a figure shows, its name and the lines under it.
    func figure(_ id: String) async throws -> String { try await text(".body[data-body='\(id)']") }
}

// MARK: - The sounds themselves

@Suite struct ChimeTests {
    @Test(arguments: Chime.allCases) func eachSoundIsAWholeWavFileMadeHere(chime: Chime) throws {
        let wav = chime.wav
        let samples = chime.samples()
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
        #expect(wav.count == 44 + samples.count * 2)
        #expect(samples.count == Int(chime.seconds * Double(Chime.sampleRate)))
        // The Mac can play it, and it lasts as long as it says.
        let sound = try #require(NSSound(data: wav))
        #expect(abs(sound.duration - chime.seconds) < 0.01)
    }

    @Test(arguments: Chime.allCases) func eachSoundIsSoftAndStartsAndEndsInSilence(chime: Chime) {
        let samples = chime.samples()
        #expect(samples.allSatisfy { $0.isFinite })
        #expect(abs((samples.map(abs).max() ?? 0) - 0.45) < 0.001)
        #expect(samples.first == 0)
        #expect(abs(samples.last ?? 1) < 0.001)
        // It never jumps from one sample to the next, which would be heard as a click.
        let steps = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        #expect((steps.max() ?? 1) < 0.2)
    }

    @Test func theTwoSoundsAreTwoDifferentSounds() {
        #expect(Chime.waiting.wav != Chime.merged.wav)
    }
}

// MARK: - The window's choices, kept

@Suite struct KeptLooksTests {
    @Test func soundsAreOnAndFiguresSayWhatTheyAreDoingUntilTheKingChoosesOtherwise() throws {
        let folder = try MemoryFolder()
        #expect(WindowMemory().sounds)
        #expect(WindowMemory().figureLabel == .doing)
        // A file from before these choices were kept reads as the defaults.
        try Data(#"{"drafts":{"order":"Half"},"pageSize":1.2}"#.utf8).write(to: folder.file)
        #expect(folder.kept == WindowMemory(drafts: ["order": "Half"], pageSize: 1.2))
        // One it cannot read in part keeps the rest.
        try Data(#"{"pageSize":1.1,"sounds":false,"figureLabel":"colour"}"#.utf8).write(to: folder.file)
        #expect(folder.kept == WindowMemory(pageSize: 1.1, sounds: false))
        WindowMemory(sounds: false, figureLabel: .key).write(to: folder.file)
        #expect(folder.kept == WindowMemory(sounds: false, figureLabel: .key))
    }
}

// MARK: - The window

@Suite(.serialized) @MainActor struct MotionAndSoundTests {
    @Test func aChimeRingsWhenSomethingComesToWaitOnTheKingAndTheSwitchSilencesIt() async throws {
        let page = try await OpenPage()
        // What waits already when the court is first heard is not new: no chime for it.
        let asked = OrderRecord(
            order: order("a", "Add a flag"), delegations: [task("t1", of: "a"), task("t2", of: "a", by: .acharya, "Read the docs")],
            questions: [question("q0", of: "a", task: "t1")])
        try await page.say(snapshot([asked]))

        // A second question comes to wait.
        try await page.say(.questionChanged(question("q1", of: "a", task: "t2", by: .acharya)))
        try await waitUntil("the chime") { page.rung == [.waiting] }

        // A report comes.
        try await page.say(.orderChanged(order("a", "Add a flag", .reported)))
        try await waitUntil("the second chime") { page.rung == [.waiting, .waiting] }

        // The switch is on the General page; off, the app plays nothing, and keeps it off.
        try await page.run("ACTIONS.openPage('general'); draw()")
        #expect(try await page.string("$('#page [data-action=toggleSounds]').getAttribute('aria-checked')") == "true")
        try await page.press("#page [data-action=toggleSounds]")
        #expect(try await page.string("$('#page [data-action=toggleSounds]').getAttribute('aria-checked')") == "false")
        try await waitUntil("the switch to reach the app") { !page.web.memory.sounds }
        try await page.run("ACTIONS.closePage(); draw()")
        try await page.say(.orderChanged(order("b", "Then rename it")), .orderChanged(order("b", "Then rename it", .failed)))
        // Turned on again, it is heard once; the failure while it was off was never heard.
        try await page.run("ACTIONS.toggleSounds(); draw()")
        try await waitUntil("the chime on turning it on") { page.rung.count == 3 }
        #expect(page.rung == [.waiting, .waiting, .waiting])
        #expect(page.web.memory.sounds)

        // Work to merge waits on the King too; once the King's merge is done, the merged sound plays.
        try await page.say(.waitingMergesChanged([merge("t1", of: "a")]))
        try await waitUntil("the chime for work to merge") { page.rung.count == 4 }
        try await page.run("ACTIONS.mergeWork('t1'); draw()")
        try await page.say(.waitingMergesChanged([]))
        try await waitUntil("the merged sound") { page.rung.count == 5 }
        #expect(page.rung == [.waiting, .waiting, .waiting, .waiting, .merged])

        // An order the King set aside waits on no one: nothing rings for it, but the next report does.
        try await page.say(.orderChanged(order("c", "Tidy the docs")))
        try await page.say(.orderChanged(order("c", "Tidy the docs", .setAside)))
        try await page.say(.orderChanged(order("d", "Then write the notes")))
        try await page.say(.orderChanged(order("d", "Then write the notes", .reported)))
        try await waitUntil("the chime for the next report") { page.rung.count >= 6 }
        #expect(page.rung == [.waiting, .waiting, .waiting, .waiting, .merged, .waiting])

        // ⌘K and Find a setting both know it.
        #expect(try await page.string("COMMANDS.find((c) => c.id === 'sounds').name()") == "Turn sounds off")
        #expect(try await page.string("findSettings('chime')[0].id") == "sounds")
        #expect(try await page.string("findSettings('figure')[0].id") == "figureLabel")
    }

    @Test func captionsOverMantriSayWhatTheCourtDoesAndFade() async throws {
        let page = try await OpenPage()
        try await page.takeTheClock()
        try await page.say(snapshot([OrderRecord(order: order("a", "Add a flag"))]))
        #expect(try await page.bool("$('#caption').hidden"))

        try await page.say(.delegationChanged(task("t1", of: "a", "Add a flag to the command that builds the almanac")))
        #expect(try await page.text("#caption") == "Gave SENAPATI: Add a flag to the command that bu…")
        #expect(try await page.bool("!$('#caption').hidden"))
        #expect(try await page.string("$('#caption').getAttribute('aria-hidden')") == "true")
        // It sits over the centre, above MANTRI.
        #expect(try await page.bool("$('#caption').getBoundingClientRect().bottom <= Scene.shape.y - Scene.shape.r"))
        let middle = try await page.number("(() => { const b = $('#caption').getBoundingClientRect(); return b.left + b.width / 2; })()")
        #expect(try await abs(middle - page.number("Scene.shape.x")) < 2)

        // The next waits its turn, then takes the place of the first.
        try await page.say(.delegationChanged(task("t1", of: "a", "Add a flag to the command that builds the almanac", .completed)))
        #expect(try await page.text("#caption").hasPrefix("Gave SENAPATI"))
        try await page.runFor(seconds: 1.4)
        #expect(try await page.text("#caption") == "SENAPATI handed back its work")
        // With nothing after it, it fades and goes.
        try await page.runFor(seconds: 3.4)
        #expect(try await page.bool("$('#caption').hidden"))

        // Behind a card nothing is said, and nothing is left to show when it closes.
        try await page.run("ACTIONS.openCard('a'); draw()")
        try await page.say(.delegationChanged(task("t2", of: "a", by: .acharya, "Read the docs")))
        #expect(try await page.bool("$('#caption').hidden"))
        try await page.say(.orderChanged(order("a", "Add a flag", .stopped)))
        try await page.run("ACTIONS.closeCard(); draw()")
        #expect(try await page.bool("$('#caption').hidden"))
    }

    @Test func whatShowsUnderEachFigureIsTheKingsChoiceAndIsKept() async throws {
        let folder = try MemoryFolder()
        let use = ToolUse(orderID: "a", persona: .senapati, delegationID: "t1-long-key", backend: .claude, model: "opus-test", at: start)
        let record = OrderRecord(order: order("a", "Add a flag"), delegations: [task("t1-long-key", of: "a")], toolUses: [use])
        do {
            let page = try await OpenPage(memoryFile: folder.file)
            try await page.say(snapshot([record]))
            // As the court always showed it: the state, for how long, and what it is on.
            #expect(try await page.figure("t1-long-key").hasPrefix("SENAPATIWorking"))
            #expect(try await page.figure("t1-long-key").hasSuffix("Add the flag"))
            #expect(try await page.figure("acharya") == "ACHARYA")

            try await page.chooseUnderFigure("model")
            #expect(try await page.figure("t1-long-key") == "SENAPATIopus-test")
            #expect(try await page.figure("acharya") == "ACHARYAClaude Code")
            #expect(try await page.figure("doot") == "DOOT")

            try await page.chooseUnderFigure("key")
            #expect(try await page.figure("t1-long-key") == "SENAPATIt1-long-")
            #expect(try await page.figure("acharya") == "ACHARYA")

            try await page.chooseUnderFigure("title")
            #expect(try await page.figure("t1-long-key") == "SENAPATIAdd the flag")

            try await page.chooseUnderFigure("nothing")
            #expect(try await page.figure("t1-long-key") == "SENAPATI")
            // Its name still says everything.
            #expect(try await page.string("$(\".body[data-body='t1-long-key']\").getAttribute('aria-label')").contains("Working: Add the flag"))
            try await waitUntil("the choice to be kept") { folder.kept.figureLabel == .nothing }
        }
        // After a restart the court is shown as it was left, and the menu says so.
        let page = try await OpenPage(memoryFile: folder.file)
        try await page.say(snapshot([record]))
        #expect(try await page.figure("t1-long-key") == "SENAPATI")
        try await page.run("ACTIONS.openPage('general'); draw()")
        #expect(try await page.string("$('#page select[data-figure-label]').value") == "nothing")
        #expect(try await page.text("#page [data-setting=figureLabel]").contains("Under each figure"))
    }

    @Test func aCardDropsAwayAsItClosesAndEasesToTheHeightOfTheNext() async throws {
        let page = try await OpenPage()
        try await page.takeTheClock()
        let long = (1...30).map { "A paragraph of the report, number \($0), that takes a line or two." }.joined(separator: "\n\n")
        try await page.say(
            snapshot([
                OrderRecord(order: order("b", "Write the README", .reported), report: Report(id: "rb", orderID: "b", text: long, createdAt: start)),
                OrderRecord(order: order("c", "Say hello", .reported), report: Report(id: "rc", orderID: "c", text: "Hello.", createdAt: start)),
            ]))
        let easesHeight = "$('.card').getAnimations().some((a) => a.effect.getKeyframes().some((k) => k.height))"

        try await page.run("ACTIONS.openCard('b'); draw()")
        #expect(try await page.bool("$('.card').classList.contains('rises')"))
        #expect(try await !page.bool(easesHeight))
        // The next card is drawn whole, then grows or shrinks to its own height from the last one's.
        try await page.run("ACTIONS.openCard('c'); draw()")
        #expect(try await page.bool(easesHeight))

        // Closed, it is gone at once for the keyboard and for a screen reader; a likeness drops away and goes.
        try await page.press("[data-action=closeCard]")
        #expect(try await page.number("$('#card-room').children.length") == 0)
        #expect(try await page.bool("!$('.card') && !$('#card-title')"))
        #expect(try await page.bool("$('.card-leaving').inert && $('.card-leaving').getAttribute('aria-hidden') === 'true'"))
        #expect(try await page.bool("$('.card-leaving').shadowRoot.querySelector('.card.drops #card-title')"))
        try await page.runFor(seconds: 0.5)
        #expect(try await page.bool("!$('.card-leaving')"))

        // Held still, nothing moves: no likeness, and no easing.
        try await page.run("ACTIONS.hold(); ACTIONS.openCard('b'); draw(); ACTIONS.openCard('c'); draw()")
        #expect(try await !page.bool(easesHeight))
        try await page.press("[data-action=closeCard]")
        #expect(try await page.bool("!$('.card-leaving')"))
    }

    @Test func aBadgeSaysWhenTheMacAsksForReducedMotionAndWhatItChanges() async throws {
        let page = try await OpenPage()
        try await page.takeTheClock()
        try await page.say(snapshot())
        #expect(try await page.bool("!$('.still-badge')"))

        try await page.run("window.pretendsStill = true; setStillness()")
        #expect(try await page.text("#bar-right .still-badge") == "Reduced motion")
        let tip = try await page.string("$('.still-badge').dataset.tip")
        #expect(tip.contains("Reduce Motion is on"))
        #expect(tip.contains("System Settings, Accessibility, Display"))
        // The keyboard reaches it, and its name says what the pointer is shown.
        #expect(try await page.number("$('.still-badge').tabIndex") == 0)
        #expect(try await page.string("$('.still-badge').getAttribute('aria-label')") == "Reduced motion. \(tip)")
        #expect(try await page.look("mood") == "still")

        // The King's own hold is said by its own button, not by the badge.
        try await page.run("window.pretendsStill = false; ui.isHeld = true; setStillness()")
        #expect(try await page.bool("!$('.still-badge')"))
        #expect(try await page.look("mood") == "still")
    }
}

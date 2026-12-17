import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What the King sets once: a folder's standing directions, which reach
/// MANTRI with every order and every task with its brief; the folder's own
/// rules, which the court gives each task itself, the same on every tool;
/// and saved orders.
@Suite(.removesItsFolders) struct StandingTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
    }

    private func standing(_ log: EventLog, after seen: Int = 0, where isIt: @escaping @Sendable (Standing) -> Bool) async throws -> Standing {
        try await log.first(after: seen) { event -> Standing? in
            if case .standingChanged(let standing) = event, isIt(standing) { return standing }
            return nil
        }
    }

    private func refusal(_ log: EventLog, after seen: Int) async throws -> String {
        try await log.first(after: seen) { event -> String? in
            if case .settingRefused(let text) = event { return text }
            return nil
        }
    }

    /// The folder's rules as a project keeps them: AGENTS.md, a CLAUDE.md that only points at it, and one skill.
    private func writeRules(in folder: URL) throws {
        try fixture.write("Run the tests with make check.\nNever edit generated/.", to: "AGENTS.md", in: folder)
        try fixture.write("@AGENTS.md\n", to: "CLAUDE.md", in: folder)
        let skill = folder.appendingPathComponent(".claude/skills/release")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try fixture.write(
            "---\nname: release\ndescription: \"Cut a release: tag, notes, upload.\"\n---\n\nSteps follow.", to: "SKILL.md", in: skill)
    }

    // MARK: - Reaching the work

    @Test func theKingsDirectionsAndTheFoldersRulesComeWithEveryBrief() async throws {
        try writeRules(in: workspace)
        let (core, log) = try await fixture.readyCore()
        await core.send(.addDirection(text: "  Use pnpm, never npm.  "))
        await core.send(.addDirection(text: "Write British English."))
        let set = try await standing(log) { $0.directions.count == 2 }
        #expect(set.directions.map(\.text) == ["Use pnpm, never npm.", "Write British English."])
        #expect(set.history.map(\.kind) == [.added, .added])
        // The check: CLAUDE.md only points at AGENTS.md, so it is not given twice.
        #expect(set.folderRules?.files.map(\.path) == ["AGENTS.md"])
        #expect(set.folderRules?.skills == [FolderSkill(name: "release", summary: "Cut a release: tag, notes, upload.", path: ".claude/skills/release/SKILL.md")])
        #expect(set.folderRules?.given == true)

        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan the release.")
                    + fixture.delegates("c2", to: "senapati", "Build it", brief: "Build it."),
                saying: "My King, both are at work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-1")])
        await core.send(.issueOrder(text: "Plan and build the release"))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 1 && backend.sessions(of: .senapati).count == 1 }

        let directions = "[The King's directions] The King set these once for all work in this folder."
        let mantri = try #require(backend.sessions(of: .mantri).first).request.message
        #expect(mantri.hasPrefix(directions))
        #expect(mantri.contains("\n1. Use pnpm, never npm.\n2. Write British English.\n\nPlan and build the release"))
        #expect(mantri.hasSuffix("Plan and build the release"))
        #expect(!mantri.contains("[The folder's rules]"))

        // ACHARYA works in the King's folder, and SENAPATI in its own copy; both are given the same.
        let acharya = try #require(backend.sessions(of: .acharya).first).request.message
        let senapati = try #require(backend.sessions(of: .senapati).first).request.message
        #expect(senapati.hasPrefix("[Court note] You are working in "))
        for brief in [acharya, senapati] {
            #expect(brief.contains("[The folder's rules] The folder you work in keeps rules of its own"))
            #expect(brief.contains("From AGENTS.md:\nRun the tests with make check.\nNever edit generated/."))
            #expect(!brief.contains("From CLAUDE.md"))
            #expect(brief.contains("- release: Cut a release: tag, notes, upload. (.claude/skills/release/SKILL.md)"))
            #expect(brief.contains(directions + " Keep to them unless your brief says otherwise.\n1. Use pnpm, never npm.\n2. Write British English."))
        }
        #expect(acharya.hasPrefix("[The folder's rules]"))
        #expect(acharya.hasSuffix("2. Write British English.\n\nPlan the release."))
        #expect(senapati.hasSuffix("2. Write British English.\n\nBuild it."))

        // The order's activity says what each task was given.
        let given = "Given with its brief: the King's 2 directions, the folder's rules (AGENTS.md) and word of the folder's skill."
        try await TestSupport.eventually { await log.activity.filter { $0.text == given }.count == 2 }

        // What the court hands back to MANTRI does not bring the directions again.
        backend.script(.mantri, fixture.turn(saying: "My King, the plan is made."))
        backend.sessions(of: .acharya)[0].push(fixture.reports("The plan."))
        try await TestSupport.eventually { backend.sessions(of: .mantri).count == 2 }
        #expect(!backend.sessions(of: .mantri)[1].request.message.contains("[The King's directions]"))
    }

    @Test func aFolderCanKeepItsRulesFromItsTasks() async throws {
        try writeRules(in: workspace)
        let (core, log) = try await fixture.readyCore()
        await core.send(.giveFolderRules(gives: false))
        let off = try await standing(log) { $0.folderRules?.given == false }
        // What was found is still shown, so the King can see what is kept back.
        #expect(off.folderRules?.files.map(\.path) == ["AGENTS.md"])

        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it", brief: "Plan it."), saying: "At work."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "a-1")])
        await core.send(.issueOrder(text: "Plan it"))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 1 }
        // With no directions and no rules given, the brief is the brief alone, as before.
        #expect(backend.sessions(of: .acharya)[0].request.message == "Plan it.")
        #expect(backend.sessions(of: .mantri)[0].request.message == "Plan it")

        // The choice is the folder's, and outlasts a relaunch.
        let (again, againLog) = try await fixture.core()
        #expect(try await againLog.snapshot(from: again).standing?.folderRules?.given == false)
    }

    // MARK: - Setting them

    @Test func directionsAreChangedAndRemovedWithAHistoryThatOutlastsARelaunch() async throws {
        let (core, log) = try await fixture.readyCore()
        await core.send(.addDirection(text: "Use pnpm."))
        let added = try await standing(log) { $0.directions.count == 1 }
        let id = try #require(added.directions.first?.id)

        var seen = await log.events.count
        await core.send(.addDirection(text: "   "))
        #expect(try await refusal(log, after: seen) == "A direction needs words.")
        seen = await log.events.count
        await core.send(.addDirection(text: "Use pnpm."))
        #expect(try await refusal(log, after: seen) == "That direction is already in force here.")
        seen = await log.events.count
        await core.send(.addDirection(text: String(repeating: "x", count: DirectionLimits.length + 1)))
        #expect(try await refusal(log, after: seen) == "A direction can be up to 2,000 characters; this one has 2,001.")

        await core.send(.changeDirection(id: id, text: "Use pnpm, never npm."))
        let changed = try await standing(log) { $0.history.count == 2 }
        #expect(changed.directions.map(\.text) == ["Use pnpm, never npm."])
        #expect(changed.directions.first?.id == id)
        #expect(changed.history.last == DirectionChange(directionID: id, kind: .changed, text: "Use pnpm, never npm.", before: "Use pnpm.", at: changed.history.last!.at))

        await core.send(.removeDirection(id: id))
        let removed = try await standing(log) { $0.history.count == 3 }
        #expect(removed.directions.isEmpty)
        #expect(removed.history.map(\.kind) == [.added, .changed, .removed])
        #expect(removed.history.last?.text == "Use pnpm, never npm.")
        seen = await log.events.count
        await core.send(.removeDirection(id: id))
        #expect(try await refusal(log, after: seen) == "That direction is no longer in force here.")

        // Put back, it is a new direction with the same words.
        await core.send(.addDirection(text: "Use pnpm, never npm."))
        _ = try await standing(log) { $0.history.count == 4 }

        let (again, againLog) = try await fixture.core()
        let kept = try #require(try await againLog.snapshot(from: again).standing)
        #expect(kept.directions.map(\.text) == ["Use pnpm, never npm."])
        #expect(kept.history.map(\.kind) == [.added, .changed, .removed, .added])
    }

    @Test func directionsBelongToTheirFolder() async throws {
        let (core, log) = try await fixture.core()
        await core.send(.checkBackends)
        var seen = await log.events.count
        await core.send(.addDirection(text: "Use pnpm."))
        #expect(try await refusal(log, after: seen) == "Choose a working folder first: directions and rules belong to a folder.")

        await core.send(.chooseWorkspace(path: workspace.path))
        await core.send(.addDirection(text: "Use pnpm."))
        _ = try await standing(log) { $0.directions.count == 1 }

        let other = try TestSupport.temporaryFolder()
        seen = await log.events.count
        await core.send(.chooseWorkspace(path: other.path))
        let there = try await standing(log, after: seen) { _ in true }
        #expect(there.directions.isEmpty)
        #expect(there.history.isEmpty)
        #expect(there.folderRules?.files == [])

        seen = await log.events.count
        await core.send(.chooseWorkspace(path: workspace.path))
        #expect(try await standing(log, after: seen) { _ in true }.directions.map(\.text) == ["Use pnpm."])
    }

    @Test func savedOrdersAreKeptByNameForEveryFolder() async throws {
        let (core, log) = try await fixture.core()
        await core.send(.saveTemplate(name: "  Weekly   tidy ", text: "Tidy the README.\n\nThen run the tests.  "))
        await core.send(.saveTemplate(name: "Audit", text: "Look for unused files."))
        let saved = try await standing(log) { $0.templates.count == 2 }
        // By name, with no folder chosen: saved orders belong to no folder.
        #expect(saved.templates.map(\.name) == ["Audit", "Weekly tidy"])
        #expect(saved.templates.last?.text == "Tidy the README.\n\nThen run the tests.")

        var seen = await log.events.count
        await core.send(.saveTemplate(name: "weekly TIDY", text: "Something else."))
        #expect(try await refusal(log, after: seen) == "An order is already saved as \u{201C}weekly TIDY\u{201D}. Choose another name.")
        seen = await log.events.count
        await core.send(.saveTemplate(name: "Empty", text: "  "))
        #expect(try await refusal(log, after: seen) == "A saved order needs words.")

        let audit = try #require(saved.templates.first)
        seen = await log.events.count
        await core.send(.changeTemplate(id: audit.id, name: "Zero waste", text: "Look for unused files and old branches."))
        let changed = try await standing(log, after: seen) { _ in true }
        #expect(changed.templates.map(\.name) == ["Weekly tidy", "Zero waste"])
        #expect(changed.templates.last?.id == audit.id)
        #expect(changed.templates.last?.createdAt == audit.createdAt)

        await core.send(.removeTemplate(id: audit.id))
        _ = try await standing(log) { $0.templates.count == 1 }
        let (again, againLog) = try await fixture.core()
        #expect(try await againLog.snapshot(from: again).standing?.templates.map(\.name) == ["Weekly tidy"])
    }

    @Test func aCourtThatOnlyLooksChangesNothing() async throws {
        let core = try TestSupport.core(in: fixture.records, backend: backend, takesUpWork: false)
        let log = await EventLog(core)
        let seen = await log.events.count
        await core.send(.saveTemplate(name: "Audit", text: "Look."))
        #expect(try await refusal(log, after: seen) == "This court is only looking at the records, so it cannot change a setting.")
    }

    // MARK: - The records

    @Test func theHistoryKeepsItsNewestChanges() throws {
        let store = try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite"))
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let direction = Direction(id: "d", text: "One", createdAt: start, changedAt: start)
        try store.addDirection(direction, in: "/work")
        for step in 1...(DirectionLimits.history + 4) {
            #expect(try store.changeDirection(id: "d", to: "Word \(step)", at: start.addingTimeInterval(Double(step)), in: "/work"))
        }
        let history = try store.directionHistory(in: "/work")
        #expect(history.count == DirectionLimits.history)
        #expect(history.first?.text == "Word 5")
        #expect(history.last?.text == "Word \(DirectionLimits.history + 4)")
        #expect(try store.directionHistory(in: "/elsewhere").isEmpty)
        #expect(try !store.changeDirection(id: "d", to: "x", at: start, in: "/elsewhere"))
    }

    // MARK: - Reading a folder's rules

    @Test func onlyRulesInsideTheFolderAreRead() throws {
        let outside = try TestSupport.temporaryFolder()
        try fixture.write("The secret word.", to: "notes.md", in: outside)
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("AGENTS.md"), withDestinationURL: outside.appendingPathComponent("notes.md"))
        // A link inside the folder is followed.
        let github = workspace.appendingPathComponent(".github")
        try FileManager.default.createDirectory(at: github, withIntermediateDirectories: true)
        try fixture.write("Prefer small commits.", to: "rules.md", in: workspace)
        try FileManager.default.createSymbolicLink(
            at: github.appendingPathComponent("copilot-instructions.md"), withDestinationURL: workspace.appendingPathComponent("rules.md"))
        // Not text: left out.
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: workspace.appendingPathComponent("CLAUDE.md"))

        let found = FolderRulesReader(folder: workspace).files()
        #expect(found.map(\.file.path) == [".github/copilot-instructions.md"])
        #expect(found.first?.text == "Prefer small commits.")
    }

    @Test func aLongRulesFileIsCutAndSaysSo() throws {
        let long = String(repeating: "Keep it tidy. ", count: 2_000)
        try fixture.write(long, to: "AGENTS.md", in: workspace)
        try fixture.write(long, to: "CLAUDE.md", in: workspace)
        let found = FolderRulesReader(folder: workspace).files()
        // The same words in two files are given once.
        #expect(found.count == 1)
        #expect(found[0].file == RulesFile(path: "AGENTS.md", characters: long.count, isCut: true))
        #expect(found[0].text.count == FolderRulesLimits.fileLength)
    }

    @Test func aSkillIsNamedByItsFrontMatterOrItsFolder() throws {
        for (place, name, text) in [
            (".agents/skills", "deploy", "---\ndescription: 'Ship it.'\n---\n"),
            (".claude/skills", "lint", "No front matter."),
            (".claude/skills", "deploy-copy", "---\nname: deploy\ndescription: Another.\n---\n"),
        ] {
            let folder = workspace.appendingPathComponent("\(place)/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try fixture.write(text, to: "SKILL.md", in: folder)
        }
        // A folder with no SKILL.md is no skill.
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent(".claude/skills/empty"), withIntermediateDirectories: true)
        #expect(
            FolderRulesReader(folder: workspace).skills() == [
                FolderSkill(name: "deploy", summary: "Another.", path: ".claude/skills/deploy-copy/SKILL.md"),
                FolderSkill(name: "lint", summary: "", path: ".claude/skills/lint/SKILL.md"),
            ])
    }

    // MARK: - The seam

    @Test func theNewCommandsAndEventSurviveBeingSentAsJSON() throws {
        let commands: [CourtCommand] = [
            .addDirection(text: "Use pnpm."), .changeDirection(id: "d", text: "Use pnpm, never npm."), .removeDirection(id: "d"),
            .checkFolderRules, .giveFolderRules(gives: false), .saveTemplate(name: "Audit", text: "Look."),
            .changeTemplate(id: "t", name: "Audit", text: "Look again."), .removeTemplate(id: "t"),
        ]
        #expect(try JSONDecoder().decode([CourtCommand].self, from: JSONEncoder().encode(commands)) == commands)
        let at = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let event = CourtEvent.standingChanged(
            Standing(
                directions: [Direction(id: "d", text: "Use pnpm.", createdAt: at, changedAt: at)],
                history: [DirectionChange(directionID: "d", kind: .added, text: "Use pnpm.", at: at)],
                folderRules: FolderRules(
                    files: [RulesFile(path: "AGENTS.md", characters: 12)], skills: [FolderSkill(name: "s", summary: "", path: "p")],
                    given: true, checkedAt: at),
                templates: [OrderTemplate(id: "t", name: "Audit", text: "Look.", createdAt: at, changedAt: at)]))
        #expect(try JSONDecoder().decode(CourtEvent.self, from: JSONEncoder().encode(event)) == event)
    }
}

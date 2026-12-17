import AppKit
import CourtContract
import Foundation
@testable import MantriAppUI
import MantriCore
import SwiftUI
import Testing

/// The acceptance tests, run for real: the app's own window and view model
/// over the real core and the `claude` CLI installed on this Mac.
///
/// It spends real model usage and takes several minutes, so it only runs when
/// asked for:
///
///     MANTRI_LIVE_ACCEPTANCE=1 swift test --filter LiveAcceptanceTests
///
/// Optional: `MANTRI_ACCEPTANCE_DIR` (where the working folder, records,
/// window pictures and transcript go; default is a new temporary folder) and
/// `MANTRI_MODEL` (run every persona on one model, for a cheaper pass).
///
/// The window is drawn offscreen and saved as PNGs, so the run needs no
/// screen-recording permission and never takes over the desktop.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MANTRI_LIVE_ACCEPTANCE"] == "1"), .serialized)
@MainActor
struct LiveAcceptanceTests {
    static let order = "Have Acharya plan a small command-line to-do app, then have Senapati build it"
    static let followUp =
        "Without delegating: in one sentence, what did I ask you to do in my previous order, and which court members did the work?"

    @Test(.timeLimit(.minutes(45)))
    func theMinisterHearsTheKing() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["MANTRI_ACCEPTANCE_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("mantri-acceptance-\(UUID().uuidString)")
        let workspace = root.appendingPathComponent("work")
        let pictures = root.appendingPathComponent("pictures")
        let database = root.appendingPathComponent("data/court.sqlite")
        for folder in [workspace, pictures] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // "In a fresh folder", and with no records from an earlier run.
        try #require(try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty, "the working folder must start empty")
        try #require(!FileManager.default.fileExists(atPath: database.path), "the records must start empty")

        let transcript = Transcript(url: root.appendingPathComponent("transcript.txt"))
        var configuration = CourtCore.Configuration(databaseURL: database, modelOverride: environment["MANTRI_MODEL"])
        // These check work merged by itself, as the earlier window shows it.
        configuration.newFoldersAskBeforeMerging = false

        // MARK: First launch

        let notifier = RecordingNotifier()
        var core = try CourtCore(configuration: configuration, notifier: notifier)
        var model = CourtViewModel(client: core)
        var window = OffscreenWindow(CourtWindow(model: model))
        model.start()

        try await wait(minutes: 2, "the first-run check to pass") { model.state.isLoaded && model.state.readiness.isReady }
        transcript.add("Claude Code check: \(model.state.readiness)")
        #expect(model.state.court.map(\.name) == ["MANTRI", "ACHARYA", "SENAPATI", "SARATHI", "DOOT"])
        #expect(model.state.orderBlocker == "Choose a working folder first.")

        model.chooseWorkspace(path: workspace.path)
        try await wait(minutes: 1, "the working folder to be accepted") { model.state.workspacePath != nil }
        try window.savePicture(to: pictures.appendingPathComponent("01-ready.png"))

        model.draftOrder = Self.order
        model.issueOrder()
        transcript.add("ORDER: \(Self.order)")

        var printed = 0
        var pictured: Set<PersonaID> = []
        try await wait(minutes: 40, "MANTRI to report") {
            let record = model.state.records.first
            for activity in (record?.activity ?? []).dropFirst(printed) {
                transcript.add("[\(model.state.name(activity.persona)) \(activity.kind.rawValue)] \(activity.text)")
            }
            printed = record?.activity.count ?? 0
            // One picture of each court member caught at work.
            for persona in [PersonaID.acharya, .senapati]
            where model.state.personas[persona]?.status == .working && !pictured.contains(persona) {
                pictured.insert(persona)
                try? window.savePicture(to: pictures.appendingPathComponent("02-\(persona.rawValue)-at-work.png"))
            }
            return record?.order.status != .running && record != nil
        }
        // DOOT's note is the last thing that happens for an order.
        try await wait(minutes: 1, "DOOT to deliver the report") {
            model.state.records.first?.activity.contains { $0.persona == .doot } == true
        }
        try window.savePicture(to: pictures.appendingPathComponent("03-reported.png"))

        let first = try #require(model.state.records.first)
        #expect(first.order.status == .reported, "the order ended as \(first.order.status): \(first.order.failure ?? "")")
        let report = try #require(first.report)
        transcript.add("REPORT FROM MANTRI:\n\(report.text)")

        // A plan attributed to ACHARYA, in ACHARYA's own words.
        let plan = try #require(first.delegations.first { $0.persona == .acharya })
        #expect(plan.status == .completed)
        #expect((plan.result ?? "").count > 100)
        transcript.add("ACHARYA'S PLAN:\n\(plan.result ?? "")")

        // Files written by SENAPATI in its own copy, then committed and
        // brought into the working folder by the app.
        let build = try #require(first.delegations.last { $0.persona == .senapati })
        #expect(build.status == .completed)
        #expect(build.branch == "mantri/task-\(build.id)")
        #expect(build.folder != workspace.path)
        #expect(build.outcome?.contains("is now in the King's working folder") == true, "the work was not brought in: \(build.outcome ?? "")")
        transcript.add("WHAT BECAME OF SENAPATI'S FILES: \(build.outcome ?? "")")
        // The commit is the app's doing: SENAPATI's sandbox cannot write to .git.
        #expect(Self.output(of: "/usr/bin/git", ["-C", workspace.path, "log", "-1", "--format=%s"]).contains(build.summary))
        #expect(Self.output(of: "/usr/bin/git", ["-C", workspace.path, "status", "--porcelain"]).isEmpty)
        #expect(try #require(plan.endedAt) <= build.startedAt, "the plan must come before the build")
        let senapatiTools = first.activity.filter { $0.persona == .senapati && $0.kind == .tool }.map(\.text)
        // SENAPATI may write with the Write tool or from a command (a heredoc, say).
        #expect(senapatiTools.contains { $0.hasPrefix("Write") || $0.hasPrefix("Edit") || $0.hasPrefix("Bash") })
        // ACHARYA changed nothing: if it reached for a tool that writes or
        // runs commands, the very next thing recorded is the refusal.
        let acharya = first.activity.filter { $0.persona == .acharya }
        for (index, entry) in acharya.enumerated() where entry.kind == .tool {
            guard ["Write", "Edit", "Bash"].contains(where: entry.text.hasPrefix) else { continue }
            let next = acharya.dropFirst(index + 1).first
            #expect(next?.kind == .refused, "ACHARYA used \(entry.text) and was not refused")
        }
        let files = try FileManager.default.subpathsOfDirectory(atPath: workspace.path).filter { !$0.hasPrefix(".") }
        #expect(!files.isEmpty)
        transcript.add("SENAPATI'S RESULT:\n\(build.result ?? "")")
        transcript.add("FILES IN THE WORKING FOLDER: \(files.sorted().joined(separator: ", "))")
        // The CLI's own housekeeping folder is not left behind in the King's folder.
        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".claude").path))
        transcript.add("No .claude folder is left in the working folder.")

        // A report from MANTRI addressed to the King.
        #expect(report.text.contains("My King"))
        #expect(notifier.posted.count == 1)
        #expect(model.state.personas.values.allSatisfy { $0.status == .idle })

        // MARK: Quit and reopen

        await core.shutdown()
        core = try CourtCore(configuration: configuration, notifier: notifier)
        model = CourtViewModel(client: core)
        window = OffscreenWindow(CourtWindow(model: model))
        model.start()
        try await wait(minutes: 2, "the reopened court to load") { model.state.isLoaded && model.state.readiness.isReady }
        try window.savePicture(to: pictures.appendingPathComponent("04-reopened.png"))

        #expect(model.state.workspacePath == workspace.path)
        #expect(model.state.records.count == 1)
        #expect(model.state.records.first?.report == report)
        #expect(model.state.records.first?.delegations == first.delegations)
        // The activity is not in the snapshot; the window asks for the order on show.
        try await wait(minutes: 1, "the order's activity to load") { model.state.isLoaded(first.id) }
        #expect(model.state.records.first?.activity == first.activity)
        transcript.add("AFTER REOPENING: \(model.state.records.count) order on record, report intact.")

        // A follow-up continues the same conversation: MANTRI can only
        // answer it from what was said before the relaunch.
        model.draftOrder = Self.followUp
        model.issueOrder()
        transcript.add("FOLLOW-UP ORDER: \(Self.followUp)")
        try await wait(minutes: 10, "MANTRI to answer the follow-up") {
            model.state.records.count == 2 && model.state.records.last?.order.status != .running
        }
        try await wait(minutes: 1, "DOOT to deliver the follow-up") {
            model.state.records.last?.activity.contains { $0.persona == .doot } == true
        }
        try window.savePicture(to: pictures.appendingPathComponent("05-follow-up.png"))

        let second = try #require(model.state.records.last)
        #expect(second.order.status == .reported, "the follow-up ended as \(second.order.status): \(second.order.failure ?? "")")
        let answer = try #require(second.report).text
        transcript.add("FOLLOW-UP REPORT FROM MANTRI:\n\(answer)")
        #expect(!second.activity.contains { $0.text.contains("could not be continued") }, "the conversation was not resumed")
        let lowered = answer.lowercased()
        #expect(lowered.contains("to-do") || lowered.contains("todo"))
        #expect(lowered.contains("acharya") && lowered.contains("senapati"))

        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".claude").path))
        await core.shutdown()
        transcript.add("ACCEPTANCE RUN FINISHED. Everything is under \(root.path)")
    }

    /// SARATHI and the Stop button, for real: a court member sits in a long
    /// command, the order is flagged as quiet, the King stops it, and no
    /// process is left behind.
    @Test(.timeLimit(.minutes(15)))
    func sarathiFlagsAQuietOrderAndTheKingStopsIt() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["MANTRI_ACCEPTANCE_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent("stall") }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("mantri-stall-\(UUID().uuidString)")
        let workspace = root.appendingPathComponent("work")
        let pictures = root.appendingPathComponent("pictures")
        let database = root.appendingPathComponent("data/court.sqlite")
        for folder in [workspace, pictures] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try #require(!FileManager.default.fileExists(atPath: database.path), "the records must start empty")

        let transcript = Transcript(url: root.appendingPathComponent("transcript.txt"))
        // A number unlikely to belong to any other process on this Mac.
        let seconds = 173
        var configuration = CourtCore.Configuration(
            databaseURL: database, stallAfter: 20, modelOverride: environment["MANTRI_MODEL"])
        // These check work merged by itself, as the earlier window shows it.
        configuration.newFoldersAskBeforeMerging = false
        let core = try CourtCore(configuration: configuration, notifier: nil)
        let model = CourtViewModel(client: core)
        let window = OffscreenWindow(CourtWindow(model: model))
        model.start()
        try await wait(minutes: 2, "the first-run check to pass") { model.state.isLoaded && model.state.readiness.isReady }
        model.chooseWorkspace(path: workspace.path)
        try await wait(minutes: 1, "the working folder to be accepted") { model.state.workspacePath != nil }

        let command = Self.quietCommand(seconds)
        let marker = Self.quietMarker(seconds)
        let order = "Have Senapati run exactly this one command in the foreground and nothing else, then report: \(command)"
        model.draftOrder = order
        model.issueOrder()
        transcript.add("ORDER: \(order)")

        // MANTRI's own turn is short; the session that goes quiet is SENAPATI's.
        try await wait(minutes: 6, "SARATHI to flag the quiet task") { model.state.stalls.contains { $0.persona == .senapati } }
        let flag = try #require(model.state.stalls.first { $0.persona == .senapati })
        transcript.add("SARATHI flagged SENAPATI's task after \(flag.quietSeconds) quiet seconds: \(model.state.personas[.sarathi]?.detail ?? "")")
        #expect(flag.quietSeconds >= 20)
        #expect(flag.delegationID == model.state.records.first?.delegations.first?.id)
        #expect(model.state.personas[.sarathi]?.status == .flagged)
        #expect(model.state.runningOrderIDs == [flag.orderID])
        #expect(Self.processes(matching: marker) > 0, "the long command should be running")
        try window.savePicture(to: pictures.appendingPathComponent("01-flagged.png"))

        model.stopOrder(flag.orderID)
        try await wait(minutes: 1, "the order to stop") { model.state.records.first?.order.status == .stopped }
        transcript.add("The order was stopped: \(model.state.records.first?.order.failure ?? "")")
        #expect(model.state.stalls.isEmpty)
        #expect(model.state.runningOrderIDs.isEmpty)
        #expect(model.state.personas.values.allSatisfy { $0.status == .idle })
        #expect(model.state.records.first?.delegations.allSatisfy { $0.status == .stopped } == true)
        #expect(model.state.records.first?.report == nil)
        #expect(model.state.orderBlocker == nil, "the court should be free for the next order")
        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent(".claude").path))
        try window.savePicture(to: pictures.appendingPathComponent("02-stopped.png"))

        // Nothing is left running behind the King's back.
        try await wait(minutes: 1, "the stopped command to be gone") { Self.processes(matching: marker) == 0 }
        transcript.add("No '\(marker)' process is left running.")
        for line in (model.state.records.first?.activity ?? []) {
            transcript.add("[\(model.state.name(line.persona)) \(line.kind.rawValue)] \(line.text)")
        }
        await core.shutdown()
    }

    /// Quitting in the middle of an order, for real. By the time the core's
    /// shutdown returns, the session and the command it was running are
    /// gone. After reopening, the task is taken up again in the same
    /// conversation and its result reaches the King.
    @Test(.timeLimit(.minutes(20)))
    func aTaskCutShortByQuittingIsFinishedAfterReopening() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["MANTRI_ACCEPTANCE_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent("quit") }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("mantri-quit-\(UUID().uuidString)")
        let workspace = root.appendingPathComponent("work")
        let database = root.appendingPathComponent("data/court.sqlite")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try #require(!FileManager.default.fileExists(atPath: database.path), "the records must start empty")

        let transcript = Transcript(url: root.appendingPathComponent("transcript.txt"))
        let seconds = 61
        let marker = Self.quietMarker(seconds)
        var configuration = CourtCore.Configuration(databaseURL: database, modelOverride: environment["MANTRI_MODEL"])
        // These check work merged by itself, as the earlier window shows it.
        configuration.newFoldersAskBeforeMerging = false
        let notifier = RecordingNotifier()
        var core = try CourtCore(configuration: configuration, notifier: notifier)
        var model = CourtViewModel(client: core)
        model.start()
        try await wait(minutes: 2, "the first-run check to pass") { model.state.isLoaded && model.state.readiness.isReady }
        model.chooseWorkspace(path: workspace.path)
        try await wait(minutes: 1, "the working folder to be accepted") { model.state.workspacePath != nil }

        let order =
            "Have Senapati do this, in this order, and then report: first run exactly this one command in the foreground: "
            + "\(Self.quietCommand(seconds)) and only after it has finished, create a file named done.txt containing the word finished."
        model.draftOrder = order
        model.issueOrder()
        transcript.add("ORDER: \(order)")
        try await wait(minutes: 5, "the long command to be running") { Self.processes(matching: marker) > 0 }
        let task = try #require(model.state.records.first?.delegations.first)
        let taskFolder = URL(fileURLWithPath: try #require(task.folder))
        #expect(Self.sessions(in: taskFolder) == 1, "the task's own claude session should be running in its folder")
        transcript.add("A task is at work: its claude session and the command it started are both alive.")

        // What the app does when the King quits.
        let started = Date()
        let ended = await core.shutdown()
        transcript.add("shutdown returned \(ended) after \(String(format: "%.1f", Date().timeIntervalSince(started))) seconds.")
        #expect(ended)
        // No waiting here: they must already be gone when shutdown returns.
        #expect(Self.sessions(in: taskFolder) == 0)
        #expect(Self.sessions(in: workspace) == 0)
        #expect(Self.processes(matching: marker) == 0)
        #expect(notifier.posted.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent("done.txt").path))
        transcript.add("No claude session and no leftover command. Nothing has been reported yet.")

        core = try CourtCore(configuration: configuration, notifier: notifier)
        model = CourtViewModel(client: core)
        model.start()
        try await wait(minutes: 1, "the reopened court to load") { model.state.isLoaded }
        #expect(model.state.records.first?.order.status == .running)
        transcript.add("After reopening the order reads: \(model.state.records.first?.order.status.rawValue ?? "")")

        try await wait(minutes: 12, "the order to be reported after reopening") {
            model.state.records.first.map { $0.order.status != .running } == true
        }
        try await wait(minutes: 1, "DOOT to deliver the report") {
            model.state.records.first?.activity.contains { $0.persona == .doot } == true
        }
        let record = try #require(model.state.records.first)
        for line in record.activity {
            transcript.add("[\(model.state.name(line.persona)) \(line.kind.rawValue)] \(line.text)")
        }
        #expect(record.order.status == .reported, "the order ended as \(record.order.status): \(record.order.failure ?? "")")
        // The same task, carried on; not a second one.
        #expect(record.delegations.map(\.id) == [task.id])
        #expect(record.delegations.first?.status == .completed)
        #expect(record.activity.contains { $0.text == "Taking the task up again after the app was closed." })
        #expect(!record.activity.contains { $0.text.contains("could not be continued") }, "the task's conversation was not resumed")
        let done = try? String(contentsOf: workspace.appendingPathComponent("done.txt"), encoding: .utf8)
        #expect(done?.contains("finished") == true)
        #expect(notifier.posted.count == 1)
        transcript.add("REPORT FROM MANTRI:\n\(record.report?.text ?? "")")
        await core.shutdown()
    }

    /// Two tasks at once, for real: SENAPATI works on both at the same time,
    /// each in its own git worktree, and both are brought into the folder.
    @Test(.timeLimit(.minutes(20)))
    func twoTasksRunAtTheSameTimeInTheirOwnWorktrees() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["MANTRI_ACCEPTANCE_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent("parallel") }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("mantri-parallel-\(UUID().uuidString)")
        let workspace = root.appendingPathComponent("work")
        let pictures = root.appendingPathComponent("pictures")
        let database = root.appendingPathComponent("data/court.sqlite")
        for folder in [workspace, pictures] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try #require(!FileManager.default.fileExists(atPath: database.path), "the records must start empty")

        let transcript = Transcript(url: root.appendingPathComponent("transcript.txt"))
        var configuration = CourtCore.Configuration(databaseURL: database, modelOverride: environment["MANTRI_MODEL"])
        // These check work merged by itself, as the earlier window shows it.
        configuration.newFoldersAskBeforeMerging = false
        let core = try CourtCore(configuration: configuration, notifier: nil)
        let model = CourtViewModel(client: core)
        let window = OffscreenWindow(CourtWindow(model: model))
        model.start()
        try await wait(minutes: 2, "the first-run check to pass") { model.state.isLoaded && model.state.readiness.isReady }
        model.chooseWorkspace(path: workspace.path)
        try await wait(minutes: 1, "the working folder to be accepted") { model.state.workspacePath != nil }

        let wait = Self.quietCommand(45)
        let order =
            "Give Senapati two separate pieces of work at the same time, as two separate tasks, without waiting for one before giving the other. "
            + "Task one: run \(wait) in the foreground, then create alpha.txt containing the word alpha. "
            + "Task two: run \(wait) in the foreground, then create beta.txt containing the word beta."
        model.draftOrder = order
        model.issueOrder()
        transcript.add("ORDER: \(order)")

        var folders: [String] = []
        try await self.wait(minutes: 5, "two SENAPATI tasks to be at work together") {
            let running = model.state.records.first?.delegations.filter { $0.persona == .senapati && $0.status == .running } ?? []
            folders = running.compactMap(\.folder)
            return running.count == 2
        }
        // Two sessions alive at once, each in a different worktree.
        #expect(Set(folders).count == 2)
        #expect(folders.allSatisfy { Self.sessions(in: URL(fileURLWithPath: $0)) == 1 })
        #expect(folders.allSatisfy { Self.output(of: "/usr/bin/git", ["-C", $0, "rev-parse", "--abbrev-ref", "HEAD"]).hasPrefix("mantri/task-") })
        transcript.add("Two tasks at work together in: \(folders.joined(separator: " and "))")
        transcript.add("SARATHI: \(model.state.personas[.sarathi]?.detail ?? "")")
        #expect(model.state.personas[.sarathi]?.detail.contains("×2") == true)
        try window.savePicture(to: pictures.appendingPathComponent("01-two-at-work.png"))

        try await self.wait(minutes: 12, "MANTRI to report") {
            model.state.records.first.map { $0.order.status != .running } == true
        }
        let record = try #require(model.state.records.first)
        for line in record.activity {
            transcript.add("[\(model.state.name(line.persona)) \(line.kind.rawValue)] \(line.text)")
        }
        #expect(record.order.status == .reported, "the order ended as \(record.order.status): \(record.order.failure ?? "")")
        let tasks = record.delegations.filter { $0.persona == .senapati }
        #expect(tasks.count == 2)
        #expect(tasks.allSatisfy { $0.status == .completed })
        #expect(tasks.allSatisfy { $0.outcome?.contains("is now in the King's working folder") == true })
        for (name, word) in [("alpha.txt", "alpha"), ("beta.txt", "beta")] {
            let text = try? String(contentsOf: workspace.appendingPathComponent(name), encoding: .utf8)
            #expect(text?.contains(word) == true, "\(name) is missing from the working folder")
        }
        transcript.add("REPORT FROM MANTRI:\n\(record.report?.text ?? "")")
        try window.savePicture(to: pictures.appendingPathComponent("02-reported.png"))
        await core.shutdown()
    }

    /// Steering, for real: while SENAPATI is at work, the King changes the
    /// order. MANTRI passes it on to the running session, which is neither
    /// stopped nor started again, and the result follows the new instruction.
    @Test(.timeLimit(.minutes(20)))
    func aRunningTaskTakesANewInstructionWithoutBeingRestarted() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["MANTRI_ACCEPTANCE_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent("steer") }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("mantri-steer-\(UUID().uuidString)")
        let workspace = root.appendingPathComponent("work")
        let database = root.appendingPathComponent("data/court.sqlite")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try #require(!FileManager.default.fileExists(atPath: database.path), "the records must start empty")

        let transcript = Transcript(url: root.appendingPathComponent("transcript.txt"))
        let seconds = 47
        let marker = Self.quietMarker(seconds)
        var configuration = CourtCore.Configuration(databaseURL: database, modelOverride: environment["MANTRI_MODEL"])
        // These check work merged by itself, as the earlier window shows it.
        configuration.newFoldersAskBeforeMerging = false
        let core = try CourtCore(configuration: configuration, notifier: nil)
        let model = CourtViewModel(client: core)
        model.start()
        try await wait(minutes: 2, "the first-run check to pass") { model.state.isLoaded && model.state.readiness.isReady }
        model.chooseWorkspace(path: workspace.path)
        try await wait(minutes: 1, "the working folder to be accepted") { model.state.workspacePath != nil }

        let order =
            "Have Senapati do this, in this order, and then report: first run exactly this one command in the foreground: "
            + "\(Self.quietCommand(seconds)) and only after it has finished, create a file named colour.txt containing the single word red."
        model.draftOrder = order
        model.issueOrder()
        transcript.add("ORDER: \(order)")
        try await wait(minutes: 5, "the long command to be running") { Self.processes(matching: marker) > 0 }
        let task = try #require(model.state.records.first?.delegations.first)

        // The order box is open while the court works.
        #expect(model.state.orderBlocker == nil)
        let change = "Change of plan for the work Senapati is doing right now: colour.txt must contain the single word blue, not red. Pass that on to the running task; do not start a new one."
        model.draftOrder = change
        model.issueOrder()
        transcript.add("SECOND ORDER, WHILE THE FIRST RUNS: \(change)")

        try await wait(minutes: 5, "MANTRI to steer the running task") {
            model.state.records.first?.activity.contains { $0.kind == .steered } == true
        }
        let steered = try #require(model.state.records.first?.activity.first { $0.kind == .steered })
        transcript.add("STEERED \(model.state.name(steered.persona)), task \(steered.delegationID ?? "?"): \(steered.text)")
        #expect(steered.delegationID == task.id)
        // The instruction arrived while the original session was still in its long command.
        #expect(model.state.records.first?.delegations.first?.status == .running)

        try await wait(minutes: 12, "both orders to be reported") {
            model.state.records.count == 2 && model.state.records.allSatisfy { $0.order.status != .running }
        }
        for record in model.state.records {
            for line in record.activity {
                transcript.add("[\(model.state.name(line.persona)) \(line.kind.rawValue)] \(line.text)")
            }
            transcript.add("REPORT FROM MANTRI:\n\(record.report?.text ?? record.order.failure ?? "")")
        }
        let first = try #require(model.state.records.first)
        #expect(first.order.status == .reported, "the order ended as \(first.order.status): \(first.order.failure ?? "")")
        #expect(model.state.records.last?.order.status == .reported)
        // One task did all of it: nothing was stopped and nothing was started in its place.
        #expect(model.state.records.flatMap(\.delegations).map(\.id) == [task.id])
        #expect(first.delegations.first?.status == .completed)
        let colour = try? String(contentsOf: workspace.appendingPathComponent("colour.txt"), encoding: .utf8)
        transcript.add("colour.txt contains: \(colour ?? "(missing)")")
        #expect(colour?.lowercased().contains("blue") == true)
        #expect(colour?.lowercased().contains("red") != true)
        await core.shutdown()
    }

    /// A command that does nothing for `seconds`. The CLI refuses a bare
    /// `sleep`, and `python3` on a Mac is a shim that can fail inside the
    /// sandbox, so the wait is done by perl, which is a plain program.
    private static func quietCommand(_ seconds: Int) -> String {
        "/usr/bin/perl -e 'select(undef,undef,undef,\(seconds))'"
    }

    /// What to look for in the process list to find `quietCommand(seconds)`.
    /// pgrep takes a regular expression, so the brackets are left out.
    private static func quietMarker(_ seconds: Int) -> String {
        "undef,undef,undef,\(seconds)"
    }

    /// How many running processes have `text` in their command line.
    private static func processes(matching text: String) -> Int {
        output(of: "/usr/bin/pgrep", ["-f", text]).split(whereSeparator: \.isNewline).count
    }

    /// How many court sessions (`claude` run as a court persona) are running
    /// in `folder`. Other claude sessions on this Mac are not counted: a
    /// session is told apart by the folder it runs in. This only looks;
    /// nothing here ever signals a process.
    private static func sessions(in folder: URL) -> Int {
        let canonical = folder.resolvingSymlinksInPath().path
        return output(of: "/usr/bin/pgrep", ["-f", "claude -p --agent (mantri|acharya|senapati)"])
            .split(whereSeparator: \.isNewline)
            .filter { pid in
                // lsof -Fn prints the folder as a line starting with "n".
                output(of: "/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"])
                    .split(whereSeparator: \.isNewline)
                    .contains { $0.hasPrefix("n") && URL(fileURLWithPath: String($0.dropFirst())).resolvingSymlinksInPath().path == canonical }
            }
            .count
    }

    private static func output(of program: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Polls `condition` on the main actor, which also lets the window redraw.
    private func wait(minutes: Double, _ what: String, until condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(minutes * 60)
        while Date() < deadline {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("Timed out waiting for \(what)")
        throw CancellationError()
    }
}

/// The window over the real core, for behaviour that needs no model: these
/// always run.
@Suite(.removesItsFolders, .timeLimit(.minutes(5))) @MainActor
struct WindowOverCoreTests {
    private func court() async throws -> (CourtViewModel, CourtCore) {
        let folder = try Scratch.folder()
        let core = try CourtCore(
            configuration: .init(databaseURL: folder.appendingPathComponent("court.sqlite"), claudePath: "/no/such/claude"),
            notifier: nil)
        let model = CourtViewModel(client: core)
        model.start()
        try await wait("the court to load") { model.state.isLoaded }
        return (model, core)
    }

    /// There is no wall-clock limit here: every window test shares the main
    /// actor, and the others' drawing can hold it for longer than any fixed
    /// wait. A condition that never comes is ended by the suite's time limit.
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aFolderTheCourtRefusesIsExplainedInTheWindow() async throws {
        let (model, _) = try await court()
        let missing = "/no/such/folder-\(UUID().uuidString)"
        model.folderChoiceEnded(.success(URL(fileURLWithPath: missing)))
        try await wait("the refusal to be shown") { !model.state.notices.isEmpty }
        #expect(model.state.notices == ["Cannot use \(missing) as the working folder: it does not exist."])
        #expect(model.state.workspacePath == nil)
    }

    @Test func aFileChosenInsteadOfAFolderIsExplainedInTheWindow() async throws {
        let (model, _) = try await court()
        let file = try Scratch.folder().appendingPathComponent("chosen.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        model.folderChoiceEnded(.success(file))
        try await wait("the refusal to be shown") { !model.state.notices.isEmpty }
        #expect(model.state.notices.first?.hasSuffix("as the working folder: it is a file, not a folder.") == true)
        #expect(model.state.workspacePath == nil)
    }

    @Test func aGoodFolderIsAcceptedWithoutANotice() async throws {
        let (model, _) = try await court()
        let folder = try Scratch.folder()
        model.folderChoiceEnded(.success(folder))
        try await wait("the folder to be accepted") { model.state.workspacePath != nil }
        #expect(model.state.notices.isEmpty)
        #expect(model.state.workspacePath?.hasSuffix(folder.lastPathComponent) == true)
    }

    @Test func aFolderDialogFailureIsDrawnInTheWindow() async throws {
        let (model, _) = try await court()
        model.folderChoiceEnded(.failure(CocoaError(.fileReadNoPermission)))
        #expect(model.state.notices.count == 1)
        // The notice list is part of the window that is actually drawn.
        let picture = try Scratch.folder().appendingPathComponent("notice.png")
        let window = OffscreenWindow(NoticeList(notices: model.state.notices) { _ in }, size: CGSize(width: 700, height: 120))
        try window.savePicture(to: picture)
        if let keep = ProcessInfo.processInfo.environment["MANTRI_ACCEPTANCE_DIR"] {
            try? FileManager.default.createDirectory(atPath: keep, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: picture, to: URL(fileURLWithPath: keep).appendingPathComponent("folder-failure-notice.png"))
        }
        #expect(FileManager.default.fileExists(atPath: picture.path))
    }
}

/// Hosts a SwiftUI view in a window that is never put on screen, and draws
/// it to a PNG on request.
@MainActor
final class OffscreenWindow<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<AnyView>

    init(_ content: Content, size: CGSize = CGSize(width: 1180, height: 760)) {
        _ = NSApplication.shared
        // An offscreen view has no window backdrop behind it, so give it one.
        hosting = NSHostingView(rootView: AnyView(content.background(Color(nsColor: .windowBackgroundColor))))
        hosting.frame = CGRect(origin: .zero, size: size)
        window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
    }

    func savePicture(to url: URL) throws {
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Stands in for macOS notifications, which only a real app bundle can post.
final class RecordingNotifier: NotificationPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var _posted: [String] = []
    var posted: [String] { lock.withLock { _posted } }

    func post(title: String, body: String, identifier: String, orderID: String) async -> Bool {
        lock.withLock { _posted.append("\(title): \(body)") }
        return true
    }
}

/// Prints each line as it happens and keeps a copy on disk.
@MainActor
final class Transcript {
    private let url: URL
    private var text = ""

    init(url: URL) {
        self.url = url
    }

    func add(_ line: String) {
        let stamped = "\(Date().formatted(date: .omitted, time: .standard))  \(line)"
        print(stamped)
        text += stamped + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

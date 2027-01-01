import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// ACHARYA's careful second read of held work before the King merges it:
/// asked for from the Merge card or by the folder, read-only, and its word
/// shown on the card. It never merges or discards anything itself.
@Suite(.removesItsFolders) struct MergeReviewTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
    }

    private static let review = """
        The greeting is written, but not where the order asks.

        Finding: hello.txt is at the top of the folder; the order asks for it under docs/
        - **Finding:** nothing tests it; a later change could drop it unseen
        Verdict: needs changes
        """

    /// An order whose one SENAPATI task writes hello.txt and is held for the King. Returns the task.
    private func heldWork(_ core: CourtCore, _ log: EventLog, text: String = "Greet") async throws -> Delegation {
        let delegations = fixture.delegates("c0", to: "senapati", "Write hello.txt")
        backend.script(.mantri, fixture.turn(delegations, saying: "My King, SENAPATI is at work."))
        backend.script(.senapati, [fixture.starts(.senapati, session: "s-\(text)")])
        let seen = await log.events.count
        let sessionsBefore = backend.sessions(of: .senapati).count
        await core.send(.issueOrder(text: text))
        try await TestSupport.eventually { backend.sessions(of: .senapati).count == sessionsBefore + 1 }
        _ = try await log.settled(core)
        let task = try #require(await log.tasksGivenOut.last { $0.persona == .senapati })
        try fixture.write("hello\n", to: "hello.txt", in: URL(fileURLWithPath: try #require(task.folder)))
        backend.script(.mantri, fixture.turn(saying: "My King, it is done."))
        try #require(backend.sessions(of: .senapati).last).push(fixture.reports("Wrote hello.txt.\n\nChecked: read it back"))
        _ = try await log.delegation(.completed, persona: .senapati, after: seen)
        try await TestSupport.eventually { try await log.snapshot(from: core).waitingMerges.contains { $0.delegationID == task.id } }
        return task
    }

    private func held(_ id: String, _ core: CourtCore, _ log: EventLog) async throws -> WaitingMerge? {
        try await log.snapshot(from: core).waitingMerges.first { $0.delegationID == id }
    }

    /// Waits until the review of `id` is in `state`, and returns it.
    private func review(_ id: String, _ state: MergeReview.State, _ core: CourtCore, _ log: EventLog) async throws -> MergeReview {
        try await TestSupport.eventually { try await held(id, core, log)?.review?.state == state }
        return try #require(try await held(id, core, log)?.review)
    }

    @Test func theKingAsksAcharyaAndItsWordAndFindingsAreOnTheMergeCardWhileTheWorkStillWaits() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try await heldWork(core, log)
        let merge = try #require(try await held(task.id, core, log))
        #expect(merge.review == nil)
        // Nothing is reviewed until the King asks.
        #expect(backend.sessions(of: .acharya).isEmpty)

        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")])
        await core.send(.reviewWork(delegationID: task.id))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 1 }
        let underway = try await review(task.id, .underway, core, log)
        #expect(underway.reviewer == .acharya && underway.commit == merge.commit && !underway.byFolder)

        // ACHARYA reads the task's own copy, and is told the order, the hand-back, and the changes.
        let request = try #require(backend.sessions(of: .acharya).first).request
        #expect(request.persona.info.id == .acharya)
        #expect(request.folder.path == task.folder)
        #expect(request.kingsFolder?.path == workspace.path)
        #expect(request.message.contains("The King's order: Greet"))
        #expect(request.message.contains("Wrote hello.txt."))
        #expect(request.message.contains("What SENAPATI says it checked: read it back."))
        #expect(request.message.contains("--- hello.txt\n@@ -0,0 +1 @@\n+hello"))
        #expect(request.message.contains("\"Verdict:\""))

        try #require(backend.sessions(of: .acharya).first).push(fixture.reports(Self.review))
        let given = try await review(task.id, .given, core, log)
        #expect(given.verdict == .needsChanges)
        #expect(
            given.findings == [
                "hello.txt is at the top of the folder; the order asks for it under docs/",
                "nothing tests it; a later change could drop it unseen",
            ])
        #expect(given.note == "The greeting is written, but not where the order asks.")
        #expect(given.endedAt != nil)
        // It only advises: the work still waits, and the King's folder is untouched.
        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent("hello.txt").path))
        #expect(await log.activity.contains { $0.persona == .acharya && $0.delegationID == task.id && $0.text.hasPrefix("ACHARYA reviewed the work: fit to merge once changed, with 2 findings.") })
        // On the task's timeline the review is a stretch of its own, and the work then waits for the King again.
        let lanes = await log.activity.filter { $0.delegationID == task.id && $0.lane != nil }.map { "\($0.lane!.rawValue): \($0.text.prefix(20))" }
        #expect(lanes == ["merging: Bringing in the work", "review: Reviewing the work o", "waiting: ACHARYA reviewed the"])
        // MANTRI is not told of it: no turn was started for it.
        #expect(backend.sessions(of: .mantri).count == 2)

        // The word survives a relaunch.
        #expect(await core.shutdown())
        let (again, againLog) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        #expect(try await held(task.id, again, againLog)?.review == given)

        // Merged, the work and its review are gone together.
        await again.send(.mergeWork(delegationID: task.id))
        try await TestSupport.eventually { try await held(task.id, again, againLog) == nil }
        #expect(await again.shutdown())
        #expect(try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).mergeReviews().isEmpty)
    }

    @Test func aFolderThatAsksHasEachPieceReviewedAsItIsHeld() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        #expect(try await !log.snapshot(from: core).reviewsBeforeMerging)
        await core.send(.setReviewBeforeMerging(reviews: true))
        #expect(try await log.snapshot(from: core).reviewsBeforeMerging)
        #expect(await log.events.contains(.reviewBeforeMergingChanged(reviews: true)))

        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")] + fixture.reports("Verdict: sound"))
        let task = try await heldWork(core, log)
        let given = try await review(task.id, .given, core, log)
        #expect(given.verdict == .sound && given.findings.isEmpty && given.byFolder)
        #expect(backend.sessions(of: .acharya).count == 1)

        // Turned off, held work waits for the King's own ask.
        await core.send(.setReviewBeforeMerging(reviews: false))
        let second = try await heldWork(core, log, text: "Greet again")
        #expect(try await held(second.id, core, log)?.review == nil)
        #expect(backend.sessions(of: .acharya).count == 1)
        #expect(await core.shutdown())
    }

    @Test func aFolderThatAsksHoldsTheMergeUntilAcharyaPassesTheWorkOrTheKingGoesAheadWithoutIt() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try await heldWork(core, log)
        let greeting = workspace.appendingPathComponent("hello.txt").path
        #expect(try await held(task.id, core, log)?.awaitsReview == false)
        await core.send(.setReviewBeforeMerging(reviews: true))
        #expect(try await held(task.id, core, log)?.awaitsReview == true)

        /// Merging is refused, saying why, and the work stays held with the folder untouched.
        func refused(_ why: String) async throws {
            await core.send(.mergeWork(delegationID: task.id))
            try await TestSupport.eventually { try await held(task.id, core, log)?.problem?.contains(why) == true }
            #expect(!FileManager.default.fileExists(atPath: greeting))
        }
        // No review at all.
        try await refused("ACHARYA has not reviewed it")
        // A review still under way: refused, and the review is left reading.
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-0")])
        await core.send(.reviewWork(delegationID: task.id))
        _ = try await review(task.id, .underway, core, log)
        try await refused("ACHARYA is still reviewing it")
        #expect(try await held(task.id, core, log)?.review?.state == .underway)
        await core.send(.stopReview(delegationID: task.id))
        _ = try await review(task.id, .unfinished, core, log)
        // A review that did not finish.
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1"), .turnResult(text: "I read it.", isError: false), fixture.ends])
        await core.send(.reviewWork(delegationID: task.id))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 2 }
        try await TestSupport.eventually { try await held(task.id, core, log)?.review?.problem?.contains("without handing back") == true }
        try await refused("ACHARYA's review of it did not finish")
        // Words that are not sound, and one that is no clear word.
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-2")] + fixture.reports("Verdict: needs changes"))
        await core.send(.reviewWork(delegationID: task.id))
        _ = try await review(task.id, .given, core, log)
        try await refused("ACHARYA did not find it fit to merge as it is")
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-3")] + fixture.reports("Verdict: do not merge"))
        await core.send(.reviewWork(delegationID: task.id))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 4 }
        try await TestSupport.eventually { try await held(task.id, core, log)?.review?.verdict == .doNotMerge }
        await core.send(.mergeWork(delegationID: task.id))
        _ = try await log.settled(core)
        #expect(try await held(task.id, core, log) != nil && !FileManager.default.fileExists(atPath: greeting))
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-4")] + fixture.reports("Verdict: sound - but do not merge"))
        await core.send(.reviewWork(delegationID: task.id))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 5 }
        try await TestSupport.eventually { try await held(task.id, core, log)?.review.map { $0.state == .given && $0.verdict == nil } == true }
        #expect(try await held(task.id, core, log)?.awaitsReview == true)
        try await refused("ACHARYA gave no clear word on it")

        // A sound word, but on an earlier commit than the one held, is no word on this work.
        #expect(await core.shutdown())
        let earlier = MergeReview(state: .given, commit: "0000000", verdict: .sound, startedAt: Date(timeIntervalSinceReferenceDate: 0))
        try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).saveMergeReview(earlier, forDelegation: task.id)
        let (again, againLog) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        #expect(try await held(task.id, again, againLog)?.awaitsReview == true)
        await again.send(.mergeWork(delegationID: task.id))
        try await TestSupport.eventually { try await held(task.id, again, againLog)?.problem?.contains("ACHARYA's word on it was on an earlier commit") == true }
        #expect(!FileManager.default.fileExists(atPath: greeting))

        // The King goes ahead without its word.
        await again.send(.mergeWithoutReview(delegationID: task.id))
        try await TestSupport.eventually { try await held(task.id, again, againLog) == nil }
        #expect(FileManager.default.fileExists(atPath: greeting))
        #expect(await again.shutdown())
    }

    @Test func workAcharyaFindsSoundIsMergedAsTheKingAsks() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        await core.send(.setReviewBeforeMerging(reviews: true))
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")] + fixture.reports("Verdict: sound"))
        let task = try await heldWork(core, log)
        _ = try await review(task.id, .given, core, log)
        #expect(try await held(task.id, core, log)?.awaitsReview == false)
        await core.send(.mergeWork(delegationID: task.id))
        try await TestSupport.eventually { try await held(task.id, core, log) == nil }
        #expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("hello.txt").path))
        #expect(await core.shutdown())
    }

    @Test func aReviewTheKingStopsOrThatHandsNothingBackSaysWhyAndCanBeAskedAgain() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try await heldWork(core, log)

        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")])
        await core.send(.reviewWork(delegationID: task.id))
        _ = try await review(task.id, .underway, core, log)
        await core.send(.stopReview(delegationID: task.id))
        let stopped = try await review(task.id, .unfinished, core, log)
        #expect(stopped.problem == "You stopped the review.")
        #expect(try #require(backend.sessions(of: .acharya).first).stopCount >= 1)

        backend.script(.acharya, [fixture.starts(.acharya, session: "r-2"), .turnResult(text: "I read it.", isError: false), fixture.ends])
        await core.send(.reviewWork(delegationID: task.id))
        try await TestSupport.eventually { backend.sessions(of: .acharya).count == 2 }
        try await TestSupport.eventually { try await held(task.id, core, log)?.review?.problem?.contains("without handing back") == true }
        #expect(try await held(task.id, core, log)?.review?.state == .unfinished)
        #expect(await core.shutdown())
    }

    @Test func aReviewerThatReachesForAToolItWasNotGivenIsStoppedAndItsWordIsNotTaken() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try await heldWork(core, log)

        backend.script(
            .acharya,
            [fixture.starts(.acharya, session: "r-1"), .toolUsed(.orchestrator, tool: "Bash", detail: "git push")]
                + fixture.reports("Verdict: sound"))
        await core.send(.reviewWork(delegationID: task.id))
        let review = try await review(task.id, .unfinished, core, log)
        #expect(review.problem == "Stopped for safety: ACHARYA tried to use Bash, which it was not given.")
        #expect(review.verdict == nil)
        #expect(await core.shutdown())
    }

    @Test func discardingWorkUnderReviewStopsTheReview() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try await heldWork(core, log)
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")])
        await core.send(.reviewWork(delegationID: task.id))
        _ = try await review(task.id, .underway, core, log)

        await core.send(.discardWork(delegationID: task.id))
        try await TestSupport.eventually { try #require(backend.sessions(of: .acharya).first).stopCount >= 1 }
        #expect(try await held(task.id, core, log) == nil)
        #expect(await core.shutdown())
    }

    @Test func aReviewCutOffByAKilledAppIsToldAsUnfinishedAndCanBeAskedAgain() async throws {
        let (core, log) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let task = try await heldWork(core, log)
        #expect(await core.shutdown())
        // As the records are left when the app is killed while ACHARYA reads.
        let underway = MergeReview(state: .underway, commit: "abc1234", startedAt: Date(timeIntervalSinceReferenceDate: 0))
        try CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")).saveMergeReview(underway, forDelegation: task.id)

        let (again, againLog) = try await fixture.readyCore(newFoldersAskBeforeMerging: true)
        let cut = try #require(try await held(task.id, again, againLog)?.review)
        #expect(cut.state == .unfinished && cut.problem == "The app was closed during the review.")
        backend.script(.acharya, [fixture.starts(.acharya, session: "r-1")] + fixture.reports("Verdict: do not merge"))
        await again.send(.reviewWork(delegationID: task.id))
        #expect(try await review(task.id, .given, again, againLog).verdict == .doNotMerge)
        #expect(await again.shutdown())
    }

    // MARK: - Reading the reviewer's words

    @Test func theVerdictAndFindingsAreReadFromTheReviewersOwnLines() {
        let notes = ReviewNotes(reading: Self.review)
        #expect(notes.verdict == .needsChanges)
        #expect(notes.findings.count == 2)
        #expect(notes.note == "The greeting is written, but not where the order asks.")

        #expect(ReviewNotes(reading: "**Verdict:** Sound").verdict == .sound)
        #expect(ReviewNotes(reading: "Verdict: do not merge").verdict == .doNotMerge)
        #expect(ReviewNotes(reading: "Verdict: needs changes: the path is wrong").verdict == .needsChanges)
        #expect(ReviewNotes(reading: "Verdict: sound.").verdict == .sound)
        #expect(ReviewNotes(reading: "Verdict: Sound!").verdict == .sound)
        // The brief's own words for it, copied by a careful reviewer.
        #expect(ReviewNotes(reading: "Verdict: sound (fit to merge as it is)").verdict == .sound)
        #expect(ReviewNotes(reading: "Verdict: **sound (fit to merge as it is).**").verdict == .sound)
        #expect(ReviewNotes(reading: "Verdict: maybe").verdict == nil)
        // Only the asked-for words are taken: a paraphrase or a negation is no clear word, never sound.
        for unclear in [
            "unfit to merge", "it isn't fit to merge", "not yet fit to merge", "not fit to merge", "fit to merge",
            "not sound", "unsound", "soundness is doubtful", "sound if the tests pass, which they do not",
            "sound - but do not merge", "sound: no, it needs changes", "sound (not really)", "sound; do not merge",
            "sound. But nothing tests it", "sound! Unless the build breaks", "sound. Needs changes first",
            "sound. Dont merge", "sound. Needs a fix first", "sound. Needs change", "sound. Hold off",
            "sound. Nothing to put right.", "sound. Fit to merge as it is.", "sound (fit to merge)",
        ] {
            #expect(ReviewNotes(reading: "Verdict: \(unclear)").verdict == nil, "\(unclear)")
        }
        // Several Verdict lines stand only when they agree: any that differ, or are unclear, leave no clear word.
        #expect(ReviewNotes(reading: "Verdict: do not merge\nOn second thought it is fine.\nVerdict: sound.").verdict == nil)
        #expect(ReviewNotes(reading: "Verdict: sound\nVerdict: do not merge").verdict == nil)
        #expect(ReviewNotes(reading: "Verdict: sound\nVerdict: needs changes").verdict == nil)
        #expect(ReviewNotes(reading: "Verdict: maybe\nVerdict: sound").verdict == nil)
        #expect(ReviewNotes(reading: "Verdict: sound\n- **Verdict:** sound.").verdict == .sound)
        #expect(ReviewNotes(reading: "Verdict: needs changes\nVerdict: needs changes").verdict == .needsChanges)
        #expect(ReviewNotes(reading: "1. Finding: a; b").findings == ["a; b"])
        // A line that only speaks of findings is the reviewer's words, not a finding.
        #expect(ReviewNotes(reading: "My findings follow.").findings.isEmpty)
    }

    @Test func aLongChangeIsCutInTheBriefAndTheReviewerIsToldToReadTheRest() {
        let merge = WaitingMerge(
            delegationID: "t1", orderID: "o1", persona: .senapati, summary: "Big", orderText: "Do it", why: "", workspacePath: "/Users/me/work",
            branch: "mantri/task-t1", commit: "abc1234", files: [ChangedFile(path: "a.txt", added: 1, removed: 0)], createdAt: Date())
        let long = FileChanges(path: "a.txt", lines: String(repeating: "+x\n", count: CourtCore.reviewBriefChangesLimit))
        let small = FileChanges(path: "b.txt", lines: "@@ -0,0 +1 @@\n+b")
        let brief = CourtCore.reviewBrief(of: merge, in: "/tmp/copy", by: "SENAPATI", reviewer: "ACHARYA", changes: ([small, long], false))
        #expect(brief.contains("--- b.txt\n@@ -0,0 +1 @@\n+b"))
        #expect(!brief.contains("--- a.txt"))
        #expect(brief.contains("read the rest of the changed files in the folder"))
        let unread = CourtCore.reviewBrief(of: merge, in: "/tmp/copy", by: "SENAPATI", reviewer: "ACHARYA", changes: nil)
        #expect(unread.contains("The changes could not be read for you"))
    }
}

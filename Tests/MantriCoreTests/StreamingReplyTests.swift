import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A reply is shown as it is written: the core passes on what a session has
/// written so far, keeps none of it, and says when the message is over.
@Suite(.removesItsFolders) struct StreamingReplyTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    /// Every draft the core told the clients of, in order.
    private func drafts(_ log: EventLog) async -> [ReplyDraft] {
        await log.events.compactMap { if case .replyWriting(let draft) = $0 { draft } else { nil } }
    }

    @Test func mantrisWordsAreToldAsTheyAreWrittenAndAreOverOnceSaid() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(
            .mantri,
            [fixture.mantriStarts, .saying(.orchestrator, text: "My King,"), .saying(.orchestrator, text: "My King, it is done")]
                + fixture.turn(saying: "My King, it is done.").dropFirst())

        await core.send(.issueOrder(text: "Do it"))
        let order = try await log.order(.reported)
        try await fixture.delivered(log)

        #expect(
            await drafts(log) == [
                ReplyDraft(orderID: order.id, persona: .mantri, text: "My King,"),
                ReplyDraft(orderID: order.id, persona: .mantri, text: "My King, it is done"),
                ReplyDraft(orderID: order.id, persona: .mantri, text: ""),
            ])
        // The draft is over only once the whole message is there to take its place.
        let events = await log.events
        let said = try #require(events.firstIndex {
            if case .activity(let line) = $0 { line.kind == .said && line.persona == .mantri } else { false }
        })
        let over = try #require(events.firstIndex(of: .replyWriting(ReplyDraft(orderID: order.id, persona: .mantri, text: ""))))
        #expect(said < over)
        // Nothing of the drafts was kept: the records hold the finished words only.
        let record = try await log.record(of: order.id, from: core)
        #expect(record.activity.filter { $0.persona == .mantri && $0.kind == .said }.map(\.text) == ["My King, it is done."])
        #expect(record.report?.text == "My King, it is done.")
    }

    @Test func aMembersWordsCarryItsTaskAndAreOverWhenItsSessionEndsFirst() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read it"), saying: "ACHARYA reads it."))
        backend.script(.acharya, [fixture.starts(.acharya, session: "acharya-1"), .saying(.orchestrator, text: "The file says")])
        backend.script(.mantri, fixture.turn(saying: "ACHARYA could not finish."))

        await core.send(.issueOrder(text: "Read the file"))
        let task = try await log.delegation(.running, persona: .acharya)
        let shown = try await log.first { event -> ReplyDraft? in
            if case .replyWriting(let draft) = event, draft.persona == .acharya { draft } else { nil }
        }
        #expect(shown == ReplyDraft(orderID: task.orderID, persona: .acharya, delegationID: task.id, text: "The file says"))

        // Said whole: the draft is over, though the session goes on.
        let session = try #require(backend.sessions(of: .acharya).first)
        session.push([.said(.orchestrator, text: "The file says three things.")])
        let said = try await log.first { event -> ReplyDraft? in
            if case .replyWriting(let draft) = event, draft.persona == .acharya, draft.text.isEmpty { draft } else { nil }
        }
        #expect(said.delegationID == task.id)

        // The session ends part-way through the next: what it was writing will never be finished.
        session.push([.saying(.orchestrator, text: "Next"), .ended(exitCode: 1, errorOutput: "gone")])
        try await TestSupport.eventually {
            await log.events.filter { if case .replyWriting(let draft) = $0 { draft.persona == .acharya } else { false } }.count == 4
        }
        #expect(await drafts(log).filter { $0.persona == .acharya }.map(\.text) == ["The file says", "", "Next", ""])
        _ = core
    }

    @Test func aMessageSaidWholeEndsItsDraftWhileTheSessionGoesOn() async throws {
        let (core, log) = try await fixture.readyCore()
        // Left open after the message, as a session still at work.
        backend.script(
            .mantri,
            [fixture.mantriStarts, .saying(.orchestrator, text: "First"), .said(.orchestrator, text: "First thing.")])

        await core.send(.issueOrder(text: "Begin"))
        let over = try await log.first { event -> ReplyDraft? in
            if case .replyWriting(let draft) = event, draft.text.isEmpty { draft } else { nil }
        }
        #expect(over.persona == .mantri)
        #expect(await drafts(log).map(\.text) == ["First", ""])
    }

    @Test func aStretchThatEndsPartWayThroughAMessageEndsItsDraft() async throws {
        let (core, log) = try await fixture.readyCore()
        // Left open after the stretch, as a session that waits to be told more.
        backend.script(
            .mantri,
            [fixture.mantriStarts, .saying(.orchestrator, text: "Half a"), .turnResult(text: "Half a", isError: false)])

        await core.send(.issueOrder(text: "Begin"))
        let over = try await log.first { event -> ReplyDraft? in
            if case .replyWriting(let draft) = event, draft.text.isEmpty { draft } else { nil }
        }
        #expect(over.persona == .mantri)
        #expect(await drafts(log).map(\.text) == ["Half a", ""])
    }

    @Test func aToolThatHandsOverNoPartialWordsIsShownItsReplyWhole() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, all at once."))

        await core.send(.issueOrder(text: "Do it"))
        let order = try await log.order(.reported)
        try await fixture.delivered(log)

        #expect(await drafts(log).isEmpty)
        let record = try await log.record(of: order.id, from: core)
        #expect(record.report?.text == "My King, all at once.")
    }

    @Test func eachToolSaysWhetherItsRepliesAreShownAsTheyAreWritten() throws {
        #expect(ClaudeCLIBackend.claudeAbilities.streamsReplies)
        let homes = try TestSupport.temporaryFolder()
        #expect(CodexAppServerBackend(homesFolder: homes).abilities.streamsReplies)
        #expect(CopilotACPBackend(homesFolder: homes).abilities.streamsReplies)
    }

    @Test func aToolDescribedBeforeRepliesStreamedIsTakenNotToStream() throws {
        let older = #"{"steering":"whileWorking","commandConfinement":"proven","editConfinement":"proven","#
            + #""canRemoveBuiltInTools":true,"resumes":true,"listsModels":false}"#
        let abilities = try JSONDecoder().decode(BackendAbilities.self, from: Data(older.utf8))
        #expect(!abilities.streamsReplies)
        let again = try JSONDecoder().decode(BackendAbilities.self, from: JSONEncoder().encode(ClaudeCLIBackend.claudeAbilities))
        #expect(again == ClaudeCLIBackend.claudeAbilities)
    }
}

import Foundation
import Testing

@testable import MantriCore

/// The fixtures are real output from `claude` 2.1.346, with paths scrubbed.
@Suite(.removesItsFolders) struct ClaudeStreamParserTests {
    private func events(_ fixture: String) throws -> [SessionEvent] {
        var parser = ClaudeStreamParser()
        return try TestSupport.fixture(fixture).flatMap { parser.parse(line: $0) }.filter { $0 != .heartbeat }
    }

    @Test func foregroundDelegationIsAttributedToTheDelegate() throws {
        let events = try events("foreground-delegation")

        guard case .started(_, let offered, let sandboxed) = events.first else {
            Issue.record("the stream should open with the session start")
            return
        }
        #expect(offered == ["Task"])
        #expect(sandboxed)

        let delegations = events.compactMap { event -> (id: String, agent: String)? in
            if case .delegated(let id, let agentType, _, _) = event { return (id, agentType) }
            return nil
        }
        #expect(delegations.map(\.agent) == ["senapati", "general-purpose"])
        let senapati = delegations[0].id

        // The delegate's tool calls and words carry its delegation id, never the orchestrator's.
        let tools = events.compactMap { event -> String? in
            if case .toolUsed(.delegate(let id), let tool, _) = event, id == senapati { return tool }
            return nil
        }
        #expect(tools == ["Bash", "Bash", "Bash", "Write", "Bash", "Bash"])
        #expect(!events.contains { if case .toolUsed(.orchestrator, _, _) = $0 { true } else { false } })

        // Two writes outside the folder failed in the sandbox, and one was refused outright.
        let refusals = events.filter { if case .toolRefused(.delegate(senapati), _) = $0 { true } else { false } }
        #expect(refusals.count == 3)

        #expect(events.contains(.delegateStarted(id: senapati)))
        #expect(events.contains { if case .delegateFinished(senapati, true, _) = $0 { true } else { false } })
    }

    @Test func delegatingOutsideTheCourtIsReportedAsRejected() throws {
        let events = try events("foreground-delegation")
        let rejected = events.compactMap { event -> String? in
            if case .delegateRejected(_, let reason) = event { return reason }
            return nil
        }
        #expect(rejected == ["Agent type 'general-purpose' not found. Available agents: acharya, senapati"])
    }

    @Test func backgroundDelegationProducesSeveralResultsBeforeTheTurnEnds() throws {
        let events = try events("background-delegation")

        let starts = events.filter { if case .started = $0 { true } else { false } }
        #expect(starts.count == 3)

        let agents = events.compactMap { event -> String? in
            if case .delegated(_, let agentType, _, _) = event { return agentType }
            return nil
        }
        #expect(agents == ["acharya", "senapati"])

        let results = events.compactMap { event -> String? in
            if case .turnResult(let text, false) = event { return text }
            return nil
        }
        #expect(results.count == 3)
        #expect(results.last?.hasPrefix("My King, Senapati's run is complete") == true)

        let finished = events.filter { if case .delegateFinished(_, true, _) = $0 { true } else { false } }
        #expect(finished.count == 2)
    }

    @Test func orchestratorWordsAndDelegateWordsAreKeptApart() throws {
        let events = try events("background-delegation")
        let orchestrator = events.filter { if case .said(.orchestrator, _) = $0 { true } else { false } }
        let delegates = events.filter { if case .said(.delegate, _) = $0 { true } else { false } }
        #expect(orchestrator.count == 3)
        #expect(delegates.count == 3)
    }

    private func parse(_ line: String) -> [SessionEvent] {
        var parser = ClaudeStreamParser()
        return parser.parse(line: Data(line.utf8))
    }

    @Test func junkAndUnknownLinesNeverCrashTheParser() {
        #expect(parse("not json").isEmpty)
        #expect(parse("[1,2]").isEmpty)
        #expect(parse(#"{"type":"something_new"}"#) == [.heartbeat])
        #expect(parse(#"{"type":"assistant"}"#) == [.heartbeat])
    }

    @Test func aToolCallIsSeenToStartAndToReturn() {
        var parser = ClaudeStreamParser()
        let use = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"swift build"}}]}}"#
        #expect(
            parser.parse(line: Data(use.utf8)) == [
                .toolUsed(.orchestrator, tool: "Bash", detail: "swift build"), .toolStarted(callID: "toolu_1"),
            ])
        let returned = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"Build complete"}]}}"#
        #expect(parser.parse(line: Data(returned.utf8)) == [.toolReturned(callID: "toolu_1")])
        let failed = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_2","is_error":true,"content":"exit 1"}]}}"#
        #expect(parser.parse(line: Data(failed.utf8)) == [.toolReturned(callID: "toolu_2"), .toolRefused(.orchestrator, reason: "exit 1")])
    }

    @Test func aFailedResultIsMarkedAsAnError() {
        let line = #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Not logged in"}"#
        #expect(parse(line) == [.turnResult(text: "Not logged in", isError: true)])
    }

    @Test func toolCallsAreDescribedByWhatTheyTouch() {
        #expect(ClaudeStreamParser.describe(tool: "Bash", input: ["command": "ls -la"]) == "ls -la")
        #expect(ClaudeStreamParser.describe(tool: "Write", input: ["file_path": "/a/b.txt", "content": "x"]) == "/a/b.txt")
        #expect(ClaudeStreamParser.describe(tool: "Grep", input: ["pattern": "TODO"]) == "TODO")
        #expect(ClaudeStreamParser.describe(tool: "Mystery", input: [:]) == "")
        #expect(ClaudeStreamParser.shorten(String(repeating: "a", count: 50), to: 10).count == 10)
    }

    @Test func aCommandIsKeptWhole() {
        let script = "cat > deploy.sh <<'EOF'\n" + (1...40).map { "  echo step \($0)" }.joined(separator: "\n") + "\nEOF"
        #expect(ClaudeStreamParser.describe(tool: "Bash", input: ["command": script + "\n"]) == script)
        let long = "echo " + String(repeating: "word ", count: 200) + "end"
        #expect(ClaudeStreamParser.describe(tool: "Bash", input: ["command": long]) == long)
    }

    @Test func aCommandPastTheLimitSaysItIsCut() {
        let limit = ClaudeStreamParser.commandLimit
        let atLimit = String(repeating: "a", count: limit)
        #expect(ClaudeStreamParser.wholeCommand(atLimit) == atLimit)
        let cut = ClaudeStreamParser.wholeCommand(atLimit + "bcd")
        #expect(cut == atLimit + "\n… (cut here: the first \(limit) of the command's \(limit + 3) characters are kept)")
    }

    // MARK: Words as they are written

    /// `partial-messages` is real output of CLI 2.1.351 with `--include-partial-messages`,
    /// its `init` line cut down to what the parser reads.
    @Test func wordsAreSeenAsTheyAreWrittenAndThenWhole() throws {
        let events = try events("partial-messages").filter {
            switch $0 {
            case .saying, .said: true
            default: false
            }
        }
        #expect(
            events == [
                .saying(.orchestrator, text: "one two three four five six seven"),
                .saying(.orchestrator, text: "one two three four five six seven eight nine ten"),
                .said(.orchestrator, text: "one two three four five six seven eight nine ten"),
            ])
    }

    @Test func wordsThatComeAfterTheWholeMessageAreNotShownAgain() {
        var parser = ClaudeStreamParser()
        func parse(_ line: String) -> [SessionEvent] { parser.parse(line: Data(line.utf8)) }
        _ = parse(#"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#)
        _ = parse(#"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}"#)
        #expect(
            parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Done."}}}"#)
                == [.saying(.orchestrator, text: "Done.")])
        #expect(parse(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Done."}]}}"#) == [.said(.orchestrator, text: "Done.")])
        // A late piece of the block already said whole.
        #expect(
            parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" Late"}}}"#)
                == [.heartbeat])
        // The next message starts afresh.
        _ = parse(#"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#)
        _ = parse(#"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}"#)
        #expect(
            parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Next"}}}"#)
                == [.saying(.orchestrator, text: "Next")])
    }

    @Test func aDelegatesWordsAndAToolCallsInputAreNotTheOrchestratorsWords() {
        var parser = ClaudeStreamParser()
        func parse(_ line: String) -> [SessionEvent] { parser.parse(line: Data(line.utf8)) }
        _ = parse(#"{"type":"stream_event","parent_tool_use_id":"toolu_9","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}"#)
        #expect(
            parse(#"{"type":"stream_event","parent_tool_use_id":"toolu_9","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Mine"}}}"#)
                == [.saying(.delegate(id: "toolu_9"), text: "Mine")])
        _ = parse(#"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"Bash","input":{}}}}"#)
        #expect(
            parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"command\":"}}}"#)
                == [.heartbeat])
        // Blank words so far show nothing yet.
        _ = parse(#"{"type":"stream_event","event":{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}}"#)
        #expect(
            parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"\n "}}}"#)
                == [.heartbeat])
        // The orchestrator's words are its own, with none of the delegate's.
        #expect(
            parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"Lead"}}}"#)
                == [.saying(.orchestrator, text: "Lead")])
    }
}

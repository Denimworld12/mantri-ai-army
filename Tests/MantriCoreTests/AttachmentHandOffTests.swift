import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Each tool is handed the files with the first message, in its own shape,
/// as its program reads it on its input: checked against stand-ins for
/// `claude`, `codex` and `copilot` that keep every line they are sent.
@Suite(.serialized, .removesItsFolders)
struct AttachmentHandOffTests {
    let folder: URL
    let picture: SessionAttachment
    let notes: SessionAttachment
    let pictureBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])

    init() throws {
        folder = try TestSupport.temporaryFolder()
        let kept = folder.appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try pictureBytes.write(to: kept.appendingPathComponent("01-shot.png"))
        try Data("Ship on Friday.".utf8).write(to: kept.appendingPathComponent("02-notes.txt"))
        picture = SessionAttachment(
            name: "shot.png", kind: .picture, mimeType: "image/png", byteCount: pictureBytes.count,
            file: kept.appendingPathComponent("01-shot.png"))
        notes = SessionAttachment(
            name: "notes.txt", kind: .text, mimeType: "text/plain", byteCount: 15, file: kept.appendingPathComponent("02-notes.txt"))
    }

    private func request(_ id: PersonaID, _ message: String, on backend: BackendID) throws -> SessionRequest {
        var request = SessionRequest(
            persona: try #require(TestSupport.court().persona(id)), message: message, folder: folder, account: .ordinary(backend))
        request.attachments = [picture, notes]
        return request
    }

    private func finish(_ run: SessionRun) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(TestSupport.timeout))
                throw TimedOut()
            }
            group.addTask {
                for await event in run.events {
                    if case .toolCalled(let callID, _, _) = event { run.answer(callID, "Thank you.", false) }
                }
            }
            try await group.next()
            group.cancelAll()
        }
    }

    @Test func copilotIsShownThePictureAndGivenTheTextWithItsFirstPrompt() async throws {
        let program = try FakeCopilot.install(in: folder)
        let signIn = folder.appendingPathComponent("user-copilot")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        try Data(#"{"loggedInUsers": [{"host": "https://github.com", "login": "king"}]}"#.utf8)
            .write(to: signIn.appendingPathComponent("config.json"))
        var backend = CopilotACPBackend(
            locator: ProgramLocator(
                program: "copilot", explicitPath: program.path,
                environment: ["COPILOT_HOME": signIn.path, "COPILOT_AUTO_UPDATE": "false", "PATH": "/usr/bin:/bin"],
                homeDirectory: folder),
            homesFolder: folder.appendingPathComponent("homes"))
        backend.evidenceTimeout = 10
        try await finish(backend.run(request(.mantri, "What does it show?", on: .copilot)))

        let prompts = try FakeCopilot.received(in: folder).filter { $0["method"] as? String == "session/prompt" }
        let prompt = try #require((prompts.first?["params"] as? [String: Any])?["prompt"] as? [[String: Any]])
        #expect(prompts.count == 1)
        #expect(prompt.count == 4)
        #expect(prompt[0]["text"] as? String == "What does it show?")
        #expect(prompt[2]["type"] as? String == "image")
        #expect(prompt[2]["mimeType"] as? String == "image/png")
        #expect(prompt[2]["data"] as? String == pictureBytes.base64EncodedString())
        #expect((prompt[3]["text"] as? String)?.hasSuffix("```\nShip on Friday.\n```") == true)
    }

    @Test func codexIsShownThePictureFromItsFileWithItsFirstTurn() async throws {
        let program = try FakeCodex.install(in: folder)
        let signIn = folder.appendingPathComponent("user-codex")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        try Data("{\"tokens\":\"secret\"}".utf8).write(to: signIn.appendingPathComponent("auth.json"))
        let backend = CodexAppServerBackend(
            locator: ProgramLocator(
                program: "codex", explicitPath: program.path, environment: ["CODEX_HOME": signIn.path, "PATH": "/usr/bin:/bin"],
                homeDirectory: folder),
            homesFolder: folder.appendingPathComponent("homes"))
        try await finish(backend.run(request(.mantri, "What does it show?", on: .codex)))

        let turns = try FakeCodex.received(in: folder).filter { $0["method"] as? String == "turn/start" }
        let input = try #require((turns.first?["params"] as? [String: Any])?["input"] as? [[String: Any]])
        #expect(turns.count == 1)
        #expect(input.count == 4)
        #expect(input[0]["text"] as? String == "What does it show?")
        #expect(input[2] as NSDictionary == ["type": "localImage", "path": picture.file.path])
        #expect((input[3]["text"] as? String)?.contains("Ship on Friday.") == true)
    }

    /// Keeps every line it is sent, says it took the message in, and finishes.
    static let fakeClaude = #"""
        #!/usr/bin/env python3
        import json, os, sys
        here = os.path.dirname(os.path.abspath(__file__))
        if sys.argv[1:] == ["--version"]:
            print("2.1.346 (Claude Code)"); sys.exit(0)
        log = open(os.path.join(here, "claude-received.jsonl"), "a")
        def send(o): sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
        send({"type": "system", "subtype": "init", "session_id": "c-1", "tools": [], "mcp_servers": []})
        for line in sys.stdin:
            log.write(line); log.flush()
            msg = json.loads(line)
            if msg.get("type") == "user":
                send(msg)
                send({"type": "result", "subtype": "success", "is_error": False, "result": "Seen."})
        """#

    @Test func claudeCodeIsShownThePictureInTheFirstMessage() async throws {
        let program = folder.appendingPathComponent("claude")
        try Self.fakeClaude.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let backend = ClaudeCLIBackend(
            locator: ClaudeLocator(explicitPath: program.path, environment: ["PATH": "/usr/bin:/bin"], homeDirectory: folder))
        try await finish(backend.run(request(.mantri, "What does it show?", on: .claude)))

        let lines = try String(contentsOf: folder.appendingPathComponent("claude-received.jsonl"), encoding: .utf8)
            .split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let messages = lines.filter { $0["type"] as? String == "user" }
        let content = try #require((messages.first?["message"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(content.count == 4)
        #expect(content[0] as NSDictionary == ["type": "text", "text": "What does it show?"])
        #expect(
            content[2] as NSDictionary
                == ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": pictureBytes.base64EncodedString()]])
        #expect((content[3]["text"] as? String)?.hasPrefix("Attached text “notes.txt” (15 bytes, 1 line):") == true)
    }
}

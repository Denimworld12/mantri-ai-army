import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Bytes that start as a PNG does: all the court looks at.
private func png(_ size: Int = 64) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(count: max(0, size - 8)) }
private func picture(_ name: String, size: Int = 64) -> OrderAttachment { OrderAttachment(name: name, kind: .picture, mimeType: "image/png", data: png(size)) }
private func text(_ name: String, _ words: String) -> OrderAttachment { OrderAttachment(name: name, kind: .text, mimeType: "text/plain", data: Data(words.utf8)) }
/// A PDF that declares `pages` pages in plain sight.
private func pdf(pages: Int) -> Data {
    Data(("%PDF-1.4\n" + String(repeating: "1 0 obj << /Type /Page /Parent 2 0 R >> endobj\n", count: pages)
        + "2 0 obj << /Type /Pages /Count \(pages) >> endobj\n%%EOF\n").utf8)
}

// MARK: - What may go with an order

@Suite struct AttachmentLimitTests {
    @Test func picturesAreHeldToFiveMegabytesEachAndTwentyFiveTogether() {
        let mb = AttachmentLimits.megabyte
        #expect(AttachmentLimits.refusal(of: [picture("a.png", size: 5 * mb)]) == nil)
        #expect(AttachmentLimits.refusal(of: [picture("big.png", size: 5 * mb + 1)]) == "“big.png” is too big: a picture may be up to 5 MB.")
        let five = (1...5).map { picture("\($0).png", size: 5 * mb) }
        #expect(AttachmentLimits.refusal(of: five) == nil)
        #expect(AttachmentLimits.refusal(of: five + [picture("6.png", size: 1)]) == "The pictures are too big: together they may be up to 25 MB.")
    }

    @Test func upToTwentyPicturesGoWithOneOrder() {
        let twenty = (1...20).map { picture("\($0).png") }
        #expect(AttachmentLimits.refusal(of: twenty) == nil)
        #expect(AttachmentLimits.refusal(of: twenty + [picture("21.png")]) == "Too many pictures: up to 20 go with one order.")
        // Other files do not count toward it.
        #expect(AttachmentLimits.refusal(of: twenty + [text("a.txt", "words")]) == nil)
    }

    @Test func upToFourTextFilesGoAndOtherFilesShareTwentyFiveMegabytes() {
        let texts = (1...4).map { text("\($0).txt", "words") }
        #expect(AttachmentLimits.refusal(of: texts) == nil)
        #expect(AttachmentLimits.refusal(of: texts + [text("5.txt", "more")]) == "Too many text files: up to 4 go with one order.")
        let mb = AttachmentLimits.megabyte
        let file = OrderAttachment(name: "a.zip", kind: .file, mimeType: "application/zip", data: Data(count: 20 * mb))
        #expect(AttachmentLimits.refusal(of: [file, picture("p.png", size: 5 * mb)]) == nil)
        let more = OrderAttachment(name: "b.zip", kind: .file, mimeType: "", data: Data(count: 5 * mb + 1))
        #expect(
            AttachmentLimits.refusal(of: [file, more])
                == "The files are too big: files other than pictures may be up to 25 MB together.")
    }

    @Test func sizesReadAsTheKingReadsThem() {
        #expect(readableSize(1) == "1 byte")
        #expect(readableSize(512) == "512 bytes")
        #expect(readableSize(1536) == "1.5 KB")
        #expect(readableSize(240 * 1024) == "240 KB")
        #expect(readableSize(5 * 1024 * 1024) == "5.0 MB")
        #expect(readableSize(25 * 1024 * 1024) == "25 MB")
    }

    @Test func sizesJustUnderAUnitRoundBeforeTheUnitIsPicked() {
        #expect(readableSize(10230) == "10 KB")  // 9.99 KB
        #expect(readableSize(10239) == "10 KB")
        #expect(readableSize(1_048_166) == "1.0 MB")  // 1023.6 KB
        #expect(readableSize(1_048_575) == "1.0 MB")
        #expect(readableSize(10_485_759) == "10 MB")
        #expect(readableSize(1024 * 1024 * 1024) == "1.0 GB")
        #expect(readableSize(4 * 1024 * 1024 * 1024) == "4.0 GB")
    }

    @Test func aClientThatSendsNoAttachmentsMayLeaveThemOut() throws {
        let command = try JSONDecoder().decode(CourtCommand.self, from: Data(#"{"issueOrder":{"text":"Go"}}"#.utf8))
        #expect(command == .issueOrder(text: "Go"))
        let sent = CourtCommand.issueOrder(text: "Look", attachments: [picture("a.png")])
        #expect(try JSONDecoder().decode(CourtCommand.self, from: JSONEncoder().encode(sent)) == sent)
        // As the window sends it: the bytes as base64.
        let fromPage = #"{"issueOrder":{"text":"Read","attachments":[{"name":"n.txt","kind":"text","mimeType":"text/plain","data":"aGk="}]}}"#
        #expect(
            try JSONDecoder().decode(CourtCommand.self, from: Data(fromPage.utf8))
                == .issueOrder(text: "Read", attachments: [text("n.txt", "hi")]))
    }
}

// MARK: - Keeping them

@Suite(.removesItsFolders) struct AttachmentStoreTests {
    let store: AttachmentStore

    init() throws {
        store = AttachmentStore(folder: try TestSupport.temporaryFolder().appendingPathComponent("attachments"))
    }

    @Test func filesAreKeptInTheirOrderUnderSafeNamesAndRemovedWithTheOrder() throws {
        let kept = try store.keep(
            [picture("shot.png"), text("../../notes.txt", "Line one\nLine two"), OrderAttachment(name: ".env", kind: .file, mimeType: "", data: Data("A=1".utf8))],
            for: "order-1")
        #expect(kept.map(\.fileName) == ["01-shot.png", "02-_.._notes.txt", "03-env"])
        #expect(kept.map(\.name) == ["shot.png", "../../notes.txt", ".env"])
        let files = store.files(for: "order-1")
        #expect(files.map { $0.file.deletingLastPathComponent().lastPathComponent } == ["order-1", "order-1", "order-1"])
        #expect(try String(contentsOf: files[1].file, encoding: .utf8) == "Line one\nLine two")
        #expect(files.map(\.byteCount) == [64, 17, 3])
        #expect(store.files(for: "another").isEmpty)

        store.remove(for: "order-1")
        #expect(!FileManager.default.fileExists(atPath: store.folder(of: "order-1").path))
        #expect(store.files(for: "order-1").isEmpty)
    }

    @Test func whatIsNotWhatItSaysIsKeptAsAPlainFile() {
        let fake = AttachmentStore.checked(OrderAttachment(name: "a.png", kind: .picture, mimeType: "image/png", data: Data("not a picture".utf8)))
        #expect(fake.kind == .file)
        let jpeg = AttachmentStore.checked(OrderAttachment(name: "a.png", kind: .picture, mimeType: "image/png", data: Data([0xFF, 0xD8, 0xFF, 0xE0])))
        #expect(jpeg.kind == .picture && jpeg.mimeType == "image/jpeg")
        let binary = AttachmentStore.checked(OrderAttachment(name: "a.txt", kind: .text, mimeType: "text/plain", data: Data([0x41, 0x00, 0x42])))
        #expect(binary.kind == .file)
        let latin = AttachmentStore.checked(OrderAttachment(name: "a.txt", kind: .text, mimeType: "", data: Data([0x63, 0x61, 0x66, 0xE9])))
        #expect(latin.kind == .file)
        let plain = AttachmentStore.checked(OrderAttachment(name: "  ", kind: .text, mimeType: "", data: Data("café".utf8)))
        #expect(plain.kind == .text && plain.mimeType == "text/plain" && plain.name == "Untitled")
    }

    @Test func aTextOverFiveMegabytesIsKeptAsAFileAndTheOrderIsNotRefused() {
        let big = OrderAttachment(name: "log.txt", kind: .text, mimeType: "text/plain", data: Data(repeating: 0x61, count: 5 * 1_048_576 + 1))
        let checked = AttachmentStore.checked(big)
        #expect(checked.kind == .file)
        #expect(AttachmentLimits.refusal(of: [checked]) == nil)
    }
}

// MARK: - Handing them to a session

@Suite(.removesItsFolders) struct AttachmentInputTests {
    let folder: URL

    init() throws {
        folder = try TestSupport.temporaryFolder()
    }

    private func file(_ name: String, _ data: Data, kind: AttachmentKind, type: String = "") throws -> SessionAttachment {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return SessionAttachment(name: name, kind: kind, mimeType: type, byteCount: data.count, file: url)
    }

    @Test func aPictureIsShownATextIsGivenAndAnyOtherFileIsNamedWithWhereItIsKept() throws {
        let shot = try file("shot.png", png(), kind: .picture, type: "image/png")
        let notes = try file("notes.md", Data("# Plan\nShip it.".utf8), kind: .text, type: "text/markdown")
        let archive = try file("logs.zip", Data(count: 2048), kind: .file, type: "application/zip")
        let parts = AttachmentInput.parts(message: "Look", attachments: [shot, notes, archive], policy: .task, reading: .claude)
        #expect(
            parts == [
                .text("Look"),
                .text("Attached picture “shot.png” (64 bytes):"),
                .picture(file: shot.file, mimeType: "image/png"),
                .text("Attached text “notes.md” (15 bytes, 2 lines):\n```\n# Plan\nShip it.\n```"),
                .text("Attached file “logs.zip” (application/zip, 2.0 KB), kept at \(archive.file.path)."),
            ])
    }

    @Test func mantriReadsTheStartOfALongTextAndATaskReadsAllOfIt() throws {
        let long = String(repeating: "a", count: 2_500)
        let log = try file("run.log", Data(long.utf8), kind: .text, type: "text/plain")
        let forMantri = AttachmentInput.parts(message: "Why?", attachments: [log], policy: .orchestrator, reading: .claude)
        guard case .text(let cut) = forMantri[1] else { Issue.record("no text part"); return }
        #expect(cut.hasPrefix("Attached text “run.log” (2.4 KB, 1 line). Only its first 2,000 characters, of 2,500, are given here"))
        #expect(cut.contains("kept at \(log.file.path):\n```\n" + String(repeating: "a", count: 2_000) + "\n```"))
        let forTask = AttachmentInput.parts(message: "Why?", attachments: [log], policy: .task, reading: .claude)
        #expect(forTask[1] == .text("Attached text “run.log” (2.4 KB, 1 line):\n```\n\(long)\n```"))
    }

    @Test func aFenceInTheTextCannotCloseTheOneAroundIt() throws {
        let notes = try file("a.md", Data("```swift\nlet x = 1\n```".utf8), kind: .text)
        let parts = AttachmentInput.parts(message: "", attachments: [notes], policy: .task, reading: .claude)
        #expect(parts[1] == .text("Attached text “a.md” (22 bytes, 3 lines):\n````\n```swift\nlet x = 1\n```\n````"))
    }

    @Test func aShortPDFIsShownWholeToATaskOnAToolThatReadsThem() throws {
        let short = try file("spec.pdf", pdf(pages: 3), kind: .file, type: "application/pdf")
        let long = try file("book.pdf", pdf(pages: 101), kind: .file, type: "application/pdf")
        #expect(AttachmentInput.pageCount(of: pdf(pages: 3)) == 3)
        let parts = AttachmentInput.parts(message: "Read", attachments: [short, long], policy: .task, reading: .claude)
        #expect(parts[1] == .text("Attached PDF “spec.pdf” (\(readableSize(short.byteCount))), shown whole below. A copy is kept at \(short.file.path)."))
        #expect(parts[2] == .document(file: short.file))
        #expect(parts[3] == .text("Attached file “book.pdf” (PDF, \(readableSize(long.byteCount))), kept at \(long.file.path)."))
        // MANTRI only hears of it, and a tool that reads no PDF is told where it is.
        for (policy, reading) in [(AttachmentPolicy.orchestrator, AttachmentReading.claude), (.task, .codex)] {
            let named = AttachmentInput.parts(message: "Read", attachments: [short], policy: policy, reading: reading)
            #expect(named[1] == .text("Attached file “spec.pdf” (PDF, \(readableSize(short.byteCount))), kept at \(short.file.path)."))
        }
    }

    @Test func whatAToolCannotTakeInOneMessageIsNamedInstead() throws {
        let mb = AttachmentLimits.megabyte
        let big = try file("big.png", png(4 * mb), kind: .picture, type: "image/png")
        let parts = AttachmentInput.parts(message: "Look", attachments: [big], policy: .task, reading: .claude)
        #expect(
            parts == [
                .text("Look"),
                .text("Attached picture “big.png” (4.0 MB) is too big to be shown here with the rest; it is kept at \(big.file.path)."),
            ])
        // Codex reads the file itself, so it is shown.
        #expect(AttachmentInput.parts(message: "Look", attachments: [big], policy: .task, reading: .codex).count == 3)
        // Together: the pictures shown stop short of what one message may hold.
        let pictures = try (1...6).map { try file("p\($0).png", png(3 * mb + $0), kind: .picture, type: "image/png") }
        let shown = AttachmentInput.parts(message: "Look", attachments: pictures, policy: .task, reading: .claude)
            .filter { if case .picture = $0 { return true } else { return false } }
        #expect(shown.count == 5)
        #expect(AttachmentInput.grouped(100_000) == "100,000" && AttachmentInput.grouped(999) == "999")
    }

    @Test func noToolIsShownMoreThanTwentyPicturesInOneMessage() throws {
        let pictures = try (1...22).map { try file("p\($0).png", png(), kind: .picture, type: "image/png") }
        for reading in [AttachmentReading.claude, .codex, .copilot] {
            let parts = AttachmentInput.parts(message: "Look", attachments: pictures, policy: .task, reading: reading)
            let shown = parts.compactMap { part -> URL? in
                if case .picture(let file, _) = part { return file }
                return nil
            }
            #expect(shown == pictures.prefix(20).map(\.file))
            #expect(
                parts.suffix(2) == pictures.suffix(2).map {
                    .text("Attached picture “\($0.name)” (64 bytes) is one more than can be shown here; it is kept at \($0.file.path).")
                })
        }
    }

    @Test func aFileThatIsGoneIsSaidToBeUnreadable() {
        let gone = SessionAttachment(name: "x.txt", kind: .text, mimeType: "", byteCount: 3, file: folder.appendingPathComponent("gone"))
        let parts = AttachmentInput.parts(message: "m", attachments: [gone], policy: .task, reading: .codex)
        #expect(parts[1] == .text("Attached file “x.txt” (3 bytes) could not be read from where the court keeps it."))
    }

    @Test func eachToolIsHandedAPictureInItsOwnShape() throws {
        let shot = try file("shot.png", png(), kind: .picture, type: "image/png")
        let doc = try file("spec.pdf", pdf(pages: 1), kind: .file, type: "application/pdf")
        let parts: [AttachmentPart] = [.text("Look"), .picture(file: shot.file, mimeType: "image/png"), .document(file: doc.file)]
        let base64 = png().base64EncodedString()

        let claude = AttachmentInput.claudeContent(parts)
        #expect(claude[0] as NSDictionary == ["type": "text", "text": "Look"])
        #expect(claude[1] as NSDictionary == ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": base64]])
        #expect(
            claude[2] as NSDictionary
                == ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": pdf(pages: 1).base64EncodedString()]])
        let line = try #require(
            JSONSerialization.jsonObject(with: CourtToolBridge.messageLine(content: claude)) as? [String: Any])
        #expect(line["type"] as? String == "user")
        #expect(((line["message"] as? [String: Any])?["content"] as? [Any])?.count == 3)

        let codex = AttachmentInput.codexInput(parts)
        #expect(codex[1] as NSDictionary == ["type": "localImage", "path": shot.file.path])
        #expect(codex[2] as NSDictionary == ["type": "text", "text": "(A PDF is kept at \(doc.file.path).)"])

        let copilot = AttachmentInput.copilotPrompt(parts)
        #expect(copilot[1] as NSDictionary == ["type": "image", "mimeType": "image/png", "data": base64])
    }
}

// MARK: - Through the court

@Suite(.removesItsFolders) struct CourtAttachmentTests {
    private let fixture: CourtFixture
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    @Test func mantriSeesTheFirstFourPicturesAndEveryTaskOfTheOrderGetsEverythingWhole() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Read the pictures"), saying: "My King, ACHARYA looks."))
        backend.script(.acharya, fixture.work(.acharya, session: "acharya-1", reporting: "Six screens and a log."))
        backend.script(.mantri, fixture.turn(saying: "My King, six screens and a log."))

        let pictures = (1...6).map { picture("screen-\($0).png") }
        let long = String(repeating: "x", count: 3_000)
        await core.send(.issueOrder(text: "What do these show?", attachments: pictures + [text("run.log", long)]))
        _ = try await log.order(.reported)

        let turns = backend.sessions(of: .mantri)
        let first = try #require(turns.first).request
        #expect(first.attachments.map(\.name) == ["screen-1.png", "screen-2.png", "screen-3.png", "screen-4.png", "run.log"])
        #expect(first.attachmentPolicy == .orchestrator)
        #expect(first.message.hasPrefix("[Court note] The King attached 7 files to this order: “screen-1.png” (picture, 64 bytes),"))
        #expect(first.message.contains("You are shown the first 4 of the 6 pictures."))
        #expect(first.message.hasSuffix("What do these show?"))
        // The turn that hears the result has been shown them already.
        #expect(turns.count == 2 && turns[1].request.attachments.isEmpty)

        let task = try #require(backend.sessions(of: .acharya).first).request
        #expect(task.attachments.map(\.name) == pictures.map(\.name) + ["run.log"])
        #expect(task.attachmentPolicy == .task)
        #expect(try String(contentsOf: task.attachments[6].file, encoding: .utf8) == long)

        let orderID = try await log.order(.reported).id
        #expect(await log.activity.contains { $0.text.hasPrefix("The order came with 7 files: screen-1.png (64 bytes),") })
        let kept = fixture.records.appendingPathComponent("attachments/\(orderID)")
        #expect(FileManager.default.fileExists(atPath: kept.path))

        await core.send(.deleteOrder(orderID: orderID))
        _ = try await log.first { event -> Bool? in
            if case .orderDeleted = event { return true }
            return nil
        }
        #expect(!FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func aTaskTakenUpAgainIsNotHandedTheFilesTwiceButAFreshStartIs() async throws {
        let files = [picture("shot.png"), text("notes.txt", "Look here")]
        do {
            let (core, log) = try await fixture.readyCore()
            backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "acharya", "Plan it"), saying: "My King, asking."))
            backend.script(.acharya, [fixture.starts(.acharya, session: "a-1"), .toolUsed(.orchestrator, tool: "Read", detail: "x")])
            await core.send(.issueOrder(text: "Plan from these", attachments: files))
            _ = try await log.first { event -> Bool? in
                if case .activity(let activity) = event, activity.text == "Read: x" { return true }
                return nil
            }
            #expect(await core.shutdown())
        }
        // Reopened: the task is taken up again in its own conversation, which
        // is gone, so it starts afresh in a new one.
        backend.script(.acharya, [.conversationLost, .ended(exitCode: 1, errorOutput: "No conversation found with session ID: a-1")])
        backend.script(.acharya, fixture.work(.acharya, session: "a-2", reporting: "The plan."))
        backend.script(.mantri, fixture.turn(saying: "My King, the plan."))
        let (_, log) = try await fixture.readyCore()
        _ = try await log.order(.reported)

        let sessions = backend.sessions(of: .acharya).map(\.request)
        #expect(sessions.map(\.resumeSessionID) == [nil, "a-1", nil])
        let names = files.map(\.name)
        // The conversation taken up again was handed them already; the new one was not.
        #expect(sessions.map { $0.attachments.map(\.name) } == [names, [], names])
    }

    @Test func anOrderWithTooMuchIsRefusedWithItsWordsAndNothingIsKept() async throws {
        let (core, log) = try await fixture.readyCore()
        await core.send(.issueOrder(text: "  Look  ", attachments: [picture("huge.png", size: 5 * AttachmentLimits.megabyte + 1)]))
        let (text, reason) = try await log.first { event -> (String, String)? in
            if case .orderRefused(let text, let reason) = event { return (text, reason) }
            return nil
        }
        #expect(text == "Look")
        #expect(reason == "“huge.png” is too big: a picture may be up to 5 MB. Nothing was sent; the order is back in the box.")
        _ = try await log.settled(core)
        #expect(backend.sessions.isEmpty)
        #expect(try await log.snapshot(from: core).orders.isEmpty)
        let folder = fixture.records.appendingPathComponent("attachments")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty ?? true)
    }

    @Test func theWindowIsToldWhatCameWithAnOrderAndGetsEachFileWholeWhenItAsks() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, I see it."))
        let shot = picture("shot.png", size: 300)
        let notes = text("notes.md", "Line one\nLine two")
        // A picture that is not one is kept, and told, as a plain file.
        let fake = OrderAttachment(name: "fake.png", kind: .picture, mimeType: "image/png", data: Data("not a picture".utf8))
        await core.send(.issueOrder(text: "Look at these", attachments: [shot, notes, fake]))

        let (orderID, kept) = try await log.first { event -> (String, [AttachmentInfo])? in
            if case .attachmentsKept(let orderID, let attachments) = event { return (orderID, attachments) }
            return nil
        }
        let told = [
            AttachmentInfo(name: "shot.png", kind: .picture, mimeType: "image/png", byteCount: 300),
            AttachmentInfo(name: "notes.md", kind: .text, mimeType: "text/plain", byteCount: 17),
            AttachmentInfo(name: "fake.png", kind: .file, mimeType: "image/png", byteCount: 13),
        ]
        #expect(kept == told)
        // Right after the order itself, so a window has the record to put them on.
        let events = await log.events
        let keptAt = try #require(events.firstIndex { if case .attachmentsKept = $0 { true } else { false } })
        #expect(events[..<keptAt].contains { if case .orderChanged(let order) = $0 { order.id == orderID } else { false } })
        _ = try await log.order(.reported)

        let snapshot = try await log.snapshot(from: core)
        #expect(snapshot.orders.map(\.attachments) == [told])
        #expect(try await log.record(of: orderID, from: core).attachments == told)

        func load(_ index: Int, of order: String = orderID) async throws -> OrderAttachment? {
            let seen = await log.events.count
            await core.send(.loadAttachment(orderID: order, index: index))
            return try await log.first(after: seen) { event -> OrderAttachment?? in
                if case .attachmentLoaded(let id, let at, let attachment) = event, id == order, at == index { return attachment }
                return nil
            }
        }
        #expect(try await load(0) == shot)
        #expect(try await load(1) == notes)
        #expect(try await load(2) == OrderAttachment(name: "fake.png", kind: .file, mimeType: "image/png", data: Data("not a picture".utf8)))
        #expect(try await load(3) == nil)
        #expect(try await load(0, of: "no-such-order") == nil)

        await core.send(.deleteOrder(orderID: orderID))
        _ = try await log.first { event -> Bool? in
            if case .orderDeleted = event { return true }
            return nil
        }
        #expect(try await load(0) == nil)
    }

    @Test func anOrderFromBeforeFilesWereToldHasNone() throws {
        let record = OrderRecord(order: Order(id: "o1", text: "Go", workspacePath: "/w", status: .reported, createdAt: Date(timeIntervalSince1970: 0)))
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        #expect(json["attachments"] as? [Any] != nil)
        json["attachments"] = nil
        let old = try JSONDecoder().decode(OrderRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.attachments.isEmpty)
        #expect(old == record)
    }

    @Test func anOrderWithNoFilesIsToldAsBefore() async throws {
        let (core, log) = try await fixture.readyCore()
        backend.script(.mantri, fixture.turn(saying: "My King, it is Tuesday."))
        await core.send(.issueOrder(text: "What day is it?"))
        _ = try await log.order(.reported)
        let request = try #require(backend.sessions(of: .mantri).first).request
        #expect(request.message == "What day is it?")
        #expect(request.attachments.isEmpty)
        #expect(!(await log.events.contains { if case .attachmentsKept = $0 { true } else { false } }))
        #expect(try await log.snapshot(from: core).orders.allSatisfy(\.attachments.isEmpty))
        #expect(!FileManager.default.fileExists(atPath: fixture.records.appendingPathComponent("attachments").path))
    }
}

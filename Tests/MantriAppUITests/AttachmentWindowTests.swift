import AppKit
import CourtContract
import Foundation
import Testing
import WebKit

@testable import MantriAppUI

/// The order box's files, in the window's page as it runs in the app: the
/// clip, a drop, a paste, the chips, the limits, the viewer, and what is
/// sent with the order.

private actor HeardCourt: CourtClient {
    private(set) var commands: [CourtCommand] = []
    private var listeners: [AsyncStream<CourtEvent>.Continuation] = []

    func send(_ command: CourtCommand) async { commands.append(command) }

    func events() async -> AsyncStream<CourtEvent> {
        let (stream, continuation) = AsyncStream<CourtEvent>.makeStream()
        listeners.append(continuation)
        return stream
    }

    func say(_ event: CourtEvent) {
        for listener in listeners { listener.yield(event) }
    }
}

private struct TooLong: Error, CustomStringConvertible {
    var description: String
}

@MainActor
private func waitFor(_ what: String, _ isSo: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while try await !isSo() {
        guard ContinuousClock.now < deadline else { throw TooLong(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private final class OrderBox {
    let court = HeardCourt()
    let web: WebCourt

    init() async throws {
        web = WebCourt(client: court, copyText: { _ in }, openURL: { _ in })
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitFor("the page to ask for the court") { await self.court.commands.contains(.refresh) }
        let ready = BackendReadiness.ready(version: "2.1.349 (Claude Code)", path: "/bin/claude")
        let members = [PersonaID.mantri, .acharya, .senapati, .sarathi, .doot].map {
            PersonaInfo(id: $0, name: $0.rawValue.uppercased(), title: "Member", kind: $0 == .mantri ? .orchestrator : .agent)
        }
        let tool = BackendStatus(
            id: .claude, displayName: "Claude Code", readiness: ready,
            abilities: BackendAbilities(
                steering: .whileWorking, commandConfinement: .proven, editConfinement: .proven, canRemoveBuiltInTools: true,
                resumes: true, listsModels: false),
            accounts: [], signInHint: "")
        try await say(
            .snapshot(
                CourtSnapshot(
                    court: members,
                    personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: Date()) },
                    readiness: ready, backends: [tool], backendChoice: BackendChoice(), workspacePath: "/work/almanac", orders: [],
                    runningOrderIDs: [], waitingOrderIDs: [], stalls: [], keptWorktrees: [])))
    }

    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitFor("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
        try await run("court.notices = court.notices.filter((n) => n.text !== '\(sign)'); draw()")
    }

    @discardableResult
    func run(_ script: String) async throws -> Any? {
        try await web.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func bool(_ expression: String) async throws -> Bool { try await run("return !!(\(expression))") as? Bool ?? false }
    func string(_ expression: String) async throws -> String { try await run("return String(\(expression))") as? String ?? "" }
    func text(_ selector: String) async throws -> String {
        try await string("(document.querySelector(`\(selector)`)?.textContent ?? 'missing').replace(/\\s+/g, ' ').trim()")
    }
    func chips() async throws -> String {
        try await string("[...document.querySelectorAll('#attached .attachment')].map((c) => c.className.replace('attachment is-', '') + ':' + c.querySelector('.clip').textContent).join(', ')")
    }

    /// Adds files as the clip's Open panel or a drop gives them: `files` is a script listing `File`s.
    func add(_ files: String) async throws {
        try await run("await addFiles(\(files))")
    }

    func give(_ words: String) async throws {
        try await run("const box = $('#order-text'); box.focus(); box.value = `\(words)`; box.dispatchEvent(new Event('input'))")
        try await run("$('#order-text').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true}))")
    }

    func waitForCommand(_ command: CourtCommand) async throws {
        try await waitFor("\(command)") { await self.court.commands.contains(command) }
    }
}

private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
/// The same bytes, as a script that makes them.
private let pngScript = "new Uint8Array([\(pngBytes.map(String.init).joined(separator: ","))])"
private let start = Date(timeIntervalSince1970: 1_790_000_000)

@Suite(.serialized) @MainActor struct AttachmentWindowTests {
    @Test func filesWaitInTheBoxAsChipsAndGoWithTheOrder() async throws {
        let box = try await OrderBox()
        #expect(try await box.string("$('#clip').ariaLabel").hasPrefix("Add files"))
        #expect(try await box.bool("$('#attached').hidden"))
        try await box.add(
            """
            [new File([\(pngScript)], "shot.png", {type: "image/png"}),
             new File(["Line one\\nLine two"], "notes.md"),
             new File(["%PDF-1.4"], "spec.pdf", {type: "application/pdf"})]
            """)
        #expect(try await box.chips() == "picture:shot.png, text:notes.md, file:spec.pdf")
        #expect(try await box.text("#attached .is-picture .mono") == "12 bytes")
        #expect(try await box.bool("$('#order-box').classList.contains('has-files')"))
        // A picture and a text open to be looked at; another file does not.
        #expect(try await box.string("$('#attached .is-picture .chip-face').ariaLabel") == "Look at shot.png, picture, 12 bytes")
        #expect(try await box.string("$('#attached .is-file .chip-face').tagName") == "SPAN")
        #expect(try await box.bool("$('#attached .is-picture img.thumb').src.startsWith('data:image/png;base64,')"))

        try await box.give("What is wrong here?")
        try await box.waitForCommand(
            .issueOrder(
                text: "What is wrong here?",
                attachments: [
                    OrderAttachment(name: "shot.png", kind: .picture, mimeType: "image/png", data: pngBytes),
                    OrderAttachment(name: "notes.md", kind: .text, mimeType: "text/plain", data: Data("Line one\nLine two".utf8)),
                    OrderAttachment(name: "spec.pdf", kind: .file, mimeType: "application/pdf", data: Data("%PDF-1.4".utf8)),
                ]))
        #expect(try await box.chips() == "")
        #expect(try await box.bool("$('#attached').hidden"))

        // The order is on record: the files are the court's now, and a later refusal of another order brings none back.
        try await box.say(.orderChanged(Order(id: "a", text: "What is wrong here?", workspacePath: "/work/almanac", status: .running, createdAt: start)))
        #expect(try await box.string("attached.sent.length") == "0")
    }

    @Test func anOrderWithoutFilesIsSentAsBefore() async throws {
        let box = try await OrderBox()
        try await box.give("Plain words")
        try await box.waitForCommand(.issueOrder(text: "Plain words"))
    }

    @Test func aRefusedOrderGetsItsFilesBackBeforeAnyAddedSince() async throws {
        let box = try await OrderBox()
        try await box.add(#"[new File(["first"], "a.txt", {type: "text/plain"})]"#)
        try await box.give("Read it")
        try await waitFor("the order") { await box.court.commands.count > 2 }
        try await box.add(#"[new File(["second"], "b.txt", {type: "text/plain"})]"#)
        try await box.say(.orderRefused(text: "Read it", reason: "The records cannot be written."))
        #expect(try await box.string("$('#order-text').value") == "Read it")
        #expect(try await box.chips() == "text:a.txt, text:b.txt")
    }

    @Test func whatIsTooBigIsNotAddedAndTheBoxSaysWhy() async throws {
        let box = try await OrderBox()
        try await box.add(#"[new File([new Uint8Array(5 * 1024 * 1024 + 1)], "huge.png", {type: "image/png"})]"#)
        #expect(try await box.chips() == "")
        #expect(try await box.text("#attached .attach-note") == "“huge.png” was not added: a picture may be up to 5 MB.")
        #expect(try await box.bool("!$('#attached').hidden"))

        try await box.add("[1, 2, 3, 4, 5].map((n) => new File(['words ' + n], n + '.txt', {type: 'text/plain'}))")
        #expect(try await box.chips() == "text:1.txt, text:2.txt, text:3.txt, text:4.txt")
        #expect(try await box.text("#attached .attach-note") == "“5.txt” was not added: up to 4 text files go with one order.")

        // A text over 5 MB goes as a plain file; files other than pictures share 25 MB.
        try await box.run("attached.items = []; attachmentsChanged()")
        try await box.add(#"[new File([new Uint8Array(5 * 1024 * 1024 + 1).fill(65)], "big.log", {type: "text/plain"})]"#)
        #expect(try await box.chips() == "file:big.log")
        try await box.add(#"[new File([new Uint8Array(20 * 1024 * 1024)], "more.zip", {type: "application/zip"})]"#)
        #expect(try await box.text("#attached .attach-note") == "“more.zip” was not added: files other than pictures may be up to 25 MB together.")
        // What can go still goes.
        try await box.add(#"[new File([new Uint8Array(20 * 1024 * 1024)], "a.zip"), new File([\#(pngScript)], "p.png", {type: "image/png"})]"#)
        #expect(try await box.chips() == "file:big.log, picture:p.png")

        // Up to 20 pictures go with one order.
        try await box.run("attached.items = []; attachmentsChanged()")
        try await box.add("Array.from({length: 21}, (_, n) => new File([\(pngScript)], 'p' + (n + 1) + '.png', {type: 'image/png'}))")
        #expect(try await box.string("attached.items.length") == "20")
        #expect(try await box.text("#attached .attach-note") == "“p21.png” was not added: up to 20 pictures go with one order.")
    }

    @Test func aLongPasteWaitsAsAChipAndAPastedPictureIsAdded() async throws {
        let box = try await OrderBox()
        try await box.run(
            """
            const data = new DataTransfer();
            data.setData("text/plain", "x".repeat(2500));
            const event = new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true });
            $("#order-text").dispatchEvent(event);
            window.pasteTaken = event.defaultPrevented;
            """)
        #expect(try await box.bool("pasteTaken"))
        #expect(try await box.chips() == "text:Pasted text")
        #expect(try await box.text("#attached .mono") == "2.4 KB")
        // A short paste is left to go into the words.
        try await box.run(
            """
            const data = new DataTransfer();
            data.setData("text/plain", "short");
            const event = new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true });
            $("#order-text").dispatchEvent(event);
            window.pasteTaken = event.defaultPrevented;
            """)
        #expect(try await !box.bool("pasteTaken"))
        try await box.run(
            """
            const data = new DataTransfer();
            data.items.add(new File([\(pngScript)], "", {type: "image/png"}));
            $("#order-text").dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
            """)
        try await waitFor("the pasted picture") { try await box.chips().contains("picture:") }
        #expect(try await box.chips() == "text:Pasted text, picture:Pasted picture.png")
    }

    @Test func filesDroppedOnTheWindowGoIntoTheBox() async throws {
        let box = try await OrderBox()
        try await box.run(
            """
            const data = new DataTransfer();
            data.items.add(new File(["dropped words"], "drop.txt", {type: "text/plain"}));
            document.body.dispatchEvent(new DragEvent("dragenter", { dataTransfer: data, bubbles: true }));
            window.lit = $("#order-box").classList.contains("dropping");
            const over = new DragEvent("dragover", { dataTransfer: data, bubbles: true, cancelable: true });
            $("#sky").dispatchEvent(over);
            window.overTaken = over.defaultPrevented;
            $("#sky").dispatchEvent(new DragEvent("drop", { dataTransfer: data, bubbles: true, cancelable: true }));
            """)
        #expect(try await box.bool("lit"))
        #expect(try await box.bool("overTaken"))
        try await waitFor("the dropped file") { try await box.chips() == "text:drop.txt" }
        #expect(try await !box.bool("$('#order-box').classList.contains('dropping')"))
    }

    @Test func aPictureOrATextOpensToBeLookedAtAndEscapeClosesOnlyIt() async throws {
        let box = try await OrderBox()
        try await box.add(
            """
            [new File([\(pngScript)], "one.png", {type: "image/png"}), new File([\(pngScript)], "two.png", {type: "image/png"}),
             new File(["a\\nb\\nc"], "three.txt", {type: "text/plain"})]
            """)
        try await box.run("$('#attached .is-picture .chip-face').click()")
        #expect(try await box.bool("!$('#attach-view').hidden"))
        #expect(try await box.text("#attach-view h2") == "one.png")
        #expect(try await box.text("#attach-view header p") == "12 bytes · 1 of 2")
        #expect(try await box.string("document.activeElement.dataset.key") == "viewClose")
        try await box.run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowRight', bubbles: true, cancelable: true}))")
        #expect(try await box.text("#attach-view h2") == "two.png")
        try await box.run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: 'Escape', bubbles: true, cancelable: true}))")
        #expect(try await box.bool("$('#attach-view').hidden"))

        try await box.run("$('#attached .is-text .chip-face').click()")
        #expect(try await box.text("#attach-view header p") == "3 lines · 5 bytes")
        #expect(try await box.text("#attach-view pre") == "a b c")
        try await box.run("$('#attach-view [data-remove]').click()")
        #expect(try await box.bool("$('#attach-view').hidden"))
        #expect(try await box.chips() == "picture:one.png, picture:two.png")

        try await box.run("$('#attached .chip-remove').click()")
        #expect(try await box.chips() == "picture:two.png")
        #expect(try await box.string("document.activeElement.dataset.key").hasPrefix("open:"))
    }
}

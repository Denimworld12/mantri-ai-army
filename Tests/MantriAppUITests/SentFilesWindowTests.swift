import AppKit
import CourtContract
import Foundation
import PDFKit
import Testing
import WebKit

@testable import MantriAppUI

/// What the King sent with an order, after it went, in the window's page as
/// it runs in the app: small pictures and name-and-size rows under the King's
/// words, and the viewer that opens each file, with its sizes, pages, Save to
/// Downloads and Copy picture.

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

/// What the app was asked to put on the clipboard.
@MainActor private final class Clipboard {
    var pictures: [Data] = []
}

private let start = Date(timeIntervalSince1970: 1_790_000_000)

/// A real picture, `width` by `height`, all one colour.
private func png(width: Int = 40, height: Int = 30) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.systemTeal.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

/// A real PDF of `pages` pages, each 200 by 300 points.
private func pdf(pages: Int) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 200, height: 300)
    let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    for page in 0..<pages {
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.3 + 0.2 * Double(page), alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 160, height: 260))
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

private func order(_ id: String, _ text: String, status: OrderStatus = .reported) -> Order {
    Order(id: id, text: text, workspacePath: "/work/almanac", status: status, createdAt: start, endedAt: status == .running ? nil : start)
}

private func info(_ attachment: OrderAttachment) -> AttachmentInfo {
    AttachmentInfo(name: attachment.name, kind: attachment.kind, mimeType: attachment.mimeType, byteCount: attachment.data.count)
}

private let shot = OrderAttachment(name: "shot.png", kind: .picture, mimeType: "image/png", data: png())
private let paste = OrderAttachment(name: "Pasted text", kind: .text, mimeType: "text/plain", data: Data("first line\nsecond line\nthird".utf8))
private let spec = OrderAttachment(name: "spec.pdf", kind: .file, mimeType: "application/pdf", data: pdf(pages: 3))

@MainActor
private final class Window {
    let court = HeardCourt()
    let web: WebCourt
    let downloads: URL
    let clipboard = Clipboard()

    init(records: [OrderRecord]) async throws {
        downloads = FileManager.default.temporaryDirectory.appendingPathComponent("sent-files-\(UUID().uuidString)", isDirectory: true)
        let clipboard = clipboard
        let downloads = downloads
        web = WebCourt(
            client: court, copyText: { _ in }, openURL: { _ in },
            files: FileHands(
                downloads: { downloads },
                copyPicture: { data in
                    clipboard.pictures.append(data)
                    return true
                }))
        web.webView.frame = NSRect(x: 0, y: 0, width: 1180, height: 760)
        try await waitUntil("the page to ask for the court") { await self.court.commands.contains(.refresh) }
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
                    personas: members.map { PersonaState(persona: $0.id, status: .idle, detail: "", since: start) },
                    readiness: ready, backends: [tool], backendChoice: BackendChoice(), workspacePath: "/work/almanac",
                    orders: records, runningOrderIDs: records.filter { $0.order.status == .running }.map(\.id), waitingOrderIDs: [],
                    stalls: [], keptWorktrees: [])))
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: downloads)
    }

    func say(_ events: CourtEvent...) async throws {
        let sign = "seen \(UUID().uuidString)"
        for event in events + [.notice(sign)] { await court.say(event) }
        try await waitUntil("the events to arrive") { try await self.bool("court.notices.some((n) => n.text === '\(sign)')") }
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
    func click(_ selector: String) async throws {
        try await run("document.querySelector(`\(selector)`).click()")
    }
    func key(_ key: String) async throws {
        try await run("document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', bubbles: true, cancelable: true}))")
    }
    /// What sits under the words in `where`: each file as its kind and its name.
    func strip(_ where: String) async throws -> String {
        try await string(
            "[...document.querySelectorAll('\(`where`) .sent-files li')].map((li) => li.className ? li.className.replace('is-', '') + ':' + li.querySelector('button').ariaLabel : li.textContent.trim()).join(' | ')"
        )
    }
    func asked(_ orderID: String, _ index: Int) async -> Bool {
        await court.commands.contains(.loadAttachment(orderID: orderID, index: index))
    }
    /// Answers the page's ask for a file, as the court does.
    func give(_ orderID: String, _ index: Int, _ attachment: OrderAttachment?) async throws {
        try await waitUntil("the page to ask for file \(index)") { await self.asked(orderID, index) }
        try await say(.attachmentLoaded(orderID: orderID, index: index, attachment: attachment))
    }
}

@Suite(.serialized) @MainActor struct SentFilesWindowTests {
    @Test func picturesShowSmallUnderTheWordsAndOtherFilesAsANameAndSize() async throws {
        let six = (1...6).map { OrderAttachment(name: "screen-\($0).png", kind: .picture, mimeType: "image/png", data: png()) }
        let window = try await Window(records: [
            OrderRecord(order: order("a", "What is wrong here?"), attachments: [shot, paste, spec].map(info)),
            OrderRecord(order: order("b", "And these?"), attachments: six.map(info)),
        ])
        defer { window.cleanUp() }
        // Above the box: under each order, its files, the first four of them.
        #expect(
            try await window.strip("[data-round=a]")
                == "picture:Open shot.png, picture, \(readableSize(shot.data.count)) | text:Open Pasted text, text, 28 bytes | pdf:Open spec.pdf, PDF, \(readableSize(spec.data.count))"
        )
        #expect(try await window.text("[data-round=a] .sent-files .is-text .clip") == "Pasted text")
        #expect(try await window.text("[data-round=a] .sent-files .is-text .mono") == "28 bytes")
        #expect(try await window.strip("[data-round=b]").hasSuffix("picture:Open screen-4.png, picture, \(readableSize(six[3].data.count)) | +2 more"))
        #expect(try await window.string("$('[data-round=b] .sent-files .text-button').dataset.action") == "openCard")

        // Only the pictures are asked for, to be drawn small; until one comes it shows a mark.
        try await waitUntil("the pictures to be asked for") { await window.asked("a", 0) }
        let others = [await window.asked("a", 1), await window.asked("a", 2)]
        #expect(others == [false, false])
        #expect(try await window.bool("$('[data-round=a] .sent-thumb .thumb-wait')"))
        try await window.give("a", 0, shot)
        try await waitUntil("the small picture") { try await window.bool("$('[data-round=a] .sent-thumb img')?.src.startsWith('data:image/jpeg')") }
        #expect(try await window.string("sent.sizes['a/0'].width + 'x' + sent.sizes['a/0'].height") == "40x30")

        // The card shows them all, under its title.
        try await window.run("ACTIONS.openCard('b'); draw()")
        try await waitUntil("the card") { try await window.bool("$('#card-title')") }
        #expect(try await window.run("return document.querySelectorAll('.card .sent-files.at-card li').length") as? Int == 6)
        // A picture the court no longer keeps shows a plain mark, and its viewer says so.
        try await window.give("b", 5, nil)
        try await window.click(".card .sent-files li:last-child button")
        #expect(try await window.text("#file-view .view-note") == "This file is no longer kept with its order.")
    }

    @Test func anOrderJustGivenHasItsFilesWithoutAskingTheCourt() async throws {
        let window = try await Window(records: [])
        defer { window.cleanUp() }
        let bytes = png().map(String.init).joined(separator: ",")
        try await window.run("await addFiles([new File([new Uint8Array([\(bytes)])], 'shot.png', {type: 'image/png'})])")
        try await window.run(
            "const box = $('#order-text'); box.focus(); box.value = 'Look'; box.dispatchEvent(new Event('input')); giveOrder()")
        try await waitUntil("the order") { await window.court.commands.contains { if case .issueOrder = $0 { true } else { false } } }
        try await window.say(.orderChanged(order("n", "Look", status: .running)), .attachmentsKept(orderID: "n", attachments: [info(shot)]))
        try await waitUntil("the small picture") { try await window.bool("$('[data-round=n] .sent-thumb img')") }
        let askedAgain = await window.asked("n", 0)
        #expect(!askedAgain)
        #expect(try await window.string("recordOf('n').attachments.map((a) => a.name)") == "shot.png")
    }

    @Test func aPictureOpensFittedAndGoesToItsOwnSizeLargerAndSmaller() async throws {
        let window = try await Window(records: [OrderRecord(order: order("a", "What is wrong here?"), attachments: [shot, paste, spec].map(info))])
        defer { window.cleanUp() }
        try await window.give("a", 0, shot)
        try await waitUntil("the small picture") { try await window.bool("$('[data-round=a] .sent-thumb img')") }
        try await window.run("$('[data-round=a] .sent-thumb').focus()")
        try await window.click("[data-round=a] .sent-thumb")
        #expect(try await window.bool("!$('#file-view').hidden"))
        #expect(try await window.text("#file-view h2") == "shot.png")
        try await waitUntil("the picture") { try await window.bool("$('#file-view img.shown').naturalWidth === 40") }
        #expect(try await window.text("#file-view .named p") == "picture · \(readableSize(shot.data.count)) · 40 × 30 · 1 of 3 files")
        #expect(try await window.string("document.activeElement.dataset.view") == "close")
        // A small picture fits at its own size: it is never made larger to fit.
        #expect(try await window.text("#file-view .zoom output") == "100%")
        #expect(try await window.string("$('#file-view [data-view=fit]').ariaPressed") == "true")
        try await window.key("+")
        #expect(try await window.text("#file-view .zoom output") == "125%")
        #expect(try await window.string("$('#file-view img.shown').style.width") == "50px")
        try await window.click("#file-view [data-view=in]")
        #expect(try await window.text("#file-view .zoom output") == "150%")
        try await window.key("0")
        #expect(try await window.text("#file-view .zoom output") == "100%")
        #expect(try await window.string("$('#file-view [data-view=actual]').ariaPressed") == "true")
        try await window.key("-")
        #expect(try await window.text("#file-view .zoom output") == "75%")
        try await window.key("9")
        #expect(try await window.string("$('#file-view [data-view=fit]').ariaPressed") == "true")
        // Control and the scroll wheel, as a pinch is, change the size smoothly.
        try await window.run("$('#file-view img.shown').dispatchEvent(new WheelEvent('wheel', {deltaY: -100, ctrlKey: true, bubbles: true, cancelable: true}))")
        #expect(try await window.text("#file-view .zoom output") == "272%")
        try await window.key("9")
        // While it is open the menu bar's commands wait, and keys go to it alone.
        #expect(try await window.string("usableCommands().length") == "0")
        try await window.key("a")
        #expect(try await window.string("$('#order-text').value") == "")

        // The arrows go through the order's files; a text shows whole.
        try await window.key("ArrowRight")
        #expect(try await window.text("#file-view h2") == "Pasted text")
        try await window.give("a", 1, paste)
        #expect(try await window.text("#file-view pre") == "first line second line third")
        #expect(try await window.text("#file-view .named p") == "text · 28 bytes · 3 lines · 2 of 3 files")
        #expect(try await window.bool("$('#file-view [data-view=copyText]') && !$('#file-view .zoom')"))
        try await window.key("ArrowLeft")
        #expect(try await window.text("#file-view h2") == "shot.png")

        // Escape closes it, and the focus goes back to the picture it was opened from.
        try await window.key("Escape")
        #expect(try await window.bool("$('#file-view').hidden"))
        #expect(try await window.string("document.activeElement.dataset.key") == "roundFile:a|0")
        #expect(try await window.string("usableCommands().length") != "0")
    }

    @Test func aFileIsSavedIntoDownloadsUnderAFreeNameAndAPictureCopied() async throws {
        let window = try await Window(records: [OrderRecord(order: order("a", "Look"), attachments: [info(shot)])])
        defer { window.cleanUp() }
        try await window.give("a", 0, shot)
        try await window.run("ACTIONS.openFile('a|0')")
        try await waitUntil("the picture") { try await window.bool("$('#file-view img.shown')?.naturalWidth") }

        try await window.click("#file-view [data-view=save]")
        let first = window.downloads.appendingPathComponent("shot.png")
        try await waitUntil("the file in Downloads") { FileManager.default.fileExists(atPath: first.path) }
        #expect(try Data(contentsOf: first) == shot.data)
        try await waitUntil("word that it was saved") { try await window.text("#toast") == "Saved to Downloads as shot.png" }
        // A second time it does not take the first one's place.
        try await window.click("#file-view [data-view=save]")
        let second = window.downloads.appendingPathComponent("shot 2.png")
        try await waitUntil("the second file") { FileManager.default.fileExists(atPath: second.path) }
        try await waitUntil("word that it was saved") { try await window.text("#toast") == "Saved to Downloads as shot 2.png" }

        try await window.click("#file-view [data-view=copyPicture]")
        try await waitUntil("the picture on the clipboard") { window.clipboard.pictures == [shot.data] }
        try await waitUntil("word that it was copied") { try await window.text("#toast") == "Picture copied" }
    }

    @Test func aPDFShowsPageByPageDrawnByTheApp() async throws {
        let window = try await Window(records: [OrderRecord(order: order("a", "Read the spec"), attachments: [info(spec)])])
        defer { window.cleanUp() }
        try await window.run("ACTIONS.openFile('a|0')")
        #expect(try await window.text("#file-view .view-note") == "Getting the file from the court…")
        try await window.give("a", 0, spec)
        try await waitUntil("the pages") { try await window.run("return document.querySelectorAll('#file-view .pdf-page').length") as? Int == 3 }
        #expect(try await window.text("#file-view .named p") == "PDF · \(readableSize(spec.data.count)) · 3 pages")
        try await waitUntil("the first page drawn") { try await window.bool("$('#file-view .pdf-page img').src.startsWith('data:image/jpeg')") }
        #expect(try await window.text("#file-view .pages-step output") == "Page 1 of 3")
        // Fitted to the width, a page keeps its own shape.
        let shape = try await window.run("const p = $('#file-view .pdf-page'); return p.offsetHeight / p.offsetWidth") as? Double ?? 0
        #expect(abs(shape - 1.5) < 0.02)
        try await window.key("PageDown")
        #expect(try await window.text("#file-view .pages-step output") == "Page 2 of 3")
        try await window.key("0")
        #expect(try await window.text("#file-view .zoom output") == "100%")
        #expect(try await window.string("$('#file-view .pdf-page').style.width") == "200px")
        #expect(window.web.heldPDF?.id == "a/0")
        try await window.key("Escape")
        try await waitUntil("the app to let the PDF go") { window.web.heldPDF == nil }
    }

    @Test func aPDFThatCannotBeReadAndAFileWithNoViewSaySoAndStillSave() async throws {
        let broken = OrderAttachment(name: "broken.pdf", kind: .file, mimeType: "application/pdf", data: Data("%PDF-1.4 not really".utf8))
        let zip = OrderAttachment(name: "logs.zip", kind: .file, mimeType: "application/zip", data: Data([0x50, 0x4B, 3, 4]))
        let clip = OrderAttachment(name: "run.mp4", kind: .file, mimeType: "video/mp4", data: Data(count: 64))
        let window = try await Window(records: [OrderRecord(order: order("a", "Look"), attachments: [broken, zip, clip].map(info))])
        defer { window.cleanUp() }
        try await window.run("ACTIONS.openFile('a|0')")
        try await window.give("a", 0, broken)
        try await waitUntil("word on the PDF") { try await window.text("#file-view .view-note").hasPrefix("This PDF could not be read.") }
        #expect(try await window.bool("$('#file-view [data-view=save]')"))

        try await window.key("ArrowRight")
        try await window.give("a", 1, zip)
        #expect(try await window.text("#file-view .view-note") == "MANTRI does not show this kind of file. Save it to Downloads to open it in an app of its own.")
        try await window.click("#file-view [data-view=save]")
        try await waitUntil("the zip in Downloads") { FileManager.default.fileExists(atPath: window.downloads.appendingPathComponent("logs.zip").path) }

        try await window.key("ArrowRight")
        try await window.give("a", 2, clip)
        #expect(try await window.bool("$('#file-view video.shown').src.startsWith('blob:')"))
        #expect(try await window.text("#file-view .named p") == "recording · 64 bytes · 3 of 3 files")
    }

    @Test func aDeletedOrderTakesItsFilesAndItsViewerAway() async throws {
        let window = try await Window(records: [OrderRecord(order: order("a", "Look"), attachments: [info(paste)])])
        defer { window.cleanUp() }
        try await window.run("ACTIONS.openFile('a|0')")
        try await window.give("a", 0, paste)
        #expect(try await window.bool("!$('#file-view').hidden"))
        try await window.say(.orderDeleted(orderID: "a"))
        #expect(try await window.bool("$('#file-view').hidden"))
        #expect(try await window.string("sent.whole.size") == "0")
    }

    // MARK: - The app's own part

    @Test func aFileSavedIntoDownloadsTakesAFreeName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("free-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(WebCourt.freePlace(for: "shot.png", in: folder).lastPathComponent == "shot.png")
        try Data().write(to: folder.appendingPathComponent("shot.png"))
        try Data().write(to: folder.appendingPathComponent("shot 2.png"))
        #expect(WebCourt.freePlace(for: "shot.png", in: folder).lastPathComponent == "shot 3.png")
        try Data().write(to: folder.appendingPathComponent("Pasted text"))
        #expect(WebCourt.freePlace(for: "Pasted text", in: folder).lastPathComponent == "Pasted text 2")
        // A name cannot reach another folder, or hide.
        #expect(WebCourt.freePlace(for: "../../etc/passwd", in: folder).deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(WebCourt.freePlace(for: ".hidden", in: folder).lastPathComponent == "hidden")
    }

    @Test func aPageIsDrawnOnWhiteAtTheWidthAskedAndTurnedAsThePDFSays() throws {
        let document = try #require(PDFDocument(data: pdf(pages: 1)))
        let page = try #require(document.page(at: 0))
        let drawn = try #require(WebCourt.picture(of: page, width: 400))
        let picture = try #require(NSBitmapImageRep(data: drawn))
        #expect(picture.pixelsWide == 400 && picture.pixelsHigh == 600)
        // The margin is white; the middle is the page's own colour.
        #expect(try #require(picture.colorAt(x: 5, y: 5)).brightnessComponent > 0.95)
        #expect(try #require(picture.colorAt(x: 200, y: 300)).brightnessComponent < 0.8)
        page.rotation = 90
        #expect(WebCourt.shownSize(of: page) == CGSize(width: 300, height: 200))
        let turnedPage = try #require(WebCourt.picture(of: page, width: 300))
        let turned = try #require(NSBitmapImageRep(data: turnedPage))
        #expect(turned.pixelsWide == 300 && turned.pixelsHigh == 200)
    }
}

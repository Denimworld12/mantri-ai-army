import AppKit
import PDFKit
import os

/// What the page's file viewer (viewer.js) asks of the app for a file the
/// King sent with an order: the pages of a PDF drawn as pictures, the file
/// saved into Downloads, a picture put on the clipboard. The page has the
/// file's bytes already, from the court; it hands them over as base64.
struct FileHands {
    /// Where Save to Downloads puts a file.
    var downloads: @MainActor () -> URL
    /// Puts a picture on the clipboard. Returns `false` when the bytes are not one.
    var copyPicture: @MainActor (Data) -> Bool

    static let mac = FileHands(
        downloads: {
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        },
        copyPicture: { data in
            guard let picture = NSImage(data: data) else { return false }
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.writeObjects([picture])
        })
}

/// The one PDF open in the viewer, by the page's name for it.
struct HeldPDF {
    var id: String
    var document: PDFDocument
}

extension WebCourt {
    private static let viewerLog = Logger(subsystem: "MantriAppUI", category: "Viewer")
    /// The widest a page is drawn, in pixels.
    static let widestPage = 4096

    /// Holds a PDF to draw its pages, and tells the page how many there are and their shapes.
    func openPDF(id: String, base64: String) {
        guard let data = Data(base64Encoded: base64), let document = PDFDocument(data: data), document.pageCount > 0 else {
            heldPDF = nil
            answerViewer("pdfOpened(id, null)", ["id": id])
            return
        }
        heldPDF = HeldPDF(id: id, document: document)
        let sizes = (0..<document.pageCount).map { index -> [String: Double] in
            let size = document.page(at: index).map(Self.shownSize) ?? .zero
            return ["width": size.width, "height": size.height]
        }
        answerViewer("pdfOpened(id, pages)", ["id": id, "pages": sizes])
    }

    /// Draws one page of the PDF held, `width` pixels wide, and hands it to the page as a picture.
    func drawPDFPage(id: String, page index: Int, width: Int) {
        guard let held = heldPDF, held.id == id, let page = held.document.page(at: index),
            let jpeg = Self.picture(of: page, width: width)
        else { return }
        answerViewer(
            "pdfPageDrawn(id, page, width, url)",
            ["id": id, "page": index, "width": width, "url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"])
    }

    func closePDF(id: String) {
        if heldPDF?.id == id { heldPDF = nil }
    }

    /// Saves a file into Downloads under its own name, or with a number added
    /// when that is taken, and says in the page where it went.
    func saveToDownloads(name: String, base64: String) {
        guard let data = Data(base64Encoded: base64) else { return }
        let folder = files.downloads()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let place = Self.freePlace(for: name, in: folder)
            try data.write(to: place, options: .withoutOverwriting)
            answerViewer("fileSaved(name, null)", ["name": place.lastPathComponent])
        } catch {
            Self.viewerLog.error("A file could not be saved into Downloads: \(error)")
            answerViewer("fileSaved(name, why)", ["name": name, "why": error.localizedDescription])
        }
    }

    func copyPicture(base64: String) {
        let isCopied = Data(base64Encoded: base64).map(files.copyPicture) ?? false
        answerViewer("pictureCopied(isCopied)", ["isCopied": isCopied])
    }

    private func answerViewer(_ script: String, _ arguments: [String: Any]) {
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page)
    }

    // MARK: Drawing and naming

    /// A page's size as it is shown, in points: turned as the PDF says.
    static func shownSize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }

    /// One page on white, `width` pixels wide and as tall as its shape makes it.
    static func picture(of page: PDFPage, width: Int) -> Data? {
        let size = shownSize(of: page)
        guard size.width > 0, size.height > 0 else { return nil }
        let wide = max(1, min(width, widestPage))
        let high = max(1, min(Int((CGFloat(wide) * size.height / size.width).rounded()), 4 * widestPage))
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let drawing = context.cgContext
        drawing.setFillColor(CGColor(gray: 1, alpha: 1))
        drawing.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        drawing.scaleBy(x: CGFloat(wide) / size.width, y: CGFloat(high) / size.height)
        // The page turns itself, and starts at its own box.
        page.draw(with: .cropBox, to: drawing)
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }

    /// Where `name` goes in `folder` without taking the place of a file there:
    /// "shot.png", then "shot 2.png", "shot 3.png" and so on.
    static func freePlace(for name: String, in folder: URL) -> URL {
        let refused = CharacterSet(charactersIn: "/:\\\0").union(.controlCharacters).union(.newlines)
        var safe = String(String.UnicodeScalarView(name.unicodeScalars.map { refused.contains($0) ? "_" : $0 }))
        while safe.hasPrefix(".") { safe.removeFirst() }
        safe = safe.trimmingCharacters(in: .whitespaces)
        if safe.isEmpty { safe = "file" }
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var place = folder.appendingPathComponent(safe)
        var number = 2
        while FileManager.default.fileExists(atPath: place.path) {
            place = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            number += 1
        }
        return place
    }
}

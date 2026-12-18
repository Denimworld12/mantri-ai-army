import CourtContract
import Foundation

/// One file kept with an order, as the sessions of that order are handed it.
struct KeptAttachment: Codable, Sendable, Equatable {
    var name: String
    var kind: AttachmentKind
    var mimeType: String
    var byteCount: Int
    /// The file's name in the order's folder of attachments.
    var fileName: String
}

/// Keeps the files the King sends with an order, one folder per order,
/// beside the app's records: `<attachments>/<order id>/`. Each holds the
/// files, under names the app chose, and `kept.json`, which lists them in
/// the order they were given with the names the King gave them.
///
/// The files are kept for as long as the order is: a task taken up again
/// after a quit is handed them again, and deleting the order removes them.
struct AttachmentStore: Sendable {
    let folder: URL

    static let listName = "kept.json"

    /// The folder of one order's attachments.
    func folder(of orderID: String) -> URL {
        folder.appendingPathComponent(Self.safeName(orderID), isDirectory: true)
    }

    /// Writes `attachments` for `orderID`, replacing any kept before. A
    /// picture or text file that is not what it says is kept as a plain file.
    @discardableResult
    func keep(_ attachments: [OrderAttachment], for orderID: String) throws -> [KeptAttachment] {
        let place = folder(of: orderID)
        let manager = FileManager.default
        try? manager.removeItem(at: place)
        try manager.createDirectory(at: place, withIntermediateDirectories: true)
        do {
            var kept: [KeptAttachment] = []
            for (index, attachment) in attachments.enumerated() {
                let checked = Self.checked(attachment)
                let fileName = String(format: "%02d-", index + 1) + Self.safeName(checked.name)
                try checked.data.write(to: place.appendingPathComponent(fileName), options: .atomic)
                kept.append(
                    KeptAttachment(
                        name: checked.name, kind: checked.kind, mimeType: checked.mimeType, byteCount: checked.data.count,
                        fileName: fileName))
            }
            let list = try JSONEncoder().encode(kept)
            try list.write(to: place.appendingPathComponent(Self.listName), options: .atomic)
            return kept
        } catch {
            try? manager.removeItem(at: place)
            throw error
        }
    }

    /// What is kept for `orderID`, in the order it was given. Empty when nothing is.
    func kept(for orderID: String) -> [KeptAttachment] {
        let list = folder(of: orderID).appendingPathComponent(Self.listName)
        guard let data = try? Data(contentsOf: list) else { return [] }
        return (try? JSONDecoder().decode([KeptAttachment].self, from: data)) ?? []
    }

    /// The files kept for `orderID`, ready to hand to a session.
    func files(for orderID: String) -> [SessionAttachment] {
        let place = folder(of: orderID)
        return kept(for: orderID).map {
            SessionAttachment(
                name: $0.name, kind: $0.kind, mimeType: $0.mimeType, byteCount: $0.byteCount,
                file: place.appendingPathComponent($0.fileName))
        }
    }

    /// One file kept for `orderID`, whole, by its place in the list. `nil` when it is not kept.
    func attachment(for orderID: String, at index: Int) -> OrderAttachment? {
        let kept = kept(for: orderID)
        guard kept.indices.contains(index) else { return nil }
        let file = kept[index]
        guard let data = try? Data(contentsOf: folder(of: orderID).appendingPathComponent(file.fileName)) else { return nil }
        return OrderAttachment(name: file.name, kind: file.kind, mimeType: file.mimeType, data: data)
    }

    /// The names of the folders kept, one per order that came with files.
    func ordersWithFiles() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    func remove(for orderID: String) {
        try? FileManager.default.removeItem(at: folder(of: orderID))
    }

    // MARK: Checking what was sent

    /// `attachment`, with its kind checked against its bytes: only a real
    /// PNG, JPEG, GIF or WebP is a picture, and only UTF-8 is text.
    static func checked(_ attachment: OrderAttachment) -> OrderAttachment {
        var checked = attachment
        if checked.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { checked.name = "Untitled" }
        switch checked.kind {
        case .picture:
            if let type = pictureType(of: checked.data) {
                checked.mimeType = type
            } else {
                checked.kind = .file
            }
        case .text:
            if checked.data.count > AttachmentLimits.textFile || String(data: checked.data, encoding: .utf8) == nil || checked.data.contains(0) {
                checked.kind = .file
            } else if checked.mimeType.isEmpty {
                checked.mimeType = "text/plain"
            }
        case .file:
            break
        }
        return checked
    }

    /// The picture type the bytes start with, if they are one every tool takes.
    static func pictureType(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset..<offset + bytes.count]) == bytes
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) { return "image/gif" }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "image/webp" }
        return nil
    }

    /// A name that is safe as one file name: no folders, no hidden files,
    /// nothing a file system refuses, and not too long.
    static func safeName(_ name: String) -> String {
        let refused = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters).union(.newlines)
        var safe = String(String.UnicodeScalarView(name.unicodeScalars.map { refused.contains($0) ? "_" : $0 }))
        while safe.hasPrefix(".") { safe.removeFirst() }
        safe = safe.trimmingCharacters(in: .whitespaces)
        if safe.isEmpty { safe = "file" }
        if safe.utf8.count > 120 {
            let ext = (safe as NSString).pathExtension
            let stem = String((safe as NSString).deletingPathExtension.prefix(80))
            safe = ext.isEmpty || ext.count > 10 ? stem : "\(stem).\(ext)"
        }
        return safe
    }
}

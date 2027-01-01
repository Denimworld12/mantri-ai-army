import Foundation

// MARK: - What goes with an order

/// What kind of file the King attached, as the court hands it on.
public enum AttachmentKind: String, Codable, Sendable, Hashable {
    /// A PNG, JPEG, GIF or WebP picture. Sessions are shown it.
    case picture
    /// Words: a text file, or a long paste. Sessions are given its text.
    case text
    /// Anything else, such as a PDF. Kept with the order; a task is told where.
    case file
}

/// One file the King sends with an order, whole.
public struct OrderAttachment: Codable, Sendable, Hashable {
    /// The file's own name, or "Pasted text" for a paste.
    public var name: String
    public var kind: AttachmentKind
    /// For example "image/png" or "text/plain". Empty when not known.
    public var mimeType: String
    public var data: Data

    public init(name: String, kind: AttachmentKind, mimeType: String, data: Data) {
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.data = data
    }
}

/// What a client is told of one file kept with an order: everything but
/// its bytes, which it asks for with `loadAttachment` when it shows them.
public struct AttachmentInfo: Codable, Sendable, Hashable {
    /// The file's own name, or "Pasted text" for a paste.
    public var name: String
    /// As the court checked it: only a real picture is a `picture`.
    public var kind: AttachmentKind
    public var mimeType: String
    public var byteCount: Int

    public init(name: String, kind: AttachmentKind, mimeType: String, byteCount: Int) {
        self.name = name
        self.kind = kind
        self.mimeType = mimeType
        self.byteCount = byteCount
    }
}

/// How much may go with one order. The window holds to the same numbers
/// (`attach.js`), and says so before anything is sent; the core checks
/// again, because another client may not.
public enum AttachmentLimits {
    public static let megabyte = 1024 * 1024
    /// One picture.
    public static let picture = 5 * megabyte
    /// Every picture of one order together.
    public static let pictures = 25 * megabyte
    /// Pictures with one order. Claude takes at most 20 in a request before
    /// it holds each to 2000 by 2000 pixels, which a Retina screenshot is not.
    public static let pictureCount = 20
    /// One text file. A bigger one goes as a plain file.
    public static let textFile = 5 * megabyte
    /// Text files (and long pastes) with one order.
    public static let textFiles = 4
    /// Everything that is not a picture, together.
    public static let files = 25 * megabyte
    /// The picture types every tool can be shown.
    public static let pictureTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// Why `attachments` may not go with one order, or `nil` when they may.
    public static func refusal(of attachments: [OrderAttachment]) -> String? {
        var pictures = 0
        var pictureCount = 0
        var texts = 0
        var files = 0
        for attachment in attachments {
            let size = attachment.data.count
            let name = "“\(attachment.name)”"
            switch attachment.kind {
            case .picture:
                guard size <= picture else { return "\(name) is too big: a picture may be up to 5 MB." }
                pictures += size
                guard pictures <= self.pictures else { return "The pictures are too big: together they may be up to 25 MB." }
                pictureCount += 1
                guard pictureCount <= self.pictureCount else { return "Too many pictures: up to 20 go with one order." }
            case .text:
                guard size <= textFile else { return "\(name) is too big: a text file may be up to 5 MB." }
                texts += 1
                guard texts <= textFiles else { return "Too many text files: up to 4 go with one order." }
                files += size
            case .file:
                files += size
            }
            guard files <= self.files else {
                return "The files are too big: files other than pictures may be up to 25 MB together."
            }
        }
        return nil
    }
}

/// A size as the King reads it: "512 bytes", "240 KB", "2.1 MB", "4.0 GB".
public func readableSize(_ bytes: Int) -> String {
    if bytes < 1024 { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
    let units = ["KB", "MB", "GB"]
    var value = Double(bytes) / 1024
    var unit = 0
    // Rounded first, then the unit picked, so 1,048,575 bytes reads "1.0 MB", not "1024 KB".
    while unit < units.count - 1, value.rounded() >= 1024 {
        value /= 1024
        unit += 1
    }
    return value < 9.95 ? String(format: "%.1f", value) + " " + units[unit] : "\(Int(value.rounded())) \(units[unit])"
}

import CourtContract
import Foundation

/// A file the King sent with an order, as a session is handed it.
struct SessionAttachment: Sendable, Equatable {
    var name: String
    var kind: AttachmentKind
    var mimeType: String
    var byteCount: Int
    /// Where the court keeps it.
    var file: URL
}

/// How much of what was attached a session is given.
struct AttachmentPolicy: Sendable, Equatable {
    /// The characters of each text file given in the message. The rest is
    /// left out, and the message says how much that is.
    var textLimit: Int
    /// A PDF may be shown whole, to a tool that reads them.
    var showsDocuments: Bool

    /// MANTRI reads the start of a long text and passes the work on; a task
    /// it gives out is given all of it.
    static let orchestrator = AttachmentPolicy(textLimit: 2_000, showsDocuments: false)
    static let task = AttachmentPolicy(textLimit: 100_000, showsDocuments: true)
}

/// What one tool can be shown in a message: whether it reads a PDF, how big
/// a picture, and all that is shown together, may be, and how many pictures.
/// What is over is named with the place it is kept instead.
struct AttachmentReading: Sendable, Equatable {
    var documents: Bool
    /// The biggest picture shown, in bytes.
    var picture: Int
    /// Every picture and PDF shown in one message together, in bytes.
    var shown: Int
    /// The most pictures shown in one message. Claude holds every picture of
    /// a request with more than 20 to 2000 by 2000 pixels, and takes 100 at most.
    var pictures = 20

    /// Claude takes a picture of up to 5 MB as sent, which is base64, and a
    /// request of up to 32 MB in all.
    static let claude = AttachmentReading(documents: true, picture: 3_750_000, shown: 18 * AttachmentLimits.megabyte)
    /// Codex reads the pictures from their files itself.
    static let codex = AttachmentReading(documents: false, picture: AttachmentLimits.picture, shown: AttachmentLimits.pictures)
    static let copilot = AttachmentReading(documents: false, picture: AttachmentLimits.picture, shown: 18 * AttachmentLimits.megabyte)
}

/// The first message of a session with its attachments, in parts that each
/// tool then writes in its own shape (see `claudeContent`, `codexInput`
/// and `copilotPrompt`).
enum AttachmentPart: Equatable {
    case text(String)
    /// A picture to be shown, from the file.
    case picture(file: URL, mimeType: String)
    /// A PDF to be shown whole, from the file.
    case document(file: URL)
}

enum AttachmentInput {
    /// The biggest PDF shown whole, and the most pages. Bigger ones are named, with where they are kept.
    static let documentLimit = 10 * AttachmentLimits.megabyte
    static let documentPageLimit = 100

    /// `message`, then each attachment: a picture is shown, a text file's
    /// words are given (up to the policy's limit), and any other file is
    /// named with the place it is kept. `reading` says what the tool can be
    /// shown; a picture it cannot is named in the same way.
    static func parts(
        message: String, attachments: [SessionAttachment], policy: AttachmentPolicy, reading: AttachmentReading
    ) -> [AttachmentPart] {
        var parts: [AttachmentPart] = [.text(message)]
        var shown = 0
        var pictures = 0
        func fits(_ bytes: Int) -> Bool { shown + bytes <= reading.shown }
        for attachment in attachments {
            let name = "“\(attachment.name)”"
            let size = readableSize(attachment.byteCount)
            let readable = FileManager.default.isReadableFile(atPath: attachment.file.path)
            switch attachment.kind {
            case .picture where AttachmentLimits.pictureTypes.contains(attachment.mimeType) && readable:
                guard pictures < reading.pictures else {
                    parts.append(
                        .text("Attached picture \(name) (\(size)) is one more than can be shown here; it is kept at \(attachment.file.path)."))
                    continue
                }
                guard attachment.byteCount <= reading.picture, fits(attachment.byteCount) else {
                    parts.append(
                        .text("Attached picture \(name) (\(size)) is too big to be shown here with the rest; it is kept at \(attachment.file.path)."))
                    continue
                }
                shown += attachment.byteCount
                pictures += 1
                parts.append(.text("Attached picture \(name) (\(size)):"))
                parts.append(.picture(file: attachment.file, mimeType: attachment.mimeType))
            case .text:
                guard let data = try? Data(contentsOf: attachment.file) else {
                    parts.append(.text(unreadable(attachment)))
                    continue
                }
                parts.append(.text(textPart(String(decoding: data, as: UTF8.self), of: attachment, limit: policy.textLimit)))
            default:
                if reading.documents, policy.showsDocuments, fits(attachment.byteCount), isShowableDocument(attachment) {
                    shown += attachment.byteCount
                    parts.append(
                        .text("Attached PDF \(name) (\(size)), shown whole below. A copy is kept at \(attachment.file.path)."))
                    parts.append(.document(file: attachment.file))
                } else if readable {
                    parts.append(.text("Attached file \(name) (\(describe(attachment)), \(size)), kept at \(attachment.file.path)."))
                } else {
                    parts.append(.text(unreadable(attachment)))
                }
            }
        }
        return parts
    }

    /// A text file's words, cut at `limit` characters, fenced so that no
    /// line of it can close the fence early.
    static func textPart(_ text: String, of attachment: SessionAttachment, limit: Int) -> String {
        let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        let size = readableSize(attachment.byteCount)
        var heading = "Attached text “\(attachment.name)” (\(size), \(lines) \(lines == 1 ? "line" : "lines"))"
        var shown = text
        if text.count > limit {
            shown = String(text.prefix(limit))
            heading += ". Only its first \(grouped(limit)) characters, of \(grouped(text.count)), are given here; "
                + "the whole of it is kept at \(attachment.file.path)"
        }
        let fence = String(repeating: "`", count: max(3, longestRun(of: "`", in: shown) + 1))
        return "\(heading):\n\(fence)\n\(shown)\n\(fence)"
    }

    /// A count with its thousands marked, the same on every Mac: "100,000".
    static func grouped(_ number: Int) -> String {
        let digits = String(number)
        var out = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { out.append(",") }
            out.append(digit)
        }
        return out
    }

    private static func unreadable(_ attachment: SessionAttachment) -> String {
        "Attached file “\(attachment.name)” (\(readableSize(attachment.byteCount))) could not be read from where the court keeps it."
    }

    /// A few words on what a file is, from its type or its name.
    static func describe(_ attachment: SessionAttachment) -> String {
        if attachment.mimeType == "application/pdf" || attachment.name.lowercased().hasSuffix(".pdf") { return "PDF" }
        if !attachment.mimeType.isEmpty { return attachment.mimeType }
        let ext = (attachment.name as NSString).pathExtension
        return ext.isEmpty ? "file" : "\(ext.uppercased()) file"
    }

    /// Whether a PDF is small enough, and short enough, to be shown whole.
    /// One whose pages cannot be counted is not.
    static func isShowableDocument(_ attachment: SessionAttachment) -> Bool {
        guard attachment.byteCount <= documentLimit,
            let data = try? Data(contentsOf: attachment.file), data.starts(with: Array("%PDF-".utf8))
        else { return false }
        let pages = pageCount(of: data)
        return pages > 0 && pages <= documentPageLimit
    }

    /// The pages a PDF declares, counted from its page objects. Zero when
    /// they are packed where they cannot be read without unpacking.
    static func pageCount(of data: Data) -> Int {
        let text = String(decoding: data, as: Unicode.ASCII.self)
        guard let pattern = try? NSRegularExpression(pattern: #"/Type\s*/Page(?![a-zA-Z])"#) else { return 0 }
        return pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func longestRun(of mark: Character, in text: String) -> Int {
        var longest = 0
        var run = 0
        for character in text {
            run = character == mark ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }

    /// The bytes of a part's file, base64-encoded. `nil` if it cannot be read.
    static func base64(of file: URL) -> String? {
        (try? Data(contentsOf: file))?.base64EncodedString()
    }

    // MARK: Each tool's shape

    /// Content blocks of a Claude Code `user` message.
    static func claudeContent(_ parts: [AttachmentPart]) -> [[String: Any]] {
        parts.map { part in
            switch part {
            case .text(let text):
                return ["type": "text", "text": text]
            case .picture(let file, let mimeType):
                guard let data = base64(of: file) else { return ["type": "text", "text": "(The picture could not be read.)"] }
                return ["type": "image", "source": ["type": "base64", "media_type": mimeType, "data": data]]
            case .document(let file):
                guard let data = base64(of: file) else { return ["type": "text", "text": "(The PDF could not be read.)"] }
                return ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": data]]
            }
        }
    }

    /// `UserInput` items of a Codex `turn/start`. Codex reads a picture from
    /// its file; it is shown no PDF, so `parts` should not hold one.
    static func codexInput(_ parts: [AttachmentPart]) -> [[String: Any]] {
        parts.map { part in
            switch part {
            case .text(let text): ["type": "text", "text": text]
            case .picture(let file, _): ["type": "localImage", "path": file.path]
            case .document(let file): ["type": "text", "text": "(A PDF is kept at \(file.path).)"]
            }
        }
    }

    /// Content blocks of a Copilot `session/prompt`. Copilot says it takes
    /// pictures (`promptCapabilities.image`); it is shown no PDF.
    static func copilotPrompt(_ parts: [AttachmentPart]) -> [[String: Any]] {
        parts.map { part in
            switch part {
            case .text(let text):
                return ["type": "text", "text": text]
            case .picture(let file, let mimeType):
                guard let data = base64(of: file) else { return ["type": "text", "text": "(The picture could not be read.)"] }
                return ["type": "image", "mimeType": mimeType, "data": data]
            case .document(let file):
                return ["type": "text", "text": "(A PDF is kept at \(file.path).)"]
            }
        }
    }
}

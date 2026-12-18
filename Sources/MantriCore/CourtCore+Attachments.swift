import CourtContract
import Foundation

/// The files the King sends with an order: kept beside the records, shown
/// to MANTRI with the order, and handed to every task MANTRI gives out for it.
extension CourtCore {
    /// The most pictures MANTRI is shown with one order. A task it gives out is shown every one.
    static let picturesShownToMantri = 4

    var attachments: AttachmentStore {
        AttachmentStore(folder: store.url.deletingLastPathComponent().appendingPathComponent("attachments", isDirectory: true))
    }

    /// Checks and keeps what came with a new order. Returns why it may not
    /// go with the order, if it may not; nothing is kept then.
    func keepAttachments(_ given: [OrderAttachment], for orderID: String) -> String? {
        let checked = given.map(AttachmentStore.checked)
        if let refusal = AttachmentLimits.refusal(of: checked) {
            return refusal + " Nothing was sent; the order is back in the box."
        }
        do {
            try attachments.keep(checked, for: orderID)
            return nil
        } catch {
            return "The attached files could not be kept, so the order was not given: \(error.localizedDescription)"
        }
    }

    /// What a client is told of the files kept with `orderID`, in the order given.
    func attachmentInfos(for orderID: String) -> [AttachmentInfo] {
        attachments.kept(for: orderID).map {
            AttachmentInfo(name: $0.name, kind: $0.kind, mimeType: $0.mimeType, byteCount: $0.byteCount)
        }
    }

    /// `records`, each with the files kept with its order. Only the orders
    /// that came with files are looked up.
    func withAttachments(_ records: [OrderRecord]) -> [OrderRecord] {
        let withFiles = attachments.ordersWithFiles()
        guard !withFiles.isEmpty else { return records }
        return records.map { record in
            guard withFiles.contains(AttachmentStore.safeName(record.id)) else { return record }
            var record = record
            record.attachments = attachmentInfos(for: record.id)
            return record
        }
    }

    /// Sends one file of an order whole, for the window to show; or `nil` in its place when it is not kept.
    func loadAttachment(orderID: String, index: Int) {
        emit(.attachmentLoaded(orderID: orderID, index: index, attachment: attachments.attachment(for: orderID, at: index)))
    }

    /// One line for the order's activity naming what came with it.
    static func attachmentsLine(_ kept: [SessionAttachment]) -> String {
        let names = kept.map { "\($0.name) (\(readableSize($0.byteCount)))" }.joined(separator: ", ")
        return "The order came with \(count(kept.count, "file")): \(names)."
    }

    /// What MANTRI is handed with a turn that tells it `items`: the order's
    /// attachments, when the order itself is among them, and the words that
    /// say what they are. Only the first few pictures are shown to MANTRI.
    func attachmentsForMantri(of order: Order, items: [CourtStore.InboxItem]) -> (files: [SessionAttachment], words: String)? {
        guard items.contains(where: { $0.orderID == order.id && $0.delegationID == nil }) else { return nil }
        let kept = attachments.files(for: order.id)
        guard !kept.isEmpty else { return nil }
        var shown: [SessionAttachment] = []
        var pictures = 0
        for file in kept {
            if file.kind == .picture {
                pictures += 1
                if pictures > Self.picturesShownToMantri { continue }
            }
            shown.append(file)
        }
        return (shown, Self.attachmentWords(kept, picturesShown: min(pictures, Self.picturesShownToMantri)))
    }

    /// What a task is handed with its first message: every file of its order, whole.
    func attachmentsForTask(_ delegation: Delegation) -> [SessionAttachment] {
        attachments.files(for: delegation.orderID)
    }

    /// The court note MANTRI reads above the order when files came with it.
    static func attachmentWords(_ kept: [SessionAttachment], picturesShown: Int) -> String {
        let list = kept.map { file -> String in
            let kind =
                switch file.kind {
                case .picture: "picture"
                case .text: "text"
                case .file: AttachmentInput.describe(file)
                }
            return "“\(file.name)” (\(kind), \(readableSize(file.byteCount)))"
        }
        let pictures = kept.filter { $0.kind == .picture }.count
        var words =
            "[Court note] The King attached \(count(kept.count, "file")) to this order: \(list.joined(separator: ", ")). "
            + "They follow the order below. "
        if pictures > picturesShown {
            words += "You are shown the first \(picturesShown) of the \(pictures) pictures. "
        }
        words +=
            "You see the pictures and the start of each text; other files are only named. Every task you give out for "
            + "this order is handed all of them, whole, so do not copy them into a brief: say what to do with them."
        return words
    }

    private static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }
}

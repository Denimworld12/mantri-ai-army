import Foundation

/// Says that a court is at work on a set of records, so that no other
/// process takes up the same work at the same time.
///
/// A court that carries work out takes up every task the last launch left
/// unfinished and tells MANTRI what is in the inbox. Two such courts over
/// the same records would run every task twice, in the same folder. So a
/// court that takes up work holds this lock for as long as it is open, and
/// a second one refuses to open while it is held. A court that only looks
/// does not take it.
///
/// The lock is an exclusive `flock` on a file beside the records. The
/// system lets go of it when the process ends, however it ends, so a crash
/// never leaves the records locked.
final class CourtLock: Sendable {
    private let descriptor: Int32

    /// Takes the lock for the records at `databaseURL`, or throws
    /// `CourtLockError.held` at once if another court has it.
    init(beside databaseURL: URL) throws {
        try AppRecords.guardAgainstOpening(databaseURL)
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let path = databaseURL.path + ".lock"
        // Close-on-exec, so a session started by this court does not keep the
        // lock held after the court itself has gone.
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw CourtLockError.unusable(path: path, reason: String(cString: strerror(errno)))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK {
                throw CourtLockError.held(records: databaseURL.deletingLastPathComponent().path)
            }
            throw CourtLockError.unusable(path: path, reason: String(cString: strerror(code)))
        }
        self.descriptor = descriptor
    }

    deinit {
        // Let go of outright, not only closed: a program this process is just
        // starting has a copy of the descriptor until it is running, and the
        // lock would stay held for as long as that copy is open.
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

enum CourtLockError: Error, CustomStringConvertible, Equatable {
    /// Another court is at work on the same records.
    case held(records: String)
    /// The lock file could not be opened or locked.
    case unusable(path: String, reason: String)

    var description: String {
        switch self {
        case .held(let records):
            "Another MANTRI court is already at work on the records in \(records). "
                + "Only one may carry out work at a time: close the other one (the app, or a running "
                + "`mantri-court order`) and try again. `mantri-court show` can look at the records meanwhile."
        case .unusable(let path, let reason):
            "The court's records could not be locked at \(path): \(reason)"
        }
    }
}

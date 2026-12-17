import Foundation

#if os(Windows)
import WinSDK
#endif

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
/// The lock is an exclusive `flock` on a file beside the records; on
/// Windows, `LockFileEx` on the same file. Windows' locks stop others
/// reading and writing what they cover, so the records themselves are never
/// locked, only this file of their own. The system lets go of it when the
/// process ends, however it ends, so a crash never leaves the records locked.
final class CourtLock: Sendable {
    #if os(macOS) || os(Linux)
    private let descriptor: Int32
    #elseif os(Windows)
    private let file: Windows.SharedHandle
    #else
    #error("Hold a lock on a file on this platform.")
    #endif

    /// Takes the lock for the records at `databaseURL`, or throws
    /// `CourtLockError.held` at once if another court has it.
    init(beside databaseURL: URL) throws {
        try AppRecords.guardAgainstOpening(databaseURL)
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let path = databaseURL.path + ".lock"
        #if os(macOS) || os(Linux)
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
        #elseif os(Windows)
        // Not passed on to the programs this court starts, so a session
        // never keeps the lock held after the court has gone.
        let opened = Windows.withLongPath(path) {
            CreateFileW(
                $0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let opened, opened != Windows.invalidHandle else {
            throw CourtLockError.unusable(path: path, reason: Windows.message(for: GetLastError()))
        }
        var whole = OVERLAPPED()
        guard
            LockFileEx(
                opened, DWORD(LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY), 0, DWORD.max, DWORD.max, &whole)
        else {
            let error = GetLastError()
            CloseHandle(opened)
            if error == DWORD(ERROR_LOCK_VIOLATION) || error == DWORD(ERROR_IO_PENDING) {
                throw CourtLockError.held(records: databaseURL.deletingLastPathComponent().path)
            }
            throw CourtLockError.unusable(path: path, reason: Windows.message(for: error))
        }
        file = Windows.SharedHandle(handle: opened)
        #endif
    }

    deinit {
        #if os(macOS) || os(Linux)
        // Let go of outright, not only closed: a program this process is just
        // starting has a copy of the descriptor until it is running, and the
        // lock would stay held for as long as that copy is open.
        flock(descriptor, LOCK_UN)
        close(descriptor)
        #elseif os(Windows)
        var whole = OVERLAPPED()
        UnlockFileEx(file.handle, 0, DWORD.max, DWORD.max, &whole)
        CloseHandle(file.handle)
        #endif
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

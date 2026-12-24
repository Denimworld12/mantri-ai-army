#if os(Windows)
import CRT
import Foundation
import WinSDK

/// The calls on Windows that MantriCore makes itself, kept in one place so
/// that the rest reads as it does on the Mac and Linux.
///
/// Every path handed to Windows here goes in its long form (`\\?\C:\...`),
/// so that a project folder deeper than Windows' old 260-character limit
/// still works whatever the system's own setting for long paths is.
enum Windows {
    /// The handle Windows returns when it could not open something.
    nonisolated(unsafe) static let invalidHandle = HANDLE(bitPattern: -1)

    /// Seconds Windows has been awake since it started (its unbiased
    /// interrupt time, which leaves out the time asleep).
    static func awakeTime() -> TimeInterval {
        var ticks: ULONGLONG = 0
        QueryUnbiasedInterruptTime(&ticks)
        return TimeInterval(ticks) / 10_000_000
    }

    /// `GetFileAttributesW`'s answer when there is nothing at the path.
    static let invalidAttributes = DWORD.max

    /// A handle handed to another thread. A Windows handle may be used
    /// from any thread; Swift cannot know that of a plain pointer.
    struct SharedHandle: @unchecked Sendable {
        var handle: HANDLE
    }

    /// The path of a file URL as Windows' calls take it: `C:\Users\...`.
    static func nativePath(of url: URL) -> String {
        var path = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
        path = path.replacingOccurrences(of: "/", with: "\\")
        // Written as a URL writes it, `/C:/...`, the path has a slash before its drive.
        let characters = Array(path)
        if characters.count >= 3, characters[0] == "\\", characters[1].isLetter, characters[2] == ":" {
            path.removeFirst()
        }
        return path
    }

    /// `text` as Windows' calls take it: UTF-16, ending in a zero.
    static func wide(_ text: String) -> [WCHAR] {
        Array(text.utf16) + [0]
    }

    /// Text that Windows wrote as UTF-16, up to its first zero.
    static func string(_ characters: [WCHAR]) -> String {
        let end = characters.firstIndex(of: 0) ?? characters.endIndex
        return String(decoding: characters[..<end], as: UTF16.self)
    }

    /// `path` made whole, with backslashes, and in the long form that is
    /// not held to 260 characters: `\\?\C:\...`, or `\\?\UNC\server\...`
    /// for a shared folder. A path already in that form is kept as it is.
    static func longPath(_ path: String) -> String {
        let backslashed = path.replacingOccurrences(of: "/", with: "\\")
        if backslashed.hasPrefix("\\\\?\\") { return backslashed }
        var full = [WCHAR](repeating: 0, count: 32_768)
        let length = wide(backslashed).withUnsafeBufferPointer {
            GetFullPathNameW($0.baseAddress, DWORD(full.count), &full, nil)
        }
        let whole = length > 0 && Int(length) < full.count ? string(full) : backslashed
        if whole.hasPrefix("\\\\?\\") { return whole }
        if whole.hasPrefix("\\\\") { return "\\\\?\\UNC\\" + whole.dropFirst(2) }
        return "\\\\?\\" + whole
    }

    /// Calls `body` with `path` in its long form, as Windows takes it.
    static func withLongPath<Result>(_ path: String, _ body: (UnsafePointer<WCHAR>) -> Result) -> Result {
        wide(longPath(path)).withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    /// A path as Windows gives it back, `\\?\C:\Users\...`, as MANTRI writes
    /// paths: `C:/Users/...`, the form `URL.path` has on Windows.
    static func plainPath(_ path: String) -> String {
        var plain = path
        if plain.hasPrefix("\\\\?\\UNC\\") {
            plain = "\\\\" + plain.dropFirst(8)
        } else if plain.hasPrefix("\\\\?\\") {
            plain = String(plain.dropFirst(4))
        }
        return plain.replacingOccurrences(of: "\\", with: "/")
    }

    /// The path of what is at `path`, with every link, junction and short
    /// name resolved, as the disk spells it; `nil` when nothing is there.
    static func finalPath(of path: String) -> String? {
        let handle = withLongPath(path) {
            // Asks for no access at all, and opens a folder too (backup
            // semantics): only its name is wanted.
            CreateFileW(
                $0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != invalidHandle else { return nil }
        defer { CloseHandle(handle) }
        var name = [WCHAR](repeating: 0, count: 32_768)
        let length = GetFinalPathNameByHandleW(
            handle, &name, DWORD(name.count), DWORD(FILE_NAME_NORMALIZED) | DWORD(VOLUME_NAME_DOS))
        guard length > 0, Int(length) < name.count else { return nil }
        return plainPath(string(name))
    }

    /// Makes `path` another name for the file at `existing` (a hard link),
    /// which any user may do on one NTFS drive. Returns whether it did.
    static func hardLink(_ path: String, to existing: String) -> Bool {
        withLongPath(path) { new in withLongPath(existing) { CreateHardLinkW(new, $0, nil) } }
    }

    /// Which file is at `path`, following a link: its drive's serial number
    /// and its number on that drive, which every name of one file shares;
    /// `nil` when nothing is there.
    static func fileIdentity(of path: String) -> [UInt64]? {
        let handle = withLongPath(path) {
            // Asks for no access at all: only the file's numbers are wanted.
            CreateFileW(
                $0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != invalidHandle else { return nil }
        defer { CloseHandle(handle) }
        var information = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &information) else { return nil }
        return [
            UInt64(information.dwVolumeSerialNumber),
            UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow),
        ]
    }

    /// What Windows says about what is at `path`, not following a link;
    /// `nil` when nothing is there.
    static func attributes(of path: String) -> DWORD? {
        let attributes = withLongPath(path) { GetFileAttributesW($0) }
        return attributes == invalidAttributes ? nil : attributes
    }

    /// The kind of entry `attributes` describe, as `FileSystem` numbers them.
    /// A link or a junction is a link, whatever it leads to.
    static func kind(of attributes: DWORD) -> Int32 {
        if attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 { return FileSystem.link }
        if attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 { return FileSystem.folder }
        return FileSystem.file
    }

    /// What is directly in `folder`, as `FileSystem.entries` gives it.
    static func entries(of folder: String) -> (entries: [FileSystem.Entry], failure: Int32) {
        var found = WIN32_FIND_DATAW()
        let pattern = longPath(folder) + "\\*"
        let search = wide(pattern).withUnsafeBufferPointer { FindFirstFileW($0.baseAddress, &found) }
        guard let search, search != invalidHandle else {
            let error = GetLastError()
            // An empty drive's root has nothing in it, not even `.`.
            return error == DWORD(ERROR_FILE_NOT_FOUND) ? ([], 0) : ([], errorNumber(error))
        }
        defer { FindClose(search) }
        var entries: [FileSystem.Entry] = []
        repeat {
            let name = withUnsafeBytes(of: &found.cFileName) {
                String(decodingCString: $0.baseAddress!.assumingMemoryBound(to: WCHAR.self), as: UTF16.self)
            }
            if name != ".", name != ".." {
                entries.append(FileSystem.Entry(name: name, kind: kind(of: found.dwFileAttributes)))
            }
        } while FindNextFileW(search, &found)
        return (entries, 0)
    }

    /// Makes one folder. Returns 0, or the error number.
    static func makeFolder(_ path: String) -> Int32 {
        withLongPath(path) { CreateDirectoryW($0, nil) } ? 0 : errorNumber(GetLastError())
    }

    /// Removes a folder if it is empty. Whether it was removed.
    @discardableResult
    static func removeEmptyFolder(_ path: String) -> Bool {
        withLongPath(path) { RemoveDirectoryW($0) }
    }

    /// Removes a file, never a folder. Whether it was removed.
    static func removeFile(_ path: String) -> Bool {
        withLongPath(path) { DeleteFileW($0) }
    }

    /// The C library's error number nearest to a Windows error.
    static func errorNumber(_ error: DWORD) -> Int32 {
        // Swift's notes on Windows give most error numbers as `DWORD`s; not all.
        switch error {
        case DWORD(ERROR_FILE_NOT_FOUND), DWORD(ERROR_PATH_NOT_FOUND), DWORD(ERROR_INVALID_DRIVE): ENOENT
        case DWORD(ERROR_ALREADY_EXISTS), DWORD(ERROR_FILE_EXISTS): EEXIST
        case DWORD(ERROR_ACCESS_DENIED), DWORD(ERROR_SHARING_VIOLATION), DWORD(ERROR_LOCK_VIOLATION): EACCES
        case DWORD(ERROR_NOT_SAME_DEVICE): EXDEV
        case DWORD(ERROR_NOT_SUPPORTED): ENOTSUP
        default: EIO
        }
    }

    /// What Windows says an error is, in words.
    static func message(for error: DWORD) -> String {
        var text = [WCHAR](repeating: 0, count: 1024)
        let length = FormatMessageW(
            DWORD(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS), nil, error, 0, &text, DWORD(text.count), nil)
        let said = length > 0 ? string(text).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return said.isEmpty ? "Windows error \(error)" : "\(said) (Windows error \(error))"
    }

    /// A time Windows gives, in tenths of a millionth of a second since
    /// 1601, as a date.
    static func date(of time: FILETIME) -> Date {
        Date(timeIntervalSince1970: seconds(of: time) - 11_644_473_600)
    }

    /// A time Windows gives, in seconds since 1601.
    static func seconds(of time: FILETIME) -> TimeInterval {
        let ticks = UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
        return TimeInterval(ticks) / 10_000_000
    }
}
#endif

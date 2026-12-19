import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import CLinuxSystem
import Glibc
#elseif os(Windows)
import CRT
import WinSDK
#else
#error("Import this platform's C library.")
#endif

/// The few calls on files and folders that differ between the Mac, Linux
/// and Windows.
enum FileSystem {
    /// What is at a path: a folder, a file, a link, or something else (a
    /// socket, a pipe). The numbers are `readdir`'s `d_type`s, which Linux
    /// gives as `Int` and the Mac as `Int32`, so they are made one; Windows
    /// has none of its own and uses the same numbers.
    #if os(macOS) || os(Linux)
    static let folder = Int32(DT_DIR)
    static let file = Int32(DT_REG)
    static let link = Int32(DT_LNK)
    #elseif os(Windows)
    static let folder: Int32 = 4
    static let file: Int32 = 8
    static let link: Int32 = 10
    #else
    #error("Number this platform's kinds of entry in a folder.")
    #endif

    /// One entry in a folder.
    struct Entry: Sendable, Equatable {
        var name: String
        /// `folder`, `file`, `link`, or another number for anything else.
        var kind: Int32
    }

    /// The time, no later than the disk would stamp a file made from now
    /// on. Linux stamps files from a coarse clock, a few thousandths of a
    /// second behind the exact one, so a file made just after an exact
    /// reading can seem to be older than it; this reads that coarse clock.
    /// A file made in the same tick has the very same stamp, but a `Date`
    /// keeps only about a quarter of a microsecond near now, and the stamp
    /// read back as a `Date` can come out a step lower: a quarter of such
    /// files seemed older. So a microsecond is taken off. Windows stamps
    /// files from its system time, which moves in steps of up to 16
    /// thousandths of a second, and this reads that, a microsecond less for
    /// the same reason.
    static func timeNoLaterThanTheNextFile() -> Date {
        #if os(macOS)
        return Date()
        #elseif os(Linux)
        var now = timespec()
        clock_gettime(CLOCK_REALTIME_COARSE, &now)
        return Date(timeIntervalSince1970: TimeInterval(now.tv_sec) + TimeInterval(now.tv_nsec) / 1_000_000_000 - 0.000_001)
        #elseif os(Windows)
        var now = FILETIME()
        GetSystemTimeAsFileTime(&now)
        return Windows.date(of: now).addingTimeInterval(-0.000_001)
        #else
        #error("Read the clock this platform stamps new files with.")
        #endif
    }

    /// `path` with every link in it resolved and nothing left to tidy, as
    /// `realpath` gives it; `nil` when there is nothing there. On Windows
    /// the drive letter and each name are as the disk spells them, and the
    /// path is written with forward slashes, as `URL.path` writes one.
    static func canonicalPath(_ path: String) -> String? {
        #if os(macOS) || os(Linux)
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
        #elseif os(Windows)
        return Windows.finalPath(of: path)
        #else
        #error("Resolve a path's links on this platform.")
        #endif
    }

    /// Makes `path` a second name for the file at `existing`: a hard link.
    /// On Windows that needs neither Developer Mode nor administrator
    /// rights, as a symbolic link does, only that both are on one drive.
    /// Returns whether it was made.
    static func hardLink(_ path: String, to existing: String) -> Bool {
        #if os(macOS)
        return Darwin.link(existing, path) == 0
        #elseif os(Linux)
        return Glibc.link(existing, path) == 0
        #elseif os(Windows)
        return Windows.hardLink(path, to: existing)
        #else
        #error("Make a hard link on this platform.")
        #endif
    }

    /// Whether `one` and `other` name the same file, following links:
    /// both are there and are one file, as a hard link and its file are.
    static func sameFile(_ one: String, _ other: String) -> Bool {
        #if os(macOS) || os(Linux)
        var first = stat()
        var second = stat()
        guard stat(one, &first) == 0, stat(other, &second) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
        #elseif os(Windows)
        guard let first = Windows.fileIdentity(of: one), let second = Windows.fileIdentity(of: other) else { return false }
        return first == second
        #else
        #error("Tell whether two paths are one file on this platform.")
        #endif
    }

    /// Whether anything is at `path`, following a link there.
    static func exists(_ path: String) -> Bool {
        #if os(macOS) || os(Linux)
        return access(path, F_OK) == 0
        #elseif os(Windows)
        return Windows.attributes(of: path) != nil
        #else
        #error("Say whether a path exists on this platform.")
        #endif
    }

    /// What is at `path`, not following a link there: `folder`, `file`,
    /// `link`, another number for anything else, or `nil` for nothing.
    static func kind(at path: String) -> Int32? {
        #if os(macOS) || os(Linux)
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return folder
        case S_IFREG: return file
        case S_IFLNK: return link
        default: return 0
        }
        #elseif os(Windows)
        return Windows.attributes(of: path).map(Windows.kind(of:))
        #else
        #error("Say what is at a path on this platform, without following a link.")
        #endif
    }

    /// What is directly in `folder`, without `.` and `..`, and 0; or no
    /// entries and the error number when the folder could not be read.
    /// Links are not followed, and nothing is asked about each entry on its
    /// own: build output can be very large.
    static func entries(of folder: String) -> (entries: [Entry], failure: Int32) {
        #if os(macOS) || os(Linux)
        guard let directory = opendir(folder) else { return ([], errno) }
        defer { closedir(directory) }
        var entries: [Entry] = []
        while let entry = readdir(directory) {
            let name = name(of: entry)
            if name != ".", name != ".." { entries.append(Entry(name: name, kind: Int32(entry.pointee.d_type))) }
        }
        return (entries, 0)
        #elseif os(Windows)
        return Windows.entries(of: folder)
        #else
        #error("List a folder on this platform.")
        #endif
    }

    /// Makes the folder `path`, whose parent must exist. Returns 0, or the
    /// error number. Windows has no such permissions, and ignores `mode`.
    @discardableResult
    static func makeFolder(_ path: String, mode: UInt16) -> Int32 {
        #if os(macOS) || os(Linux)
        return mkdir(path, mode_t(mode)) == 0 ? 0 : errno
        #elseif os(Windows)
        return Windows.makeFolder(path)
        #else
        #error("Make a folder on this platform.")
        #endif
    }

    /// Gives `target` the permissions `source` has, and `adding` as well.
    /// Nothing on Windows, which keeps no such permissions.
    static func copyPermissions(of source: String, to target: String, adding: UInt16) {
        #if os(macOS) || os(Linux)
        var original = stat()
        if lstat(source, &original) == 0 { chmod(target, original.st_mode & 0o777 | mode_t(adding)) }
        #elseif os(Windows)
        return
        #else
        #error("Copy a file's permissions on this platform, or say there are none.")
        #endif
    }

    /// Removes the folder `path` if it is empty, and leaves it otherwise.
    /// Whether it was removed.
    @discardableResult
    static func removeEmptyFolder(_ path: String) -> Bool {
        #if os(macOS) || os(Linux)
        return rmdir(path) == 0
        #elseif os(Windows)
        return Windows.removeEmptyFolder(path)
        #else
        #error("Remove an empty folder on this platform.")
        #endif
    }

    /// Removes the file `path`; never a folder. Whether it was removed.
    static func removeFile(_ path: String) -> Bool {
        #if os(macOS) || os(Linux)
        return unlink(path) == 0
        #elseif os(Windows)
        return Windows.removeFile(path)
        #else
        #error("Remove a file on this platform.")
        #endif
    }

    /// Whether `name` matches the shell pattern `pattern`, as `fnmatch` with
    /// no flags reads one. Windows has no `fnmatch`: there `*` stands for
    /// any run of characters and `?` for one, which is all the court's
    /// patterns use.
    static func matches(_ pattern: String, _ name: String) -> Bool {
        #if os(macOS) || os(Linux)
        return fnmatch(pattern, name, 0) == 0
        #elseif os(Windows)
        return wildcard(Array(pattern.unicodeScalars)[...], matches: Array(name.unicodeScalars)[...])
        #else
        #error("Match a name against a shell pattern on this platform.")
        #endif
    }

    /// `*` and `?` matching, for a platform without `fnmatch`.
    static func wildcard(_ pattern: ArraySlice<Unicode.Scalar>, matches name: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let first = pattern.first else { return name.isEmpty }
        switch first {
        case "*":
            let rest = pattern.dropFirst()
            var tail = name
            while true {
                if wildcard(rest, matches: tail) { return true }
                guard !tail.isEmpty else { return false }
                tail = tail.dropFirst()
            }
        case "?":
            return !name.isEmpty && wildcard(pattern.dropFirst(), matches: name.dropFirst())
        default:
            return name.first == first && wildcard(pattern.dropFirst(), matches: name.dropFirst())
        }
    }

    #if os(macOS) || os(Linux)
    /// The name of an entry `readdir` returned.
    static func name(of entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                String(cString: $0)
            }
        }
    }

    /// The whole of a small file, read to its end. Files in /proc say they
    /// are empty until read, so their size is not asked first.
    static func readSmallFile(_ path: String) -> String? {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var contents = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { break }
            contents += chunk[0..<count]
        }
        return String(decoding: contents, as: UTF8.self)
    }
    #endif

    /// Makes `target` a copy of `source` that shares its space on the disk
    /// until one of the two is written to: a file, a link (as a link, not
    /// what it leads to), or a folder with everything in it. Returns 0, or
    /// the error number: `ENOTSUP` or `EXDEV` where the disk cannot share
    /// space. Something may be left at `target` when it fails.
    static func clone(_ source: String, to target: String) -> Int32 {
        #if os(macOS)
        return clonefile(source, target, UInt32(CLONE_NOFOLLOW)) == 0 ? 0 : errno
        #elseif os(Linux)
        return cloneOnLinux(source, to: target)
        #elseif os(Windows)
        // NTFS cannot share a file's space between two copies, and a copy
        // in full is not made in its place: that is the Mac's rule too.
        return ENOTSUP
        #else
        #error("Clone a file, a link or a folder on this platform, or return ENOTSUP.")
        #endif
    }

    #if os(Linux)
    /// Linux has no call that clones a folder, so each file in it is cloned
    /// on its own. Where the disk cannot share space (ext4, which WSL2
    /// uses, cannot) nothing is copied in full instead: that is the Mac's
    /// rule too.
    private static func cloneOnLinux(_ source: String, to target: String) -> Int32 {
        var info = stat()
        guard lstat(source, &info) == 0 else { return errno }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            var destination = [CChar](repeating: 0, count: 4097)
            let length = readlink(source, &destination, destination.count - 1)
            guard length >= 0 else { return errno }
            guard symlink(destination, target) == 0 else { return errno }
        case S_IFREG:
            let from = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard from >= 0 else { return errno }
            defer { close(from) }
            let to = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard to >= 0 else { return errno }
            let failure = mantri_clone_file(to, from) == 0 ? 0 : errno
            close(to)
            guard failure == 0 else {
                unlink(target)
                return [EOPNOTSUPP, EINVAL, ENOTTY, ENOSYS].contains(failure) ? EOPNOTSUPP : failure
            }
            chmod(target, info.st_mode & 0o7777)
        case S_IFDIR:
            guard mkdir(target, 0o700) == 0 else { return errno }
            guard let directory = opendir(source) else { return errno }
            defer { closedir(directory) }
            while let entry = readdir(directory) {
                let name = name(of: entry)
                guard name != ".", name != ".." else { continue }
                let failure = cloneOnLinux(source + "/" + name, to: target + "/" + name)
                guard failure == 0 else { return failure }
            }
            chmod(target, info.st_mode & 0o7777)
        default:
            // A socket or a pipe holds nothing to copy.
            return 0
        }
        // As the Mac's clone does, the copy keeps the original's times.
        var times = [info.st_atim, info.st_mtim]
        utimensat(AT_FDCWD, target, &times, AT_SYMLINK_NOFOLLOW)
        return 0
    }
    #endif
}

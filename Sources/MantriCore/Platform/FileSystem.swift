import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import CLinuxSystem
import Glibc
#else
#error("Import this platform's C library.")
#endif

/// The few calls on files and folders that differ between the Mac and Linux.
enum FileSystem {
    /// What an entry `readdir` returned is, as its `d_type` says. Linux
    /// gives these as `Int` and the Mac as `Int32`, so they are made one.
    static let folder = Int32(DT_DIR)
    static let file = Int32(DT_REG)
    static let link = Int32(DT_LNK)

    /// The time, no later than the disk would stamp a file made from now
    /// on. Linux stamps files from a coarse clock, a few thousandths of a
    /// second behind the exact one, so a file made just after an exact
    /// reading can seem to be older than it; this reads that coarse clock.
    /// A file made in the same tick has the very same stamp, but a `Date`
    /// keeps only about a quarter of a microsecond near now, and the stamp
    /// read back as a `Date` can come out a step lower: a quarter of such
    /// files seemed older. So a microsecond is taken off.
    static func timeNoLaterThanTheNextFile() -> Date {
        #if os(macOS)
        return Date()
        #elseif os(Linux)
        var now = timespec()
        clock_gettime(CLOCK_REALTIME_COARSE, &now)
        return Date(timeIntervalSince1970: TimeInterval(now.tv_sec) + TimeInterval(now.tv_nsec) / 1_000_000_000 - 0.000_001)
        #else
        #error("Read the clock this platform stamps new files with.")
        #endif
    }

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

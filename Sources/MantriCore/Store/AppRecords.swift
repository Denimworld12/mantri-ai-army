import Foundation

/// The records the installed app keeps, and the guard that keeps
/// development builds out of them.
///
/// A debug build (what `swift build`, `swift run` and `swift test` make, the
/// app and `mantri-court` alike) refuses to open records inside
/// `~/Library/Application Support/MANTRI AI Army` (on Windows,
/// `%LOCALAPPDATA%\MANTRI AI Army`), so that a test or a trial
/// run can never change the King's orders, accounts or usage by accident.
/// Such a run is given a folder of its own with `MANTRI_DATA_DIR`; one that
/// really means to open the app's records sets `MANTRI_USE_APP_RECORDS=1`.
/// A release build opens them as it always has.
public enum AppRecords {
    /// Set to `1` to let a debug build open the app's own records.
    public static let permission = "MANTRI_USE_APP_RECORDS"

    /// Where the app keeps its records unless `MANTRI_DATA_DIR` says otherwise.
    public static var folder: URL {
        folderForTests ?? ownFolder.appendingPathComponent("MANTRI AI Army")
    }

    /// The folder the system gives programs for their own records. On
    /// Windows that is the local one, `%LOCALAPPDATA%`: the roaming one
    /// is copied between computers, and the records and the tasks' folders
    /// belong to this PC.
    private static var ownFolder: URL {
        #if os(macOS) || os(Linux)
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #elseif os(Windows)
        if let local = Host.value(of: "LOCALAPPDATA", in: ProcessInfo.processInfo.environment), !local.isEmpty {
            return URL(fileURLWithPath: local, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppData/Local", isDirectory: true)
        #else
        #error("Name the folder this platform gives programs for their own records.")
        #endif
    }

    /// Stands in for `folder` in a test, so that the guard can be checked
    /// without going near the real one.
    @TaskLocal static var folderForTests: URL?

    #if DEBUG
        static let isGuarded = true
    #else
        static let isGuarded = false
    #endif

    public struct Refused: Error, CustomStringConvertible, Equatable {
        public let path: String

        public var description: String {
            "This is a development build of MANTRI, and it does not open the app's own records in \(path), so that a "
                + "test or a trial run cannot change them. Set MANTRI_DATA_DIR to a folder of its own, or "
                + "\(AppRecords.permission)=1 to open the app's records anyway."
        }
    }

    /// Throws `Refused` if a debug build is about to open something at `url`
    /// inside the app's own records, without leave to.
    static func guardAgainstOpening(
        _ url: URL, environment: [String: String] = ProcessInfo.processInfo.environment, isGuarded: Bool = isGuarded
    ) throws {
        guard isGuarded, environment[permission] != "1" else { return }
        let records = canonicalComponents(folder)
        let opened = canonicalComponents(url)
        // The app's records sit on a volume that ignores case, as macOS's own does.
        guard opened.count >= records.count,
            zip(opened, records).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame })
        else { return }
        throw Refused(path: folder.path)
    }

    /// The path's components with every link resolved, as far as it exists.
    private static func canonicalComponents(_ url: URL) -> [String] {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        let resolved = FileSystem.canonicalPath(existing.path) ?? existing.path
        return URL(fileURLWithPath: resolved).pathComponents + rest
    }
}

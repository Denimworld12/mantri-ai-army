import Foundation

/// Tidies what the `claude` CLI leaves in the working folder.
///
/// Every sandboxed session creates `.claude/.cc-writes`, an empty folder, in
/// the folder it runs in (seen with CLI 2.1.346). It is the CLI's own
/// housekeeping and means nothing once the session is over, so the King's
/// folder should not keep it.
///
/// Only what the session itself added is removed, and only if it is empty:
/// a `.claude` folder that was there before, or anything with content, is
/// left exactly as it is. Removal uses `rmdir`, which cannot delete a folder
/// that has anything in it.
///
/// Sessions overlap in one folder (MANTRI's turn and ACHARYA's task both
/// run in the King's folder), so what was there "before" is noted when the
/// first of them starts and the tidying waits until the last has ended:
/// see `ClaudeLeftovers.Shared`.
struct ClaudeLeftovers: Sendable {
    private let settingsFolder: URL
    private let writesFolder: URL
    private let settingsFolderExisted: Bool
    private let writesFolderExisted: Bool

    /// Notes what is in `workspace` before a session starts.
    init(before workspace: URL) {
        settingsFolder = workspace.appendingPathComponent(".claude")
        writesFolder = settingsFolder.appendingPathComponent(".cc-writes")
        settingsFolderExisted = FileManager.default.fileExists(atPath: settingsFolder.path)
        writesFolderExisted = FileManager.default.fileExists(atPath: writesFolder.path)
    }

    /// Removes the empty folders the session added. Call once the session's
    /// process has exited.
    func removeAfterSession() {
        if !writesFolderExisted { FileSystem.removeEmptyFolder(writesFolder.path) }
        if !settingsFolderExisted { FileSystem.removeEmptyFolder(settingsFolder.path) }
    }

    /// Keeps count of the sessions running in each folder, for all the
    /// sessions of one backend.
    final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var folders: [String: (leftovers: ClaudeLeftovers, sessions: Int)] = [:]

        /// Call before a session's process starts in `workspace`.
        func sessionStarts(in workspace: URL) {
            lock.withLock {
                let key = workspace.standardizedFileURL.path
                var entry = folders[key] ?? (ClaudeLeftovers(before: workspace), 0)
                entry.sessions += 1
                folders[key] = entry
            }
        }

        /// Call once that session's process has exited. Tidies the folder
        /// if no other session is still running in it.
        func sessionEnded(in workspace: URL) {
            lock.withLock {
                let key = workspace.standardizedFileURL.path
                guard var entry = folders[key] else { return }
                entry.sessions -= 1
                if entry.sessions > 0 {
                    folders[key] = entry
                } else {
                    folders[key] = nil
                    entry.leftovers.removeAfterSession()
                }
            }
        }
    }
}

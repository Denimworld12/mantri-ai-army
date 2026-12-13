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
        if !writesFolderExisted { rmdir(writesFolder.path) }
        if !settingsFolderExisted { rmdir(settingsFolder.path) }
    }
}

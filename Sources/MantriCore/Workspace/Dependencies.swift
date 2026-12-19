import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#else
#error("Import this platform's C library.")
#endif

/// What a task's copy was given of the King's installed dependencies. Every
/// path is as the persona's folder sees it.
struct CopiedDependencies: Sendable, Equatable {
    struct LeftOut: Sendable, Equatable {
        var folder: String
        var reason: String
    }

    var copied: [String] = []
    /// Files kept out of the copied folders because they are commonly secret.
    var secrets: [String] = []
    /// Folders that could not be copied, and why.
    var leftOut: [LeftOut] = []
}

/// Installed dependencies in a task's copy.
///
/// A task's worktree has only what is committed, and a session has no
/// network to install anything with, so without this a project that needs
/// its packages can be neither built nor tested there.
///
/// The folders are cloned: the copy shares the originals' space on the disk
/// until one of the two is written to, and neither ever sees the other's
/// changes. They are never a part of the task's work. Which they are is
/// written down beside the worktree's own git files, where a session cannot
/// write and which go when the worktree goes.
extension Workspace {
    /// Folders that hold installed dependencies and nothing else. Kept
    /// short, and without build output: only names that hardly ever mean
    /// anything else in a folder git ignores. `vendor` alone does: some keep
    /// repositories of their own there.
    static let dependencyFolders = ["node_modules", "bower_components", ".venv", "venv", "Pods", "vendor/bundle"]

    /// Files never copied, as patterns in lower case. The last that matches decides.
    private static let privateFiles =
        [
            ".envrc", "*.env", ".npmrc", ".yarnrc", ".yarnrc.yml", ".netrc", "_netrc", ".pypirc", "pip.conf", ".git-credentials",
            ".htpasswd", ".pgpass", ".dockercfg", "credentials", "credentials.json", "*.key", "*.ppk", "*.jks", "*.keystore",
        ] + secretFiles

    /// Folders never copied from inside another. A `.git` can hold a
    /// password in its settings, and one that is a file leads git to a
    /// repository of the King's.
    private static let privateFolders: Set<String> = [".git", ".ssh", ".aws", ".gnupg"]

    /// The most files cloned in one step. A step cannot be cut short, and
    /// one of this size takes a few hundredths of a second.
    private static let mostInOneStep = 2000

    // MARK: Copying

    /// Clones the installed dependencies of the King's repository into the
    /// task's copy of it. A task can start without them, so what cannot be
    /// copied is named in the result. Throws only when `stop` calls it off.
    func copyDependencies(into worktree: TaskWorktree, git: Git, stop: GitStop?) throws -> CopiedDependencies {
        var result = CopiedDependencies()
        do {
            let top = try top(git: git).path
            let found = try installedDependencies(top: top, git: git.stoppable(by: stop)).filter { folder in
                guard Self.makePlace(for: folder, in: worktree.root.path) else { return false }
                let reason = Self.reasonNotToCopy(top + "/" + folder, to: worktree.root.path + "/" + folder)
                if let reason { result.leftOut.append(.init(folder: Self.path(to: folder, in: worktree), reason: reason)) }
                return reason == nil
            }
            guard !found.isEmpty else { return result }
            // Written down first, so that one copied in part is known for what it is.
            try Data(found.joined(separator: "\0").utf8).write(to: copiedFoldersRecord(of: worktree, git: git))

            for folder in found {
                let (from, to) = (top + "/" + folder, worktree.root.path + "/" + folder)
                let name = Self.path(to: folder, in: worktree)
                var secrets: [String] = []
                do {
                    try Self.clone(from, to: to, stop: stop, secrets: &secrets)
                    result.copied.append(name)
                    result.secrets += secrets.map { name + $0.dropFirst(from.count) }
                } catch let failure as CloneFailure {
                    // Half of a folder of packages is worse than none.
                    Self.deleteInBackground([URL(fileURLWithPath: to)])
                    result.leftOut.append(.init(folder: name, reason: failure.description))
                }
            }
        } catch let stopped as GitStop.Stopped {
            throw stopped
        } catch {
            result.leftOut.append(.init(folder: "installed dependencies", reason: "\(error)"))
        }
        return result
    }

    /// The folders on the list that git ignores, from the top of the repository.
    private func installedDependencies(top: String, git: Git) throws -> [String] {
        try Self.ignored(in: URL(fileURLWithPath: top), git: git)
            .map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .filter { path in Self.dependencyFolders.contains { path == $0 || path.hasSuffix("/" + $0) } }
    }

    /// Whether the copy has the folder that `path` belongs in. It does not if
    /// that folder is not committed. The `vendor` of a `vendor/bundle` is
    /// often there for nothing else, so it is made.
    private static func makePlace(for path: String, in root: String) -> Bool {
        if path == "vendor/bundle" || path.hasSuffix("/vendor/bundle") {
            let vendor = (path as NSString).deletingLastPathComponent
            if isPlain(parentOf: vendor, in: root) { mkdir(root + "/" + vendor, 0o755) }
        }
        return isPlain(parentOf: path, in: root)
    }

    private static func reasonNotToCopy(_ from: String, to: String) -> String? {
        var (theirs, ours) = (stat(), stat())
        guard lstat(from, &theirs) == 0 else { return "it is gone" }
        if theirs.st_mode & S_IFMT == S_IFLNK { return "it is a link to another place" }
        guard theirs.st_mode & S_IFMT == S_IFDIR else { return "it is not a folder" }
        return lstat(to, &ours) == 0 ? "it is committed, and the copy has it as it was committed" : nil
    }

    private struct CloneFailure: Error, CustomStringConvertible {
        var code: Int32
        var description: String {
            switch code {
            case EXDEV, ENOTSUP: "it is on a disk it cannot be copied from without taking up its space again"
            default: "it could not be copied (\(String(cString: strerror(code))))"
            }
        }
    }

    /// Clones the folder `from` as `to`, without the files in it that are
    /// commonly secret, whose paths are added to `secrets`. Links are
    /// cloned as links.
    ///
    /// A folder cloned in one call takes a tenth of the time of one cloned
    /// file by file. So each folder inside is looked through first, and
    /// cloned whole if it is small and has nothing to leave out.
    static func clone(_ from: String, to: String, stop: GitStop?, secrets: inout [String]) throws {
        guard mkdir(to, 0o700) == 0 else { throw CloneFailure(code: errno) }
        for (name, kind) in try entries(of: from) {
            try stop?.check()
            let (source, target) = (from + "/" + name, to + "/" + name)
            if isPrivate(name, kind) {
                // A public certificate is named like a private key, and Python's `requests` does not load without its own.
                guard kind == DT_REG, name.lowercased().hasSuffix(".pem"), holdsOnlyPublicKeys(source) else {
                    secrets.append(source)
                    continue
                }
            }
            switch kind {
            case FileSystem.folder:
                var room = mostInOneStep
                if try !canBeClonedWhole(source, room: &room) {
                    try clone(source, to: target, stop: stop, secrets: &secrets)
                    continue
                }
            case FileSystem.file, FileSystem.link: break
            default: continue  // A socket or a pipe is not a part of a package.
            }
            let failure = FileSystem.clone(source, to: target)
            guard failure == 0 else { throw CloneFailure(code: failure) }
        }
        var original = stat()
        if lstat(from, &original) == 0 { chmod(to, original.st_mode & 0o777 | 0o700) }
    }

    /// Whether `folder` has no more than `room` entries, all of them to be copied.
    private static func canBeClonedWhole(_ folder: String, room: inout Int) throws -> Bool {
        for (name, kind) in try entries(of: folder) {
            room -= 1
            guard room >= 0, !isPrivate(name, kind), [FileSystem.folder, FileSystem.file, FileSystem.link].contains(kind) else { return false }
            if kind == DT_DIR, try !canBeClonedWhole(folder + "/" + name, room: &room) { return false }
        }
        return true
    }

    private static func entries(of folder: String) throws -> [(name: String, kind: Int32)] {
        guard let directory = opendir(folder) else { throw CloneFailure(code: errno) }
        defer { closedir(directory) }
        var entries: [(String, Int32)] = []
        while let entry = readdir(directory) {
            let name = FileSystem.name(of: entry)
            if name != ".", name != ".." { entries.append((name, Int32(entry.pointee.d_type))) }
        }
        return entries
    }

    /// Whether something of this name inside a folder is never copied.
    static func isPrivate(_ name: String, _ kind: Int32) -> Bool {
        let name = name.lowercased()
        if privateFolders.contains(name) { return true }
        // Code is often kept in a folder called `credentials`, say.
        guard kind != DT_DIR else { return false }
        var isPrivate = false
        for pattern in privateFiles {
            let allows = pattern.hasPrefix("!")
            guard allows == isPrivate else { continue }
            if fnmatch(allows ? String(pattern.dropFirst()) : pattern, name, 0) == 0 { isPrivate = !allows }
        }
        return isPrivate
    }

    private static func holdsOnlyPublicKeys(_ file: String) -> Bool {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return false }
        return !text.contains("PRIVATE KEY")
            && ["-----BEGIN CERTIFICATE-----", "-----BEGIN PUBLIC KEY-----"].contains { text.contains($0) }
    }

    // MARK: What was copied

    /// The folders copied into a task's copy, from its top, where they are
    /// still in their place. They are no part of the task's work.
    func copiedFolders(in worktree: TaskWorktree, git: Git) -> [String] {
        guard let record = try? copiedFoldersRecord(of: worktree, git: git), let data = try? Data(contentsOf: record) else {
            return []
        }
        return data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            .filter { Self.isPlain(parentOf: $0, in: worktree.root.path) }
    }

    /// Those of the copied folders that the task's ignore rules no longer
    /// keep out of a commit. Git must be told of these by name, and refuses
    /// to be told of one that it ignores.
    func copiedFoldersNoLongerIgnored(in worktree: TaskWorktree, git: Git) throws -> [String] {
        let copied = copiedFolders(in: worktree, git: git)
        guard !copied.isEmpty else { return [] }
        let ignored = Set(try Self.ignored(in: worktree.root, below: copied, git: git))
        return copied.filter { !ignored.contains($0 + "/") }
    }

    /// What git ignores in a repository, below `paths` if any are given. An
    /// ignored folder is named with a slash, and not looked into. One that
    /// is ignored only for what is in it is named with its contents.
    static func ignored(in top: URL, below paths: [String] = [], git: Git) throws -> [String] {
        try git.list(
            ["--literal-pathspecs", "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--"]
                + paths, in: top)
    }

    private func copiedFoldersRecord(of worktree: TaskWorktree, git: Git) throws -> URL {
        URL(fileURLWithPath: try git.run(["rev-parse", "--absolute-git-dir"], in: worktree.root))
            .appendingPathComponent("mantri-copied-folders")
    }

    /// Takes the copied folders out of a task's copy at once. Deleting tens
    /// of thousands of files takes seconds, which nobody has to wait for.
    func removeCopiedFolders(from worktree: TaskWorktree, git: Git) {
        Self.deleteInBackground(copiedFolders(in: worktree, git: git).map { worktree.root.appendingPathComponent($0) })
    }

    /// Moves `folders` out of the way, to a temporary place on the same disk,
    /// and deletes them afterwards. One that cannot be moved is deleted first.
    static func deleteInBackground(_ folders: [URL]) {
        let fileManager = FileManager.default
        for folder in folders {
            if let aside = try? fileManager.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder.deletingLastPathComponent(), create: true)
            {
                let moved = (try? fileManager.moveItem(at: folder, to: aside.appendingPathComponent("removed"))) != nil
                DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: aside) }
                if moved { continue }
            }
            try? fileManager.removeItem(at: folder)
        }
    }

    /// `path`, given from the top of the worktree, as a path from the persona's folder.
    private static func path(to path: String, in worktree: TaskWorktree) -> String {
        let below = worktree.url.path.dropFirst(worktree.root.path.count).split(separator: "/")
        let parts = path.split(separator: "/")
        let shared = zip(below, parts).prefix { $0 == $1 }.count
        return (below.dropFirst(shared).map { _ in ".." } + parts.dropFirst(shared)).joined(separator: "/")
    }

    /// Whether the folder that `path` is in is there below `root`, and is
    /// reached without a link. A task can put a link to the King's folder
    /// in a folder's place, and what is behind it is not the task's.
    private static func isPlain(parentOf path: String, in root: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        guard let top = realpath(root, nil) else { return false }
        defer { free(top) }
        guard let real = realpath(root + "/" + parent, nil) else { return false }
        defer { free(real) }
        return String(cString: real) == String(cString: top) + (parent.isEmpty ? "" : "/" + parent)
    }
}

import Foundation

/// The King's working folder. SENAPATI works in a copy of it made for each
/// task (`TaskWorktree`); only the court's own git work changes the folder.
struct Workspace: Sendable, Equatable {
    var url: URL

    var path: String { url.path }

    enum Problem: Error, CustomStringConvertible, Equatable {
        case missing(String)
        case notAFolder(String)
        case notWritable(String)
        /// The folder is the court's own, or inside it: the records and the tasks' folders.
        case insideCourtFolder(path: String, courtFolder: String)
        /// The folder holds the court's own folder.
        case holdsCourtFolder(path: String, courtFolder: String)

        /// Every refusal is told the same way: what was chosen, then why it cannot be used.
        var description: String {
            switch self {
            case .missing(let path): Self.refusal(path, "it does not exist.")
            case .notAFolder(let path): Self.refusal(path, "it is a file, not a folder.")
            case .notWritable(let path): Self.refusal(path, "it cannot be written to.")
            case .insideCourtFolder(let path, let courtFolder) where path == courtFolder:
                Self.refusal(path, "it is the court's own records folder.")
            case .insideCourtFolder(let path, let courtFolder):
                Self.refusal(path, "it is inside the court's own records, in \(courtFolder).")
            case .holdsCourtFolder(let path, let courtFolder):
                Self.refusal(
                    path,
                    "it holds the court's own records, in \(courtFolder), and the court's work there would take its own "
                        + "records into the folder's history.")
            }
        }

        private static func refusal(_ path: String, _ reason: String) -> String {
            "Cannot use \(path) as the working folder: \(reason)"
        }
    }

    /// Checks that `path` is a folder work can happen in.
    ///
    /// The path is made canonical with `realpath`, so one folder reached two
    /// ways is one workspace with one conversation. (`URL.resolvingSymlinksInPath`
    /// is not used: it rewrites `/private/var` to `/var`, which is not canonical.)
    static func validated(path: String) throws -> Workspace {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) else {
            throw Problem.missing(expanded)
        }
        guard isDirectory.boolValue else { throw Problem.notAFolder(expanded) }
        guard let canonical = realpath(expanded, nil) else { throw Problem.missing(expanded) }
        defer { free(canonical) }
        let resolved = URL(fileURLWithPath: String(cString: canonical))
        guard FileManager.default.isWritableFile(atPath: resolved.path) else {
            throw Problem.notWritable(resolved.path)
        }
        return Workspace(url: resolved)
    }

    /// Refuses a folder that is one of the court's own (`courtFolders`: the
    /// records and the tasks' folders), lies inside one, or holds one. The
    /// court makes a folder that is not yet a repository into one and
    /// commits what is in it, and git work in a task's folder belongs to the
    /// court alone, so either way the court would be working on its own
    /// records.
    func checkApart(from courtFolders: [URL]) throws {
        let mine = path.hasSuffix("/") ? path : path + "/"
        for folder in courtFolders {
            let court = Self.canonical(folder.path)
            let theirs = court.hasSuffix("/") ? court : court + "/"
            if mine.hasPrefix(theirs) { throw Problem.insideCourtFolder(path: path, courtFolder: court) }
            if theirs.hasPrefix(mine) { throw Problem.holdsCourtFolder(path: path, courtFolder: court) }
        }
    }

    /// `path` as `realpath` gives it, or as it is if it does not exist yet.
    private static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

// MARK: - A folder per task

/// The folder one task works in: a git worktree of the King's working
/// folder, on a branch of its own. Two tasks at once cannot tread on each
/// other, and neither touches the King's folder until its work is brought in.
struct TaskWorktree: Sendable, Equatable {
    /// Where the persona works. Inside `root`; the same folder unless the
    /// King's working folder sits below the top of its repository.
    var url: URL
    /// The top of the worktree.
    var root: URL
    var branch: String
    /// The King's folder had changes that were not committed when the task
    /// began. The task starts from the last commit and does not see them.
    var leftUncommittedChangesBehind: Bool
}

/// What became of a task's work when it was handed back.
enum Landing: Sendable, Equatable {
    /// The task changed no files.
    case unchanged
    /// Committed and brought into the King's working folder.
    case landed(commit: String)
    /// Committed, but it could not be brought in. The branch and the
    /// worktree are kept exactly as they are.
    case kept(commit: String, reason: String)
}

extension Workspace {
    static func branch(forTask taskID: String) -> String {
        "mantri/task-\(taskID)"
    }

    /// Makes the worktree for one task under `folder`.
    ///
    /// A working folder that is not yet a git repository becomes one, and a
    /// repository with no commit gets a first commit of what is in the
    /// folder, because a worktree needs a commit to start from. A repository
    /// that already has commits is not committed to here.
    ///
    /// A working folder that sits inside some other repository which ignores
    /// it (a scratch folder under a project, say) is not part of that
    /// repository as far as its work goes: nothing written there could be
    /// committed to it. Such a folder becomes a repository of its own, and
    /// the one around it is not touched.
    ///
    /// `stop` can call all of it off at any point, and then nothing of the
    /// task's copy is left. `tell` hears of the first commit, and of the copy
    /// that follows it; see `makeFirstCommit`.
    func prepareWorktree(
        taskID: String, under folder: URL, git: Git, stop: GitStop? = nil, tell: (FirstCommitNews) -> Void = { _ in }
    ) throws -> TaskWorktree {
        let stoppable = git.stoppable(by: stop)
        let needsRepository =
            try !stoppable.isInsideWorkTree(url) || stoppable.succeeds(["check-ignore", "--quiet", "."], in: url)
        var uncommitted = false
        if !needsRepository, stoppable.succeeds(["rev-parse", "--verify", "--quiet", "HEAD"], in: url) {
            // Without the lock it would take to note what it saw, which it could leave behind if killed.
            uncommitted = !(try stoppable.run(["--no-optional-locks", "status", "--porcelain", "."], in: url)).isEmpty
        } else {
            try makeFirstCommit(makingRepository: needsRepository, git: git, stop: stop, tell: tell)
            try stop?.check()
            tell(.copying)
        }

        let prefix = try prefixInRepository(git: stoppable)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = folder.appendingPathComponent(taskID)
        let branch = Self.branch(forTask: taskID)
        do {
            try stoppable.run(["worktree", "add", "-b", branch, root.path, "HEAD"], in: url)
            try stop?.check()
        } catch let stopped as GitStop.Stopped {
            abandon(root, branch: branch, git: git)
            throw stopped
        }

        let workFolder = prefix.isEmpty ? root : root.appendingPathComponent(prefix)
        try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        return TaskWorktree(
            url: workFolder, root: root, branch: branch, leftUncommittedChangesBehind: uncommitted)
    }

    /// The working folder's path from the top of its repository, with a slash
    /// at its end. Empty when it is the top.
    func prefixInRepository(git: Git) throws -> String {
        String(try git.output(of: ["rev-parse", "--show-prefix"], in: url).dropLast())
    }

    /// Records a finished task's work as one commit and brings it into the
    /// King's working folder.
    ///
    /// The merge is given up, and undone, if it does not go through cleanly:
    /// the King's folder is then exactly as it was and the work stays on its
    /// branch. A worktree whose work was brought in, or that changed
    /// nothing, is removed along with its branch.
    func land(_ worktree: TaskWorktree, message: String, git: Git) throws -> Landing {
        try git.run(["add", "-A"], in: worktree.root)
        if !(try git.run(["status", "--porcelain"], in: worktree.root)).isEmpty {
            try git.run(identity(git, in: worktree.root) + ["commit", "-m", message], in: worktree.root)
        }
        guard try git.run(["rev-list", "--count", "HEAD..\(worktree.branch)"], in: url) != "0" else {
            remove(worktree, git: git)
            return .unchanged
        }
        let commit = try git.run(["rev-parse", "--short", worktree.branch], in: url)
        do {
            try git.run(identity(git, in: url) + ["merge", "--no-edit", worktree.branch], in: url)
        } catch let failure as Git.Failure {
            _ = try? git.run(["merge", "--abort"], in: url)
            return .kept(commit: commit, reason: Self.mergeFailure(from: failure.output))
        }
        remove(worktree, git: git)
        return .landed(commit: commit)
    }

    /// Why a merge did not go through, in one line, from what git printed.
    ///
    /// Git's first line is rarely the reason: for a clash it is
    /// `Auto-merging <file>`, and the lines that name the clash follow. So
    /// the `CONFLICT` lines are the reason when there are any. Otherwise it
    /// is everything git said, which for changes that are in the way is the
    /// error and the files it lists.
    static func mergeFailure(from output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let conflicts = lines.filter { $0.hasPrefix("CONFLICT") }
        let reason = (conflicts.isEmpty ? lines : conflicts).joined(separator: " ")
        return ClaudeStreamParser.shorten(reason, to: 300)
    }

    /// Files in a task's folder that ignore rules, the King's or those of
    /// `makeFirstCommit`, leave out of every commit, so they are not
    /// brought in with the rest. Ask before `land`, which removes the
    /// worktree.
    ///
    /// Asked from the top of the worktree, which is a repository by its own
    /// `.git`, and named as the persona's folder sees them.
    func filesLeftOut(of worktree: TaskWorktree, git: Git) -> [String] {
        let below = worktree.url.path.dropFirst(worktree.root.path.count).drop { $0 == "/" }
        let prefix = below.isEmpty ? "" : below + "/"
        let listing =
            (try? git.run(["status", "--porcelain", "-z", "--ignored", "--", prefix.isEmpty ? "." : String(below)], in: worktree.root))
            ?? ""
        return listing.split(separator: "\0")
            .filter { $0.hasPrefix("!! ") }
            .map { String($0.dropFirst(3)) }
            .map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 }
            // The session's own housekeeping is not the task's work.
            .filter { !$0.hasPrefix(".claude/") }
    }

    /// Takes a task's worktree and its branch away. The branch goes only if
    /// the King's folder already has everything on it, so this never loses work.
    func remove(_ worktree: TaskWorktree, git: Git) {
        _ = try? git.run(["worktree", "remove", "--force", worktree.root.path], in: url)
        _ = try? git.run(["branch", "-d", worktree.branch], in: url)
    }

    /// Takes away a copy no task has worked in, whole or half made, without
    /// waiting for its files to be deleted: in a large folder that takes long.
    func abandon(_ root: URL, branch: String, git: Git) {
        if let aside = try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: root.deletingLastPathComponent(), create: true)
        {
            try? FileManager.default.moveItem(at: root, to: aside.appendingPathComponent(root.lastPathComponent))
            Thread.detachNewThread { try? FileManager.default.removeItem(at: aside) }
        }
        // Forced twice: git keeps a copy locked while it makes it.
        _ = try? git.run(["worktree", "remove", "--force", "--force", root.path], in: url)
        _ = try? git.run(["branch", "-d", branch], in: url)
    }

    /// Takes a kept task's folder and branch away for good, at the King's
    /// word. Unlike `remove`, the branch goes even when its work was never
    /// brought in: that work is gone afterwards. Returns why something is
    /// still there, if anything is.
    ///
    /// The folder goes even when the King's folder can no longer be asked
    /// (it was moved, say); git forgets it the next time it tidies up.
    func discard(_ worktree: TaskWorktree, git: Git) -> String? {
        let fileManager = FileManager.default
        _ = try? git.run(["worktree", "remove", "--force", "--force", worktree.root.path], in: url)
        if fileManager.fileExists(atPath: worktree.root.path) {
            do {
                try fileManager.removeItem(at: worktree.root)
            } catch {
                return "The folder \(worktree.root.path) could not be removed: \(error.localizedDescription)"
            }
            _ = try? git.run(["worktree", "prune"], in: url)
        }
        if git.succeeds(["rev-parse", "--verify", "--quiet", "refs/heads/\(worktree.branch)"], in: url) {
            do {
                try git.run(["branch", "-D", worktree.branch], in: url)
            } catch {
                return "The branch \(worktree.branch) could not be removed: \(error)"
            }
        }
        return nil
    }

    /// A commit needs an author. The King's own git identity is used when
    /// there is one; otherwise the court signs for itself.
    func identity(_ git: Git, in folder: URL) -> [String] {
        if git.succeeds(["config", "user.email"], in: folder), git.succeeds(["config", "user.name"], in: folder) {
            return []
        }
        return ["-c", "user.name=MANTRI AI Army", "-c", "user.email=court@mantri.invalid"]
    }
}

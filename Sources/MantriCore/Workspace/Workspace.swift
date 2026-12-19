import CourtContract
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
        /// The folder has no commit of its own for a task to start from, and holds these repositories.
        case holdsRepositories(path: String, repositories: [String])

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
            case .holdsRepositories(let path, let repositories):
                Self.refusal(
                    path,
                    "it is a folder of git repositories (\(Workspace.examples(of: repositories))), and a task's copy of it "
                        + "would have them empty. Choose one of them instead.")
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

    /// The first few of `names`, for a sentence.
    static func examples(of names: [String]) -> String {
        names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", and others" : "")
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
    /// Folders that are git repositories of their own (submodules, or
    /// repositories inside the King's), as the persona's folder names them.
    /// Their files are not in the task's copy.
    var repositoriesLeftEmpty: [String] = []
    /// What was checked out in the King's folder when the task began. `nil`
    /// for a task recorded before this was.
    var startedFrom: CheckedOut?
    /// The King's installed dependencies in the task's copy.
    var dependencies = CopiedDependencies()
    /// The commit the copy was made from, when that is the tip of an earlier
    /// task's work held for the King's merge rather than what is checked out
    /// (`startedFrom`). Its commits are not this task's own.
    var builtOn: String? = nil
    /// With `builtOn`, the commits the King's folder has gained since that
    /// held work began, which are not in the copy.
    var commitsNotInCopy = 0
}

/// An earlier task's work held on its branch, that a later task of the same
/// order is to start from: see `Workspace.prepareWorktree`.
struct HeldBase: Sendable, Equatable {
    var branch: String
    /// What was checked out in the King's folder when the earlier task began.
    var startedFrom: CheckedOut?
}

/// What is checked out in a folder.
struct CheckedOut: Sendable, Equatable {
    var commit: String
    /// The branch checked out or, in the middle of `operation`, the one it
    /// began on. `nil` when there is none.
    var branch: String?
    /// `rebase` or `bisect`, in the middle of one: they take the folder off
    /// its branch for a while.
    var operation: String?

    private static let branches = "refs/heads/"

    /// `ref` is a branch by its full name. Anything else is no branch.
    init(commit: String, ref: String?, operation: String? = nil) {
        self.commit = commit
        branch = ref.flatMap { $0.hasPrefix(Self.branches) ? String($0.dropFirst(Self.branches.count)) : nil }
        self.operation = operation
    }

    /// As it is kept in the records: the commit's id, then the branch's full
    /// name and the operation, if any, with spaces between.
    var recorded: String {
        ([commit] + [branch.map { Self.branches + $0 }, operation].compactMap { $0 }).joined(separator: " ")
    }

    init(recorded: String) {
        let parts = recorded.split(separator: " ").map(String.init)
        self.init(
            commit: parts.first ?? "", ref: parts.dropFirst().first { $0.hasPrefix(Self.branches) },
            operation: parts.dropFirst().first { !$0.hasPrefix(Self.branches) })
    }

    /// For a sentence.
    var description: String {
        if let operation { return "the middle of a \(operation)" + (branch.map { " of branch \($0)" } ?? "") }
        return branch.map { "branch \($0)" } ?? "commit \(commit.prefix(7)), on no branch"
    }
}

/// What became of a task's work when it was handed back.
enum Landing: Sendable, Equatable {
    /// The task changed no files.
    case unchanged
    /// Committed and brought into the King's working folder, onto `target`.
    case landed(commit: String, onto: CheckedOut)
    /// Committed, but it could not be brought in. The branch and the
    /// worktree are kept exactly as they are.
    case kept(commit: String, reason: String)
    /// Committed, and held on its branch for the King to merge: the folder
    /// asks before merging. The branch and the worktree are kept as they are.
    case held(commit: String)
    /// `rest` is what became of everything else, but the task also wrote in
    /// `folders`, which are repositories of their own, and a commit cannot
    /// hold those files. The worktree, the only place they are, is kept.
    indirect case leftInCopy(folders: [String], rest: Landing)

    /// Whether the task's copy has nothing left in it that is not elsewhere,
    /// so that it goes, with its branch, once its work is in.
    var removesCopy: Bool {
        switch self {
        case .unchanged, .landed: true
        case .kept, .held, .leftInCopy: false
        }
    }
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
    /// The first commit would hold a repository inside the folder only as a
    /// link, so a folder that needs one and holds repositories is refused,
    /// and left as it is. With a commit to start from it is allowed, and the
    /// worktree says which folders are empty in it.
    ///
    /// `stop` can call all of it off at any point, and then nothing of the
    /// task's copy is left. `tell` hears of the first commit, and of the copy
    /// that follows it; see `makeFirstCommit`.
    ///
    /// With `base`, the copy starts from that held work instead of from what
    /// is checked out, so the task builds on it, if the held work began from
    /// the branch checked out now and from a commit it still holds: merged
    /// then, the task's work brings only that held work along. Otherwise it
    /// starts from what is checked out, as any task does.
    func prepareWorktree(
        taskID: String, under folder: URL, git: Git, stop: GitStop? = nil, buildingOn base: HeldBase? = nil,
        tell: (FirstCommitNews) -> Void = { _ in }
    ) throws -> TaskWorktree {
        let stoppable = git.stoppable(by: stop)
        let isRepository = try isRepository(git: stoppable)
        let hasCommit = isRepository && hasCommit(git: stoppable)
        if !hasCommit { try refuseRepositoriesInside(isRepository: isRepository, git: stoppable) }
        var uncommitted = false
        if hasCommit {
            // Without the lock it would take to note what it saw, which it could leave behind if killed.
            uncommitted = !(try stoppable.run(["--no-optional-locks", "status", "--porcelain", "."], in: url)).isEmpty
        } else {
            try makeFirstCommit(makingRepository: !isRepository, git: git, stop: stop, tell: tell)
            try stop?.check()
            tell(.copying)
        }

        let startedFrom = try checkedOut(git: git)
        let builtOn = base.flatMap { heldTip($0, startedFrom: startedFrom, git: stoppable) }
        let prefix = try prefixInRepository(git: stoppable)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = folder.appendingPathComponent(taskID)
        let branch = Self.branch(forTask: taskID)
        do {
            try stoppable.run(["worktree", "add", "-b", branch, root.path, builtOn ?? startedFrom.commit], in: url)
            try stop?.check()
        } catch let stopped as GitStop.Stopped {
            abandon(root, branch: branch, git: git)
            throw stopped
        }

        let workFolder = prefix.isEmpty ? root : root.appendingPathComponent(prefix)
        try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        // Only for telling: a task can start without it.
        let empty = Set(
            ((try? links(in: workFolder, git: git)) ?? []) + ((try? repositoriesNotRecorded(in: url, git: git)) ?? []))
        var worktree = TaskWorktree(
            url: workFolder, root: root, branch: branch, leftUncommittedChangesBehind: uncommitted,
            repositoriesLeftEmpty: empty.sorted(), startedFrom: startedFrom, builtOn: builtOn)
        if let builtOn {
            // Only for telling: a task can start without it.
            let count = try? git.output(of: ["rev-list", "--count", "\(builtOn)..\(startedFrom.commit)"], in: url)
            worktree.commitsNotInCopy = count.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        do {
            worktree.dependencies = try copyDependencies(into: worktree, git: git, stop: stop)
        } catch {
            abandon(root, branch: branch, git: git)
            throw error
        }
        return worktree
    }

    /// The tip of held work a new task may start from, as `prepareWorktree`
    /// says; `nil` when it may not.
    private func heldTip(_ base: HeldBase, startedFrom now: CheckedOut, git: Git) -> String? {
        guard let start = base.startedFrom, start.operation == nil, now.operation == nil, start.branch == now.branch,
            git.succeeds(["merge-base", "--is-ancestor", start.commit, now.commit], in: url)
        else { return nil }
        return try? git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(base.branch)^{commit}"], in: url)
    }

    /// The working folder's path from the top of its repository, with a slash
    /// at its end. Empty when it is the top.
    func prefixInRepository(git: Git) throws -> String {
        String(try git.output(of: ["rev-parse", "--show-prefix"], in: url).dropLast())
    }

    // MARK: Repositories inside

    /// Refuses a folder no task could work in because it is only a folder of
    /// repositories: see `prepareWorktree`, which refuses it too. Asked when
    /// the folder is chosen, so the King hears it before giving an order.
    func checkIsNotAFolderOfRepositories(git: Git) throws {
        let isRepository = try isRepository(git: git)
        if isRepository, hasCommit(git: git) { return }
        try refuseRepositoriesInside(isRepository: isRepository, git: git)
    }

    /// Whether the folder's work can be committed to a repository it is already in.
    private func isRepository(git: Git) throws -> Bool {
        try git.isInsideWorkTree(url) && !git.succeeds(["check-ignore", "--quiet", "."], in: url)
    }

    private func hasCommit(git: Git) -> Bool {
        git.succeeds(["rev-parse", "--verify", "--quiet", "HEAD"], in: url)
    }

    private func refuseRepositoriesInside(isRepository: Bool, git: Git) throws {
        let found: [String]
        if isRepository {
            found = try links(in: url, git: git) + repositoriesNotRecorded(in: url, git: git)
        } else {
            // Git looks through the folder as it would to commit it, but with
            // its own files kept elsewhere, so the folder stays as it is.
            let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("mantri-look-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: elsewhere) }
            try git.run(["init"], in: elsewhere)
            found = try repositoriesNotRecorded(
                in: url, git: git,
                as: ["--git-dir=\(elsewhere.appendingPathComponent(".git").path)", "--work-tree=\(url.path)"])
        }
        guard found.isEmpty else { throw Problem.holdsRepositories(path: path, repositories: Set(found).sorted()) }
    }

    /// Repositories that git has on record below `folder`, each as a link to
    /// one of its commits: submodules, and repositories added like a file.
    private func links(in folder: URL, git: Git) throws -> [String] {
        // "<mode> <object> <stage>\t<path>", with the mode 160000 for a link.
        try git.list(["ls-files", "--stage", "-z"], in: folder)
            .filter { $0.hasPrefix("160000 ") }
            .compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) }
    }

    /// Repositories below `folder` that git has no record of and no rule to ignore.
    ///
    /// Git's own search for files to add is used: it passes over ignored
    /// folders, does not go into a repository it finds or follow symbolic
    /// links, and names a repository, alone of all folders, with a slash.
    private func repositoriesNotRecorded(in folder: URL, git: Git, as options: [String] = []) throws -> [String] {
        try git.list(options + ["ls-files", "--others", "--exclude-standard", "-z"], in: folder)
            .filter { $0.hasSuffix("/") }
            .map { String($0.dropLast()) }
    }

    /// Folders of a task's copy with files in them that git does not offer
    /// to commit as files, because the folder is a repository of its own: one
    /// the King's repository links to, or one the task made. Named from the
    /// top of the copy.
    private func repositoriesWrittenIn(_ worktree: TaskWorktree, git: Git) throws -> [String] {
        func path(_ name: String) -> URL { worktree.root.appendingPathComponent(name) }
        let linked = try links(in: worktree.root, git: git).filter { link in
            Self.pathAndFoldersAbove(link).allSatisfy { Self.isFolder(path($0).path) == true } && Self.holdsFiles(path(link))
        }
        return try linked + repositoriesNotRecorded(in: worktree.root, git: git)
    }

    /// What is staged in a task's copy that would write into a repository of
    /// the King's, or take the place of a folder that is or holds one, as the
    /// King's folder is now. Named from the top, by the repository or by what
    /// would take its place.
    ///
    /// A folder whose files the King's repository has on record is an
    /// ordinary one to git, even with a repository in it.
    private func stagedOverRepositories(in worktree: TaskWorktree, git: Git) throws -> [String] {
        let top = try top(git: git)
        var known: [String: Bool] = [:]
        func isTheKingsRepository(_ path: String) throws -> Bool {
            if let answer = known[path] { return answer }
            let folder = top.appendingPathComponent(path).path
            let answer = try Self.isFolder(folder) == true && Self.isFolder(folder + "/.git") != nil
                && git.list(["ls-files", "--stage", "-z", "--", ":(top,literal)\(path)"], in: top)
                    .allSatisfy { $0.hasPrefix("160000 ") }
            known[path] = answer
            return answer
        }
        let links = try links(in: top, git: git)
        // "<status>", then "<path>", for each.
        let staged = try git.list(
            ["diff-index", "--cached", "--no-renames", "--ignore-submodules=none", "--name-status", "-z", "HEAD", "--"],
            in: worktree.root)
        return try stride(from: 0, to: staged.count - 1, by: 2).compactMap { index in
            let (status, path) = (staged[index], staged[index + 1])
            if let repository = try Self.pathAndFoldersAbove(path).first(where: isTheKingsRepository) { return repository }
            let takesThePlace = status != "D"
                && (links.contains { $0 == path || $0.hasPrefix(path + "/") }
                    || Self.holdsRepository(top.appendingPathComponent(path).path))
            return takesThePlace ? path : nil
        }
    }

    /// The folders `path` is in, outermost first, and then `path` itself.
    private static func pathAndFoldersAbove(_ path: String) -> [String] {
        let parts = path.split(separator: "/")
        return parts.indices.map { parts[...$0].joined(separator: "/") }
    }

    /// The top of the King's repository.
    func top(git: Git) throws -> URL {
        URL(fileURLWithPath: try git.run(["rev-parse", "--show-toplevel"], in: url))
    }

    /// Folders among those the copy ignores that have files in them and are
    /// repositories in the King's folder, and ignored files in place of a
    /// folder that is or holds one there. Being ignored, they are in no commit either.
    ///
    /// One that is a repository in the copy too was fetched there by a tool
    /// (a package a build needs, say), and goes with the other ignored files.
    private func repositoriesIgnored(writtenIn worktree: TaskWorktree, git: Git) throws -> [String] {
        let top = try top(git: git)
        let copied = Set(copiedFolders(in: worktree, git: git))
        func replacesARepository(_ path: String) -> Bool {
            !copied.contains(path) && Self.isFolder(worktree.root.appendingPathComponent(path).path) == false
                && Self.holdsRepository(top.appendingPathComponent(path).path)
        }
        let ignored = try Self.ignored(in: worktree.root, git: git)
        var found = ignored.filter { !$0.hasSuffix("/") && replacesARepository($0) }
        var waiting = ignored.filter { $0.hasSuffix("/") }.map { String($0.dropLast()) }
        while let path = waiting.popLast() {
            let (theirs, copy) = (top.appendingPathComponent(path).path, worktree.root.appendingPathComponent(path).path)
            // What the King's folder does not have holds no repository of the
            // King's, and the court's own copies are left as they are.
            guard !copied.contains(path), access(theirs, F_OK) == 0, access(copy + "/.git", F_OK) != 0 else { continue }
            if access(theirs + "/.git", F_OK) == 0 {
                if Self.holdsFiles(worktree.root.appendingPathComponent(path)) { found.append(path) }
            } else {
                waiting += Self.subfolders(of: copy).map { path + "/" + $0 }
                found += Self.subfolders(of: theirs).map { path + "/" + $0 }.filter(replacesARepository)
            }
        }
        return found
    }

    /// The folders directly in `path`. Links are not followed. Build output
    /// can be very large, so nothing is asked about each file on its own.
    private static func subfolders(of path: String) -> [String] {
        guard let directory = opendir(path) else { return [] }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            guard entry.pointee.d_type == DT_DIR else { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// Whether `path` is a folder and not a file or a link; `nil` when nothing is there.
    private static func isFolder(_ path: String) -> Bool? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT == S_IFDIR : nil
    }

    /// Whether `path` is a folder that is a repository or has one anywhere below it.
    private static func holdsRepository(_ path: String) -> Bool {
        isFolder(path) == true
            && (access(path + "/.git", F_OK) == 0 || subfolders(of: path).contains { holdsRepository(path + "/" + $0) })
    }

    /// Whether there is anything but folders in `folder`. Links are not followed.
    private static func holdsFiles(_ folder: URL) -> Bool {
        let fileManager = FileManager.default
        guard (try? fileManager.attributesOfItem(atPath: folder.path))?[.type] as? FileAttributeType == .typeDirectory else {
            return false
        }
        guard let contents = fileManager.enumerator(atPath: folder.path) else { return true }
        while contents.nextObject() != nil {
            if contents.fileAttributes?[.type] as? FileAttributeType != .typeDirectory { return true }
        }
        return false
    }

    // MARK: Handing back

    /// Records a finished task's work as one commit and brings it into the
    /// King's working folder.
    ///
    /// The merge is given up, and undone, if it does not go through cleanly:
    /// the King's folder is then exactly as it was and the work stays on its
    /// branch. A worktree whose work was brought in, or that changed
    /// nothing, is removed along with its branch, unless it holds files that
    /// could not be committed (`Landing.leftInCopy`). Without `removing`
    /// that is left for the caller to do, with `remove`.
    func land(_ worktree: TaskWorktree, message: String, git: Git, removing: Bool = true) throws -> Landing {
        let left = try commitWork(of: worktree, message: message, git: git)
        let landing = try bringIn(worktree, git: git)
        guard left.isEmpty else {
            return .leftInCopy(folders: left.map { Self.name($0, in: worktree) }, rest: landing)
        }
        if removing, landing.removesCopy { remove(worktree, git: git) }
        return landing
    }

    /// Records a finished task's work as one commit on its branch, as
    /// `land` does, but leaves it there: the King's folder is not touched,
    /// and the copy is kept. It is `held`, unless the task changed nothing.
    ///
    /// `again` is for a task that handed its work back while the app was at
    /// work on it before: work already in the King's folder is told as
    /// brought in, and a copy that is gone is `CopyGone`, as for `landAgain`.
    func hold(_ worktree: TaskWorktree, message: String, git: Git, again: Bool = false) throws -> Landing {
        if again {
            if let commit = try alreadyBroughtIn(worktree, git: git) {
                return .landed(commit: commit, onto: try checkedOut(git: git))
            }
            guard FileManager.default.fileExists(atPath: worktree.root.path) else {
                let kept =
                    branchExists(worktree, git: git)
                    && (try? ownCommits(of: worktree, besidesOtherBranches: false, git: git))?.isEmpty == false
                throw CopyGone(worktree: worktree, branchKept: kept)
            }
        }
        let left = try commitWork(of: worktree, message: message, git: git)
        // The held work it was built on is not this task's: on its own, that is no change.
        let own = try ownCommits(of: worktree, besidesOtherBranches: worktree.startedFrom == nil, besides: worktree.builtOn, git: git)
        let held: Landing = own.isEmpty ? .unchanged : .held(commit: try git.run(["rev-parse", "--short", worktree.branch], in: url))
        return left.isEmpty ? held : .leftInCopy(folders: left.map { Self.name($0, in: worktree) }, rest: held)
    }

    /// What the task's own commits change, file by file, against what it
    /// started from. Renames are told as a file removed and a file added.
    ///
    /// A task built on held work is told with that work, as merging it would
    /// bring both: against where the held work and the King's folder part.
    func changes(of worktree: TaskWorktree, git: Git) throws -> [ChangedFile] {
        try changes(from: changeBase(of: worktree, git: git), to: worktree.branch, git: git)
    }

    /// Where what held work changes is told from: what the task started
    /// from, or for work built on held work, where it and the King's folder part.
    private func changeBase(of worktree: TaskWorktree, git: Git) throws -> String {
        let start = worktree.builtOn == nil ? worktree.startedFrom?.commit : nil
        return try start ?? git.run(["merge-base", "HEAD", worktree.branch], in: url)
    }

    /// The options every diff of a task's work is read with. Only git's own
    /// diff runs: no outside diff program and no conversion the King's
    /// settings name, and paths are always from the top of the repository.
    /// A moved submodule is told as its two commits, under its own
    /// "diff --git" line, whatever the King's `diff.submodule` says: told
    /// another way it would have no such line, and git would read inside it.
    private static let diffOptions = [
        "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", "--no-relative", "--submodule=short",
    ]

    /// From `base` to `tip`, or with no `tip` to the files in `folder` as they
    /// are now: those git knows of, not the new ones it has not been told of.
    private func changes(from base: String, to tip: String?, in folder: URL? = nil, git: Git) throws -> [ChangedFile] {
        let range = [base] + (tip.map { [$0] } ?? []) + ["--"]
        let deleted = Set(try git.list(["diff", "--name-only", "--diff-filter=D", "-z"] + Self.diffOptions + range, in: folder ?? url))
        // "<added>\t<removed>\t<path>" for each, with "-" for both for a file not counted in lines.
        return try git.list(["diff", "--numstat", "-z"] + Self.diffOptions + range, in: folder ?? url).compactMap { entry in
            let parts = entry.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            let path = String(parts[2])
            return ChangedFile(path: path, added: Int(parts[0]), removed: Int(parts[1]), deleted: deleted.contains(path))
        }
    }

    /// What a task's own commits changed, file by file, once its work is
    /// merged or kept: against the held work it was built on, or what it
    /// started from. Empty for a task recorded before its start was.
    func delivered(_ worktree: TaskWorktree, git: Git) throws -> [ChangedFile] {
        guard let base = worktree.builtOn ?? worktree.startedFrom?.commit else { return [] }
        return try changes(from: base, to: worktree.branch, git: git)
    }

    /// What held work changes, line by line, against what `changes(of:)`
    /// counts it from: what merging it would bring into the King's folder.
    /// Git only reads here; nothing the task wrote is run (`diffOptions`).
    ///
    /// Files are shown whole, in `changes(of:)`'s order, while they fit in
    /// `lineLimit` changed lines and `fileLimit` files, and in `byteLimit`
    /// bytes, none over `fileByteLimit` on its own: a line can be of any
    /// length. The rest are named without their lines, and `isCut` says so. A
    /// file git does not tell in lines is named as such.
    func heldChanges(
        of worktree: TaskWorktree, git: Git, lineLimit: Int = 20_000, fileLimit: Int = 300,
        byteLimit: Int = 2_000_000, fileByteLimit: Int = 256_000
    ) throws -> (files: [FileChanges], isCut: Bool) {
        let limits = ChangeLimits(lines: lineLimit, files: fileLimit, bytes: byteLimit, fileBytes: fileByteLimit)
        let read = try heldLineChanges(of: worktree, git: git, limits: limits)
        return (read.files, read.isCut)
    }

    /// `heldChanges`, with each file's lines added and removed.
    func heldLineChanges(of worktree: TaskWorktree, git: Git, limits: ChangeLimits = ChangeLimits()) throws -> LineChanges {
        try lineChanges(from: try changeBase(of: worktree, git: git), to: worktree.branch, git: git, limits: limits)
    }

    /// How much of a task's changes is shown, line by line: see `heldChanges`.
    struct ChangeLimits: Sendable {
        var lines = 20_000
        var files = 300
        var bytes = 2_000_000
        var fileBytes = 256_000
    }

    /// A task's changes: each file counted, and each told line by line as far as the limits let it.
    struct LineChanges: Sendable, Equatable {
        var counts: [ChangedFile]
        var files: [FileChanges]
        var isCut: Bool
    }

    /// What a task has written in its own copy so far, against what
    /// `changes(of:)` counts its work from: what it committed and what it
    /// has not, and the new files git has not been told of, each told as
    /// added whole. The court's own housekeeping, folders that are
    /// repositories of their own, and copied dependencies are left out, as
    /// they are from the commit made of its work.
    ///
    /// Git only reads (`diffOptions`) and takes no lock it can do without,
    /// and a new file is read, never run; a link is told by where it points,
    /// and not followed.
    func changesSoFar(of worktree: TaskWorktree, git: Git, limits: ChangeLimits = ChangeLimits()) throws -> LineChanges {
        let git = git.withoutOptionalLocks()
        let leftOut = try copiedFoldersNoLongerIgnored(in: worktree, git: git).map { ":(top,exclude,literal)\($0)" }
        let new = try git.list(["ls-files", "--others", "--exclude-standard", "-z", "--", ":/"] + leftOut, in: worktree.root)
            // A folder named with a slash is a repository of its own: git does not look into it, and nor does the commit.
            .filter { !$0.hasSuffix("/") && !$0.hasPrefix(".claude/") && !$0.contains("/.claude/") }
        return try lineChanges(
            from: try changeBase(of: worktree, git: git), to: nil, in: worktree.root, newFiles: new, git: git, limits: limits)
    }

    /// What a task's work changed once it was merged or kept: from `base`,
    /// what its copy was made from, to `commit`, the tip of its branch as it
    /// was delivered. Both are read in the King's repository. Git only reads.
    func deliveredChanges(from base: String, to commit: String, git: Git, limits: ChangeLimits = ChangeLimits()) throws -> LineChanges {
        try lineChanges(from: base, to: commit, git: git, limits: limits)
    }

    /// Each file changed from `base` to `tip` (or with no `tip`, to the files
    /// in `folder` as they are, with `newFiles` added whole), counted, and
    /// told line by line while they fit the limits: in `limits.lines` changed
    /// lines and `limits.files` files, and in `limits.bytes` bytes, none over
    /// `limits.fileBytes` on its own. The rest are named without their lines,
    /// and `isCut` says so. A file git does not tell in lines is named as such.
    private func lineChanges(
        from base: String, to tip: String?, in folder: URL? = nil, newFiles: [String] = [], git: Git, limits: ChangeLimits
    ) throws -> LineChanges {
        let folder = folder ?? url
        let known = try changes(from: base, to: tip, in: folder, git: git)
        let knownPaths = Set(known.map(\.path))
        let isNew = Set(newFiles)
        var newPatches: [String: String] = [:]
        var newCounts: [ChangedFile] = []
        var binary = Set<String>()
        for (index, path) in newFiles.enumerated() where !knownPaths.contains(path) {
            guard index < limits.files, let read = Self.newFile(path, in: folder, byteLimit: limits.fileBytes) else {
                newCounts.append(ChangedFile(path: path, added: nil, removed: nil))
                continue
            }
            newCounts.append(ChangedFile(path: path, added: read.lines == nil ? nil : read.added, removed: read.lines == nil ? nil : 0))
            if let lines = read.lines { newPatches[path] = lines } else { binary.insert(path) }
        }
        let files = newCounts.isEmpty ? known : (known + newCounts).sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        var budget = limits.lines
        var shown: [String] = []
        var isCut = false
        for (index, file) in files.enumerated() {
            guard let added = file.added, let removed = file.removed else {
                if isNew.contains(file.path), !binary.contains(file.path) { isCut = true }
                continue
            }
            if index < limits.files, added + removed <= budget {
                budget -= added + removed
                shown.append(file.path)
            } else {
                isCut = true
            }
        }
        var patches: [String: String] = [:]
        let shownKnown = shown.filter(knownPaths.contains)
        if !shownKnown.isEmpty {
            // Every file is asked for, those not told in lines too, unless some are left out.
            let every = shownKnown.count == known.filter { $0.added != nil }.count
            let asked = every ? known.map(\.path) : shownKnown
            let paths = every ? [] : shownKnown.map { ":(top,literal)\($0)" }
            let patch = try git.output(
                of: ["diff", "-U3"] + Self.diffOptions + [base] + (tip.map { [$0] } ?? []) + ["--"] + paths, in: folder)
            let parts = Self.filePatches(patch)
            // Git tells the files in the same order as it counted them.
            guard parts.count == asked.count else {
                throw Git.Failure(command: "diff", output: "it told \(parts.count) files where \(asked.count) were asked for")
            }
            patches = Dictionary(zip(asked, parts), uniquingKeysWith: { first, _ in first })
        }
        for path in shown where !knownPaths.contains(path) { patches[path] = newPatches[path] }
        var bytes = limits.bytes
        for path in shown {
            let size = patches[path]?.utf8.count ?? 0
            if size <= limits.fileBytes, size <= bytes {
                bytes -= size
            } else {
                patches[path] = nil
                isCut = true
            }
        }
        let told = files.map { file in
            file.added == nil && (binary.contains(file.path) || !isNew.contains(file.path))
                ? FileChanges(path: file.path, lines: nil, isBinary: true)
                : FileChanges(path: file.path, lines: patches[file.path])
        }
        return LineChanges(counts: files, files: told, isCut: isCut)
    }

    /// A new file in a task's copy, as git would tell it added whole: its
    /// lines, each marked added, from "@@" on, and how many there are. A file
    /// with a NUL byte near its start is not told in lines (`lines` is nil),
    /// as git would not. A link is told by where it points. `nil` when it
    /// cannot be read, or is over `byteLimit`.
    static func newFile(_ path: String, in top: URL, byteLimit: Int) -> (added: Int, lines: String?)? {
        let file = top.appendingPathComponent(path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        let data: Data
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path) else { return nil }
            data = Data(target.utf8)
        } else {
            guard attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.size] as? Int ?? .max) <= byteLimit,
                let read = try? Data(contentsOf: file)
            else { return nil }
            data = read
        }
        if data.prefix(8000).contains(0) { return (0, nil) }
        let text = String(decoding: data, as: UTF8.self)
        if text.isEmpty { return (0, "") }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let endsInNewline = lines.last == ""
        if endsInNewline { lines.removeLast() }
        let head = lines.count == 1 ? "@@ -0,0 +1 @@" : "@@ -0,0 +1,\(lines.count) @@"
        let body = [head] + lines.map { "+" + $0 } + (endsInNewline ? [] : ["\\ No newline at end of file"])
        return (lines.count, body.joined(separator: "\n"))
    }

    /// Each file's part of a unified diff, from its first "@@" on. A file
    /// with no lines changed (only its mode, say) has an empty part.
    ///
    /// A file that became a link, or a link that became a file, is told by
    /// git as two in a row under the same "diff --git" line, one removed and
    /// one added, but counted once: its part holds both.
    static func filePatches(_ patch: String) -> [String] {
        // Each file's blocks, each block the lines under one "diff --git" line.
        var parts: [[[Substring]]] = []
        var header: Substring?
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                if line == header {
                    parts[parts.count - 1].append([])
                } else {
                    parts.append([[]])
                }
                header = line
            } else if !parts.isEmpty {
                parts[parts.count - 1][parts[parts.count - 1].count - 1].append(line)
            }
        }
        return parts.map { blocks in
            blocks.compactMap { lines -> String? in
                guard let first = lines.firstIndex(where: { $0.hasPrefix("@@") }) else { return nil }
                var hunks = lines[first...]
                while hunks.last?.isEmpty == true { hunks = hunks.dropLast() }
                return hunks.joined(separator: "\n")
            }.joined(separator: "\n")
        }
    }

    /// Commits whatever the task wrote in its copy that a commit can hold.
    /// Returns the folders, from the top of the copy, that it wrote in and
    /// that a commit cannot hold, because each is or holds a repository.
    private func commitWork(of worktree: TaskWorktree, message: String, git: Git) throws -> [String] {
        let written = try repositoriesWrittenIn(worktree, git: git)
        let ignored = try repositoriesIgnored(writtenIn: worktree, git: git)
        // Git passes over files in the folder of a link by itself. One with a
        // repository in it is left out by name: git would go into it, refuse
        // it if it has no commit, or record a commit that only this copy has.
        // So are copied dependencies that the task stopped ignoring.
        let leftOut = try (written
            .filter { FileManager.default.fileExists(atPath: worktree.root.appendingPathComponent($0 + "/.git").path) }
            + copiedFoldersNoLongerIgnored(in: worktree, git: git))
            .map { ":(top,exclude,literal)\($0)" }
        try git.run(["add", "-A"] + (leftOut.isEmpty ? [] : ["--", "."] + leftOut), in: worktree.root)
        let held = Set(try stagedOverRepositories(in: worktree, git: git))
        if !held.isEmpty {
            try git.run(["reset", "--quiet", "HEAD", "--"] + held.map { ":(top,literal)\($0)" }, in: worktree.root)
        }
        if !git.succeeds(["diff-index", "--cached", "--quiet", "HEAD", "--"], in: worktree.root) {
            try git.run(identity(git, in: worktree.root) + ["commit", "-m", message], in: worktree.root)
        }
        let apart = held.union(written).union(ignored)
        return apart.filter { !Self.pathAndFoldersAbove($0).dropLast().contains(where: apart.contains) }.sorted()
    }

    /// The task's copy is gone and its work is not in the King's folder.
    struct CopyGone: Error, CustomStringConvertible, Equatable {
        var worktree: TaskWorktree
        /// The task's branch is still there, with commits of its own.
        var branchKept: Bool

        var description: String {
            "The task's folder, \(worktree.root.path), was gone and its work is not in the King's working folder, so "
                + "nothing could be brought in."
                + (branchKept ? " What it had committed is on branch \(worktree.branch)." : "")
        }
    }

    /// `land`, for a task that handed its work back while the app was at
    /// work on it before, and was killed part way through. Git did what it
    /// did then; this goes on from there. Its copy is never removed here:
    /// see `land`'s `removing`.
    ///
    /// Work that is already in the King's folder is not brought in again, or
    /// taken for no change: it is told as brought in, as it was. Otherwise
    /// it is brought in as `land` does. A copy that is gone with its work
    /// not in the King's folder is `CopyGone`.
    func landAgain(_ worktree: TaskWorktree, message: String, git: Git) throws -> Landing {
        if let commit = try alreadyBroughtIn(worktree, git: git) {
            return .landed(commit: commit, onto: try checkedOut(git: git))
        }
        guard FileManager.default.fileExists(atPath: worktree.root.path) else {
            let kept =
                branchExists(worktree, git: git)
                && (try? ownCommits(of: worktree, besidesOtherBranches: false, git: git))?.isEmpty == false
            throw CopyGone(worktree: worktree, branchKept: kept)
        }
        return try land(worktree, message: message, git: git, removing: false)
    }

    /// The tip of the task's branch, shortened, if the branch has commits
    /// of the task's own and is wholly in what is checked out in the King's
    /// folder: the work was brought in. Only the court commits to the
    /// branch, and only just before it is brought in, so the copy holds
    /// nothing since that is not in the King's folder too.
    ///
    /// Not known for a task recorded before its start was.
    private func alreadyBroughtIn(_ worktree: TaskWorktree, git: Git) throws -> String? {
        guard let start = worktree.startedFrom, branchExists(worktree, git: git) else { return nil }
        let own = try git.run(["rev-list", "--max-count=1", worktree.branch, "--not", start.commit], in: url)
        guard !own.isEmpty, git.succeeds(["merge-base", "--is-ancestor", worktree.branch, "HEAD"], in: url) else { return nil }
        return try git.run(["rev-parse", "--short", worktree.branch], in: url)
    }

    /// Whether what is checked out in the King's folder holds `commit`.
    func holds(_ commit: String, git: Git) -> Bool {
        git.succeeds(["merge-base", "--is-ancestor", commit, "HEAD"], in: url)
    }

    private func branchExists(_ worktree: TaskWorktree, git: Git) -> Bool {
        git.succeeds(["rev-parse", "--verify", "--quiet", "refs/heads/\(worktree.branch)"], in: url)
    }

    /// What is checked out in the King's folder now.
    private func checkedOut(git: Git) throws -> CheckedOut {
        let commit = try git.run(["rev-parse", "HEAD"], in: url)
        if let folder = gitFolder(git: git) {
            func state(_ name: String) -> String? {
                (try? String(contentsOfFile: folder + "/" + name, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let name = state("rebase-merge/head-name") ?? state("rebase-apply/head-name") {
                return CheckedOut(commit: commit, ref: name, operation: "rebase")
            }
            if state("BISECT_LOG") != nil {
                let ref = state("BISECT_START").map { "refs/heads/\($0)" }
                    .flatMap { git.succeeds(["show-ref", "--verify", "--quiet", $0], in: url) ? $0 : nil }
                return CheckedOut(commit: commit, ref: ref, operation: "bisect")
            }
        }
        return CheckedOut(commit: commit, ref: try? git.run(["symbolic-ref", "--quiet", "HEAD"], in: url))
    }

    /// Merges what is committed on the task's branch into the King's folder.
    ///
    /// That is done only when the King is in the middle of nothing, what was
    /// checked out when the task began still is, and it still holds the
    /// commit the task began from. In any other case a merge could bring
    /// along commits that are not the task's, so the work is kept aside.
    private func bringIn(_ worktree: TaskWorktree, git: Git) throws -> Landing {
        let own = try ownCommits(of: worktree, besidesOtherBranches: worktree.startedFrom == nil, git: git)
        guard !own.isEmpty else { return .unchanged }
        let commit = try git.run(["rev-parse", "--short", worktree.branch], in: url)
        let target = try checkedOut(git: git)
        let start = worktree.startedFrom
        let operation = operationInProgress(git: git)
        var causes: [String] = []
        if let operation { causes.append("\(operation) is in progress there, and was left exactly as it is") }
        if let start {
            if start.operation != nil {
                causes.append("the task started in \(start.description)")
            } else if operation == nil, start.branch != target.branch {
                causes.append("the task started from \(start.description), and \(target.description) is checked out there now")
            } else if operation == nil, !git.succeeds(["merge-base", "--is-ancestor", start.commit, "HEAD"], in: url) {
                causes.append("what is checked out there no longer holds commit \(start.commit.prefix(7)), which the task started from")
            }
        }
        if !causes.isEmpty {
            let steps = [operation.map { _ in "finish what is in progress" }, (start ?? target).branch.map { "check out branch \($0)" }]
                .compactMap { $0 }
            return .kept(
                commit: commit,
                reason: causes.joined(separator: "; ") + "; to bring in only the task's own work, "
                    + (steps.isEmpty ? "" : steps.joined(separator: ", ") + ", then ")
                    + "run: git cherry-pick \(own.joined(separator: " "))")
        }
        // Git refuses to make a merge commit beside staged changes, whatever
        // they touch, and puts the folder back together after trying. So it
        // is not asked to, and what is staged stays exactly as it is.
        let staged = try git.list(["diff-index", "--cached", "--name-only", "-z", "HEAD", "--"], in: url)
        if !staged.isEmpty, needsMergeCommit(worktree.branch, git: git) {
            return .kept(
                commit: commit,
                reason: "changes that are not committed are staged there, to \(Self.examples(of: staged)), and git merges "
                    + "nothing beside staged changes; commit or unstage them, then bring this work in: "
                    + "with \(target.description) checked out, run: git merge \(worktree.branch)")
        }
        do {
            try git.run(identity(git, in: url) + ["merge", "--no-edit", worktree.branch], in: url)
        } catch let failure as Git.Failure {
            // Only this merge is undone. One the King began since the check
            // above made git refuse this one, and is the King's to finish.
            let tip = try? git.run(["rev-parse", "--verify", "--quiet", worktree.branch], in: url)
            if let tip, tip == (try? git.run(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: url)) {
                _ = try? git.run(["merge", "--abort"], in: url)
            }
            return .kept(commit: commit, reason: Self.mergeFailure(from: failure.output))
        }
        return .landed(commit: commit, onto: target)
    }

    /// Whether bringing `branch` in takes a commit of its own, and not only a step forward.
    private func needsMergeCommit(_ branch: String, git: Git) -> Bool {
        !git.succeeds(["merge-base", "--is-ancestor", "HEAD", branch], in: url)
            || (try? git.run(["config", "--type=bool", "--get", "merge.ff"], in: url)) == "false"
    }

    /// What the King has begun with git in the working folder and not
    /// finished, if anything. Work merged into the middle of it would be
    /// mixed up with it or lost with it.
    private func operationInProgress(git: Git) -> String? {
        guard let path = gitFolder(git: git) else { return nil }
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + name) }
        func points(_ name: String) -> Bool { git.succeeds(["rev-parse", "--verify", "--quiet", name], in: url) }

        if points("MERGE_HEAD") { return "a merge" }
        // Before the cherry-pick: a rebase that stopped on a clash is in the middle of one.
        if has("rebase-merge") || has("rebase-apply") { return "a rebase" }
        if points("CHERRY_PICK_HEAD") { return "a cherry-pick" }
        if points("REVERT_HEAD") { return "a revert" }
        // Between two commits of a series there is only the list of what is left.
        if has("sequencer/todo") { return "a cherry-pick or revert of several commits" }
        if has("BISECT_LOG") { return "a bisect" }
        return nil
    }

    /// Where git keeps what it has begun in the working folder: beside `HEAD`,
    /// which for a folder that is itself a worktree is not in the repository's `.git`.
    private func gitFolder(git: Git) -> String? {
        try? git.run(["rev-parse", "--absolute-git-dir"], in: url)
    }

    /// The commits on the task's branch that are the task's own, oldest
    /// first: not the one it was given to start from, nor any in the King's
    /// folder or, if so asked, on another branch.
    private func ownCommits(
        of worktree: TaskWorktree, besidesOtherBranches: Bool, besides other: String? = nil, git: Git
    ) throws -> [String] {
        try git.run(
            ["rev-list", "--reverse", "--abbrev-commit", worktree.branch, "--not", "HEAD"]
                + (worktree.startedFrom.map { [$0.commit] } ?? []) + (other.map { [$0] } ?? [])
                + (besidesOtherBranches ? ["--exclude=\(worktree.branch)", "--branches"] : []),
            in: url
        ).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// `path`, given from the top of the worktree, as the persona's folder sees it.
    private static func name(_ path: String, in worktree: TaskWorktree) -> String {
        let below = worktree.url.path.dropFirst(worktree.root.path.count).drop { $0 == "/" }
        return !below.isEmpty && path.hasPrefix(below + "/") ? String(path.dropFirst(below.count + 1)) : path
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
    ///
    /// Installed dependencies the court copied there are not named.
    func filesLeftOut(of worktree: TaskWorktree, git: Git) -> [String] {
        let below = worktree.url.path.dropFirst(worktree.root.path.count).drop { $0 == "/" }
        let prefix = below.isEmpty ? "" : below + "/"
        let listing =
            (try? git.run(
                // Git is not sent into a repository the persona may have written.
                ["status", "--porcelain", "-z", "--ignored", "--ignore-submodules=all", "--", prefix.isEmpty ? "." : String(below)],
                in: worktree.root))
            ?? ""
        let copied = copiedFolders(in: worktree, git: git).map { $0 + "/" }
        return listing.split(separator: "\0")
            .filter { $0.hasPrefix("!! ") }
            .map { String($0.dropFirst(3)) }
            .flatMap { name -> [String] in
                guard name.hasSuffix("/"), copied.contains(where: { $0.hasPrefix(name) }) else { return [name] }
                // It is a copied folder, or one that holds it: what else is in there is named.
                let inside = (try? Self.ignored(in: worktree.root, below: [name], git: git)) ?? []
                return inside.filter { item in !copied.contains { ($0.hasPrefix(item) && item.hasSuffix("/")) || item.hasPrefix($0) } }
            }
            .map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 }
            // The session's own housekeeping is not the task's work.
            .filter { !$0.hasPrefix(".claude/") }
    }

    /// Takes a task's worktree and its branch away. The branch goes only if
    /// everything the task put on it is on another branch or in the King's
    /// folder, so this never loses work.
    func remove(_ worktree: TaskWorktree, git: Git) {
        removeCopiedFolders(from: worktree, git: git)
        _ = try? git.run(["worktree", "remove", "--force", worktree.root.path], in: url)
        if (try? ownCommits(of: worktree, besidesOtherBranches: true, git: git))?.isEmpty == true {
            _ = try? git.run(["branch", "-D", worktree.branch], in: url)
        }
    }

    /// `remove`, for a copy whose work is in and whose removal the app may
    /// have been killed in the middle of: what is left of it goes, and its
    /// branch as `remove` says. Git will not remove a copy that has lost
    /// its own `.git` file, so such a copy is deleted here first.
    ///
    /// Only for a copy whose work is known to be in the King's folder.
    func removeWhatIsLeft(of worktree: TaskWorktree, git: Git) {
        if FileManager.default.fileExists(atPath: worktree.root.path),
            !git.succeeds(["worktree", "remove", "--force", worktree.root.path], in: url)
        {
            try? FileManager.default.removeItem(at: worktree.root)
        }
        remove(worktree, git: git)
    }

    /// Takes away a copy no task has worked in, whole or half made, without
    /// waiting for its files to be deleted: in a large folder that takes long.
    func abandon(_ root: URL, branch: String, git: Git) {
        Self.deleteInBackground([root])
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
        removeCopiedFolders(from: worktree, git: git)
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

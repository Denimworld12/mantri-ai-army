import Foundation

/// The first commit of a working folder that has none, which the court
/// makes itself because a task's worktree needs a commit to start from.
extension Workspace {
    /// What is told of the first commit as it is made.
    enum FirstCommitNews: Sendable, Equatable {
        /// It is about to be made, which takes a while in a large folder.
        case began(makingRepository: Bool)
        /// It is made. `leftOut` names what the court kept out of it.
        case made(madeRepository: Bool, leftOut: [String])
    }

    /// What the court keeps out of a first commit, as git's ignore patterns:
    /// files that are commonly secret, then folders that are made again from
    /// the rest. Kept short: only names that hardly ever mean anything else.
    static let firstCommitExclusions = [
        ".env", ".env.*", "!.env*.example", "!.env*.sample", "!.env*.template",
        "*.pem", "*.key", "*.p8", "*.p12", "*.pfx", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519",
        "node_modules", ".venv", "venv", "__pycache__", ".build", "DerivedData",
    ]

    private static let exclusionsHeading = "# Left out by MANTRI AI Army when it made this repository's first commit."

    /// Makes the folder a repository if `makingRepository`, and commits what
    /// is in it but for `firstCommitExclusions`.
    ///
    /// Those are written to the repository's own `info/exclude`, so nothing
    /// is added to the King's files, and later commits leave them out too. A
    /// `.gitignore` of the King's has the last word over it.
    ///
    /// Can be called off through `stop` at any point. What is there then is
    /// a repository without a commit, or half of one, and either is where
    /// the next call starts from.
    func makeFirstCommit(
        makingRepository: Bool, git: Git, stop: GitStop?, tell: (FirstCommitNews) -> Void
    ) throws {
        let stoppable = git.stoppable(by: stop)
        tell(.began(makingRepository: makingRepository))
        do {
            if makingRepository { try stoppable.run(["init"], in: url) }
            try excludeFromFirstCommit(git: stoppable)
            try stoppable.run(["add", "-A", "."], in: url)
            try stoppable.run(
                identity(stoppable, in: url) + ["commit", "--allow-empty", "-m", "The working folder as the court found it"],
                in: url)
        } catch let stopped as GitStop.Stopped {
            if let start = stopped.commandStart { removeLocks(since: start, git: git) }
            throw stopped
        }
        // Asked even if a stop came just now: the commit is there, so this is the one time to tell of it.
        tell(.made(madeRepository: makingRepository, leftOut: leftOutOfFirstCommit(git: git)))
    }

    private func excludeFromFirstCommit(git: Git) throws {
        let file = URL(
            fileURLWithPath: try git.run(["rev-parse", "--git-path", "info/exclude"], in: url), relativeTo: url)
        let present = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
        if present.range(of: Data(Self.exclusionsHeading.utf8)) == nil {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Put first, because the last pattern that matches decides: rules the King has there win.
            let rules = ([Self.exclusionsHeading] + Self.firstCommitExclusions).joined(separator: "\n") + "\n\n"
            try (Data(rules.utf8) + present).write(to: file, options: .atomic)
        }
        // Ignore rules do not touch what the King had already staged.
        let staged = try git.run(["ls-files", "-z", "--cached", "--ignored"] + Self.exclusionArguments, in: url)
            .split(separator: "\0").map(String.init)
        for start in stride(from: 0, to: staged.count, by: 500) {
            let some = staged[start..<min(start + 500, staged.count)]
            try git.run(["--literal-pathspecs", "rm", "--cached", "--force", "--quiet", "--"] + some, in: url)
        }
    }

    private static var exclusionArguments: [String] {
        firstCommitExclusions.flatMap { ["-x", $0] }
    }

    /// What the court's patterns kept out, files before folders. A folder is named once, not file by file.
    private func leftOutOfFirstCommit(git: Git) -> [String] {
        let listing =
            (try? git.run(
                ["ls-files", "-z", "--others", "--ignored", "--directory"] + Self.exclusionArguments, in: url)) ?? ""
        let names = listing.split(separator: "\0").map(String.init).sorted()
        // Git also lists a folder for holding nothing but such files, right before them.
        let matched = names.indices
            .filter { !(names[$0].hasSuffix("/") && $0 + 1 < names.count && names[$0 + 1].hasPrefix(names[$0])) }
            .map { names[$0] }
        return matched.filter { !$0.hasSuffix("/") } + matched.filter { $0.hasSuffix("/") }.map { String($0.dropLast()) }
    }

    /// Takes away lock files a command that had to be killed left behind.
    /// Git holds its locks from start to end, so one made since the command
    /// started is that command's; an older one is another process's.
    private func removeLocks(since start: Date, git: Git) {
        // Asked for by name first: git does not see a repository that is only half made.
        var gitFolder = url.appendingPathComponent(".git")
        var isFolder: ObjCBool = false
        if !FileManager.default.fileExists(atPath: gitFolder.path, isDirectory: &isFolder) || !isFolder.boolValue {
            guard let path = try? git.run(["rev-parse", "--absolute-git-dir"], in: url) else { return }
            gitFolder = URL(fileURLWithPath: path)
        }
        guard let files = FileManager.default.enumerator(at: gitFolder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for case let file as URL in files {
            if file.lastPathComponent == "objects" {
                files.skipDescendants()
            } else if file.pathExtension == "lock",
                let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, made >= start
            {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

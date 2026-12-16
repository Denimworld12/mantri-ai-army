import Foundation

/// The first commit of a working folder that has none, which the court
/// makes itself because a task's worktree needs a commit to start from.
extension Workspace {
    /// What is told of the first use of a working folder as it goes on.
    enum FirstCommitNews: Sendable, Equatable {
        /// The commit is about to be made, which takes a while in a large folder.
        case began(makingRepository: Bool)
        /// It is made. `leftOut` names what the court kept out of it.
        case made(madeRepository: Bool, leftOut: [String])
        /// The task's copy of the folder is about to be made, which takes a while too.
        case copying
    }

    private static let generatedFolders = ["node_modules", ".venv", "venv", "__pycache__", ".build", "DerivedData"]

    /// What the court keeps out of a first commit by name, as git's ignore
    /// patterns: files that are commonly secret, then folders that are made
    /// again from the rest. Kept short: only names that hardly ever mean
    /// anything else. A `.key` file may be a Keynote presentation, so those
    /// are told apart by what is in them; see `excludeFromFirstCommit`.
    static let firstCommitExclusions = [
        ".env", ".env.*", "!.env*.example", "!.env*.sample", "!.env*.template",
        "*.pem", "*.p8", "*.p12", "*.pfx", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519",
    ] + generatedFolders

    private static let exclusionsHeading = "# Left out by MANTRI AI Army when it made this repository's first commit."

    /// How a key in a text file begins.
    private static let keyHeader = "-----BEGIN"

    /// Makes the folder a repository if `makingRepository`, and commits what
    /// is in it but for `firstCommitExclusions` and key files.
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
        try stop?.check()
        tell(.began(makingRepository: makingRepository))
        let leftOut: [String]
        do {
            if makingRepository { try stoppable.run(["init"], in: url) }
            let (exclusions, unstagedAbove) = try excludeFromFirstCommit(git: stoppable)
            try stoppable.run(["add", "-A", "."], in: url)
            // Asked before the commit, so that once it is there it can be told of whatever happens.
            leftOut = try leftOutOfFirstCommit(exclusions, unstagedAbove: unstagedAbove, git: stoppable)
            try stoppable.run(
                identity(stoppable, in: url) + ["commit", "--allow-empty", "-m", "The working folder as the court found it"],
                in: url)
        } catch let stopped as GitStop.Stopped {
            if let start = stopped.commandStart { removeLocks(since: start, git: git) }
            throw stopped
        }
        tell(.made(madeRepository: makingRepository, leftOut: leftOut))
    }

    /// Writes the rules, and unstages what they match anywhere in the
    /// repository, because the commit takes in all that is staged. Returns
    /// the rules, and what was unstaged above the working folder.
    private func excludeFromFirstCommit(git: Git) throws -> (exclusions: [String], unstagedAbove: [String]) {
        let file = URL(
            fileURLWithPath: try git.run(["rev-parse", "--git-path", "info/exclude"], in: url), relativeTo: url)
        let present = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
        let presentLines = Set(String(decoding: present, as: UTF8.self).split(separator: "\n").map(String.init))
        let keys = try keyRules(git: git)
        let missing =
            (presentLines.contains(Self.exclusionsHeading) ? [] : [Self.exclusionsHeading] + Self.firstCommitExclusions)
            + keys.filter { !presentLines.contains($0) }
        if !missing.isEmpty {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Put first, because the last pattern that matches decides: rules the King has there win.
            try (Data((missing.joined(separator: "\n") + "\n\n").utf8) + present).write(to: file, options: .atomic)
        }

        // Ignore rules do not touch what the King had already staged. What
        // matches the court's rules goes, unless the King's own un-ignore it.
        let exclusions = Self.firstCommitExclusions + keys
        let ignored = Set(try paths(["ls-files", "-z", "--cached", "--ignored", "--exclude-standard", "--", ":/"], git: git))
        let staged = try paths(
            ["ls-files", "-z", "--cached", "--ignored"] + Self.arguments(for: exclusions) + ["--", ":/"], git: git
        ).filter(ignored.contains)
        for start in stride(from: 0, to: staged.count, by: 500) {
            let some = staged[start..<min(start + 500, staged.count)]
            try git.run(["--literal-pathspecs", "rm", "--cached", "--force", "--quiet", "--"] + some, in: url)
        }
        return (exclusions, staged.filter { $0.hasPrefix("../") })
    }

    /// A rule for each `.key` file that is a key and not a Keynote
    /// presentation, by its own path from the top of the repository.
    private func keyRules(git: Git) throws -> [String] {
        let prefix = try git.run(["rev-parse", "--show-prefix"], in: url)
        let here = try paths(
            ["ls-files", "-z", "--cached", "--others"] + Self.arguments(for: Self.firstCommitExclusions)
                + ["--", ":(icase)*.key"], git: git
        ).filter { beginsAsKey(url.appendingPathComponent($0)) }.map { prefix + $0 }
        // What is staged is asked of the index: the commit takes it from there, not from the folder.
        var staged: [String] = []
        do {
            staged = try paths(
                ["grep", "--cached", "--full-name", "--no-color", "-l", "-z", "-I", "-G", "-e", "^" + Self.keyHeader,
                 "--", ":(top,icase)*.key"], git: git)
        } catch let failure as Git.Failure where failure.output.isEmpty {
            // How git says that it found none.
        }
        return Set(here + staged).sorted().map { path in
            "/" + path.unicodeScalars.map { scalar in
                switch scalar {
                case "\\", "*", "?", "[": "\\\(scalar)"
                // A rule is one line; this stands for any one character.
                case "\n": "?"
                default: String(scalar)
                }
            }.joined()
        }
    }

    private func beginsAsKey(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let header = Data(Self.keyHeader.utf8)
        return (try? handle.read(upToCount: header.count)) == header
    }

    private func paths(_ arguments: [String], git: Git) throws -> [String] {
        try git.run(arguments, in: url).split(separator: "\0").map(String.init)
    }

    private static func arguments(for exclusions: [String]) -> [String] {
        exclusions.flatMap { ["-x", $0] }
    }

    /// What the court's rules kept out, files before folders. A folder is named once, not file by file.
    private func leftOutOfFirstCommit(_ exclusions: [String], unstagedAbove: [String], git: Git) throws -> [String] {
        let names = try paths(
            ["ls-files", "-z", "--others", "--ignored", "--directory"] + Self.arguments(for: exclusions), git: git
        ).sorted()
        // Git also lists a folder for holding nothing but such files, right before them.
        let matched = names.indices
            .filter { !(names[$0].hasSuffix("/") && $0 + 1 < names.count && names[$0 + 1].hasPrefix(names[$0])) }
            .map { names[$0] }
        let above = Set(unstagedAbove.map { path in
            let parts = path.split(separator: "/")
            guard let folder = parts.dropLast().firstIndex(where: { Self.generatedFolders.contains(String($0)) }) else { return path }
            return parts[...folder].joined(separator: "/") + "/"
        }).sorted()
        let all = matched + above
        return all.filter { !$0.hasSuffix("/") } + all.filter { $0.hasSuffix("/") }.map { String($0.dropLast()) }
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

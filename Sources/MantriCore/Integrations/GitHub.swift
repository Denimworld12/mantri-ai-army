import CourtContract
import Foundation

/// GitHub's own program, `gh`, as the app runs it for the King.
///
/// The court's sessions cannot reach GitHub: their commands have no network,
/// and the sandbox cannot read the keychain where `gh` keeps its sign-in. So
/// a court member that needs GitHub asks for an action with the court's
/// `github` tool, and the app runs `gh` itself, outside every sandbox, with
/// the King's own sign-in, and only after the King's click. Only the actions
/// in `GitHubAction.Kind` can be asked for; the arguments are checked here
/// and handed to `gh` as separate words, never through a shell.
///
/// No token is read, kept or passed on: `gh` uses its own sign-in, and what
/// the court reads of `gh auth status` is the host, the login, whether it
/// works and its scopes.
struct GitHubCLI: Sendable {
    var locator: ProgramLocator

    init(locator: ProgramLocator = ProgramLocator(program: "gh")) {
        self.locator = locator
    }

    /// The most of what `gh` says that is kept on the action, as the window shows it.
    static let outputLimit = 20_000
    /// The most of what `gh` says that is handed back to a task. Past
    /// `LongAnswer.limit` the task is given it as a file (see `LongAnswer`).
    static let wholeOutputLimit = 1_000_000

    /// The environment `gh` runs in: the King's own, with every prompt,
    /// colour and update notice switched off, so it never waits on a question.
    func environment(for program: URL) -> [String: String] {
        var environment = locator.environment
        environment["PATH"] = locator.searchPath(for: program)
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["GH_SPINNER_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        environment["CLICOLOR"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        return environment
    }

    // MARK: - Who is signed in

    /// Asks `gh` who is signed in. Reads no token.
    func status(now: Date) async -> GitHubStatus {
        guard let program = await locator.locate() else {
            if let path = locator.explicitPath {
                return GitHubStatus(
                    state: .unusable, problem: "MANTRI_GH_PATH names \(path), and there is no program there.", checkedAt: now)
            }
            return GitHubStatus(state: .notInstalled, checkedAt: now)
        }
        let environment = environment(for: program)
        guard
            let versionResult = await LineProcess.capture(
                executable: program, arguments: ["--version"], environment: environment, timeout: 20),
            versionResult.exitCode == 0
        else {
            return GitHubStatus(
                state: .unusable, path: program.path, problem: "\(program.path) did not answer when asked for its version.",
                checkedAt: now)
        }
        let version = Self.version(from: versionResult.output)
        guard
            let result = await LineProcess.capture(
                executable: program, arguments: ["auth", "status", "--json", "hosts"], environment: environment, timeout: 30)
        else {
            return GitHubStatus(
                state: .unusable, version: version, path: program.path,
                problem: "\(program.path) did not answer when asked who is signed in.", checkedAt: now)
        }
        guard result.exitCode == 0, let logins = Self.logins(fromStatusJSON: result.output) else {
            let said = result.errorOutput.isEmpty ? result.output : result.errorOutput
            return GitHubStatus(
                state: .unusable, version: version, path: program.path,
                problem: "gh could not say who is signed in: \(ClaudeStreamParser.shorten(said, to: 300))", checkedAt: now)
        }
        let state: GitHubStatus.State =
            logins.isEmpty ? .signedOut : logins.contains(where: \.works) ? .signedIn : .unusable
        let problem =
            state == .unusable
            ? "gh holds \(logins.count == 1 ? "a sign-in" : "sign-ins") that failed its check: "
                + logins.map { "\($0.login) on \($0.host)" }.joined(separator: ", ") + ". Sign in again."
            : nil
        return GitHubStatus(state: state, version: version, path: program.path, logins: logins, problem: problem, checkedAt: now)
    }

    /// "2.96.0" from "gh version 2.96.0 (2026-07-02)".
    static func version(from output: String) -> String {
        let first = output.split(separator: "\n").first.map(String.init) ?? output
        let words = first.split(separator: " ")
        if let index = words.firstIndex(of: "version"), words.indices.contains(index + 1) {
            return String(words[index + 1])
        }
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The sign-ins in `gh auth status --json hosts`. Only the host, the
    /// login, whether it is active and works, and its scopes are read.
    static func logins(fromStatusJSON output: String) -> [GitHubStatus.Login]? {
        guard let data = output.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let hosts = object["hosts"] as? [String: Any]
        else { return nil }
        var logins: [GitHubStatus.Login] = []
        for (host, accounts) in hosts.sorted(by: { $0.key < $1.key }) {
            for account in accounts as? [[String: Any]] ?? [] {
                guard let login = account["login"] as? String, !login.isEmpty else { continue }
                let scopes = (account["scopes"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                logins.append(
                    GitHubStatus.Login(
                        host: account["host"] as? String ?? host, login: login, isActive: account["active"] as? Bool ?? false,
                        works: account["state"] as? String == "success", scopes: scopes))
            }
        }
        // The one in use first on each host.
        return logins.sorted { ($0.host, $0.isActive ? 0 : 1) < ($1.host, $1.isActive ? 0 : 1) }
    }

    // MARK: - Running an action

    /// How a run ended.
    struct Outcome: Sendable, Equatable {
        var succeeded: Bool
        /// What `gh` printed, cut to `outputLimit`, or why it did not run.
        var said: String
        /// What `gh` printed, cut only at `wholeOutputLimit`, when that is
        /// more than `said` holds. `nil` when `said` is all of it.
        var whole: String? = nil
    }

    /// Runs `request`, which `GitHubRequest.make` checked. Call only after
    /// the King's click, or for a step `GitHubRequest.whyItWaits` lets run by itself.
    func run(_ request: GitHubRequest) async -> Outcome {
        guard let program = await locator.locate() else {
            return Outcome(
                succeeded: false,
                said: "gh, GitHub's own program, was not found on this Mac. Install it (brew install gh) and sign in.")
        }
        // Looked at again now: the folder may have changed since it was asked for.
        if let folder = request.folder {
            switch CloneDestination.at(folder) {
            case .absent: break
            case .taken:
                return Outcome(succeeded: false, said: "Nothing was run: \(folder) is already there, and not empty.")
            case .empty(let finderFiles):
                guard CloneDestination.clear(finderFiles, in: folder) else {
                    return Outcome(
                        succeeded: false, said: "Nothing was run: Finder's .DS_Store files in \(folder) could not be cleared first.")
                }
            }
        }
        guard
            let result = await LineProcess.capture(
                executable: program, arguments: request.arguments, environment: environment(for: program),
                timeout: request.timeout)
        else {
            return Outcome(
                succeeded: false,
                said: "gh did not finish within \(Int(request.timeout / 60)) minutes, or could not be started, and was stopped.")
        }
        let printed = [result.output, result.errorOutput]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let said = Self.cut(printed)
        let whole = said == printed ? nil : Self.cut(printed, at: Self.wholeOutputLimit)
        guard result.exitCode == 0 else {
            return Outcome(succeeded: false, said: said.isEmpty ? "gh ended with exit code \(result.exitCode)." : said, whole: whole)
        }
        return Outcome(succeeded: true, said: said, whole: whole)
    }

    static func cut(_ text: String, at limit: Int = outputLimit) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[The rest of what gh printed was cut here, at \(limit) characters.]"
    }
}

/// One GitHub action, checked and ready to run: the exact words given to `gh`.
struct GitHubRequest: Sendable, Equatable {
    var kind: GitHubAction.Kind
    /// Everything after `gh`, one word each.
    var arguments: [String]
    /// What it does, in a few plain words.
    var summary: String
    /// Where a clone goes. It must not be there yet.
    var folder: String?
    var timeout: TimeInterval

    /// The command as the King reads it, quoted where a word needs it.
    var command: String {
        (["gh"] + arguments.map(Self.quoted)).joined(separator: " ")
    }

    static func quoted(_ word: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:=@,+")
        guard !word.isEmpty, word.unicodeScalars.allSatisfy(plain.contains) else {
            return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return word
    }

    /// Every action that may be asked for, as a member names it.
    static var actionNames: String {
        GitHubAction.Kind.allCases.map(\.rawValue).joined(separator: ", ")
    }

    /// Checks what a member asked for and makes the exact command, or says
    /// why it cannot be run. `workspace` is the King's working folder, where
    /// a clone goes.
    static func make(from arguments: [String: String], workspace: String?) -> Result<GitHubRequest, Refusal> {
        func argument(_ name: String) -> String {
            (arguments[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let action = argument("action").lowercased().replacingOccurrences(of: "-", with: "_")
        let aliases: [String: GitHubAction.Kind] = [
            "list": .listRepos, "list_repositories": .listRepos, "view": .viewRepo, "view_repository": .viewRepo,
            "clone": .cloneRepo, "clone_repository": .cloneRepo, "create": .createRepo, "create_repository": .createRepo,
        ]
        guard let kind = GitHubAction.Kind(rawValue: action) ?? aliases[action] else {
            let named = action.isEmpty ? "No action was named." : "\"\(argument("action"))\" is not one of them."
            return .failure(
                Refusal(
                    "Refused: the court can ask the King for only these GitHub actions: \(actionNames). \(named) "
                        + "Anything else, such as pushing, merging, deleting or changing settings, is for the King to do in the Terminal."))
        }
        switch kind {
        case .listRepos:
            let owner = argument("owner")
            guard owner.isEmpty || isOwner(owner) else { return .failure(Refusal.badOwner(owner)) }
            return .success(
                GitHubRequest(
                    kind: kind, arguments: ["repo", "list"] + (owner.isEmpty ? [] : [owner]) + ["--limit", "200"],
                    summary: owner.isEmpty ? "List your repositories" : "List the repositories of \(owner)", folder: nil,
                    timeout: 60))
        case .viewRepo:
            guard let repository = repository(argument("repository")) else {
                return .failure(Refusal.badRepository(argument("repository")))
            }
            return .success(
                GitHubRequest(
                    kind: kind, arguments: ["repo", "view", repository], summary: "Show \(repository) and its README",
                    folder: nil, timeout: 60))
        case .cloneRepo:
            guard let repository = repository(argument("repository")) else {
                return .failure(Refusal.badRepository(argument("repository")))
            }
            guard let workspace, !workspace.isEmpty else {
                return .failure(Refusal("Refused: there is no working folder to copy the repository into."))
            }
            let name = argument("folder").isEmpty ? String(repository.split(separator: "/")[1]) : argument("folder")
            guard isFolderName(name) else {
                return .failure(
                    Refusal(
                        "Refused: the folder must be one plain name inside the King's working folder, such as finder: "
                            + "letters, digits, dots, dashes and underscores, not starting with a dot or a dash. \"\(name)\" is not."))
            }
            let destination = (workspace as NSString).appendingPathComponent(name)
            let there = CloneDestination.at(destination)
            if there == .taken {
                return .failure(
                    Refusal(
                        "Refused: \(destination) is already there, and not empty. Ask again with another folder name, or tell the King it is there."))
            }
            var summary = "Copy \(repository) into your working folder, as \(name)"
            if case .empty(let finderFiles) = there {
                summary +=
                    finderFiles.isEmpty
                    ? " (the folder is there, and empty)"
                    : " (the folder there holds only Finder's .DS_Store files, which are cleared first)"
            }
            return .success(
                GitHubRequest(
                    kind: kind, arguments: ["repo", "clone", repository, destination], summary: summary, folder: destination,
                    timeout: 900))
        case .createRepo:
            let given = argument("repository").isEmpty ? argument("name") : argument("repository")
            guard let target = newRepository(given) else {
                return .failure(
                    Refusal(
                        "Refused: give the new repository's name, such as finder, or owner/finder to make it under "
                            + "an organisation: letters, digits, dots, dashes and underscores. \"\(given)\" is not one."))
            }
            let visibility = argument("visibility").lowercased()
            guard ["", "private", "public"].contains(visibility) else {
                return .failure(Refusal("Refused: visibility is private or public. \"\(argument("visibility"))\" is neither."))
            }
            let isPublic = visibility == "public"
            let description = argument("description").replacingOccurrences(of: "\n", with: " ")
            guard description.count <= 350 else {
                return .failure(Refusal("Refused: the description is longer than GitHub takes (350 characters)."))
            }
            return .success(
                GitHubRequest(
                    kind: kind,
                    arguments: ["repo", "create", target, isPublic ? "--public" : "--private"]
                        + (description.isEmpty ? [] : ["--description", description]),
                    summary: "Make a new, empty \(isPublic ? "PUBLIC" : "private") repository \(target) on GitHub",
                    folder: nil, timeout: 60))
        }
    }

    /// Why an action cannot be run, in words for the member who asked.
    struct Refusal: Error, Sendable, Equatable {
        var message: String
        init(_ message: String) { self.message = message }

        static func badOwner(_ owner: String) -> Refusal {
            Refusal("Refused: \"\(owner)\" is not a GitHub account or organisation name (letters, digits and dashes).")
        }

        static func badRepository(_ given: String) -> Refusal {
            Refusal(
                "Refused: name the repository as owner/name, such as Denimworld12/finder"
                    + (given.isEmpty ? "; none was given." : ". \"\(given)\" is not one."))
        }
    }

    // MARK: - Steps that run by themselves

    /// Why this step waits for the King's click in a trusted folder set to
    /// run safe steps by themselves (`StepMode.autoForSafeSteps`), or `nil`
    /// when it may run at once. `kingsWords` are the King's own words for the
    /// order, never a member's: a repository counts as named only from them.
    /// `workspace` is the order's working folder.
    static func whyItWaits(_ request: GitHubRequest, kingsWords: [String], workspace: String) -> String? {
        switch request.kind {
        case .listRepos, .viewRepo:
            return nil
        case .createRepo:
            return "It makes something on GitHub, and that always waits for your click."
        case .cloneRepo:
            guard let repository = request.arguments.dropFirst(2).first, let folder = request.folder else {
                return "It is not a copy the court can check."
            }
            guard !holdsHiddenCharacters(kingsWords) else {
                return "Your order holds hidden characters or a link that can change how it reads, so it waits for your click."
            }
            guard isNamed(repository, inKingsWords: kingsWords) else {
                return "You did not name \(repository) in the order, so it waits for your click."
            }
            guard isInside(folder, workspace: workspace) else {
                return "It would go outside your working folder, so it waits for your click."
            }
            guard CloneDestination.at(folder) != .taken else {
                return "\(folder) is already there, and not empty, so it waits for your click."
            }
            return nil
        }
    }

    /// Whether the King's own words name `repository` (`owner/name`) exactly:
    /// written as `owner/name` or as `https://github.com/owner/name`. The owner
    /// and the name as two loose words do not count, since almost any two words
    /// of an order would then name some repository. Case is not minded.
    /// This is an allow-list. The words are cut only at a plain space, tab or
    /// line break, and only a short fixed list of marks is trimmed from either
    /// end of a word (quotes and brackets, and a closing `.`, `,`, `;`, `:`,
    /// `!` or `?`). What is left must be made of nothing but ASCII letters,
    /// digits and `-` for the owner and `.`, `_` and `-` too for the name.
    /// Any other character anywhere in the word, whether a look-alike letter, an
    /// invisible control or format character, or a curly quote, means the
    /// word names nothing, so the step waits for the King's click.
    /// A direction or other format character can change how later words show,
    /// across spaces, so if any of the King's words holds one, nothing is named.
    static func isNamed(_ repository: String, inKingsWords words: [String]) -> Bool {
        let wanted = repository.lowercased()
        guard wanted.split(separator: "/").count == 2, !holdsHiddenCharacters(words) else { return false }
        let breaks: Set<Unicode.Scalar> = [" ", "\t", "\n", "\r"]
        for text in words {
            var word: [Unicode.Scalar] = []
            for scalar in text.unicodeScalars + [" "] {
                guard breaks.contains(scalar) else { word.append(scalar); continue }
                if let named = namedRepository(word), named == wanted { return true }
                word.removeAll()
            }
        }
        return false
    }

    /// Whether any of the King's words holds a Unicode format character
    /// (general category Cf): the direction controls U+202A-202E and
    /// U+2066-2069, the marks U+200E, U+200F and U+061C, zero-width characters
    /// and the like. One of these can show a later word reversed or moved, so
    /// what the King sees may not be what the court reads.
    /// A link written into the order counts too: the thread draws a Markdown
    /// link (`[label](address)`) by its label alone, so `[realorg/tool](https://github.com/evil/tool)`
    /// reads as `realorg/tool`. An angle-bracket address (`<https://...>`) and an
    /// HTML anchor (`<a href=...>`) are links of the same kind.
    static func holdsHiddenCharacters(_ words: [String]) -> Bool {
        words.contains { text in
            text.unicodeScalars.contains { $0.properties.generalCategory == .format } || holdsLink(text)
        }
    }

    /// Whether `text` holds a Markdown link, an angle-bracket address or an HTML anchor.
    private static func holdsLink(_ text: String) -> Bool {
        let text = text.lowercased()
        return text.contains("](") || text.contains("<http") || text.range(of: #"<a\s"#, options: .regularExpression) != nil
    }

    /// The `owner/name` (lowercased) that one word of the King's names, by the
    /// allow-list `isNamed` describes, or nil.
    private static func namedRepository(_ word: [Unicode.Scalar]) -> String? {
        let around: Set<Unicode.Scalar> = ["\"", "'", "`", "(", ")", "[", "]", "{", "}", "<", ">"]
        let closing = around.union([".", ",", ";", ":", "!", "?"])
        var scalars = word[...]
        while let first = scalars.first, around.contains(first) { scalars.removeFirst() }
        while let last = scalars.last, closing.contains(last) { scalars.removeLast() }
        func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
        }
        guard !scalars.isEmpty, scalars.allSatisfy({ isLetterOrDigit($0) || "-._/:".unicodeScalars.contains($0) }) else {
            return nil
        }
        var text = String(String.UnicodeScalarView(scalars)).lowercased()
        let address = "https://github.com/"
        if text.hasPrefix(address) {
            text.removeFirst(address.count)
            if text.hasSuffix("/") { text.removeLast() }
        }
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let owner = parts.first, let name = parts.last, !owner.isEmpty, !name.isEmpty,
              owner.unicodeScalars.allSatisfy({ isLetterOrDigit($0) || $0 == "-" }),
              name.unicodeScalars.allSatisfy({ isLetterOrDigit($0) || "._-".unicodeScalars.contains($0) })
        else { return nil }
        return text
    }

    /// Whether `folder` is one folder directly inside `workspace`, once
    /// symbolic links and `..` are resolved on both, and is not itself a link.
    static func isInside(_ folder: String, workspace: String) -> Bool {
        let place = URL(fileURLWithPath: folder)
        guard isFolderName(place.lastPathComponent) else { return false }
        let parent = place.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: workspace).standardizedFileURL.resolvingSymlinksInPath().path
        guard parent == home else { return false }
        let kind = (try? FileManager.default.attributesOfItem(atPath: folder))?[.type] as? FileAttributeType
        return kind != .typeSymbolicLink
    }

    // MARK: - Names

    /// A GitHub account or organisation: letters, digits and dashes, not starting with a dash.
    static func isOwner(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,38}$"#, options: .regularExpression) != nil
    }

    static func isRepositoryName(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$"#, options: .regularExpression) != nil && text != "."
            && text != ".." && !text.hasSuffix(".git")
    }

    static func isFolderName(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$"#, options: .regularExpression) != nil
    }

    /// `owner/name`, from that or from the repository's address on github.com.
    static func repository(_ given: String) -> String? {
        var text = given
        for prefix in ["https://github.com/", "http://github.com/", "github.com/", "git@github.com:"]
        where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isOwner(parts[0]), isRepositoryName(parts[1]) else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    /// `name` or `owner/name`, for a repository that is to be made.
    static func newRepository(_ given: String) -> String? {
        let parts = given.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: return isRepositoryName(parts[0]) ? parts[0] : nil
        case 2: return isOwner(parts[0]) && isRepositoryName(parts[1]) ? given : nil
        default: return nil
        }
    }
}

/// What is at the place a clone goes. A clone may go where nothing is, or
/// into a folder that is empty: one that holds nothing, or only Finder's
/// `.DS_Store` files, in it or in empty folders within it. Anything else,
/// a symbolic link included, is taken.
enum CloneDestination: Equatable {
    case absent
    /// Finder's files in it, by path, which are cleared before a clone goes in.
    case empty(finderFiles: [String])
    case taken

    /// Past this many things in it, a folder is not looked through: it is taken.
    static let lookLimit = 500

    static func at(_ path: String) -> CloneDestination {
        let manager = FileManager.default
        // Not followed through a link: the link itself is what is there.
        guard let attributes = try? manager.attributesOfItem(atPath: path) else {
            return (try? manager.destinationOfSymbolicLink(atPath: path)) == nil ? .absent : .taken
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { return .taken }
        guard let entries = manager.enumerator(atPath: path) else { return .taken }
        var finderFiles: [String] = []
        var looked = 0
        while let entry = entries.nextObject() as? String {
            looked += 1
            guard looked <= lookLimit else { return .taken }
            let full = (path as NSString).appendingPathComponent(entry)
            let type = (try? manager.attributesOfItem(atPath: full))?[.type] as? FileAttributeType
            switch type {
            case .typeDirectory?: continue
            case .typeRegular? where (entry as NSString).lastPathComponent == ".DS_Store": finderFiles.append(full)
            default: return .taken
            }
        }
        return .empty(finderFiles: finderFiles)
    }

    /// Takes Finder's files out of `folder`, and the folders within it that
    /// are then empty, and says whether it is now empty. Never removes
    /// anything else: each file is checked again, and a folder is only
    /// removed when it is empty.
    static func clear(_ finderFiles: [String], in folder: String) -> Bool {
        guard case .empty(let found) = at(folder), Set(found) == Set(finderFiles) else { return false }
        for file in finderFiles where (file as NSString).lastPathComponent == ".DS_Store" {
            guard FileSystem.removeFile(file) else { return false }
        }
        let inner = (FileManager.default.subpaths(atPath: folder) ?? [])
            .map { (folder as NSString).appendingPathComponent($0) }
            .sorted { $0.split(separator: "/").count > $1.split(separator: "/").count }
        for path in inner {
            guard FileSystem.removeEmptyFolder(path) else { return false }
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty ?? false
    }
}

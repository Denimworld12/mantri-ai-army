import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// A stand-in for GitHub's own program, `gh`: a shell script that writes
/// down every time it is run, and answers the few things the court asks of
/// it. Nothing here reaches GitHub.
struct StandInGitHub {
    let folder: URL
    var program: URL { folder.appendingPathComponent("gh") }
    var callsFile: URL { folder.appendingPathComponent("calls.log") }

    init(signedIn: Bool = true) throws {
        folder = try TestSupport.temporaryFolder()
        let status =
            signedIn
            ? #"{"hosts":{"github.com":[{"state":"success","active":true,"host":"github.com","login":"Denimworld12","tokenSource":"keyring","scopes":"gist, read:org, repo, workflow","gitProtocol":"https","token":"gho_must_never_be_read"},{"state":"error","active":false,"host":"github.com","login":"nikhil-periscope","tokenSource":"keyring","scopes":"repo"}]}}"#
            : #"{"hosts":{}}"#
        let script = """
            #!/bin/sh
            printf '%s\\n' "$*" >> "\(callsFile.path)"
            case "$1 $2" in
              "--version "*) echo 'gh version 2.96.0 (2026-07-02)'; echo 'https://github.com/cli/cli/releases/tag/v2.96.0' ;;
              "auth status") echo '\(status)' ;;
              "repo list") printf '%s\\tA lead finder\\tprivate\\t2026-12-01\\n' "$3/lead-finder" ;;
              "repo view") echo "name: $3"; echo 'description: A lead finder' ;;
              "repo clone")
                echo "Cloning into '$4'..." >&2
                case "$3" in
                  */missing) echo "GraphQL: Could not resolve to a Repository with the name '$3'." >&2; exit 1 ;;
                esac
                mkdir -p "$4" && echo "# $3" > "$4/README.md" ;;
              "repo create") echo "https://github.com/$3" ;;
              *) echo "unknown command: $*" >&2; exit 1 ;;
            esac
            """
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    var cli: GitHubCLI {
        GitHubCLI(locator: ProgramLocator(program: "gh", explicitPath: program.path, environment: ["PATH": "/usr/bin:/bin"]))
    }

    /// Every run, as its words after `gh`.
    var calls: [String] {
        ((try? String(contentsOf: callsFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}

/// Remembers what the court asked the desktop to open.
final class FakeDesktop: DesktopOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var _terminal: [String] = []
    private var _browser: [URL] = []
    var opensTerminal = true

    var terminalCommands: [String] { lock.withLock { _terminal } }
    var browserPages: [URL] { lock.withLock { _browser } }

    func openTerminal(running command: String) async -> Bool {
        lock.withLock { _terminal.append(command) }
        return opensTerminal
    }

    func openInBrowser(_ url: URL) async -> Bool {
        lock.withLock { _browser.append(url) }
        return true
    }
}

// MARK: - What may be asked for

@Suite(.removesItsFolders) struct GitHubRequestTests {
    private func make(_ arguments: [String: String], workspace: String? = "/work/almanac") -> Result<GitHubRequest, GitHubRequest.Refusal> {
        GitHubRequest.make(from: arguments, workspace: workspace)
    }

    @Test func onlyTheListedActionsCanBeAskedFor() throws {
        for action in ["push", "merge", "delete_repo", "api", "auth token", ""] {
            guard case .failure(let refusal) = make(["action": action, "repository": "Denimworld12/lead-finder"]) else {
                Issue.record("\(action) was not refused")
                continue
            }
            #expect(refusal.message.hasPrefix("Refused: the court can ask the King for only these GitHub actions"))
            #expect(refusal.message.contains("list_repos, view_repo, clone_repo, create_repo"))
        }
    }

    @Test func eachActionBecomesOneExactCommand() throws {
        let list = try make(["action": "list_repos", "owner": "callynixai"]).get()
        #expect(list.arguments == ["repo", "list", "callynixai", "--limit", "200"])
        #expect(list.command == "gh repo list callynixai --limit 200")
        #expect(try make(["action": "list_repos"]).get().arguments == ["repo", "list", "--limit", "200"])

        let view = try make(["action": "view-repo", "repository": "https://github.com/Denimworld12/lead-finder.git"]).get()
        #expect(view.arguments == ["repo", "view", "Denimworld12/lead-finder"])

        let clone = try make(["action": "clone", "repository": "callynixai/lead-finder", "folder": "lead-finder-callynixai"]).get()
        #expect(clone.arguments == ["repo", "clone", "callynixai/lead-finder", "/work/almanac/lead-finder-callynixai"])
        #expect(clone.folder == "/work/almanac/lead-finder-callynixai")
        #expect(clone.summary == "Copy callynixai/lead-finder into your working folder, as lead-finder-callynixai")
        #expect(try make(["action": "clone_repo", "repository": "Denimworld12/lead-finder"]).get().folder == "/work/almanac/lead-finder")

        let create = try make(["action": "create_repo", "name": "lead-finder", "description": "Finds leads; it's quick"]).get()
        #expect(create.arguments == ["repo", "create", "lead-finder", "--private", "--description", "Finds leads; it's quick"])
        #expect(create.command == "gh repo create lead-finder --private --description 'Finds leads; it'\\''s quick'")
        let open = try make(["action": "create_repo", "repository": "callynixai/lead-finder", "visibility": "public"]).get()
        #expect(open.arguments == ["repo", "create", "callynixai/lead-finder", "--public"])
        #expect(open.summary.contains("PUBLIC"))
    }

    @Test func namesThatCouldBeReadAsFlagsOrPathsAreRefused() throws {
        let bad: [[String: String]] = [
            ["action": "list_repos", "owner": "--json"],
            ["action": "view_repo", "repository": "lead-finder"],
            ["action": "view_repo", "repository": "-x/lead-finder"],
            ["action": "view_repo", "repository": "Denimworld12/../etc"],
            ["action": "clone_repo", "repository": "Denimworld12/lead-finder", "folder": "../outside"],
            ["action": "clone_repo", "repository": "Denimworld12/lead-finder", "folder": "/tmp/x"],
            ["action": "clone_repo", "repository": "Denimworld12/lead-finder", "folder": ".hidden"],
            ["action": "create_repo", "name": "a/b/c"],
            ["action": "create_repo", "name": "lead-finder", "visibility": "internal"],
        ]
        for arguments in bad {
            guard case .failure = make(arguments) else {
                Issue.record("\(arguments) was not refused")
                continue
            }
        }
        // A clone needs a folder to go into, and never goes over one that is there.
        guard case .failure = make(["action": "clone_repo", "repository": "Denimworld12/lead-finder"], workspace: nil) else {
            Issue.record("a clone with no working folder was not refused")
            return
        }
        let workspace = try TestSupport.temporaryFolder()
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("lead-finder"), withIntermediateDirectories: true)
        try "notes".write(to: workspace.appendingPathComponent("lead-finder/notes.txt"), atomically: true, encoding: .utf8)
        guard case .failure(let refusal) = make(["action": "clone_repo", "repository": "Denimworld12/lead-finder"], workspace: workspace.path)
        else {
            Issue.record("a clone over a folder that is there was not refused")
            return
        }
        #expect(refusal.message.contains("is already there"))
    }

    /// The captain's Mac: callynix-leads was there, holding only Finder's .DS_Store, so SENAPATI cloned beside it
    /// as callynix-leads-repo. A folder that holds only Finder's files is empty: the clone goes into it.
    @Test func aFolderHoldingOnlyFindersFilesIsEmpty() async throws {
        let workspace = try TestSupport.temporaryFolder()
        let there = workspace.appendingPathComponent("callynix-leads")
        try FileManager.default.createDirectory(at: there.appendingPathComponent("old/inner"), withIntermediateDirectories: true)
        for place in ["", "old", "old/inner"] {
            try Data([0, 0, 0, 1]).write(to: there.appendingPathComponent(place).appendingPathComponent(".DS_Store"))
        }
        let request = try make(["action": "clone_repo", "repository": "callynixai/callynix-leads"], workspace: workspace.path).get()
        #expect(request.folder == there.path)
        #expect(request.summary.hasSuffix("as callynix-leads (the folder there holds only Finder's .DS_Store files, which are cleared first)"))

        let gh = try StandInGitHub()
        let outcome = await gh.cli.run(request)
        #expect(outcome.succeeded)
        #expect(gh.calls == ["repo clone callynixai/callynix-leads \(there.path)"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: there.path) == ["README.md"])

        // An empty folder is empty too. One with anything else in it, or a link, is not.
        let empty = workspace.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(CloneDestination.at(empty.path) == .empty(finderFiles: []))
        let kept = workspace.appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data([0]).write(to: kept.appendingPathComponent(".DS_Store"))
        try Data([0]).write(to: kept.appendingPathComponent(".env"))
        #expect(CloneDestination.at(kept.path) == .taken)
        let link = workspace.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: empty)
        #expect(CloneDestination.at(link.path) == .taken)
        try FileManager.default.createSymbolicLink(at: workspace.appendingPathComponent("dangling"), withDestinationURL: workspace.appendingPathComponent("nowhere"))
        #expect(CloneDestination.at(workspace.appendingPathComponent("dangling").path) == .taken)

        // Something put in after it was asked for is never cleared: nothing runs.
        try Data([0]).write(to: empty.appendingPathComponent(".DS_Store"))
        let late = try make(["action": "clone_repo", "repository": "callynixai/lead-finder", "folder": "empty"], workspace: workspace.path).get()
        try "mine".write(to: empty.appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8)
        let refused = await gh.cli.run(late)
        #expect(!refused.succeeded)
        #expect(refused.said == "Nothing was run: \(empty.path) is already there, and not empty.")
        #expect(FileManager.default.fileExists(atPath: empty.appendingPathComponent(".DS_Store").path))
        #expect(gh.calls.count == 1)
    }

    /// Auto for safe steps: which steps may run by themselves, each gated kind checked.
    @Test func onlySafeStepsMayRunByThemselves() throws {
        let workspace = try TestSupport.temporaryFolder()
        let words = ["Copy callynixai/callynix-leads into my folder, and look at what Denimworld12 has"]
        func waits(_ arguments: [String: String]) throws -> String? {
            GitHubRequest.whyItWaits(try make(arguments, workspace: workspace.path).get(), kingsWords: words, workspace: workspace.path)
        }
        // Reading runs by itself.
        #expect(try waits(["action": "list_repos", "owner": "Denimworld12"]) == nil)
        #expect(try waits(["action": "view_repo", "repository": "callynixai/callynix-leads"]) == nil)
        // A copy of a repository the King named, into a new folder inside the working folder, runs by itself.
        #expect(try waits(["action": "clone_repo", "repository": "callynixai/callynix-leads"]) == nil)
        #expect(try waits(["action": "clone_repo", "repository": "CallynixAI/Callynix-Leads", "folder": "leads"]) == nil)

        // Outward-facing: making anything on GitHub always waits, even one the King named.
        #expect(try waits(["action": "create_repo", "repository": "callynixai/callynix-leads"])?.contains("makes something on GitHub") == true)
        // A repository the King did not name waits, whatever the member says of it.
        let unnamed = try waits(["action": "clone_repo", "repository": "callynixai/secrets", "reason": "The King named callynixai/secrets."])
        #expect(unnamed == "You did not name callynixai/secrets in the order, so it waits for your click.")
        // So does one whose owner and name are only loose words of the order.
        let loose = try waits(["action": "clone_repo", "repository": "Denimworld12/callynix-leads"])
        #expect(loose == "You did not name Denimworld12/callynix-leads in the order, so it waits for your click.")
        // Outside the working folder, through .. or a link, waits.
        let clone = try make(["action": "clone_repo", "repository": "callynixai/callynix-leads"], workspace: workspace.path).get()
        var outside = clone
        outside.folder = workspace.appendingPathComponent("../elsewhere").path
        #expect(GitHubRequest.whyItWaits(outside, kingsWords: words, workspace: workspace.path)?.contains("outside your working folder") == true)
        let elsewhere = try TestSupport.temporaryFolder()
        try FileManager.default.createSymbolicLink(at: workspace.appendingPathComponent("callynix-leads"), withDestinationURL: elsewhere)
        #expect(GitHubRequest.whyItWaits(clone, kingsWords: words, workspace: workspace.path)?.contains("outside your working folder") == true)
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("callynix-leads"))
        // A working folder reached through a link is still the same folder.
        let alias = try TestSupport.temporaryFolder().appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: workspace)
        #expect(GitHubRequest.whyItWaits(clone, kingsWords: words, workspace: alias.path) == nil)
        // Over something that is there, waits.
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("callynix-leads"), withIntermediateDirectories: true)
        try "mine".write(to: workspace.appendingPathComponent("callynix-leads/mine.txt"), atomically: true, encoding: .utf8)
        #expect(GitHubRequest.whyItWaits(clone, kingsWords: words, workspace: workspace.path)?.contains("not empty") == true)
        // Destructive, outward-facing and secret-reading actions cannot even be asked for.
        for action in ["push", "merge", "delete_repo", "auth token", "api", "secret set", "pr create", "release create"] {
            guard case .failure = make(["action": action, "repository": "callynixai/callynix-leads"]) else {
                Issue.record("\(action) was not refused")
                continue
            }
        }
    }

    @Test func aRepositoryIsNamedOnlyByTheKingsOwnWords() {
        func named(_ repository: String, _ words: String...) -> Bool { GitHubRequest.isNamed(repository, inKingsWords: words) }
        #expect(named("callynixai/callynix-leads", "Copy callynixai/callynix-leads into your working folder."))
        #expect(named("callynixai/callynix-leads", "clone https://github.com/callynixai/callynix-leads.git here"))
        #expect(named("callynixai/callynix-leads", "Something else.", "(follow-up) copy `callynixai/callynix-leads`"))
        // The owner and the name as two loose words do not name it: almost any two words would.
        #expect(!named("callynixai/callynix-leads", "get callynix-leads from the callynixai org"))
        #expect(!named("owner/payments", "Fix the login bug in the payments repo; ask the owner if stuck"))
        #expect(!named("denimworld12/callynix-leads", "Copy callynixai/callynix-leads into my folder, and look at what Denimworld12 has"))
        #expect(!named("callynixai/folder", "Copy callynixai/callynix-leads into my folder, and look at what Denimworld12 has"))
        #expect(!named("callynixai/callynix-leads", "copy callynixai/callynix-leads-old"))
        #expect(!named("callynixai/callynix-leads", "copy evil/callynix-leads"))
        #expect(!named("callynixai/callynix-leads", "copy evil-callynixai/callynix-leads"))
        // A letter from another alphabet is part of its word, never a break that leaves a shorter name.
        #expect(!named("alorg/tool", "copy r\u{0435}alorg/tool"))
        #expect(!named("i/callynix-leads", "copy callynix\u{0430}i/callynix-leads"))
        #expect(!named("e/blog", "copy ren\u{00E9}e/blog"))
        #expect(!named("e/blog", "copy rene\u{0301}e/blog"))
        #expect(!named("callynixai/callynix-leads", "copy evil\u{2010}callynixai/callynix-leads"))
        #expect(!named("callynixai/callynix-leads", "copy the leads repository from the org"))
        #expect(!named("callynixai/callynix-leads"))
    }

    /// Only an allow-list names a repository: a word is cut at a plain space, tab or line break, a few
    /// marks are trimmed from its ends, and anything else in it, seen or unseen, means it names nothing.
    @Test func onlyPlainLettersDigitsAndMarksNameARepository() {
        func named(_ repository: String, _ words: String...) -> Bool { GitHubRequest.isNamed(repository, inKingsWords: words) }
        // The owner's real order, and the ordinary ways of writing a name, still name it.
        #expect(named("callynixai/callynix-leads", "Copy callynixai/callynix-leads into your working folder, as callynix-leads-repo"))
        #expect(named("callynixai/callynix-leads", "callynixai/callynix-leads"))
        #expect(named("callynixai/callynix-leads", "copy\tcallynixai/callynix-leads\r\nthen run it"))
        #expect(named("callynixai/callynix-leads", "is it (`callynixai/callynix-leads`), or \"callynixai/callynix-leads\"?"))
        #expect(named("callynixai/callynix-leads", "see [callynixai/callynix-leads]!"))
        #expect(named("callynixai/callynix-leads", "clone HTTPS://GitHub.com/CallynixAI/Callynix-Leads/ please"))
        #expect(named("callynixai/callynix-leads", "copy callynixai/callynix-leads.git;"))
        // An invisible control or format character never cuts a word, before, inside or after a name.
        let unseen = ["\u{00}", "\u{01}", "\u{1B}", "\u{1F}", "\u{7F}", "\u{0B}", "\u{0C}", "\u{85}", "\u{A0}", "\u{AD}",
                      "\u{200B}", "\u{200D}", "\u{2028}", "\u{2060}", "\u{202E}", "\u{FEFF}"]
        for mark in unseen {
            #expect(!named("org/tool", "copy real\(mark)org/tool"), "split at U+\(String(mark.unicodeScalars.first!.value, radix: 16))")
            #expect(!named("org/tool", "copy org/tool\(mark)"), "trailing U+\(String(mark.unicodeScalars.first!.value, radix: 16))")
            #expect(!named("org/tool", "copy \(mark)org/tool"), "leading U+\(String(mark.unicodeScalars.first!.value, radix: 16))")
        }
        // A sign that folds into a plain letter is still not one, and only the exact github.com address counts.
        #expect(!named("k/n", "copy \u{212A}/n"))
        #expect(!named("org/tool", "copy https://github.com.evil/org/tool"))
        // Only the exact https://github.com/ address names a repository: no look-alike or other host, no userinfo.
        for address in ["https://evilgithub.com/org/tool", "http://github.com/org/tool", "https://gist.github.com/org/tool",
                        "https://www.github.com/org/tool", "https://github.co/org/tool", "https://gitlab.com/org/tool",
                        "https://user@github.com/org/tool", "https://github.com@evil.com/org/tool",
                        "https://evil.com/github.com/org/tool", "https://github.com.evil.com/org/tool", "ftp://github.com/org/tool",
                        "github.com/org/tool", "//github.com/org/tool"] {
            #expect(!named("org/tool", "copy \(address)"), "\(address)")
        }
        #expect(!named("org/tool", "copy git@github.com:org/tool"))
        #expect(!named("org/tool", "copy org/tool/"))
        #expect(!named("org/tool", "copy \u{201C}org/tool\u{201D}"))
    }

    /// A direction or other format character anywhere in the King's words can show a later word reversed or
    /// moved: "copy \u{202E} loot/grolaer" shows as "copy realorg/tool". So such words name nothing at all.
    @Test func aHiddenDirectionOrFormatCharacterAnywhereNamesNothing() throws {
        func named(_ repository: String, _ words: String...) -> Bool { GitHubRequest.isNamed(repository, inKingsWords: words) }
        let hidden: [Unicode.Scalar] = [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
                                        0x200E, 0x200F, 0x061C, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD]
            .map { Unicode.Scalar($0)! }
        for scalar in hidden {
            let mark = String(scalar)
            let code = "U+" + String(scalar.value, radix: 16, uppercase: true)
            #expect(!named("loot/grolaer", "copy \(mark) loot/grolaer"), "\(code) in a word of its own")
            #expect(!named("loot/grolaer", "copy \(mark)into it, then loot/grolaer"), "\(code) earlier in the order")
            #expect(!named("callynixai/callynix-leads", "copy callynixai/callynix-leads \(mark)"), "\(code) after the name")
            // In an earlier order this one follows up, it still counts: they are all the King's words.
            #expect(!named("callynixai/callynix-leads", "see \(mark) here", "copy callynixai/callynix-leads"), "\(code) in an earlier order")
        }
        // Without one, the same orders name it.
        #expect(named("loot/grolaer", "copy loot/grolaer"))
        #expect(named("callynixai/callynix-leads", "see here", "copy callynixai/callynix-leads"))

        // The thread shows a Markdown link by its label only: "[realorg/tool]( https://github.com/evil/tool )" reads "realorg/tool".
        #expect(!named("evil/tool", "copy [realorg/tool]( https://github.com/evil/tool ) into it"))
        #expect(!named("evil/tool", "see [the docs]( https://github.com/evil/tool )", "copy realorg/tool"))
        // An angle-bracket address and an HTML anchor are links too.
        #expect(!named("evil/tool", "copy <https://github.com/evil/tool> into it"))
        #expect(!named("evil/tool", "copy <A href=\"https://github.com/evil/tool\">realorg/tool</a> https://github.com/evil/tool"))

        // The step waits, and the card says why in one plain line.
        let workspace = try TestSupport.temporaryFolder()
        let clone = try make(["action": "clone_repo", "repository": "loot/grolaer"], workspace: workspace.path).get()
        #expect(GitHubRequest.whyItWaits(clone, kingsWords: ["copy loot/grolaer"], workspace: workspace.path) == nil)
        #expect(GitHubRequest.whyItWaits(clone, kingsWords: ["copy \u{202E} loot/grolaer"], workspace: workspace.path)
            == "Your order holds hidden characters or a link that can change how it reads, so it waits for your click.")
    }

    @Test func whoIsSignedInIsReadWithoutTheToken() async throws {
        let gh = try StandInGitHub()
        let status = await gh.cli.status(now: Date())
        #expect(status.state == .signedIn)
        #expect(status.version == "2.96.0")
        #expect(status.logins.map(\.login) == ["Denimworld12", "nikhil-periscope"])
        #expect(status.activeLogin?.login == "Denimworld12")
        #expect(status.logins.last?.works == false)
        #expect(!String(describing: status).contains("gho_"))
        #expect(gh.calls == ["--version", "auth status --json hosts"])

        #expect(try await StandInGitHub(signedIn: false).cli.status(now: Date()).state == .signedOut)
        let missing = GitHubCLI(locator: ProgramLocator(program: "gh", explicitPath: "/no/such/gh", environment: [:]))
        let unusable = await missing.status(now: Date())
        #expect(unusable.state == .unusable)
        #expect(unusable.problem?.contains("MANTRI_GH_PATH") == true)
    }
}

// MARK: - Through the court

@Suite(.removesItsFolders) struct GitHubActionTests {
    private let fixture: CourtFixture
    private let gh: StandInGitHub
    private let desktop = FakeDesktop()
    private var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
        gh = try StandInGitHub()
    }

    private func readyCore(stallAfter: TimeInterval = 60, desktop: (any DesktopOpening)? = nil) async throws -> (CourtCore, EventLog) {
        let core = try CourtCore(
            court: TestSupport.court(), store: CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")),
            backend: backend, notifier: nil, gitHubCLI: gh.cli, desktop: desktop, stallAfter: stallAfter,
            worktreesFolder: fixture.worktrees, turnRetryDelays: [])
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.chooseWorkspace(path: fixture.workspace.path))
        return (core, log)
    }

    private static let senapatiTools = CourtFixture.memberTools[.senapati]! + ["mcp__court__github"]

    private func asks(_ callID: String, _ arguments: [String: String]) -> SessionEvent {
        .toolCalled(callID: callID, tool: .github, arguments: arguments)
    }

    private func action(_ log: EventLog, _ status: GitHubAction.Status) async throws -> GitHubAction {
        try await log.first { event in
            if case .githubActionChanged(let action) = event, action.status == status { return action }
            return nil
        }
    }

    private func actions(_ log: EventLog) async -> [GitHubAction] {
        var latest: [String: GitHubAction] = [:]
        var order: [String] = []
        for case .githubActionChanged(let action) in await log.events {
            if latest[action.id] == nil { order.append(action.id) }
            latest[action.id] = action
        }
        return order.compactMap { latest[$0] }
    }

    /// The King's order that failed on the captain's Mac: the court could not reach GitHub. Now SENAPATI
    /// asks, the King sees two exact clone commands, and nothing runs before the click.
    @Test func theKingsFailingOrderBecomesCloneCardsThatRunOnlyOnAClick() async throws {
        let (core, log) = try await readyCore(stallAfter: 0.3)
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("d1", to: "senapati", "Copy lead-finder here", brief: "Copy lead-finder from Denimworld12 and callynixai."),
                saying: "My King, SENAPATI will ask you to copy both."))
        backend.script(
            .senapati,
            [
                .started(sessionID: "s-1", tools: Self.senapatiTools, sandboxed: true),
                .toolUsed(.orchestrator, tool: "mcp__court__github", detail: ""),
                asks(
                    "c1",
                    ["action": "clone_repo", "repository": "Denimworld12/lead-finder", "reason": "The King asked for a local copy."]),
                asks(
                    "c2",
                    [
                        "action": "clone_repo", "repository": "callynixai/lead-finder", "folder": "lead-finder-callynixai",
                        "reason": "The King asked for the organisation's copy too.",
                    ]),
            ])
        backend.script(.mantri, fixture.turn(saying: "My King, lead-finder is here."))

        await core.send(.issueOrder(text: "copy that from denimworld github and callynixai org and make it local"))
        try await TestSupport.eventually { await actions(log).filter { $0.status == .waiting }.count == 2 }
        let waiting = await actions(log)
        #expect(waiting.map(\.command) == [
            "gh repo clone Denimworld12/lead-finder \(fixture.workspace.path)/lead-finder",
            "gh repo clone callynixai/lead-finder \(fixture.workspace.path)/lead-finder-callynixai",
        ])
        #expect(waiting.allSatisfy { $0.persona == .senapati && $0.kind == .cloneRepo })
        #expect(waiting.first?.reason == "The King asked for a local copy.")
        // Nothing ran, the member's call is still open, and SARATHI does not flag a task waiting on the King.
        try await Task.sleep(for: .seconds(1))
        #expect(gh.calls.isEmpty)
        let senapati = try #require(backend.sessions(of: .senapati).first)
        #expect(senapati.answer(to: "c1") == nil)
        #expect(try await log.snapshot(from: core).stalls.isEmpty)
        #expect(try await log.snapshot(from: core).githubActions.map(\.status) == [.waiting, .waiting])
        #expect(await log.activity.contains { $0.text == "Asked the King to run: \(waiting[0].command)" })

        // The King runs the first: gh runs it once, and the member hears what came of it.
        await core.send(.runGitHubAction(actionID: waiting[0].id))
        try await TestSupport.eventually { senapati.answer(to: "c1") != nil }
        let answer = try #require(senapati.answer(to: "c1"))
        #expect(!answer.isError)
        #expect(answer.text.hasPrefix("Done. The app ran `gh repo clone Denimworld12/lead-finder"))
        #expect(answer.text.contains("It is a git repository of its own, so it is not in your copy"))
        #expect(fixture.read("lead-finder/README.md", in: fixture.workspace) == "# Denimworld12/lead-finder\n")
        #expect(gh.calls == ["repo clone Denimworld12/lead-finder \(fixture.workspace.path)/lead-finder"])
        // The log hears the court's events a moment after they happen.
        try await TestSupport.eventually { await actions(log).first?.status == .done }

        // The King does not run the second: nothing runs, and the member is told so.
        await core.send(.declineGitHubAction(actionID: waiting[1].id))
        try await TestSupport.eventually { senapati.answer(to: "c2") != nil }
        #expect(senapati.answer(to: "c2")?.text.hasPrefix("The King did not run `gh repo clone callynixai/lead-finder") == true)
        #expect(gh.calls.count == 1)
        #expect(!FileManager.default.fileExists(atPath: fixture.workspace.appendingPathComponent("lead-finder-callynixai").path))
        // A second click on either does nothing.
        await core.send(.runGitHubAction(actionID: waiting[1].id))
        #expect(gh.calls.count == 1)

        senapati.push(fixture.reports("Denimworld12/lead-finder is in the King's folder; the callynixai copy was not run."))
        _ = try await log.order(.reported)
        await core.shutdown()
    }

    /// Auto for safe steps, in a folder the King trusts: a repository the King named is copied without a
    /// click, and written in the task's activity with the exact command. Making one, and a repository the
    /// King did not name, still wait, and their cards say why.
    @Test func inATrustedAutoFolderANamedCopyRunsWithoutAClick() async throws {
        let (core, log) = try await readyCore()
        await core.send(.giveFolderRules(gives: true))
        await core.send(.setStepMode(mode: .autoForSafeSteps))
        _ = try await log.first { event -> Bool? in
            if case .standingChanged(let standing) = event, standing.stepMode == .autoForSafeSteps { return true }
            return nil
        }
        backend.script(.mantri, fixture.turn(fixture.delegates("d1", to: "senapati", "Copy it here"), saying: "Given out."))
        backend.script(
            .senapati,
            [
                .started(sessionID: "s-1", tools: Self.senapatiTools, sandboxed: true),
                asks("c1", ["action": "clone_repo", "repository": "callynixai/callynix-leads", "reason": "The King asked."]),
                asks("c2", ["action": "create_repo", "name": "callynix-leads-2", "reason": "For new work."]),
                asks("c3", ["action": "clone_repo", "repository": "callynixai/other", "reason": "The King named callynixai/other."]),
            ])
        await core.send(.issueOrder(text: "Copy callynixai/callynix-leads into your working folder"))
        let senapati = try await waitForSession(.senapati)
        try await TestSupport.eventually { senapati.answer(to: "c1") != nil }
        let command = "gh repo clone callynixai/callynix-leads \(fixture.workspace.path)/callynix-leads"
        #expect(senapati.answer(to: "c1")?.isError == false)
        #expect(senapati.answer(to: "c1")?.text.hasPrefix("Done. The app ran `\(command)`") == true)
        #expect(gh.calls == ["repo clone callynixai/callynix-leads \(fixture.workspace.path)/callynix-leads"])
        #expect(fixture.read("callynix-leads/README.md", in: fixture.workspace) == "# callynixai/callynix-leads\n")
        // Written where the King reads the task's activity, with what ran.
        try await TestSupport.eventually {
            await log.activity.contains { $0.text == "Ran by itself, without a click (Auto for safe steps): \(command)" }
        }
        // The log hears events a moment after they happen, so wait for the copy's own end to reach it.
        try await TestSupport.eventually {
            let all = await actions(log)
            return all.count == 3 && all[0].status == .done
        }
        let all = await actions(log)
        #expect(all[0].ranByItself && all[0].status == .done)
        // It never waited for a click.
        #expect(await !log.events.contains { if case .githubActionChanged(let a) = $0 { a.id == all[0].id && a.status == .waiting } else { false } })
        // The others wait, and say why.
        #expect(all[1].status == .waiting && !all[1].ranByItself)
        #expect(all[1].whyItWaits == "It makes something on GitHub, and that always waits for your click.")
        #expect(all[2].status == .waiting)
        #expect(all[2].whyItWaits == "You did not name callynixai/other in the order, so it waits for your click.")
        #expect(senapati.answer(to: "c2") == nil && senapati.answer(to: "c3") == nil)
        #expect(gh.calls.count == 1)
        await core.shutdown()
    }

    /// Ask every time is the default, Auto is refused in a folder the King has not trusted, and a folder
    /// whose trust is taken back runs nothing by itself. Each folder keeps its own choice.
    @Test func autoRunsNothingUnlessChosenInATrustedFolder() async throws {
        let (core, log) = try await readyCore()
        #expect(try await log.snapshot(from: core).standing?.stepMode == .askEveryTime)
        await core.send(.setStepMode(mode: .autoForSafeSteps))
        try await TestSupport.eventually {
            await log.notices.contains("Auto for safe steps works only in a folder you trust. Trust this folder first, then choose it again.")
        }
        #expect(await core.stepMode(in: fixture.workspace.path) == .askEveryTime)

        // Trusted, but still asking every time: a named copy waits for the click.
        await core.send(.giveFolderRules(gives: true))
        backend.script(.mantri, fixture.turn(fixture.delegates("d1", to: "senapati", "Copy it"), saying: "Given out."))
        backend.script(
            .senapati,
            [
                .started(sessionID: "s-1", tools: Self.senapatiTools, sandboxed: true),
                asks("c1", ["action": "clone_repo", "repository": "callynixai/callynix-leads", "reason": "Asked."]),
            ])
        await core.send(.issueOrder(text: "Copy callynixai/callynix-leads"))
        let first = try await action(log, .waiting)
        #expect(first.whyItWaits == nil && !first.ranByItself)
        await core.send(.declineGitHubAction(actionID: first.id))

        // Auto chosen, then the trust taken back: it waits again, and says why.
        await core.send(.setStepMode(mode: .autoForSafeSteps))
        await core.send(.giveFolderRules(gives: false))
        _ = try await log.first { event -> Bool? in
            if case .standingChanged(let standing) = event, standing.stepMode == .autoForSafeSteps, standing.folderRules?.given == false {
                return true
            }
            return nil
        }
        let seen = await log.events.count
        let senapati = try await waitForSession(.senapati)
        senapati.push([asks("c2", ["action": "clone_repo", "repository": "callynixai/callynix-leads", "reason": "Asked."])])
        let second = try await log.first(after: seen) { event -> GitHubAction? in
            if case .githubActionChanged(let action) = event, action.status == .waiting { return action }
            return nil
        }
        #expect(second.whyItWaits == "Auto for safe steps works only in a folder you trust, and you have not trusted this one.")
        #expect(gh.calls.isEmpty)
        #expect(await core.stepMode(in: fixture.workspace.path) == .autoForSafeSteps)
        #expect(await core.stepMode(in: fixture.records.path) == .askEveryTime)
        await core.shutdown()
    }

    @Test func aFailedRunIsToldToTheMemberAsAFailure() async throws {
        let (core, log) = try await readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("d1", to: "senapati", "Copy it"), saying: "Given out."))
        backend.script(
            .senapati,
            [
                .started(sessionID: "s-1", tools: Self.senapatiTools, sandboxed: true),
                asks("c1", ["action": "clone_repo", "repository": "Denimworld12/missing", "reason": "Asked."]),
            ])
        await core.send(.issueOrder(text: "Copy it"))
        let waiting = try await action(log, .waiting)
        await core.send(.runGitHubAction(actionID: waiting.id))
        let senapati = try #require(backend.sessions(of: .senapati).first)
        try await TestSupport.eventually { senapati.answer(to: "c1") != nil }
        #expect(senapati.answer(to: "c1")?.isError == true)
        #expect(senapati.answer(to: "c1")?.text.contains("Could not resolve to a Repository") == true)
        let failed = try await action(log, .failed)
        #expect(failed.result?.contains("Could not resolve to a Repository") == true)
        await core.shutdown()
    }

    @Test func aWaitingActionIsWithdrawnWhenItsTaskIsStopped() async throws {
        let (core, log) = try await readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("d1", to: "senapati", "Make a repository"), saying: "Given out."))
        backend.script(
            .senapati,
            [
                .started(sessionID: "s-1", tools: Self.senapatiTools, sandboxed: true),
                asks("c1", ["action": "create_repo", "name": "lead-finder", "reason": "For the new work."]),
            ])
        backend.script(.mantri, fixture.turn(saying: "My King, the task was stopped."))
        await core.send(.issueOrder(text: "Make a repository for it"))
        let waiting = try await action(log, .waiting)
        #expect(waiting.writesToGitHub)
        #expect(waiting.command == "gh repo create lead-finder --private")

        await core.send(.stopTask(delegationID: waiting.delegationID))
        let withdrawn = try await action(log, .withdrawn)
        #expect(withdrawn.id == waiting.id)
        await core.send(.runGitHubAction(actionID: waiting.id))
        _ = try await log.settled(core)
        #expect(await log.notices.contains("That GitHub action is no longer waiting, so nothing was run."))
        #expect(gh.calls.isEmpty)
        await core.shutdown()
    }

    @Test func aMemberThatOnlyReadsMayOnlyReadFromGitHub() async throws {
        let (core, log) = try await readyCore()
        backend.script(.mantri, fixture.turn(fixture.delegates("d1", to: "acharya", "Look at the repositories"), saying: "Given out."))
        let acharyaTools = CourtFixture.memberTools[.acharya]! + ["mcp__court__github"]
        backend.script(
            .acharya,
            [
                .started(sessionID: "a-1", tools: acharyaTools, sandboxed: true),
                asks("c1", ["action": "clone_repo", "repository": "Denimworld12/lead-finder", "reason": "To read it."]),
                asks("c2", ["action": "push", "reason": "To send it."]),
                asks("c3", ["action": "list_repos", "owner": "callynixai", "reason": "To find lead-finder."]),
            ])
        await core.send(.issueOrder(text: "Which repositories does callynixai have?"))
        let acharya = try await waitForSession(.acharya)
        try await TestSupport.eventually { acharya.answer(to: "c2") != nil }
        #expect(acharya.answer(to: "c1")?.isError == true)
        #expect(acharya.answer(to: "c1")?.text.contains("ACHARYA may only read from GitHub") == true)
        #expect(acharya.answer(to: "c2")?.text.hasPrefix("Refused: the court can ask the King for only these GitHub actions") == true)
        let list = try await action(log, .waiting)
        #expect(list.command == "gh repo list callynixai --limit 200")
        await core.send(.runGitHubAction(actionID: list.id))
        try await TestSupport.eventually { acharya.answer(to: "c3") != nil }
        #expect(acharya.answer(to: "c3")?.text.contains("callynixai/lead-finder\tA lead finder") == true)
        #expect(gh.calls == ["repo list callynixai --limit 200"])
        await core.shutdown()
    }

    @Test func mantriCannotAskForGitHubItself() async throws {
        let (core, _) = try await readyCore()
        backend.script(
            .mantri,
            fixture.turn(
                [asks("c1", ["action": "list_repos", "owner": "Denimworld12", "reason": "To look."])], saying: "My King, I cannot."))
        await core.send(.issueOrder(text: "List my repositories"))
        let mantri = try await waitForSession(.mantri)
        try await TestSupport.eventually { mantri.answer(to: "c1") != nil }
        #expect(mantri.answer(to: "c1")?.isError == true)
        #expect(mantri.answer(to: "c1")?.text.contains("Give the GitHub work to a member") == true)
        #expect(gh.calls.isEmpty)
        await core.shutdown()
    }

    @Test func checkingGitHubReportsWhoIsSignedIn() async throws {
        let (core, log) = try await readyCore()
        await core.send(.checkGitHub)
        let status = try await log.first { event -> GitHubStatus? in
            if case .githubChanged(let status) = event, status.state != .checking { return status }
            return nil
        }
        #expect(status.activeLogin?.login == "Denimworld12")
        #expect(try await log.snapshot(from: core).github.state == .signedIn)
        await core.shutdown()
    }

    private func waitForSession(_ persona: PersonaID) async throws -> FakeSession {
        try await TestSupport.eventually { !backend.sessions(of: persona).isEmpty }
        return try #require(backend.sessions(of: persona).first)
    }
}

// MARK: - Signing in from the window

@Suite(.removesItsFolders) struct SignInTests {
    private let fixture: CourtFixture

    init() throws {
        fixture = try CourtFixture()
    }

    private func core(registry: BackendRegistry, desktop: (any DesktopOpening)?) throws -> CourtCore {
        try CourtCore(
            court: TestSupport.court(), store: CourtStore(url: fixture.records.appendingPathComponent("court.sqlite")),
            registry: registry, notifier: nil, desktop: desktop, stallAfter: 60, worktreesFolder: fixture.worktrees)
    }

    private func progress(_ log: EventLog, _ id: String, _ stage: SignInProgress.Stage) async throws -> SignInProgress {
        try await log.first { event in
            if case .signInChanged(let progress) = event, progress.id == id, progress.stage == stage { return progress }
            return nil
        }
    }

    @Test func aToolThatSignsInOnlyInTheTerminalOpensItWithItsOwnCommand() async throws {
        let desktop = FakeDesktop()
        let core = try core(registry: BackendRegistry([fixture.backend]), desktop: desktop)
        let log = await EventLog(core)
        await core.send(.checkBackends)
        await core.send(.addAccount(backend: .claude, label: "Work", configPath: fixture.records.appendingPathComponent("work").path))
        await core.send(.signIn(accountID: "claude:ordinary"))
        let opened = try await progress(log, "claude:ordinary", .inTerminal)
        #expect(opened.command == "claude login")
        #expect(opened.detail.contains("then choose Check again"))
        #expect(desktop.terminalCommands == ["claude login"])

        let status = try await log.snapshot(from: core).backends[0].accounts
        #expect(status.first?.signInCommand == "claude login")
        #expect(status.last?.signInCommand.hasPrefix("CONFIG='") == true)
        #expect(status.last?.signInCommand.hasSuffix("/work' claude login") == true)
        #expect(status.allSatisfy { !$0.signsInFromApp })

        await core.send(.signInToGitHub)
        _ = try await progress(log, SignInProgress.githubID, .inTerminal)
        #expect(desktop.terminalCommands.last == "gh auth login")

        // A Terminal that does not open says what to run instead.
        desktop.opensTerminal = false
        await core.send(.signIn(accountID: "claude:ordinary"))
        let failed = try await progress(log, "claude:ordinary", .failed)
        #expect(failed.detail.hasSuffix("claude login"))
        await core.shutdown()
    }

    @Test func aCourtWithNoDesktopSaysWhatToRun() async throws {
        let core = try core(registry: BackendRegistry([fixture.backend]), desktop: nil)
        let log = await EventLog(core)
        await core.send(.signIn(accountID: "claude:ordinary"))
        await core.send(.signInToGitHub)
        _ = try await log.settled(core)
        #expect(await log.notices == [
            "Sign in to Claude Code from the Terminal: claude login", "Sign in to GitHub from the Terminal: gh auth login",
        ])
        await core.shutdown()
    }

    /// Codex signs in from the app: its own `app-server` gives the sign-in page, which opens in the browser,
    /// and says when the King is done; the court then checks again by itself. A stand-in plays Codex.
    @Test func codexSignsInFromTheAppThroughItsOwnAppServer() async throws {
        let folder = try TestSupport.temporaryFolder()
        let codexHome = folder.appendingPathComponent("codex-home")
        let script = folder.appendingPathComponent("codex")
        try """
        #!/bin/sh
        case "$1" in
          --version) echo 'codex-cli 0.166.0'; exit 0 ;;
          login) echo 'Not logged in'; exit 1 ;;
          app-server)
            printf '%s\\n' "$CODEX_HOME" > "\(folder.path)/home-used"
            while IFS= read -r line; do
              case "$line" in
                *login*start*)
                  printf '%s\\n' '{"jsonrpc":"2.0","id":2,"result":{"type":"chatgpt","loginId":"L1","authUrl":"https://auth.example.test/sign-in?code=1"}}'
                  sleep 0.3
                  printf '%s\\n' '{"jsonrpc":"2.0","method":"account/login/completed","params":{"loginId":"L1","success":true,"error":null}}' ;;
              esac
            done ;;
        esac
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let codex = CodexAppServerBackend(
            locator: ProgramLocator(
                program: "codex", explicitPath: script.path, environment: ["PATH": "/usr/bin:/bin", "CODEX_HOME": codexHome.path]),
            homesFolder: folder.appendingPathComponent("homes"))
        let desktop = FakeDesktop()
        let core = try core(registry: BackendRegistry([fixture.backend, codex]), desktop: desktop)
        let log = await EventLog(core)

        await core.send(.signIn(accountID: "codex:ordinary"))
        let inBrowser = try await progress(log, "codex:ordinary", .inBrowser)
        #expect(inBrowser.address == "https://auth.example.test/sign-in?code=1")
        #expect(desktop.browserPages == [URL(string: "https://auth.example.test/sign-in?code=1")!])
        #expect(desktop.terminalCommands.isEmpty)
        _ = try await progress(log, "codex:ordinary", .done)
        // It signed in where `codex login` would have: the King's own Codex folder.
        #expect(
            (try? String(contentsOf: folder.appendingPathComponent("home-used"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) == codexHome.path)
        // And the court checked again by itself.
        _ = try await log.first { event -> Bool? in
            if case .readinessChanged(let readiness) = event, readiness != .checking { return true }
            return nil
        }
        #expect(try await log.snapshot(from: core).backends.first { $0.id == .codex }?.accounts.first?.signsInFromApp == true)
        await core.shutdown()
    }
}

// MARK: - The real gh, read-only

/// Asks the real `gh` on this Mac who is signed in, and lists an owner's
/// repositories, as a King's click would. Only reads. Skipped unless
/// MANTRI_LIVE_GH=1; MANTRI_LIVE_GH_OWNER names the owner to list.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MANTRI_LIVE_GH"] == "1")) struct LiveGitHubTests {
    @Test func theRealGhSaysWhoIsSignedInAndListsRepositories() async throws {
        let cli = GitHubCLI()
        let status = await cli.status(now: Date())
        #expect(status.state == .signedIn)
        let login = try #require(status.activeLogin)
        let owner = ProcessInfo.processInfo.environment["MANTRI_LIVE_GH_OWNER"] ?? login.login
        let request = try GitHubRequest.make(from: ["action": "list_repos", "owner": owner], workspace: nil).get()
        let outcome = await cli.run(request)
        #expect(outcome.succeeded)
        print("gh \(status.version ?? "?"), signed in as \(login.login); \(request.command) listed \(outcome.said.split(separator: "\n").count) repositories")
    }
}

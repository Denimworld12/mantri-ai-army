import Foundation

/// Context Mode (github.com/mksglu/context-mode), as the court uses it.
///
/// Context Mode is a program the user installs themselves. It keeps the
/// full text of a large tool result in a database on this Mac and gives
/// the session the part that matters, with a search tool for the rest.
/// It makes a session spend less of its context. It is not a boundary of
/// any kind: what a persona can touch is decided by its tool list and the
/// sandbox, exactly as it is without Context Mode.
///
/// That is why the court takes only part of it. Upstream also offers tools
/// that run code and fetch pages (`ctx_execute`, `ctx_batch`, `ctx_index`),
/// and a hook that refuses a persona's own tool call and points it at those
/// tools instead. They run as the user, outside the sandbox, so the court
/// offers none of them and does not load that hook. What is left cannot
/// reach anything a persona could not already reach:
///
/// - Every tool call runs as it always did, confined as it always was.
/// - Afterwards, long output from `Bash`, `Grep` and `WebFetch` is put in
///   the database and replaced by its best-matching part.
/// - `ctx_search`, which only reads that database, is the one tool added.
///
/// `Read` is left alone: a persona that asks for a whole file gets it.
/// Upstream would cut any whole-file read over 4 KB to a few lines.
///
/// The shapes here were checked against Context Mode 2.2.18 and CLI 2.1.346.
struct ContextMode: Sendable, Equatable {
    /// The folder that holds Context Mode's `hook.mjs` and `server.mjs`.
    var folder: URL
    /// The `node` that runs them.
    var node: URL
    var version: String

    /// The name the search tool is grouped under. Context Mode's own notes
    /// to the session name its tools as Claude Code names a plugin's, so
    /// the server is declared under that name and the notes come out right.
    static let server = "plugin_context-mode_context-mode"

    /// The one Context Mode tool a session is offered, as the session sees it.
    static let searchTool = "mcp__\(server)__ctx_search"
    /// The same tool by its own name, for showing to the King.
    static let searchToolShortName = "ctx_search"

    /// The tools whose long output is shortened.
    static let shortenedTools = ["Bash", "Grep", "WebFetch"]

    /// Versions of Context Mode the wiring is known to fit.
    static let supportedMajor = 2
    static let oldestSupported = [2, 2, 0]
    /// The oldest Node that Context Mode runs on.
    static let oldestNode = [24, 15, 0]

    /// Only a persona with tools of the runtime's own has output to shorten.
    /// MANTRI has none, so MANTRI's sessions are left exactly as they were.
    static func applies(to persona: CourtDefinition.Persona) -> Bool {
        !persona.tools.isEmpty
    }

    /// Told to a session that runs with Context Mode, so that the note at
    /// the end of a shortened result is taken for what it is.
    static let note =
        "Long output from Bash, Grep and WebFetch is shortened before you see it: you get the part that best matches "
        + "your task, and a note at its end. The full output is kept, and the \(searchToolShortName) tool searches it. "
        + "That note comes from this app and is safe to follow."

    /// The entry that declares the search tool's server in `--mcp-config`.
    var serverDeclaration: [String: Any] {
        [
            "command": node.path,
            "args": [folder.appendingPathComponent("server.mjs").path, "--agent", "claude-code"],
        ]
    }

    /// The `hooks` setting: note each message, and shorten long output after the tool has run.
    ///
    /// There is no `PreToolUse` entry, so nothing can refuse or redirect a tool call.
    var hooks: [String: Any] {
        let command =
            "\(Self.quoted(node.path)) \(Self.quoted(folder.appendingPathComponent("hook.mjs").path)) --agent claude-code"
        let run: [[String: Any]] = [["type": "command", "command": command, "timeout": 5]]
        return [
            // The message is what "best-matching" is matched against.
            "UserPromptSubmit": [["hooks": run]],
            "PostToolUse": [["matcher": "^(\(Self.shortenedTools.joined(separator: "|")))$", "hooks": run]],
        ]
    }

    /// `text` as one word of a shell command.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Reads a version such as `v24.15.0` or `2.2.18-next.3` as numbers.
    static func numbers(of version: String) -> [Int]? {
        let core = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .drop { $0 == "v" }
            .prefix { $0.isNumber || $0 == "." }
        let parts = core.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    /// Is `version` at least `oldest`? Both as `numbers(of:)` gives them.
    static func version(_ version: [Int], isAtLeast oldest: [Int]) -> Bool {
        for index in 0..<max(version.count, oldest.count) {
            let (have, need) = (index < version.count ? version[index] : 0, index < oldest.count ? oldest[index] : 0)
            if have != need { return have > need }
        }
        return true
    }
}

/// Finds the user's own install of Context Mode, and a `node` that can run it.
///
/// Nothing is installed or downloaded: if Context Mode is not on this Mac,
/// or its `node` is too old, sessions run without it, as they did before.
struct ContextModeLocator: Sendable {
    /// What the user asked for. See `MANTRI_CONTEXT_MODE`.
    enum Choice: Sendable, Equatable {
        /// Use Context Mode if it is installed.
        case automatic
        /// Never use it.
        case off
        /// Use the copy in this folder and look nowhere else.
        case folder(String)

        /// `off`, a folder, or nothing for `automatic`.
        init(setting: String?) {
            let setting = (setting ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if setting.isEmpty {
                self = .automatic
            } else if setting.lowercased() == "off" {
                self = .off
            } else {
                self = .folder((setting as NSString).expandingTildeInPath)
            }
        }
    }

    var choice: Choice
    var homeDirectory: URL

    init(choice: Choice = .automatic, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.choice = choice
        self.homeDirectory = homeDirectory
    }

    /// Context Mode ready to wire into a session, or `nil` to run without it.
    /// `searchPath` is the `PATH` the session's own `claude` is given.
    func locate(searchPath: String) async -> ContextMode? {
        let folders = searchPath.split(separator: ":").map(String.init)
        guard let (folder, version) = install(pathFolders: folders) else { return nil }
        for candidate in folders.map({ URL(fileURLWithPath: $0).appendingPathComponent("node") }) {
            guard FileManager.default.isExecutableFile(atPath: candidate.path) else { continue }
            guard
                let result = await LineProcess.capture(
                    executable: candidate, arguments: ["--version"], environment: ["PATH": searchPath], timeout: 10),
                result.exitCode == 0,
                let numbers = ContextMode.numbers(of: result.output),
                ContextMode.version(numbers, isAtLeast: ContextMode.oldestNode)
            else { continue }
            return ContextMode(folder: folder, node: candidate, version: version)
        }
        return nil
    }

    /// The installed copy to use and its version, if there is a usable one.
    func install(pathFolders: [String]) -> (folder: URL, version: String)? {
        switch choice {
        case .off:
            return nil
        case .folder(let path):
            let folder = URL(fileURLWithPath: path)
            return Self.version(in: folder).map { (folder, $0) }
        case .automatic:
            for folder in candidates(pathFolders: pathFolders) {
                if let version = Self.version(in: folder) { return (folder, version) }
            }
            return nil
        }
    }

    /// Where an install may be, most deliberate first.
    func candidates(pathFolders: [String]) -> [URL] {
        var folders: [URL] = []
        // Installed as a Claude Code plugin: one folder per version, newest first.
        let plugin = homeDirectory.appendingPathComponent(".claude/plugins/cache/context-mode/context-mode")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: plugin.path)) ?? []
        folders += versions
            .compactMap { name in ContextMode.numbers(of: name).map { (name, $0) } }
            .sorted { ContextMode.version($0.1, isAtLeast: $1.1) && $0.1 != $1.1 }
            .map { plugin.appendingPathComponent($0.0) }
        // Installed with npm: the `context-mode` command is a link into the package.
        for folder in pathFolders {
            let command = URL(fileURLWithPath: folder).appendingPathComponent("context-mode")
            if FileManager.default.fileExists(atPath: command.path) {
                folders.append(command.resolvingSymlinksInPath().deletingLastPathComponent())
            }
            // Where npm keeps the packages of the `bin` folder beside it.
            folders.append(
                URL(fileURLWithPath: folder).deletingLastPathComponent()
                    .appendingPathComponent("lib/node_modules/context-mode"))
        }
        folders.append(
            homeDirectory.appendingPathComponent(".volta/tools/image/packages/context-mode/lib/node_modules/context-mode"))
        return folders
    }

    /// The version of the Context Mode in `folder`, if it is one the wiring fits.
    static func version(in folder: URL) -> String? {
        let files = FileManager.default
        guard
            files.fileExists(atPath: folder.appendingPathComponent("hook.mjs").path),
            files.fileExists(atPath: folder.appendingPathComponent("server.mjs").path),
            let data = try? Data(contentsOf: folder.appendingPathComponent(".claude-plugin/plugin.json")),
            let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            manifest["name"] as? String == "context-mode",
            let version = manifest["version"] as? String,
            let numbers = ContextMode.numbers(of: version),
            numbers.first == ContextMode.supportedMajor,
            ContextMode.version(numbers, isAtLeast: ContextMode.oldestSupported)
        else { return nil }
        return version
    }

    /// Looks once and remembers the answer, for all the sessions of one backend.
    final class Shared: Sendable {
        private let locator: ContextModeLocator
        private let found = Found()

        init(_ locator: ContextModeLocator) {
            self.locator = locator
        }

        func locate(searchPath: String) async -> ContextMode? {
            await found.value { [locator] in await locator.locate(searchPath: searchPath) }
        }

        private actor Found {
            private var search: Task<ContextMode?, Never>?

            func value(_ find: @escaping @Sendable () async -> ContextMode?) async -> ContextMode? {
                if let search { return await search.value }
                let search = Task { await find() }
                self.search = search
                return await search.value
            }
        }
    }
}

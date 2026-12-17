import Foundation

/// The `COPILOT_HOME` a Copilot session runs in: a folder the app owns, one
/// per account, holding the court's own `settings.json`, the court's persona
/// files, and the account's sign-in.
///
/// Copilot reads everything from `COPILOT_HOME`: settings (hooks among
/// them), MCP servers, skills, agents, plugins, permissions. So the court
/// never runs in the user's own Copilot folder. Copilot keeps the sign-in
/// token itself in the system keychain, under the account's host and login;
/// what names it is the `loggedInUsers` and `lastLoggedInUser` entries of
/// `config.json`. Those two entries, and nothing else, are copied from the
/// account's own folder each time a session starts, so a session is signed
/// in exactly when the user's own Copilot is. This was checked against
/// Copilot 1.0.128.
struct CopilotHome: Sendable {
    /// The folder the app owns, given to Copilot as `COPILOT_HOME`.
    var folder: URL
    /// The folder the account's sign-in lives in: the user's own Copilot
    /// folder for the ordinary account, or the account's own folder.
    var signInFolder: URL

    /// The `config.json` entries that say who is signed in.
    static let signInKeys = ["loggedInUsers", "lastLoggedInUser"]
    /// The `config.json` entries never kept in the app's home. A folder
    /// Copilot trusts has its own tool servers (`.mcp.json`,
    /// `.github/mcp.json`) started, outside the sandbox, since the court's
    /// relay needs `sandboxMcpServers` off. Checked against Copilot 1.0.128:
    /// a trusted folder's server ran, an untrusted folder's did not.
    static let neverKept = ["trustedFolders"]

    /// What every court session's Copilot is configured with.
    ///
    /// - The sandbox is on, with no network for commands, no way for a
    ///   command to step out of it (`allowBypass`), and no credentials handed
    ///   to it. Sessions are also started with `--sandbox`, so a Mac that
    ///   cannot run the sandbox fails every command rather than running it
    ///   unconfined.
    /// - The court's relay is a local tool server; it runs outside the
    ///   sandbox (`sandboxMcpServers: false`) so that it can reach the app.
    ///   It is the app's own program and carries only the court's tools.
    /// - Hooks, memory and the question form are off.
    static var settings: [String: Any] { [
        "sandbox": [
            "enabled": true,
            "sandboxMcpServers": false,
            "allowBypass": false,
            "addCurrentWorkingDirectory": true,
            "auth": ["git": false, "gh": false],
            "userPolicy": ["network": ["allowOutbound": false, "allowLocalNetwork": false]],
        ],
        "disableAllHooks": true,
        "memory": false,
        "askUser": false,
    ] }

    /// The app-owned home for `account`, under `root`.
    static func forAccount(
        _ account: BackendAccount, under root: URL, environment: [String: String], homeDirectory: URL
    ) -> CopilotHome {
        let safe = account.id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let signIn: URL
        if let folder = account.configDirectory {
            signIn = folder
        } else if let configured = environment["COPILOT_HOME"], !configured.isEmpty {
            signIn = URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)
        } else {
            signIn = homeDirectory.appendingPathComponent(".copilot")
        }
        return CopilotHome(folder: root.appendingPathComponent(String(safe)), signInFolder: signIn)
    }

    var settingsFile: URL { folder.appendingPathComponent("settings.json") }
    var configFile: URL { folder.appendingPathComponent("config.json") }
    var agentsFolder: URL { folder.appendingPathComponent("agents") }
    var sessionsFolder: URL { folder.appendingPathComponent("session-state") }
    /// Where the court's relay sockets are made. Outside every folder a
    /// session may write in.
    var relayFolder: URL { folder.appendingPathComponent("relay") }

    /// The session folder Copilot keeps for the conversation `sessionID`.
    func sessionFolder(_ sessionID: String) -> URL {
        sessionsFolder.appendingPathComponent(sessionID)
    }

    /// Makes the folder ready for a session: the court's settings and the
    /// account's sign-in. Returns `false` if the folder could not be made. A
    /// missing sign-in is not an error here: Copilot then has nobody signed in.
    @discardableResult
    func prepare() -> Bool {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try manager.createDirectory(at: agentsFolder, withIntermediateDirectories: true)
            try manager.createDirectory(at: relayFolder, withIntermediateDirectories: true)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: relayFolder.path)
            try writeIfChanged(Self.json(Self.settings), to: settingsFile)
            try copySignIn()
        } catch {
            return false
        }
        return true
    }

    /// Writes the persona file a session runs as, and returns its agent name.
    func writeAgent(_ text: String, named name: String) throws {
        try writeIfChanged(Data(text.utf8), to: agentsFolder.appendingPathComponent("\(name).agent.md"))
    }

    /// Copies who is signed in from the account's own `config.json` into the
    /// app's, keeping what Copilot itself added there. With nobody signed in
    /// there, nobody is signed in here either.
    private func copySignIn() throws {
        let source = Self.readConfig(signInFolder.appendingPathComponent("config.json"))
        var config = Self.readConfig(configFile)
        let before = config.map { Self.json($0) }
        var updated = config ?? [:]
        for key in Self.signInKeys {
            updated[key] = source?[key]
        }
        for key in Self.neverKept {
            updated[key] = nil
        }
        config = updated
        let after = Self.json(updated)
        guard before != after else { return }
        try writeIfChanged(after, to: configFile)
    }

    /// Reads a Copilot `config.json`, which starts with `//` comment lines.
    static func readConfig(_ url: URL) -> [String: Any]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let body = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
    }

    private func writeIfChanged(_ data: Data, to url: URL) throws {
        if let current = try? Data(contentsOf: url), current == data { return }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8)
    }
}

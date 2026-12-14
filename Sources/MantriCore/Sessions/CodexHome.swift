import Foundation

/// The `CODEX_HOME` a Codex session runs in: a folder the app owns, one per
/// account, holding the app's own `config.toml` and a link to the account's
/// sign-in.
///
/// Codex's `app-server` has no flag to leave the user's own configuration
/// out, and reads it from `CODEX_HOME`. So the court never runs in the
/// user's own Codex folder: it runs in this one, where the configuration is
/// the court's and the only thing borrowed is `auth.json`, by a symbolic
/// link. Codex writes a refreshed sign-in through the link, so the user's
/// own file stays current; this was checked against Codex 0.166.0, whose
/// sign-in writer opens the file in place rather than replacing it. Should a
/// later Codex replace the link with a file of its own, `prepare` notices,
/// carries the newer sign-in back to the user's file, and links it again.
struct CodexHome: Sendable {
    /// The folder the app owns, given to Codex as `CODEX_HOME`.
    var folder: URL
    /// The folder the account's sign-in lives in: the user's own Codex
    /// folder for the ordinary account, or the account's own folder.
    var signInFolder: URL

    /// What every court session's Codex is configured with. Everything that
    /// could give a session a tool the court did not choose is off: helpers
    /// of Codex's own (`multi_agent`), plugins, apps, browser and computer
    /// use, hooks, memories. The project's own `AGENTS.md` is not read
    /// (`project_doc_max_bytes = 0`): a persona's instructions are the court's.
    /// Skills are switched off one by one when each session starts, because
    /// Codex finds them in the working folder; see `CodexAppServerBackend`.
    static let configuration = """
        # Written by MANTRI AI Army. The court's sessions run with this
        # configuration only; the user's own Codex settings are not read.
        web_search = "disabled"
        project_doc_max_bytes = 0

        [features]
        multi_agent = false
        apps = false
        plugins = false
        browser_use = false
        computer_use = false
        image_generation = false
        goals = false
        hooks = false
        view_image = false
        tool_suggest = false
        skill_search = false
        memories = false
        sleep_tool = false

        [skills.bundled]
        enabled = false

        """

    /// The app-owned home for `account`, under `root`.
    static func forAccount(
        _ account: BackendAccount, under root: URL, environment: [String: String], homeDirectory: URL
    ) -> CodexHome {
        let safe = account.id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let signIn: URL
        if let folder = account.configDirectory {
            signIn = folder
        } else if let configured = environment["CODEX_HOME"], !configured.isEmpty {
            signIn = URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)
        } else {
            signIn = homeDirectory.appendingPathComponent(".codex")
        }
        return CodexHome(folder: root.appendingPathComponent(String(safe)), signInFolder: signIn)
    }

    var authFile: URL { folder.appendingPathComponent("auth.json") }
    var signInFile: URL { signInFolder.appendingPathComponent("auth.json") }
    var configFile: URL { folder.appendingPathComponent("config.toml") }

    /// Makes the folder ready for a session: the court's configuration, and
    /// the link to the sign-in. Returns `false` if the folder could not be
    /// made. A missing sign-in is not an error here: Codex then reports
    /// that nobody is signed in.
    @discardableResult
    func prepare() -> Bool {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeConfiguration()
        } catch {
            return false
        }
        relink()
        return true
    }

    /// Writes the court's configuration unless the file already starts
    /// with it. What Codex added below it, the skills a session switched
    /// off, is kept: removing it while another session starts could let a
    /// skill back in.
    private func writeConfiguration() throws {
        let current = (try? String(contentsOf: configFile, encoding: .utf8)) ?? ""
        guard !current.hasPrefix(Self.configuration) else { return }
        try Self.configuration.write(to: configFile, atomically: true, encoding: .utf8)
    }

    /// Points `auth.json` at the account's sign-in. A file Codex left in
    /// the link's place holds a sign-in newer than the user's own if it was
    /// written later; it is carried back first, so the refresh is not lost.
    func relink() {
        let manager = FileManager.default
        let linkPath = authFile.path
        let target = signInFile.path
        if let destination = try? manager.destinationOfSymbolicLink(atPath: linkPath) {
            if destination == target { return }
            try? manager.removeItem(atPath: linkPath)
        } else if manager.fileExists(atPath: linkPath) {
            // A regular file: Codex replaced the link.
            if Self.modified(linkPath) > Self.modified(target),
                let data = manager.contents(atPath: linkPath)
            {
                try? data.write(to: signInFile, options: .atomic)
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
            }
            try? manager.removeItem(atPath: linkPath)
        }
        guard manager.fileExists(atPath: target) else { return }
        try? manager.createSymbolicLink(atPath: linkPath, withDestinationPath: target)
    }

    private static func modified(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
    }
}

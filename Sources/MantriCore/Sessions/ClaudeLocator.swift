import Foundation

/// Finds the user's own `claude` program.
///
/// An app started from the Dock does not get the shell's `PATH`, so looking
/// there is not enough: the usual install folders are checked too, and the
/// login shell is asked last.
struct ClaudeLocator: Sendable {
    /// Set to use one exact program and skip the search.
    var explicitPath: String?
    var environment: [String: String]
    var homeDirectory: URL

    init(
        explicitPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.explicitPath = explicitPath
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    /// Folders that commonly hold `claude` or the tools it starts.
    var usualFolders: [String] {
        let home = homeDirectory.path
        return [
            "\(home)/.local/bin",
            "\(home)/.claude/local",
            "\(home)/.volta/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
    }

    private var pathFolders: [String] {
        (environment["PATH"] ?? "").split(separator: ":").map(String.init)
    }

    func locate() async -> URL? {
        if let explicitPath {
            return Self.isProgram(explicitPath) ? URL(fileURLWithPath: explicitPath) : nil
        }
        for folder in pathFolders + usualFolders {
            let candidate = "\(folder)/claude"
            if Self.isProgram(candidate) { return URL(fileURLWithPath: candidate) }
        }
        return await askLoginShell()
    }

    /// The `PATH` to give `claude`, so the programs it starts can be found
    /// even when the app itself was started without the shell's `PATH`.
    func searchPath(for program: URL) -> String {
        var folders = pathFolders
        let additions = [program.deletingLastPathComponent().path] + usualFolders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        for folder in additions where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders.joined(separator: ":")
    }

    private func askLoginShell() async -> URL? {
        let shell = environment["SHELL"] ?? "/bin/zsh"
        guard Self.isProgram(shell) else { return nil }
        // Markers fence the answer off from anything the shell's start-up files print.
        let script = "printf '<<%s>>' \"$(command -v claude)\""
        guard
            let result = await LineProcess.capture(
                executable: URL(fileURLWithPath: shell), arguments: ["-ilc", script],
                environment: environment, timeout: 10),
            let start = result.output.range(of: "<<"),
            let end = result.output.range(of: ">>", range: start.upperBound..<result.output.endIndex)
        else { return nil }
        let path = String(result.output[start.upperBound..<end.lowerBound])
        return Self.isProgram(path) ? URL(fileURLWithPath: path) : nil
    }

    private static func isProgram(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }
}

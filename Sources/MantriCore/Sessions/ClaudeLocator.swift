import Foundation

/// Finds the user's own `claude` program.
typealias ClaudeLocator = ProgramLocator

/// Finds one of the user's own CLI programs: `claude`, `codex`.
///
/// An app started from the Dock does not get the shell's `PATH`, so looking
/// there is not enough: the usual install folders are checked too, and the
/// login shell is asked last.
///
/// On Windows only `.exe` programs are looked for: npm's `.cmd` stand-ins run
/// through `cmd.exe`, which cuts a session's long arguments short (see
/// `WindowsLaunch`). There is no login shell to ask.
struct ProgramLocator: Sendable {
    /// The program's name, as it is typed in the Terminal.
    var program: String
    /// Set to use one exact program and skip the search.
    var explicitPath: String?
    var environment: [String: String]
    var homeDirectory: URL

    init(
        program: String = "claude",
        explicitPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.program = program
        self.explicitPath = explicitPath
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    /// Folders that commonly hold the program or the tools it starts.
    var usualFolders: [String] {
        let home = homeDirectory.path
        #if os(Windows)
        return Self.usualWindowsFolders(home: home, environment: environment)
        #else
        return [
            "\(home)/.local/bin",
            "\(home)/.claude/local",
            "\(home)/.volta/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        #endif
    }

    /// Where Windows installs put `claude.exe` and `codex.exe`: Claude Code's
    /// own installer, Codex's, WinGet's links, and the real Codex program
    /// inside npm's package, whose `codex.cmd` is not used.
    static func usualWindowsFolders(home: String, environment: [String: String]) -> [String] {
        let local = Host.value(of: "LOCALAPPDATA", in: environment).flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/AppData/Local"
        let roaming = Host.value(of: "APPDATA", in: environment).flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/AppData/Roaming"
        let codexPackage = "\(roaming)/npm/node_modules/@openai/codex/vendor"
        return [
            "\(home)/.local/bin",
            "\(local)/Programs/OpenAI/Codex/bin",
            "\(local)/Microsoft/WinGet/Links",
            "\(codexPackage)/x86_64-pc-windows-msvc/codex",
            "\(codexPackage)/aarch64-pc-windows-msvc/codex",
        ]
    }

    /// Folders Windows' own programs live in, which a session's commands
    /// need: PowerShell among them.
    private var windowsSystemFolders: [String] {
        let root = Host.value(of: "SystemRoot", in: environment).flatMap { $0.isEmpty ? nil : $0 } ?? "C:/Windows"
        return ["\(root)/System32", root, "\(root)/System32/Wbem", "\(root)/System32/WindowsPowerShell/v1.0"]
    }

    private var pathFolders: [String] {
        Host.pathFolders(Host.value(of: "PATH", in: environment))
    }

    func locate() async -> URL? {
        if let explicitPath {
            return Self.isProgram(explicitPath) ? URL(fileURLWithPath: explicitPath) : nil
        }
        for folder in pathFolders + usualFolders where !Host.isWindowsDrive(folder) {
            let candidate = "\(folder)/\(Host.programFile(program))"
            if Self.isProgram(candidate) { return URL(fileURLWithPath: candidate) }
        }
        return await askLoginShell()
    }

    /// The `PATH` to give the program, so the programs it starts can be found
    /// even when the app itself was started without the shell's `PATH`.
    /// Windows' own folders are left out: a Windows program started from
    /// WSL2 runs outside Linux, and outside the session's sandbox.
    func searchPath(for program: URL) -> String {
        var folders = pathFolders.filter { !Host.isWindowsDrive($0) }
        #if os(Windows)
        let system = windowsSystemFolders
        #else
        let system = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        #endif
        let additions = [program.deletingLastPathComponent().path] + usualFolders + system
        for folder in additions where !folders.contains(folder) {
            folders.append(folder)
        }
        return Host.path(of: folders)
    }

    private func askLoginShell() async -> URL? {
        #if os(Windows)
        return nil
        #else
        let shell = environment["SHELL"] ?? Host.fallbackShell
        guard Self.isProgram(shell) else { return nil }
        // Markers fence the answer off from anything the shell's start-up files print.
        let script = "printf '<<%s>>' \"$(command -v \(program))\""
        guard
            let result = await LineProcess.capture(
                executable: URL(fileURLWithPath: shell), arguments: ["-ilc", script],
                environment: environment, timeout: 10),
            let start = result.output.range(of: "<<"),
            let end = result.output.range(of: ">>", range: start.upperBound..<result.output.endIndex)
        else { return nil }
        let path = String(result.output[start.upperBound..<end.lowerBound])
        return Self.isProgram(path) && !Host.isWindowsDrive(path) ? URL(fileURLWithPath: path) : nil
        #endif
    }

    private static func isProgram(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        #if os(Windows)
        if WindowsLaunch.refusal(toStart: path) != nil { return false }
        #endif
        return FileManager.default.isExecutableFile(atPath: path)
    }
}

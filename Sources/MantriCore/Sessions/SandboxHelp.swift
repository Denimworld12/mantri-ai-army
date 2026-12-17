import Foundation

/// What to tell the King when Claude Code cannot confine its commands.
///
/// MANTRI stops any session whose commands are not confined to the working
/// folder. On the Mac, Claude Code's sandbox is built in. On Linux, WSL2
/// included, it needs two programs that are often not installed:
/// bubblewrap (`bwrap`) and `socat`. Without them Claude Code runs every
/// command unconfined, so MANTRI stops each Claude session, as it should.
/// This says plainly what to install. Nothing is installed for the King.
/// On native Windows Claude Code's own sandbox is new and not proven on the
/// PC, so MANTRI does not rely on it, offers nothing to install, and keeps
/// Claude Code to work that runs no commands.
public enum SandboxHelp {
    /// The reason a session that reported its sandbox off is stopped.
    public static let notConfined = "Stopped for safety: commands could not be confined to the working folder."

    /// The programs Claude Code's sandbox needs on Linux, with the package
    /// each comes in on Ubuntu.
    static let linuxPrograms: [(program: String, package: String)] = [("bwrap", "bubblewrap"), ("socat", "socat")]

    /// The packages Claude Code's sandbox needs that are not installed,
    /// looked for in `path` and the usual system folders. Always empty on
    /// the Mac, where nothing is needed.
    public static func missingForClaude(path: String? = ProcessInfo.processInfo.environment["PATH"]) -> [String] {
        #if os(macOS)
        return []
        #elseif os(Linux)
        let folders = Host.pathFolders(path) + ["/usr/local/bin", "/usr/bin", "/bin"]
        return linuxPrograms.filter { needed in
            !folders.contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + needed.program) }
        }.map(\.package)
        #elseif os(Windows)
        return []
        #else
        #error("Say what Claude Code's sandbox needs on this platform.")
        #endif
    }

    /// What is missing, and how to install it, when some is; else `nil`.
    public static func whatToInstall(path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
        advice(missing: missingForClaude(path: path))
    }

    /// What to say when the packages `missing` are not installed.
    static func advice(missing: [String]) -> String? {
        guard !missing.isEmpty else { return nil }
        let named = missing.joined(separator: " and ")
        return "Claude Code's sandbox needs \(named), which \(missing.count == 1 ? "is" : "are") not installed. "
            + "Until \(missing.count == 1 ? "it is" : "they are"), MANTRI stops every Claude session for safety. "
            + "Install \(missing.count == 1 ? "it" : "them") with: sudo apt-get install \(missing.joined(separator: " "))"
    }

    /// Why nothing can be installed for Claude Code's sandbox on Windows,
    /// and what to use for building work instead.
    static let windowsAdvice =
        "Claude Code's Windows sandbox is new and not proven on this PC, so MANTRI does not rely on it and lets "
        + "Claude Code do only work that runs no commands. "
        + "For building work, set up Codex's Windows sandbox (run `\(CodexWindowsSandbox.setupCommand)`), "
        + "or use MANTRI's Linux route (WSL2)."

    /// What to tell the King after a session was stopped for `notConfined`.
    public static func afterStop(path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
        #if os(macOS)
        return nil
        #elseif os(Linux)
        return whatToInstall(path: path)
            ?? "bubblewrap and socat are installed, but Claude Code still could not start its sandbox. "
            + "On Ubuntu 24.04 and later the system's AppArmor rules can block it: "
            + "see https://code.claude.com/docs/en/sandbox-troubleshooting.md#apparmor-restriction-stops-bubblewrap"
        #elseif os(Windows)
        return windowsAdvice
        #else
        #error("Say what to do when Claude Code's sandbox did not start on this platform.")
        #endif
    }
}

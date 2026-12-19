import Foundation

/// What differs about the computer MANTRI runs on, in what it says and where
/// it looks.
///
/// Every platform split in MantriCore names each platform it supports, and
/// stops the build on any other with `#error`, so a new platform (Windows is
/// planned) fills in a branch of its own instead of falling into another's.
enum Host {
    /// How the court names the computer to the King.
    #if os(macOS)
    static let thisComputer = "this Mac"
    #elseif os(Linux)
    static let thisComputer = "this computer"
    #else
    #error("Name this platform's computer for the King.")
    #endif

    /// The shell asked for a program's place when the user's own is not known.
    #if os(macOS)
    static let fallbackShell = "/bin/zsh"
    #elseif os(Linux)
    static let fallbackShell = "/bin/bash"
    #else
    #error("Choose this platform's login shell, or how else to find a program.")
    #endif

    /// What separates the folders in `PATH`.
    #if os(macOS) || os(Linux)
    static let pathSeparator: Character = ":"
    #else
    #error("Give this platform's PATH separator.")
    #endif

    /// The folders in a `PATH`, in order.
    static func pathFolders(_ path: String?) -> [String] {
        (path ?? "").split(separator: pathSeparator).map(String.init)
    }

    /// A `PATH` made of `folders`.
    static func path(of folders: [String]) -> String {
        folders.joined(separator: String(pathSeparator))
    }

    /// The name of Claude Code's tool that runs commands.
    #if os(macOS) || os(Linux)
    static let claudeShellTool = "Bash"
    #else
    #error("Name Claude Code's command tool on this platform.")
    #endif

    /// Whether `path` is in a Windows drive, as Linux in WSL2 sees one:
    /// `/mnt/c/...`. WSL2 adds the Windows `PATH` to Linux's, so the
    /// Windows copies of `claude` and `codex` are found there. They run
    /// outside Linux, where Claude Code has no sandbox, and are never used.
    static func isWindowsDrive(_ path: String) -> Bool {
        #if os(macOS)
        return false
        #elseif os(Linux)
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 2 && parts[0] == "mnt" && parts[1].count == 1 && parts[1].first?.isLetter == true
        #else
        #error("Say whether a path is outside this platform's own system.")
        #endif
    }
}

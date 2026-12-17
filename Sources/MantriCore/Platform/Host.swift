import Foundation

/// What differs about the computer MANTRI runs on, in what it says and where
/// it looks.
///
/// Every platform split in MantriCore names each platform it supports, and
/// stops the build on any other with `#error`, so a new platform fills in a
/// branch of its own instead of falling into another's.
enum Host {
    /// Whether this is Windows itself, not Linux in WSL2. Claude Code cannot
    /// confine commands there, so the court's rules for it differ: see
    /// `HostRules`.
    #if os(Windows)
    static let isNativeWindows = true
    #elseif os(macOS) || os(Linux)
    static let isNativeWindows = false
    #else
    #error("Say whether this platform is Windows.")
    #endif

    /// How the court names the computer to the King.
    #if os(macOS)
    static let thisComputer = "this Mac"
    #elseif os(Linux)
    static let thisComputer = "this computer"
    #elseif os(Windows)
    static let thisComputer = "this PC"
    #else
    #error("Name this platform's computer for the King.")
    #endif

    /// The shell asked for a program's place when the user's own is not
    /// known. Windows has no login shell that knows more than `PATH` and
    /// the usual folders: see `ProgramLocator`.
    #if os(macOS)
    static let fallbackShell = "/bin/zsh"
    #elseif os(Linux)
    static let fallbackShell = "/bin/bash"
    #elseif os(Windows)
    #else
    #error("Choose this platform's login shell, or how else to find a program.")
    #endif

    /// What separates the folders in `PATH`.
    #if os(macOS) || os(Linux)
    static let pathSeparator: Character = ":"
    #elseif os(Windows)
    static let pathSeparator: Character = ";"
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

    /// The value of the variable `name` in `environment`. Windows does not
    /// tell `Path` from `PATH`, and usually spells it `Path`.
    static func value(of name: String, in environment: [String: String]) -> String? {
        #if os(macOS) || os(Linux)
        return environment[name]
        #elseif os(Windows)
        if let exact = environment[name] { return exact }
        return environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        #else
        #error("Say whether this platform's variable names tell case apart.")
        #endif
    }

    /// Sets the variable `name` in `environment`, or removes it for `nil`.
    /// On Windows any spelling of it in another case goes first, so a
    /// program is never given two of it.
    static func set(_ name: String, to value: String?, in environment: inout [String: String]) {
        #if os(Windows)
        for key in environment.keys where key != name && key.caseInsensitiveCompare(name) == .orderedSame {
            environment[key] = nil
        }
        #elseif os(macOS) || os(Linux)
        #else
        #error("Say whether this platform's variable names tell case apart.")
        #endif
        environment[name] = value
    }

    /// The file a program typed as `program` is kept in. On Windows only a
    /// real program (`.exe`) is ever started: never a `.cmd` or `.bat`, such
    /// as npm's, whose arguments go through `cmd.exe`, which cuts a long
    /// line short and has let quoting through before.
    static func programFile(_ program: String) -> String {
        #if os(macOS) || os(Linux)
        return program
        #elseif os(Windows)
        return program.lowercased().hasSuffix(".exe") ? program : program + ".exe"
        #else
        #error("Name a program's file on this platform.")
        #endif
    }

    /// The device that reads as empty and takes in anything written to it.
    #if os(macOS) || os(Linux)
    static let nullDevice = "/dev/null"
    #elseif os(Windows)
    static let nullDevice = "NUL"
    #else
    #error("Name this platform's null device.")
    #endif

    /// Whether `path` names a place from the top of a disk, not from the
    /// folder a program happens to be in. On Windows: `C:\...`, `C:/...`,
    /// or a shared folder, `\\server\...`.
    static func isAbsolutePath(_ path: String) -> Bool {
        #if os(macOS) || os(Linux)
        return path.hasPrefix("/")
        #elseif os(Windows)
        let characters = Array(path)
        if characters.count >= 3, characters[0].isASCII, characters[0].isLetter, characters[1] == ":",
            characters[2] == "\\" || characters[2] == "/"
        {
            return true
        }
        return path.hasPrefix("\\\\") || path.hasPrefix("//")
        #else
        #error("Say what an absolute path looks like on this platform.")
        #endif
    }

    /// The name of Claude Code's tool that runs commands. On Windows
    /// without Git Bash, Claude Code names it `PowerShell`; the court never
    /// offers it there, because Claude Code cannot confine commands on
    /// Windows (see `HostRules`).
    #if os(macOS) || os(Linux)
    static let claudeShellTool = "Bash"
    #elseif os(Windows)
    static let claudeShellTool = "PowerShell"
    #else
    #error("Name Claude Code's command tool on this platform.")
    #endif

    /// Whether `path` is in a Windows drive, as Linux in WSL2 sees one:
    /// `/mnt/c/...`. WSL2 adds the Windows `PATH` to Linux's, so the
    /// Windows copies of `claude` and `codex` are found there. They run
    /// outside Linux, where MANTRI does not rely on Claude Code's sandbox,
    /// and are never used.
    /// On Windows itself its drives are its own, and none is outside.
    static func isWindowsDrive(_ path: String) -> Bool {
        #if os(macOS) || os(Windows)
        return false
        #elseif os(Linux)
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 2 && parts[0] == "mnt" && parts[1].count == 1 && parts[1].first?.isLetter == true
        #else
        #error("Say whether a path is outside this platform's own system.")
        #endif
    }
}

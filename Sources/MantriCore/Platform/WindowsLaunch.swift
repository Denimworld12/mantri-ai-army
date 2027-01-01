import Foundation

/// How a program is started on Windows, worked out as plain text: the one
/// command line Windows passes a program, and the block of variables it
/// runs with. Kept apart from the calls that start it (see `LineProcess` on
/// Windows) so that it can be checked on any computer.
enum WindowsLaunch {
    /// The longest command line Windows starts a program with, in UTF-16
    /// units, with the zero that ends it.
    static let longestCommandLine = 32_767

    /// Variables a Windows program cannot do without, or that much of
    /// Windows looks for. They are carried over from MANTRI's own when a
    /// session's variables leave them out: Windows' own libraries fail to
    /// start without `SystemRoot`, for one.
    static let essentialVariables = [
        "SystemRoot", "windir", "SystemDrive", "ComSpec", "PATHEXT", "TEMP", "TMP", "USERPROFILE", "LOCALAPPDATA",
        "APPDATA", "ProgramData", "ProgramFiles",
    ]

    /// Why `program` is not started, if it is not. Only a real program is:
    /// a `.cmd` or `.bat` runs through `cmd.exe`, which cuts a line longer
    /// than 8,191 characters short and has let quoting through before, and
    /// a session's line holds a persona's whole instructions.
    static func refusal(toStart program: String) -> String? {
        let lowered = program.lowercased()
        guard lowered.hasSuffix(".cmd") || lowered.hasSuffix(".bat") else { return nil }
        return "\(program) is a script for cmd.exe, which MANTRI does not start: install the program itself (an .exe)."
    }

    /// `argument` as one argument on a Windows command line, read back as
    /// it is by the C runtime's rules, which `CommandLineToArgvW`, Rust's
    /// and Bun's programs follow too: quotes around anything with a space,
    /// a tab or a quote in it, a backslash before each quote inside, and
    /// the backslashes before a quote, or before the closing one, doubled.
    static func quoted(_ argument: String) -> String {
        if !argument.isEmpty, !argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\u{0B}" || $0 == "\"" }) {
            return argument
        }
        var result = "\""
        var backslashes = 0
        for character in argument {
            if character == "\\" {
                backslashes += 1
                continue
            }
            if character == "\"" {
                result += String(repeating: "\\", count: backslashes * 2 + 1) + "\""
            } else {
                result += String(repeating: "\\", count: backslashes) + String(character)
            }
            backslashes = 0
        }
        result += String(repeating: "\\", count: backslashes * 2) + "\""
        return result
    }

    /// The whole command line: the program, then each argument, quoted.
    static func commandLine(program: String, arguments: [String]) -> String {
        ([program] + arguments).map(quoted).joined(separator: " ")
    }

    /// The variables a program runs with, as Windows takes them: each
    /// `NAME=value` ends in a zero, in the order of their names with case
    /// ignored, and one more zero ends the block. Windows does not tell
    /// `Path` from `PATH`, so of two such names only one is kept: the one
    /// written all in capitals, as MANTRI writes the ones it sets.
    /// `inherited` gives what `essentialVariables` leaves out.
    static func environmentBlock(_ environment: [String: String], inherited: [String: String]) -> String {
        var chosen: [String: (name: String, value: String)] = [:]
        func add(_ name: String, _ value: String) {
            let key = name.uppercased()
            if let earlier = chosen[key], earlier.name == key, name != key { return }
            chosen[key] = (name, value)
        }
        for (name, value) in environment.sorted(by: { $0.key < $1.key }) where !name.isEmpty && !name.dropFirst().contains("=") {
            add(name, value)
        }
        for name in essentialVariables where chosen[name.uppercased()] == nil {
            if let value = inherited.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value {
                add(name, value)
            }
        }
        let lines = chosen.sorted { $0.key < $1.key }.map { "\($0.value.name)=\($0.value.value)\u{0}" }
        // With no variables at all, Windows still looks for two zeros.
        return lines.isEmpty ? "\u{0}\u{0}" : lines.joined() + "\u{0}"
    }
}

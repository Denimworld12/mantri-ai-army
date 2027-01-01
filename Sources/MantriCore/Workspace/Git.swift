import Foundation

/// Runs `git` on the court's behalf.
///
/// Only this code runs git. A persona's session is sandboxed and cannot
/// write to `.git`, so SENAPATI never creates a repository, a branch or a
/// commit: the app prepares the folder before the work and records it after.
///
/// Because these commands run outside the sandbox on files a persona has
/// just written, nothing the persona wrote may be executed by them:
///
/// - Hooks are switched off. A repository can point `core.hooksPath` at a
///   tracked folder, which would let a persona plant a hook for the app to run.
/// - A folder is never taken for a repository because of what is in it.
///   Below the top of a repository a persona can write `HEAD`, `objects`,
///   `refs` and a `config` naming a command, and git would otherwise read
///   that folder as a bare repository and run the command.
/// - Commit signing is switched off and git may not prompt, so a command
///   can never wait for a person who is not there.
/// - `GIT_*` variables from the app's own environment are dropped, so git
///   acts on the folder it is given and nothing else.
/// - On Windows, paths longer than Windows' old limit of 260 characters
///   are allowed (`core.longpaths`), since a task's copy sits deep in the
///   app's folder.
///
/// Another git process at work on the same repository (an editor checking
/// the folder's status, say) holds a lock file for a moment, and git
/// refuses to run beside it. A command refused for that is tried again for
/// a little while before it fails. Git takes the lock before it changes
/// anything, so trying again is safe.
struct Git: Sendable {
    struct Failure: Error, CustomStringConvertible, Equatable {
        var command: String
        /// All that git said: what it printed, then its warnings and errors.
        var output: String

        var description: String {
            output.isEmpty ? "git \(command) failed." : "git \(command) failed: \(output)"
        }
    }

    private var environment: [String: String]
    /// How long a command waits, all told, for another git process's lock.
    var lockPatience: TimeInterval = 3
    /// Calls this `Git`'s commands off, for the few that may be cut short.
    private var stop: GitStop?

    /// `searchPath` is where to look for `git`; `nil` keeps the environment's own `PATH`.
    init(environment: [String: String] = ProcessInfo.processInfo.environment, searchPath: String? = nil) {
        // Windows' variable names are the same whatever their case.
        var cleaned = environment.filter { !(Host.isNativeWindows ? $0.key.uppercased() : $0.key).hasPrefix("GIT_") }
        if let searchPath { Host.set("PATH", to: searchPath, in: &cleaned) }
        cleaned["LC_ALL"] = "C"
        cleaned["GIT_TERMINAL_PROMPT"] = "0"
        cleaned["GIT_EDITOR"] = "true"
        cleaned["GIT_MERGE_AUTOEDIT"] = "no"
        self.environment = cleaned
    }

    /// The same git, with commands that `stop` can end. See `GitStop` for which may be.
    func stoppable(by stop: GitStop?) -> Git {
        var git = self
        git.stop = stop
        return git
    }

    /// The same git, taking no lock it can do without: what it reads in a
    /// copy a task is at work in never keeps the court's own commit waiting.
    func withoutOptionalLocks() -> Git {
        var git = self
        Host.set("GIT_OPTIONAL_LOCKS", to: "0", in: &git.environment)
        return git
    }

    private static var safetyArguments: [String] {
        var arguments = [
            "-c", "core.hooksPath=\(Host.nullDevice)", "-c", "safe.bareRepository=explicit", "-c", "commit.gpgsign=false",
        ]
        if Host.isNativeWindows { arguments += ["-c", "core.longpaths=true"] }
        return arguments
    }

    /// `git.exe` on Windows, which has no `env` to find it: the first on
    /// the `PATH`, or where Git for Windows installs itself.
    private var windowsProgram: URL? {
        let programFiles = Host.value(of: "ProgramFiles", in: environment).flatMap { $0.isEmpty ? nil : $0 } ?? "C:/Program Files"
        let folders = Host.pathFolders(Host.value(of: "PATH", in: environment)) + ["\(programFiles)/Git/cmd"]
        return folders.lazy.map { "\($0)/git.exe" }.first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// Runs `git <arguments>` in `folder` and returns what it printed, trimmed.
    @discardableResult
    func run(_ arguments: [String], in folder: URL) throws -> String {
        try output(of: arguments, in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs `git <arguments>` in `folder` and returns what it printed, as it
    /// is, for names that may begin or end with a space. Warnings are not in it.
    func output(of arguments: [String], in folder: URL) throws -> String {
        let giveUp = Date().addingTimeInterval(lockPatience)
        while true {
            try stop?.check()
            do {
                return try runOnce(arguments, in: folder)
            } catch let failure as Failure where Self.isHeldByAnotherProcess(failure) && Date() < giveUp {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    /// Whether git refused because another git process holds one of the repository's lock files.
    static func isHeldByAnotherProcess(_ failure: Failure) -> Bool {
        failure.output.contains(".lock': File exists")
    }

    /// Runs a `git` command that lists things with `-z`, and returns what it listed.
    ///
    /// Git's warnings (a folder it may not read, say) are left out, so that
    /// they are never taken for a part of a name.
    func list(_ arguments: [String], in folder: URL) throws -> [String] {
        try output(of: arguments, in: folder).split(separator: "\0").map(String.init)
    }

    private func runOnce(_ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        let command = arguments.first ?? ""
        if Host.isNativeWindows {
            guard let program = windowsProgram else {
                throw Failure(command: command, output: "git was not found on \(Host.thisComputer). Install Git for Windows.")
            }
            process.executableURL = program
            process.arguments = Self.safetyArguments + ["-C", folder.path] + arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git"] + Self.safetyArguments + ["-C", folder.path] + arguments
        }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        // Apart, so a warning is never taken for what was asked for. Both are
        // read to the end at once and before waiting, so a chatty command can
        // never fill a pipe nobody is reading.
        let (output, errors) = (Spawning.pipe(), Spawning.pipe())
        process.standardOutput = output
        process.standardError = errors

        // Lock files made since then are this command's: see `removeLocks`.
        let start = FileSystem.timeNoLaterThanTheNextFile()
        do {
            try Spawning.run(process)
        } catch {
            throw Failure(command: command, output: "git could not be started (\(error.localizedDescription))")
        }
        stop?.began(process.processIdentifier)
        let errorHandle = errors.fileHandleForReading
        let errorsRead = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var errorData = Data()
        Thread.detachNewThread {
            errorData = errorHandle.readDataToEndOfFile()
            errorsRead.signal()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        errorsRead.wait()
        process.waitUntilExit()
        stop?.ended()
        let text = String(decoding: data, as: UTF8.self)
        if process.terminationStatus != 0, stop?.isRequested == true { throw GitStop.Stopped(commandStart: start) }
        guard process.terminationStatus == 0 else {
            let said = (text + String(decoding: errorData, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(command: command, output: said)
        }
        return text
    }

    /// Whether `folder` is in a repository's working tree. Throws when git
    /// cannot say, which is not the same as the folder being in none.
    func isInsideWorkTree(_ folder: URL) throws -> Bool {
        do {
            return try run(["rev-parse", "--is-inside-work-tree"], in: folder) == "true"
        } catch let failure as Failure where failure.output.contains("not a git repository") {
            return false
        }
    }

    /// Whether `git <arguments>` exits cleanly in `folder`.
    func succeeds(_ arguments: [String], in folder: URL) -> Bool {
        (try? run(arguments, in: folder)) != nil
    }
}

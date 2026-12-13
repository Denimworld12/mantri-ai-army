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
struct Git: Sendable {
    struct Failure: Error, CustomStringConvertible, Equatable {
        var command: String
        var output: String

        var description: String {
            output.isEmpty ? "git \(command) failed." : "git \(command) failed: \(output)"
        }
    }

    private let environment: [String: String]

    /// `searchPath` is where to look for `git`; `nil` keeps the environment's own `PATH`.
    init(environment: [String: String] = ProcessInfo.processInfo.environment, searchPath: String? = nil) {
        var cleaned = environment.filter { !$0.key.hasPrefix("GIT_") }
        if let searchPath { cleaned["PATH"] = searchPath }
        cleaned["LC_ALL"] = "C"
        cleaned["GIT_TERMINAL_PROMPT"] = "0"
        cleaned["GIT_EDITOR"] = "true"
        cleaned["GIT_MERGE_AUTOEDIT"] = "no"
        self.environment = cleaned
    }

    private static let safetyArguments = [
        "-c", "core.hooksPath=/dev/null", "-c", "safe.bareRepository=explicit", "-c", "commit.gpgsign=false",
    ]

    /// Runs `git <arguments>` in `folder` and returns what it printed, trimmed.
    @discardableResult
    func run(_ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + Self.safetyArguments + ["-C", folder.path] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        // One pipe for both, read to the end before waiting, so a chatty
        // command can never fill a pipe nobody is reading.
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        let command = arguments.first ?? ""
        do {
            try process.run()
        } catch {
            throw Failure(command: command, output: "git could not be started (\(error.localizedDescription))")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else { throw Failure(command: command, output: text) }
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

import Foundation

/// An answer from one of the court's own tools that is too long to hand a
/// session whole, such as a long list of repositories from the `github`
/// tool. Every word of it would stay in the conversation and fill the
/// model's room for the rest of the work, so the session is given its start
/// and the file that holds all of it, to read as far as the work needs.
///
/// The runtimes do the same for their own tools' long output, the Claude
/// Code CLI by itself and Context Mode where it is installed. This is the
/// court's part: what its own tools say.
enum LongAnswer {
    /// Answers longer than this many characters are put in a file.
    static let limit = 20_000
    /// How much of the start of a long answer is given in the conversation.
    static let shown = 2_000

    /// `text` as a session is given it: whole when it is short enough;
    /// otherwise its start, and where all of it is, written to `file`.
    static func fit(_ text: String, writingTo file: URL) -> String {
        guard text.count > limit else { return text }
        let start = String(text.prefix(shown))
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file, options: .atomic)
        } catch {
            return String(text.prefix(limit)) + "\n\n[The answer goes on, but the rest could not be kept: \(text.count - limit) "
                + "more characters were left out.]"
        }
        return start + "\n\n[The answer goes on: it is \(text.count) characters long, too long to give here whole. All of it is "
            + "in the file \(file.path). Read that file, as far as you need, for the rest.]"
    }
}

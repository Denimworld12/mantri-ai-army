import AppKit
import CourtContract
import Foundation

/// Opens the Terminal or the browser for a sign-in the King started from the
/// window.
///
/// The Terminal is given a small `.command` file in the temporary folder,
/// which removes itself as soon as it starts, prints one line on what is
/// happening, and runs the sign-in command in the King's own login shell, so
/// the tool is found as it is when the King types the command. The shell
/// stays open afterwards. Opening a file needs no permission to control the
/// Terminal; the command is the court's own, never text from a page.
struct MacDesktop: DesktopOpening {
    func openTerminal(running command: String) async -> Bool {
        guard let script = Self.writeScript(running: command),
            let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        else { return false }
        do {
            _ = try await NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: .init())
            return true
        } catch {
            try? FileManager.default.removeItem(at: script)
            return false
        }
    }

    func openInBrowser(_ url: URL) async -> Bool {
        guard url.scheme == "https" else { return false }
        return await MainActor.run { NSWorkspace.shared.open(url) }
    }

    /// The `.command` file the Terminal runs, readable and runnable by the King alone.
    static func writeScript(running command: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MANTRI sign-in", isDirectory: true)
        let file = folder.appendingPathComponent("sign-in-\(UUID().uuidString.prefix(8)).command")
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try script(running: command).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return file
        } catch {
            return nil
        }
    }

    static func script(running command: String) -> String {
        let after = "When it says you are signed in, go back to MANTRI AI Army and choose Check again."
        let inner = "\(command); printf '\\n%s\\n' \(quoted(after)); exec \"${SHELL:-/bin/zsh}\" -l"
        return """
            #!/bin/sh
            rm -f -- "$0"
            printf '%s\\n%s\\n\\n' 'MANTRI AI Army opened this window to sign in. It runs:' \(quoted(command))
            exec "${SHELL:-/bin/zsh}" -l -c \(quoted(inner))

            """
    }

    /// One word for `sh`, in single quotes.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

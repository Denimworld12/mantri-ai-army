import Foundation
import LocalTerminal

/// A shell the terminal pane shows: on the Mac, `PseudoTerminal`. Another
/// frame (Windows, Linux) gives the room its own, and the page is unchanged.
protocol PaneShell: AnyObject, Sendable {
    /// The folder it started in.
    var folder: URL { get }
    func write(_ data: Data)
    func resize(_ size: PseudoTerminal.Size)
    func holdOutput(_ isHeld: Bool)
    /// Hangs it up. An `ended` event follows once it has gone.
    func close()
}

extension PseudoTerminal: PaneShell {}

/// The app's side of the window's terminal pane: the King's own shells, and
/// the bytes between them and the page.
///
/// What the page asks for comes in as `PageMessage`s (`openTerminal`,
/// `terminalInput`, `resizeTerminal`, `closeTerminal`). What goes back is
/// three calls into the page: `terminalStarted(id, folder)`,
/// `terminalOutput(id, data)`, which the page answers once it has written
/// the bytes, and `terminalEnded(id, how)`. Bytes cross as base64, both ways.
///
/// The page never waits on a shell and a shell never outruns the page: output
/// is gathered while the page writes the last of it, and a shell is held
/// when too much is waiting.
@MainActor
final class TerminalRoom {
    /// Starts a shell in a folder at a size; its events come to the closure, on any thread.
    typealias StartShell = @MainActor (URL, PseudoTerminal.Size, @escaping @Sendable (PseudoTerminal.Event) -> Void) throws -> any PaneShell
    /// Runs a script in the page with these arguments, and waits for its answer.
    typealias CallPage = @MainActor (_ script: String, _ arguments: [String: Any]) async throws -> Void

    private final class Open {
        let token: UUID
        let shell: any PaneShell
        var waiting = Data()
        var isSending = false
        var isHeld = false
        var ending: PseudoTerminal.Ending?

        init(token: UUID, shell: any PaneShell) {
            self.token = token
            self.shell = shell
        }
    }

    /// Past this much unsent output, the shell is held.
    static let holdAt = 1024 * 1024
    /// It goes on once no more than this is waiting.
    static let releaseAt = 256 * 1024
    /// The most sent to the page in one call.
    static let sendAtMost = 64 * 1024

    private let start: StartShell
    private let home: URL
    var callPage: CallPage = { _, _ in }
    private var open: [String: Open] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, start: @escaping StartShell = TerminalRoom.startOnTheMac) {
        self.home = home
        self.start = start
    }

    static func startOnTheMac(
        folder: URL, size: PseudoTerminal.Size, events: @escaping @Sendable (PseudoTerminal.Event) -> Void
    ) throws -> any PaneShell {
        try PseudoTerminal(folder: folder, size: size, onEvent: events)
    }

    // MARK: What the page asks for

    /// Starts a shell in `folder`, or in the King's home folder when there is
    /// none or it has gone.
    func openTerminal(id: String, folder: String?, size: PseudoTerminal.Size) {
        guard open[id] == nil, !id.isEmpty else { return }
        let place = folder.map { URL(fileURLWithPath: $0) }.flatMap { Self.isFolder($0) ? $0 : nil } ?? home
        // A page that loaded again may use an id again while the shell that had it is still going.
        let token = UUID()
        do {
            let shell = try start(place, size) { event in
                // In the order the shell gave them: the main queue keeps it.
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.heard(event, from: id, token: token) } }
            }
            open[id] = Open(token: token, shell: shell)
            call("terminalStarted(id, folder)", ["id": id, "folder": shell.folder.path])
        } catch {
            call("terminalEnded(id, how)", ["id": id, "how": ["failure": "The shell could not be started: \(error.localizedDescription)"]])
        }
    }

    func input(id: String, base64: String) {
        guard let shell = open[id]?.shell, let data = Data(base64Encoded: base64), !data.isEmpty else { return }
        shell.write(data)
    }

    func resize(id: String, size: PseudoTerminal.Size) {
        open[id]?.shell.resize(size)
    }

    /// Hangs a shell up. The page hears `terminalEnded` once it has gone.
    func close(id: String) {
        open[id]?.shell.close()
    }

    /// Hangs every shell up, as the page they were shown on has gone: one that
    /// loaded again has no terminal open. The page hears nothing more of them.
    func closeAll() {
        for entry in open.values {
            // One that has ended, with its last output still on its way to the
            // page, has nothing left to wait for: no other `ended` will come.
            if entry.ending == nil { closing[entry.token] = entry.shell }
            entry.shell.close()
        }
        open.removeAll()
    }

    /// Hangs every shell up as the app quits, and waits, up to `limit`, until
    /// each has gone.
    func closeAllAndWait(limit: Duration = .seconds(3)) async {
        closeAll()
        let deadline = ContinuousClock.now.advanced(by: limit)
        while !closing.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Shells hung up with no page to tell, until they have gone.
    private var closing: [UUID: any PaneShell] = [:]

    /// Whether any shell is open or still going, for tests.
    var isEmpty: Bool { open.isEmpty && closing.isEmpty }

    // MARK: What the shells say

    private func heard(_ event: PseudoTerminal.Event, from id: String, token: UUID) {
        guard let entry = open[id], entry.token == token else {
            if case .ended = event { closing[token] = nil }
            return
        }
        switch event {
        case .output(let data):
            entry.waiting.append(data)
            if !entry.isHeld, entry.waiting.count > Self.holdAt {
                entry.isHeld = true
                entry.shell.holdOutput(true)
            }
        case .ended(let ending):
            entry.ending = ending
        }
        sendWhatWaits(id)
    }

    /// Sends the output that waits, one call at a time, then the ending.
    private func sendWhatWaits(_ id: String) {
        guard let entry = open[id], !entry.isSending else { return }
        if entry.waiting.isEmpty {
            guard let ending = entry.ending else { return }
            open[id] = nil
            call("terminalEnded(id, how)", ["id": id, "how": Self.words(for: ending)])
            return
        }
        let part = entry.waiting.prefix(Self.sendAtMost)
        entry.waiting.removeFirst(part.count)
        entry.isSending = true
        Task {
            do {
                try await callPage("return terminalOutput(id, data)", ["id": id, "data": part.base64EncodedString()])
            } catch {
                // The page is loading again; it will close this shell when it is ready.
            }
            entry.isSending = false
            guard open[id] === entry else { return }
            if entry.isHeld, entry.waiting.count <= Self.releaseAt {
                entry.isHeld = false
                entry.shell.holdOutput(false)
            }
            sendWhatWaits(id)
        }
    }

    private static func words(for ending: PseudoTerminal.Ending) -> [String: Any] {
        switch ending {
        case .exited(let code): ["code": Int(code)]
        case .killed(let signal): ["signal": Int(signal)]
        }
    }

    private func call(_ script: String, _ arguments: [String: Any]) {
        Task { try? await callPage(script, arguments) }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
}

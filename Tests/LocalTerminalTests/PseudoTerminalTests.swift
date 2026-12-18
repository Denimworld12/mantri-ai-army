import Darwin
import Foundation
import Testing

@testable import LocalTerminal

/// What one terminal said, kept as it arrives on the terminal's queue.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var output = Data()
    private var events: [PseudoTerminal.Event] = []

    func take(_ event: PseudoTerminal.Event) {
        lock.withLock {
            events.append(event)
            if case .output(let data) = event { output.append(data) }
        }
    }

    var text: String { lock.withLock { String(decoding: output, as: UTF8.self) } }
    var endings: [PseudoTerminal.Ending] {
        lock.withLock { events.compactMap { if case .ended(let ending) = $0 { ending } else { nil } } }
    }
    /// Whether the ending, once it came, came last.
    var endedLast: Bool {
        lock.withLock { if case .ended = events.last { true } else { false } }
    }
}

private struct Late: Error, CustomStringConvertible {
    var description: String
}

private func waitUntil(_ what: String, seconds: Double = 20, _ isSo: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while !isSo() {
        guard ContinuousClock.now < deadline else { throw Late(description: "Waited too long for \(what)") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// A plain `sh`, with a known prompt and no history file, in the temporary folder.
private let sh = PseudoTerminal.Shell(path: "/bin/sh")
private let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
private let quiet = PseudoTerminal.environment(from: [
    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.path, "PS1": "$ ", "HISTFILE": "", "LANG": "en_US.UTF-8",
])

private func open(
    size: PseudoTerminal.Size = .init(columns: 80, rows: 24), grace: DispatchTimeInterval = .seconds(2)
) throws -> (PseudoTerminal, Heard) {
    let heard = Heard()
    let terminal = try PseudoTerminal(
        shell: sh, folder: folder, size: size, environment: quiet, gracePeriod: grace, onEvent: { heard.take($0) })
    return (terminal, heard)
}

private func type(_ line: String, into terminal: PseudoTerminal) {
    terminal.write(Data((line + "\n").utf8))
}

private func isGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
}

/// The name of the program the process runs, as `ps` shows it.
private func programName(_ pid: pid_t) -> String {
    var name = [UInt8](repeating: 0, count: 256)
    let length = proc_name(pid, &name, UInt32(name.count))
    return String(decoding: name.prefix(Int(max(length, 0))), as: UTF8.self)
}

// Each command prints a marker made by arithmetic, so what the terminal
// echoes of the typed line never matches it.
@Suite struct PseudoTerminalTests {
    @Test func itRunsTheShellInTheFolderOnATerminalOfItsOwn() async throws {
        let (terminal, heard) = try open()
        defer { terminal.close() }
        type("pwd -P; tty; echo \"$TERM\"; test -t 0 && exec 3</dev/tty && echo \"terminal-$((40+2))\"", into: terminal)
        try await waitUntil("the shell to answer") { heard.text.contains("terminal-42") }
        #expect(heard.text.contains(folder.path))
        #expect(heard.text.contains("/dev/ttys"))
        #expect(heard.text.contains("xterm-256color"))

        // It leads a group of its own, the terminal is its controlling terminal,
        // and it runs a pipeline as a job of its own in front of it: job control works.
        type("ps -o pgid=,tpgid= -p $$ | awk -v me=$$ '{ print ($1 == me && $2 > 0 && $2 != me ? \"leads-\" 6*7 : \"follows-\" 5*7) }'", into: terminal)
        try await waitUntil("the shell to say where it stands") { heard.text.contains("leads-42") || heard.text.contains("follows-35") }
        #expect(heard.text.contains("leads-42"))
    }

    @Test func itTellsTheShellItsSize() async throws {
        let (terminal, heard) = try open(size: .init(columns: 80, rows: 24))
        defer { terminal.close() }
        type("stty size", into: terminal)
        try await waitUntil("the first size") { heard.text.contains("24 80") }
        terminal.resize(.init(columns: 132, rows: 41))
        type("stty size", into: terminal)
        try await waitUntil("the new size") { heard.text.contains("41 132") }
    }

    @Test func itSaysHowTheShellEndedAfterItsLastWords() async throws {
        let (terminal, heard) = try open()
        type("echo \"last-$((6*7))\"; exit 3", into: terminal)
        try await waitUntil("the shell to end") { !heard.endings.isEmpty }
        #expect(heard.text.contains("last-42"))
        #expect(heard.endings == [.exited(3)])
        #expect(heard.endedLast)
        // It has been reaped, not left a zombie.
        #expect(isGone(terminal.processID))
    }

    @Test func closingHangsUpTheShellAndWhatItRuns() async throws {
        let (terminal, heard) = try open()
        // Without history expansion, which would take `$!` for an event.
        type("set +H", into: terminal)
        type("sleep 300 & echo \"job-$((1+1)) $!\"", into: terminal)
        // The whole line: output can come in pieces.
        try await waitUntil("the job to start") {
            heard.text.components(separatedBy: "job-2 ").dropFirst().first?.contains(where: \.isNewline) == true
        }
        let line = heard.text.components(separatedBy: "job-2 ")[1]
        let job = try #require(pid_t(line.prefix { $0.isNumber }))
        // The shell names the job as soon as it has made it, while it is still a copy of
        // the shell. A hang-up that comes before it has become `sleep` can be lost.
        try await waitUntil("the job to run sleep") { programName(job) == "sleep" }
        #expect(!isGone(job))

        terminal.close()
        try await waitUntil("the shell to end") { !heard.endings.isEmpty }
        #expect(heard.endings.count == 1)
        #expect(isGone(terminal.processID))
        try await waitUntil("the job to end") { isGone(job) }
        // Closing again does nothing more.
        terminal.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(heard.endings.count == 1)
    }

    @Test func whatIgnoresTheHangUpIsKilledAfterTheGracePeriod() async throws {
        let (terminal, heard) = try open(grace: .milliseconds(300))
        type("exec /bin/sh -c 'trap \"\" HUP; echo \"stubborn-$((2+3))\"; while :; do sleep 1; done'", into: terminal)
        try await waitUntil("the program to start") { heard.text.contains("stubborn-5") }
        let closed = ContinuousClock.now
        terminal.close()
        try await waitUntil("the program to be killed") { !heard.endings.isEmpty }
        #expect(heard.endings == [.killed(signal: SIGKILL)])
        #expect(ContinuousClock.now - closed >= .milliseconds(250))
        #expect(isGone(terminal.processID))
    }

    @Test func itHoldsOutputUntilItIsLetGo() async throws {
        let (terminal, heard) = try open()
        defer { terminal.close() }
        type("echo \"ready-$((1+2))\"", into: terminal)
        try await waitUntil("the shell") { heard.text.contains("ready-3") }
        terminal.holdOutput(true)
        type("echo \"held-$((6*7))\"", into: terminal)
        try await Task.sleep(for: .milliseconds(400))
        #expect(!heard.text.contains("held-42"))
        terminal.holdOutput(false)
        try await waitUntil("the held output") { heard.text.contains("held-42") }
    }

    @Test func itPassesOnLongOutputWhole() async throws {
        let (terminal, heard) = try open()
        defer { terminal.close() }
        type("i=0; while [ $i -lt 3000 ]; do echo \"line $i of many\"; i=$((i+1)); done; echo \"all-$((9*9))\"", into: terminal)
        try await waitUntil("all of it") { heard.text.contains("all-81") }
        #expect(heard.text.contains("line 0 of many"))
        #expect(heard.text.contains("line 2999 of many"))
    }

    @Test func itKeepsNoneOfTheAppsOwnFilesOrBlockedSignals() async throws {
        var pipeEnds: [Int32] = [0, 0]
        #expect(pipe(&pipeEnds) == 0)
        defer { pipeEnds.forEach { Darwin.close($0) } }
        // Blocked on this thread only, while the shell starts.
        var usr1 = sigset_t()
        var before = sigset_t()
        sigemptyset(&usr1)
        sigaddset(&usr1, SIGUSR1)
        pthread_sigmask(SIG_BLOCK, &usr1, &before)
        let opened = Result { try open() }
        pthread_sigmask(SIG_SETMASK, &before, nil)
        let (terminal, heard) = try opened.get()
        defer { terminal.close() }

        type("test -e /dev/fd/\(pipeEnds[1]) && echo \"inherited-$((1))\" || echo \"closed-$((2))\"", into: terminal)
        try await waitUntil("the file check") { heard.text.contains("closed-2") || heard.text.contains("inherited-1") }
        #expect(heard.text.contains("closed-2"))

        type("/bin/sh -c 'kill -USR1 $$; echo \"alive-$((3))\"'; echo \"after-$((4))\"", into: terminal)
        try await waitUntil("the signal check") { heard.text.contains("after-4") }
        #expect(!heard.text.contains("alive-3"))
    }

    @Test func itStartsOnlyInAFolderThatIsThere() {
        let nowhere = folder.appendingPathComponent("not-there-\(UUID().uuidString)")
        #expect(throws: POSIXError.self) {
            try PseudoTerminal(shell: sh, folder: nowhere, size: .init(columns: 80, rows: 24), onEvent: { _ in })
        }
    }

    @Test func theKingsShellIsALoginShell() {
        #expect(PseudoTerminal.Shell(path: "/bin/zsh", isLogin: true).argv == ["-zsh"])
        #expect(PseudoTerminal.Shell(path: "/bin/sh", arguments: ["-i"]).argv == ["/bin/sh", "-i"])
        let mine = PseudoTerminal.Shell.mine
        #expect(mine.isLogin)
        #expect(access(mine.path, X_OK) == 0)
    }

    @Test func itsEnvironmentDescribesThisTerminal() {
        let made = PseudoTerminal.environment(from: ["PATH": "/bin", "TERM": "dumb", "TERM_SESSION_ID": "w0t0p0", "TERM_PROGRAM": "Apple_Terminal"])
        #expect(made["TERM"] == "xterm-256color")
        #expect(made["COLORTERM"] == "truecolor")
        #expect(made["TERM_PROGRAM"] == "MANTRI")
        #expect(made["TERM_SESSION_ID"] == nil)
        #expect(made["LANG"] == "en_US.UTF-8")
        #expect(made["PATH"] == "/bin")
        #expect(PseudoTerminal.environment(from: ["LC_ALL": "C"])["LANG"] == nil)
    }
}

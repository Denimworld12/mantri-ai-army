import Darwin
import Foundation

/// The King's own shell, on a pseudo-terminal: the Mac's half of the window's
/// terminal pane.
///
/// It runs as the King, in the folder asked for, outside every sandbox, the
/// way a shell in Terminal does. It belongs to the window alone: this target
/// depends on nothing of the court's, and nothing of the court's depends on
/// it, so no persona, session or court tool can reach it.
///
/// The shell leads a session of its own with the pseudo-terminal as its
/// controlling terminal, so job control, Control-C and a hang-up work as they
/// do in Terminal. It is started with `posix_spawn`, never `fork`, and with
/// only the terminal open: none of the app's own files, pipes or sockets.
///
/// Everything it does happens on one serial queue. `onEvent` is called there:
/// output in the order the shell wrote it, then `ended` exactly once, after
/// the shell has exited and been reaped and its last output has been passed on.
public final class PseudoTerminal: @unchecked Sendable {
    public struct Size: Equatable, Sendable {
        public var columns: Int
        public var rows: Int

        public init(columns: Int, rows: Int) {
            self.columns = columns
            self.rows = rows
        }
    }

    /// The program the terminal runs.
    public struct Shell: Equatable, Sendable {
        public var path: String
        public var arguments: [String]
        /// Started as a login shell, as Terminal does: its name is given with a leading `-`.
        public var isLogin: Bool

        public init(path: String, arguments: [String] = [], isLogin: Bool = false) {
            self.path = path
            self.arguments = arguments
            self.isLogin = isLogin
        }

        /// The King's own login shell, as the user database names it, or zsh.
        public static var mine: Shell {
            let named = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? ""
            let path = named.hasPrefix("/") && access(named, X_OK) == 0 ? named : "/bin/zsh"
            return Shell(path: path, isLogin: true)
        }

        /// What the program is told its own name and arguments are.
        var argv: [String] {
            let name = (path as NSString).lastPathComponent
            return [isLogin ? "-\(name)" : path] + arguments
        }
    }

    public enum Ending: Equatable, Sendable {
        case exited(Int32)
        case killed(signal: Int32)
    }

    public enum Event: Equatable, Sendable {
        case output(Data)
        case ended(Ending)
    }

    public let processID: pid_t
    public let folder: URL

    private let queue = DispatchQueue(label: "mantri.terminal")
    private let onEvent: @Sendable (Event) -> Void
    private let gracePeriod: DispatchTimeInterval
    /// The terminal's own end. -1 once it is closed.
    private var master: Int32
    private var reader: (any DispatchSourceRead)?
    private var isReaderSuspended = false
    private var exitWatch: (any DispatchSourceProcess)?
    private var unwritten = Data()
    private var isWriteWaiting = false
    private var isHeld = false
    private var isClosing = false
    private var hasEnded = false

    /// The most read at once, and so the most passed on in one `output`.
    static let chunk = 64 * 1024

    /// Starts `shell` in `folder`, which must be a folder. Throws if the terminal
    /// or the program cannot be started; nothing is left running then.
    ///
    /// - Parameter gracePeriod: how long `close` lets the shell end on its
    ///   hang-up before it is killed.
    public init(
        shell: Shell = .mine, folder: URL, size: Size, environment: [String: String] = PseudoTerminal.environment(),
        gracePeriod: DispatchTimeInterval = .seconds(2), onEvent: @escaping @Sendable (Event) -> Void
    ) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw POSIXError(.ENOTDIR)
        }
        var master: Int32 = -1
        var slave: Int32 = -1
        var window = Self.winsize(size)
        guard openpty(&master, &slave, nil, nil, &window) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // The shell opens the terminal again by its name, as the leader of a new
        // session, which makes it the session's controlling terminal.
        guard let name = ttyname(slave).map({ String(cString: $0) }) else {
            Darwin.close(master)
            Darwin.close(slave)
            throw POSIXError(.ENOTTY)
        }
        defer { Darwin.close(slave) }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        do {
            processID = try Self.spawn(shell, terminal: name, folder: folder, environment: environment)
        } catch {
            Darwin.close(master)
            throw error
        }
        self.master = master
        self.folder = folder
        self.onEvent = onEvent
        self.gracePeriod = gracePeriod
        queue.sync { watch() }
    }

    deinit {
        // Nothing to pass on any more: the shell is only made to go.
        if !hasEnded {
            kill(-processID, SIGHUP)
            kill(processID, SIGHUP)
        }
        exitWatch?.cancel()
        shutTerminal()
    }

    // MARK: To the shell

    /// Types `data` into the terminal. Never waits: what the shell is not
    /// reading yet is kept, in order, until it does.
    public func write(_ data: Data) {
        queue.async { [self] in
            guard master >= 0, !isClosing else { return }
            unwritten.append(data)
            writeWhatWaits()
        }
    }

    /// Tells the shell, and the program in front of it, the terminal's new size.
    public func resize(_ size: Size) {
        queue.async { [self] in
            guard master >= 0 else { return }
            var window = Self.winsize(size)
            _ = ioctl(master, TIOCSWINSZ, &window)
        }
    }

    /// Stops reading while `isHeld`, for a page that has not caught up yet. The
    /// shell then waits on its own writes, as it would on a slow screen.
    public func holdOutput(_ isHeld: Bool) {
        queue.async { [self] in
            self.isHeld = isHeld
            guard let reader, !isClosing else { return }
            if isHeld, !isReaderSuspended {
                reader.suspend()
                isReaderSuspended = true
            } else if !isHeld, isReaderSuspended {
                reader.resume()
                isReaderSuspended = false
            }
        }
    }

    /// Hangs the terminal up, as closing a Terminal window does: the shell
    /// and the programs in front of it are sent SIGHUP. If the shell itself
    /// has not ended after the grace period, it and its own process group are
    /// killed. `ended` follows once the shell has gone. Nothing else is killed:
    /// a program that ignores the hang-up (`nohup`, `disown`, `trap '' HUP`),
    /// in a job of its own, carries on once the shell has gone, as it would
    /// after Terminal.
    ///
    /// The terminal's end stays open, and what the shell still writes is read
    /// and dropped, until the shell has gone. A shell that finds the terminal
    /// shut before it has dealt with the hang-up can end without passing it on
    /// to its jobs, which then run on.
    public func close() {
        queue.async { [self] in
            guard !isClosing, !hasEnded else { return }
            isClosing = true
            unwritten.removeAll()
            // Nothing is shown any more, and a shell kept from writing could not end.
            isHeld = false
            if isReaderSuspended, let reader {
                reader.resume()
                isReaderSuspended = false
            }
            kill(-processID, SIGHUP)
            kill(processID, SIGHUP)
            queue.asyncAfter(deadline: .now() + gracePeriod) { [self] in
                guard !hasEnded else { return }
                kill(-processID, SIGKILL)
                kill(processID, SIGKILL)
            }
        }
    }

    // MARK: From the shell

    private func watch() {
        let reader = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        reader.setEventHandler { [weak self] in self?.readWhatWaits() }
        reader.activate()
        self.reader = reader

        let exitWatch = DispatchSource.makeProcessSource(identifier: processID, eventMask: .exit, queue: queue)
        exitWatch.setEventHandler { [weak self] in self?.reapIfEnded() }
        exitWatch.activate()
        self.exitWatch = exitWatch
        // It may have ended before it was watched.
        queue.async { [weak self] in self?.reapIfEnded() }
    }

    /// Passes on everything there is to read now. Returns false once the
    /// terminal has nothing more to give.
    @discardableResult
    private func readWhatWaits() -> Bool {
        guard master >= 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: Self.chunk)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(master, $0.baseAddress, Self.chunk) }
            if count > 0 {
                if !isClosing { onEvent(.output(Data(buffer[0..<count]))) }
                if isHeld { return true }
                continue
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN { return true }
            // End of file, or EIO: nothing holds the shell's end open any more.
            shutTerminal()
            return false
        }
    }

    private func writeWhatWaits() {
        guard master >= 0, !unwritten.isEmpty, !isWriteWaiting else { return }
        while !unwritten.isEmpty {
            let count = unwritten.withUnsafeBytes { Darwin.write(master, $0.baseAddress, min($0.count, Self.chunk)) }
            if count > 0 {
                unwritten.removeFirst(count)
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                // The shell is not reading; try again shortly.
                isWriteWaiting = true
                queue.asyncAfter(deadline: .now() + .milliseconds(10)) { [self] in
                    isWriteWaiting = false
                    writeWhatWaits()
                }
                return
            } else {
                unwritten.removeAll()
                return
            }
        }
    }

    private func reapIfEnded() {
        guard !hasEnded else { return }
        var status: Int32 = 0
        let result = waitpid(processID, &status, WNOHANG)
        guard result == processID || (result < 0 && errno == ECHILD) else { return }
        hasEnded = true
        exitWatch?.cancel()
        exitWatch = nil
        // What it wrote just before it ended, then nothing more: programs it left
        // holding the terminal are hung up with it.
        if !isClosing {
            isHeld = false
            readWhatWaits()
        }
        shutTerminal()
        let signal = status & 0x7f
        onEvent(.ended(signal == 0 ? .exited((status >> 8) & 0xff) : .killed(signal: signal)))
    }

    /// Closes the terminal's end, once the reader has let it go.
    private func shutTerminal() {
        unwritten.removeAll()
        guard master >= 0 else { return }
        let fd = master
        master = -1
        guard let reader else {
            Darwin.close(fd)
            return
        }
        self.reader = nil
        // A source let go while suspended is an error, and so is one cancelled before it resumes.
        if isReaderSuspended {
            reader.resume()
            isReaderSuspended = false
        }
        reader.setCancelHandler { Darwin.close(fd) }
        reader.cancel()
    }

    // MARK: Starting

    /// The app's own environment, as a terminal's shell expects it.
    public static func environment(from base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "MANTRI"
        // Set by Terminal or iTerm when the app was opened from one; they do not describe this terminal.
        for name in ["TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "ITERM_SESSION_ID", "LC_TERMINAL", "LC_TERMINAL_VERSION"] {
            environment[name] = nil
        }
        // An app opened from the Finder has no language set, and the shell would then show accents as escapes.
        if base["LANG"] == nil, base["LC_ALL"] == nil, base["LC_CTYPE"] == nil {
            environment["LANG"] = "en_US.UTF-8"
        }
        return environment
    }

    private static func spawn(_ shell: Shell, terminal: String, folder: URL, environment: [String: String]) throws -> pid_t {
        var attributes = posix_spawnattr_t(bitPattern: 0)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Signals the app ignores or blocks are not the shell's.
        var noSignals = sigset_t()
        var allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, terminal, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&actions, folder.path)

        var environment = environment
        environment["PWD"] = folder.path
        let argv = shell.argv.map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, shell.path, &actions, &attributes, argv, envp)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EINVAL) }
        return pid
    }

    private static func winsize(_ size: Size) -> winsize {
        Darwin.winsize(
            ws_row: UInt16(clamping: max(size.rows, 1)), ws_col: UInt16(clamping: max(size.columns, 1)), ws_xpixel: 0, ws_ypixel: 0)
    }
}

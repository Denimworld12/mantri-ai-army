import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
// Windows has a `LineProcess` of its own: see LineProcess+Windows.swift.
#else
#error("Import this platform's C library.")
#endif

#if os(macOS) || os(Linux)
/// Runs a program and hands back its standard output one line at a time.
///
/// The program is started in a process group of its own, so that stopping
/// it also stops every command it started: a build, a test run, a server.
///
/// The stream always ends with exactly one `.exit`, whether the program
/// finished, failed, or was stopped.
final class LineProcess: @unchecked Sendable {
    enum Output: Sendable {
        case line(Data)
        case exit(code: Int32, errorOutput: String)
    }

    /// How long a stopped program gets to exit on its own before it is killed.
    static let killGrace: TimeInterval = 3
    /// How long to keep reading after exit, in case a child still holds the pipe.
    static let drainGrace: TimeInterval = 2
    private static let errorOutputLimit = 16_000

    /// The program's process id. It also names the program's process group.
    let processIdentifier: pid_t
    /// When the program started, as the system records it. With the
    /// process id, this tells the program apart from a later process that
    /// is given the same id.
    let startTime: TimeInterval
    private let lock = NSLock()
    private var buffer = Data()
    private var errorOutput = Data()
    private var outputClosed = false
    private var errorClosed = false
    private var exitCode: Int32?
    private var finished = false
    private var stopRequested = false
    private let continuation: AsyncStream<Output>.Continuation
    let output: AsyncStream<Output>

    private let stdout = Spawning.pipe()
    private let stderr = Spawning.pipe()
    private let stdin = Spawning.pipe()
    /// Writes happen here, in order, so a slow reader cannot block a caller.
    private let inputQueue = DispatchQueue(label: "mantri.line-process.input")
    private var inputClosed = false

    /// Starts the program. `input` is written to its standard input, which
    /// is then closed, unless `keepInputOpen` is set: then more can be
    /// written with `write` until `closeInput` is called.
    init(
        executable: URL, arguments: [String], environment: [String: String],
        workingDirectory: URL?, input: Data?, keepInputOpen: Bool = false
    ) throws {
        (output, continuation) = AsyncStream<Output>.makeStream(bufferingPolicy: .unbounded)

        // A program that has gone away must fail the write, not kill this
        // process with SIGPIPE.
        #if os(macOS)
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #elseif os(Linux)
        _ = Self.ignoreBrokenPipes
        #else
        #error("Keep a write to a program that has gone from ending this process.")
        #endif

        do {
            processIdentifier = try Self.spawn(
                executable: executable, arguments: arguments, environment: environment,
                workingDirectory: workingDirectory,
                standardIO: (
                    stdin.fileHandleForReading.fileDescriptor, stdout.fileHandleForWriting.fileDescriptor,
                    stderr.fileHandleForWriting.fileDescriptor
                ))
        } catch {
            continuation.finish()
            throw error
        }
        startTime = ProcessTree.startTime(of: processIdentifier) ?? ProcessTree.now()
        // The program has its own copies now. Holding these would keep
        // its output open after it exits.
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()

        #if os(Linux)
        let errorHandle = stderr.fileHandleForReading
        Self.read(stdout, to: { [weak self] in self?.receive($0) }, until: { [weak self] in self?.isFinished ?? true })
        Self.read(stderr, to: { [weak self] in self?.receiveError($0, from: errorHandle) }, until: { [weak self] in self?.isFinished ?? true })
        #else
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receive(handle.availableData)
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receiveError(handle.availableData, from: handle)
        }
        #endif
        // Waits for the exit on a thread of its own, holding on to the
        // process so that the exit is always collected.
        let pid = processIdentifier
        let waiter = Thread { [self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
            self.exited(code: Self.exitCode(fromWaitStatus: status))
        }
        waiter.name = "mantri.line-process.wait"
        waiter.start()

        if let input { write(input) }
        if !keepInputOpen { closeInput() }
    }

    #if os(Linux)
    /// Reads `pipe` to its end on a thread of its own, handing each piece to
    /// `take`, and an empty piece at the end; or until `isDone`.
    ///
    /// Linux's Foundation, asked to call a handler as data comes, calls it
    /// once each time the pipe is written to, and the handler reads one
    /// piece. What a program wrote all at once and then left, past that
    /// piece, was never read, nor its end seen: of 600 lines a program
    /// printed and ended, about 450 came, after the whole `drainGrace`.
    private static func read(_ pipe: Pipe, to take: @escaping @Sendable (Data) -> Void, until isDone: @escaping @Sendable () -> Bool) {
        // The thread holds the pipe, so its descriptor stays open, and is
        // never another file's, for as long as it reads.
        let reader = Thread {
            let descriptor = pipe.fileHandleForReading.fileDescriptor
            var piece = [UInt8](repeating: 0, count: 65_536)
            while !isDone() {
                var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&waiting, 1, 200)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                let count = ready < 0 ? -1 : Glibc.read(descriptor, &piece, piece.count)
                if count > 0 {
                    take(Data(piece[..<count]))
                    continue
                }
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                take(Data())
                return
            }
        }
        reader.name = "mantri.line-process.read"
        reader.start()
    }

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    /// Linux cannot turn SIGPIPE off for one pipe, as the Mac can, so it is
    /// ignored by the whole process, once. Each program started here has
    /// it back as usual: `spawn` sets every signal to its default.
    private static let ignoreBrokenPipes: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()
    #endif

    /// Starts the program as the leader of a new process group, with only
    /// the three standard streams open.
    private static func spawn(
        executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL?,
        standardIO: (Int32, Int32, Int32)
    ) throws -> pid_t {
        #if os(macOS)
        var attributes = posix_spawnattr_t(bitPattern: 0)
        #elseif os(Linux)
        var attributes = posix_spawnattr_t()
        #else
        #error("Start a program in a process group of its own on this platform.")
        #endif
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        var allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setpgroup(&attributes, 0)
        #if os(macOS)
        // Every other descriptor is closed in the program.
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        #elseif os(Linux)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        var actions = posix_spawn_file_actions_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, standardIO.0, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, standardIO.1, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, standardIO.2, STDERR_FILENO)
        #if os(Linux)
        // Linux has no flag for it, so every other descriptor is closed here.
        // A program holding another one's pipe would keep that one's output
        // open after it exits.
        posix_spawn_file_actions_addclosefrom_np(&actions, STDERR_FILENO + 1)
        #endif
        if let workingDirectory {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path)
        }

        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EINVAL)
        }
        return pid
    }

    /// The exit code, or the number of the signal that ended the program,
    /// as `Process.terminationStatus` gives them.
    private static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : signal
    }

    /// Queues `data` for the program's standard input. Returns `false` if
    /// the input was already closed, in which case nothing is written.
    @discardableResult
    func write(_ data: Data) -> Bool {
        lock.lock()
        let closed = inputClosed
        lock.unlock()
        guard !closed else { return false }
        inputQueue.async { [stdin] in
            try? stdin.fileHandleForWriting.write(contentsOf: data)
        }
        return true
    }

    /// Closes the program's standard input once everything queued has been
    /// written. Safe to call more than once.
    func closeInput() {
        lock.lock()
        let alreadyClosed = inputClosed
        inputClosed = true
        lock.unlock()
        guard !alreadyClosed else { return }
        inputQueue.async { [stdin] in
            try? stdin.fileHandleForWriting.close()
        }
    }

    /// Asks the program, and every command it started, to stop, and kills
    /// what is left of them after `killGrace`. The kill is done by this
    /// process, so the caller must stay alive until `.exit` arrives for it
    /// to take effect.
    ///
    /// The program's process group is signalled, and so is each process it
    /// started that has put itself in a group of its own. Safe to call more
    /// than once; does nothing once the program has exited and its output
    /// has been read to the end.
    func stop() {
        lock.lock()
        let alreadyAsked = stopRequested
        stopRequested = true
        let over = finished
        lock.unlock()
        guard !alreadyAsked, !over else { return }

        let pid = processIdentifier
        let leader = ProcessTree.Entry(pid: pid, parent: 0, group: pid, startTime: startTime)
        let started = ProcessTree.descendants(of: pid) + [leader]
        ProcessTree.signal(SIGTERM, group: pid, others: started)
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) {
            // Taken again: commands started since the first look are ended too.
            ProcessTree.signal(SIGKILL, group: pid, others: started + ProcessTree.descendants(of: pid))
        }
    }

    private func receive(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if data.isEmpty {
            outputClosed = true
            stdout.fileHandleForReading.readabilityHandler = nil
            finishIfDone()
            return
        }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { continuation.yield(.line(line)) }
        }
    }

    private func receiveError(_ data: Data, from handle: FileHandle) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if data.isEmpty {
            errorClosed = true
            handle.readabilityHandler = nil
            finishIfDone()
            return
        }
        errorOutput.append(data)
        if errorOutput.count > Self.errorOutputLimit {
            errorOutput.removeFirst(errorOutput.count - Self.errorOutputLimit)
        }
    }

    private func exited(code: Int32) {
        lock.lock()
        guard exitCode == nil else {
            lock.unlock()
            return
        }
        exitCode = code
        finishIfDone()
        let stillDraining = !finished
        lock.unlock()

        guard stillDraining else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.drainGrace) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.outputClosed = true
            self.errorClosed = true
            self.finishIfDone()
            self.lock.unlock()
        }
    }

    /// Call with the lock held. Waits for both pipes to close as well as
    /// for the exit, so what the program wrote last, to either, is not lost.
    private func finishIfDone() {
        guard !finished, outputClosed, errorClosed, let exitCode else { return }
        finished = true
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        if !buffer.isEmpty {
            continuation.yield(.line(buffer))
            buffer.removeAll()
        }
        let message = String(decoding: errorOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        continuation.yield(.exit(code: exitCode, errorOutput: message))
        continuation.finish()
    }
}
#endif

extension LineProcess {
    struct Captured: Sendable {
        var exitCode: Int32
        var output: String
        var errorOutput: String
    }

    /// Runs a short program to the end and returns what it printed, or `nil`
    /// if it could not be started or ran past `timeout`.
    static func capture(
        executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval
    ) async -> Captured? {
        guard
            let process = try? LineProcess(
                executable: executable, arguments: arguments, environment: environment,
                workingDirectory: nil, input: nil)
        else { return nil }

        let timedOut = TimedOutFlag()
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            timedOut.set()
            process.stop()
        }
        defer { watchdog.cancel() }

        var lines: [String] = []
        for await item in process.output {
            switch item {
            case .line(let data):
                lines.append(String(decoding: data, as: UTF8.self))
            case .exit(let code, let errorOutput):
                if timedOut.isSet { return nil }
                return Captured(exitCode: code, output: lines.joined(separator: "\n"), errorOutput: errorOutput)
            }
        }
        return nil
    }

    final class TimedOutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }
    }
}

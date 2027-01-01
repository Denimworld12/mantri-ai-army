#if os(Windows)
import Foundation
import WinSDK

/// Runs a program and hands back its standard output one line at a time:
/// the Windows version of the Mac's and Linux's `LineProcess`, with the
/// same promises.
///
/// The program is started suspended, put in a job object of its own, and
/// only then let run, so every command it starts (a build, a test run, a
/// server) is in the job too, and stopping the program ends them all at
/// once. The job is closed when this object goes, and Windows then ends
/// whatever is still in it: a court that is closed, or that crashes, leaves
/// nothing of its sessions running.
///
/// Windows has no signal that asks any process to stop. The backends ask
/// their own programs to stop through their own protocol first (Claude
/// Code's interrupt, Codex's `turn/interrupt`); `stop` then closes the
/// program's input, which ends a session that has finished, and ends the
/// job after `killGrace`.
///
/// Commands that a tool runs as another Windows account (Codex's elevated
/// sandbox does) are started by Windows outside this job. Those tools end
/// such commands themselves when they stop.
///
/// The stream always ends with exactly one `.exit`, whether the program
/// finished, failed, or was stopped.
final class LineProcess: @unchecked Sendable {
    enum Output: Sendable {
        case line(Data)
        case exit(code: Int32, errorOutput: String)
    }

    /// Why a program could not be started.
    struct LaunchFailure: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// How long a stopped program gets to exit on its own before it is killed.
    static let killGrace: TimeInterval = 3
    /// How long to keep reading after exit, in case a child still holds the pipe.
    static let drainGrace: TimeInterval = 2
    private static let errorOutputLimit = 16_000

    /// The program's process id.
    let processIdentifier: pid_t
    /// When the program started, as Windows records it. With the process
    /// id, this tells the program apart from a later process that is given
    /// the same id.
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

    /// The job the program and everything it starts belong to. `nil` if
    /// Windows would not put the program in one (MANTRI is itself in a job
    /// that forbids it): then the program's tree is ended process by process.
    private let job: HANDLE?
    private let process: HANDLE
    /// Writes happen here, in order, so a slow reader cannot block a caller.
    private let inputQueue = DispatchQueue(label: "mantri.line-process.input")
    /// This end of the program's standard input. Used only on `inputQueue`.
    private var input: HANDLE?
    private var inputClosed = false

    /// Starts the program. `input` is written to its standard input, which
    /// is then closed, unless `keepInputOpen` is set: then more can be
    /// written with `write` until `closeInput` is called.
    init(
        executable: URL, arguments: [String], environment: [String: String],
        workingDirectory: URL?, input: Data?, keepInputOpen: Bool = false
    ) throws {
        (output, continuation) = AsyncStream<Output>.makeStream(bufferingPolicy: .unbounded)
        let started: Started
        do {
            started = try Self.start(
                executable: executable, arguments: arguments, environment: environment, workingDirectory: workingDirectory)
        } catch {
            continuation.finish()
            throw error
        }
        processIdentifier = started.pid
        process = started.process
        job = started.job
        self.input = started.input
        startTime = ProcessTree.startTime(of: started.pid) ?? Date().timeIntervalSince1970

        Self.read(started.output, name: "mantri.line-process.output") { [weak self] data in self?.receive(data) }
        Self.read(started.errors, name: "mantri.line-process.errors") { [weak self] data in self?.receiveError(data) }
        // Waits for the exit on a thread of its own, holding on to this
        // object so that the exit is always collected.
        let waiter = Thread { [self] in
            WaitForSingleObject(process, INFINITE)
            var code: DWORD = 0
            GetExitCodeProcess(process, &code)
            self.exited(code: Int32(bitPattern: code))
        }
        waiter.name = "mantri.line-process.wait"
        waiter.start()

        if let input { write(input) }
        if !keepInputOpen { closeInput() }
    }

    deinit {
        // Windows ends whatever is still in the job when its last handle closes.
        if let job { CloseHandle(job) }
        CloseHandle(process)
        if let input { CloseHandle(input) }
    }

    // MARK: Starting

    private struct Started {
        var pid: pid_t
        var process: HANDLE
        var job: HANDLE?
        var input: HANDLE
        var output: HANDLE
        var errors: HANDLE
    }

    /// A pipe: what is written to `write` is read from `read`.
    private struct PipeEnds {
        var read: HANDLE
        var write: HANDLE
    }

    private static func pipe() throws -> PipeEnds {
        var read: HANDLE?
        var write: HANDLE?
        guard CreatePipe(&read, &write, nil, 0), let read, let write else {
            throw LaunchFailure(message: "A pipe could not be made: \(Windows.message(for: GetLastError()))")
        }
        return PipeEnds(read: read, write: write)
    }

    /// Lets the program have `handle`. Only the three handles named in its
    /// start-up list reach it (see `start`), but Windows passes on none
    /// that is not marked to be passed on.
    private static func passOn(_ handle: HANDLE) {
        SetHandleInformation(handle, DWORD(HANDLE_FLAG_INHERIT), DWORD(HANDLE_FLAG_INHERIT))
    }

    /// `PROC_THREAD_ATTRIBUTE_HANDLE_LIST`, a macro Swift cannot read:
    /// attribute 2, given as input.
    private static let handleListAttribute = DWORD_PTR(0x0002_0002)

    private static func start(
        executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL?
    ) throws -> Started {
        let program = Windows.nativePath(of: executable)
        if let refusal = WindowsLaunch.refusal(toStart: program) { throw LaunchFailure(message: refusal) }
        var commandLine = Windows.wide(WindowsLaunch.commandLine(program: program, arguments: arguments))
        guard commandLine.count <= WindowsLaunch.longestCommandLine else {
            throw LaunchFailure(
                message: "The command for \(program) is \(commandLine.count) characters long, longer than Windows allows.")
        }
        var environmentBlock = Array(
            WindowsLaunch.environmentBlock(environment, inherited: ProcessInfo.processInfo.environment).utf16)
        var programName = Windows.wide(program)
        let folder = workingDirectory.map { Windows.wide(Windows.nativePath(of: $0)) }

        let (stdin, stdout, stderr) = (try pipe(), try pipe(), try pipe())
        // The program's ends, which it is given; this process keeps the others.
        let theirs = [stdin.read, stdout.write, stderr.write]
        theirs.forEach(passOn)
        defer { theirs.forEach { CloseHandle($0) } }
        func closeOurs() {
            [stdin.write, stdout.read, stderr.read].forEach { CloseHandle($0) }
        }

        // Only the three standard handles are passed on: a program holding
        // another session's pipe would keep that one's output open after
        // it exits.
        var listSize: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, 1, 0, &listSize)
        let listMemory = UnsafeMutableRawPointer.allocate(byteCount: Int(listSize), alignment: 16)
        defer { listMemory.deallocate() }
        let list = OpaquePointer(listMemory)
        guard InitializeProcThreadAttributeList(list, 1, 0, &listSize) else {
            closeOurs()
            throw LaunchFailure(message: "Windows would not prepare to start \(program): \(Windows.message(for: GetLastError())).")
        }
        defer { DeleteProcThreadAttributeList(list) }
        let handles = UnsafeMutablePointer<HANDLE?>.allocate(capacity: theirs.count)
        defer { handles.deallocate() }
        for (index, handle) in theirs.enumerated() { handles[index] = handle }
        guard
            UpdateProcThreadAttribute(
                list, 0, handleListAttribute, handles, SIZE_T(MemoryLayout<HANDLE?>.stride * theirs.count), nil, nil)
        else {
            closeOurs()
            throw LaunchFailure(message: "Windows would not prepare to start \(program): \(Windows.message(for: GetLastError())).")
        }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.StartupInfo.hStdInput = stdin.read
        startup.StartupInfo.hStdOutput = stdout.write
        startup.StartupInfo.hStdError = stderr.write
        startup.lpAttributeList = list

        // Suspended, so that it starts nothing before it is in its job;
        // with no console window of its own.
        let flags = DWORD(CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW)
        var information = PROCESS_INFORMATION()
        let created = withUnsafeMutablePointer(to: &startup) { extended in
            extended.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startupInfo in
                (folder ?? [0]).withUnsafeBufferPointer { directory in
                    CreateProcessW(
                        &programName, &commandLine, nil, nil, true, flags, &environmentBlock,
                        folder == nil ? nil : directory.baseAddress, startupInfo, &information)
                }
            }
        }
        guard created else {
            let error = GetLastError()
            closeOurs()
            throw LaunchFailure(message: "\(program) could not be started: \(Windows.message(for: error)).")
        }
        defer { CloseHandle(information.hThread) }

        let job = makeJob()
        let inJob = job.map { AssignProcessToJobObject($0, information.hProcess) } ?? false
        if !inJob, let job { CloseHandle(job) }
        ResumeThread(information.hThread)
        return Started(
            pid: pid_t(bitPattern: information.dwProcessId), process: information.hProcess, job: inJob ? job : nil,
            input: stdin.write, output: stdout.read, errors: stderr.read)
    }

    /// A job that ends everything in it when its last handle is closed.
    private static func makeJob() -> HANDLE? {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        guard
            SetInformationJobObject(
                job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
        else {
            CloseHandle(job)
            return nil
        }
        return job
    }

    /// Reads `handle` to its end on a thread of its own, handing each piece
    /// to `deliver`, then an empty piece for the end, and closes it.
    private static func read(_ handle: HANDLE, name: String, deliver: @escaping @Sendable (Data) -> Void) {
        let shared = Windows.SharedHandle(handle: handle)
        let reader = Thread {
            let handle = shared.handle
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                var count: DWORD = 0
                let read = chunk.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
                // A pipe whose writers have all gone fails with ERROR_BROKEN_PIPE: that is its end.
                guard read, count > 0 else { break }
                deliver(Data(chunk[0..<Int(count)]))
            }
            CloseHandle(handle)
            deliver(Data())
        }
        reader.name = name
        reader.start()
    }

    // MARK: Input

    /// Queues `data` for the program's standard input. Returns `false` if
    /// the input was already closed, in which case nothing is written.
    @discardableResult
    func write(_ data: Data) -> Bool {
        lock.lock()
        let closed = inputClosed
        lock.unlock()
        guard !closed else { return false }
        inputQueue.async { [self] in
            guard let input else { return }
            data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    var written: DWORD = 0
                    guard WriteFile(input, bytes.baseAddress! + offset, DWORD(bytes.count - offset), &written, nil), written > 0
                    else { return }
                    offset += Int(written)
                }
            }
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
        inputQueue.async { [self] in
            if let input { CloseHandle(input) }
            input = nil
        }
    }

    // MARK: Stopping

    /// Asks the program to stop by closing its input, and ends it, with
    /// every command it started, after `killGrace`. The kill is done by
    /// this process, so the caller must stay alive until `.exit` arrives
    /// for it to take effect. Safe to call more than once; does nothing
    /// once the program has exited and its output has been read to the end.
    func stop() {
        lock.lock()
        let alreadyAsked = stopRequested
        stopRequested = true
        let over = finished
        lock.unlock()
        guard !alreadyAsked, !over else { return }
        closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) { [self] in
            if let job {
                TerminateJobObject(job, 1)
            } else {
                ProcessTree.terminate(processIdentifier, startedAt: startTime, grace: 0)
            }
        }
    }

    // MARK: Output

    private func receive(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if data.isEmpty {
            outputClosed = true
            finishIfDone()
            return
        }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            // A Windows program may end its lines with a carriage return too.
            if line.last == 0x0D { line.removeLast() }
            if !line.isEmpty { continuation.yield(.line(line)) }
        }
    }

    private func receiveError(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if data.isEmpty {
            errorClosed = true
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
        if !buffer.isEmpty {
            if buffer.last == 0x0D { buffer.removeLast() }
            if !buffer.isEmpty { continuation.yield(.line(buffer)) }
            buffer.removeAll()
        }
        let message = String(decoding: errorOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        continuation.yield(.exit(code: exitCode, errorOutput: message))
        continuation.finish()
    }
}
#endif

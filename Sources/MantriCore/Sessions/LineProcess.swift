import Foundation

/// Runs a program and hands back its standard output one line at a time.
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

    private let process = Process()
    private let lock = NSLock()
    private var buffer = Data()
    private var errorOutput = Data()
    private var outputClosed = false
    private var errorClosed = false
    private var exitCode: Int32?
    private var finished = false
    private let continuation: AsyncStream<Output>.Continuation
    let output: AsyncStream<Output>

    private let stdout = Pipe()
    private let stderr = Pipe()
    private let stdin = Pipe()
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

        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin
        // A program that has gone away must fail the write, not kill this
        // process with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receive(handle.availableData)
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receiveError(handle.availableData, from: handle)
        }
        process.terminationHandler = { [weak self] process in
            self?.exited(code: process.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }

        if let input { write(input) }
        if !keepInputOpen { closeInput() }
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

    var processIdentifier: Int32 { process.processIdentifier }

    /// Asks the program to stop, and kills it if it does not. The kill is
    /// done by this process, so the caller must stay alive until `.exit`
    /// arrives for it to take effect.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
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

    private final class TimedOutFlag: @unchecked Sendable {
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

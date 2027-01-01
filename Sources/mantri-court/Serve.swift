import CourtContract
import Foundation
import MantriCore

/// `mantri-court serve --stdio`: the court for a client that holds this
/// process, such as the Windows window. It speaks JSON lines over standard
/// input and output and opens no network port.
///
/// - The court's first line is a `CourtGreeting`: `hello` with the contract
///   it speaks, or `refused` with why it cannot open (another process is at
///   work on the same records, say), after which it exits 2.
/// - The client's first line is `hello` with the contract it speaks. Any
///   other contract is `refused`, and the process exits 2.
/// - Then each line in is one `CourtCommand` and each line out one
///   `CourtEvent`, as JSONEncoder makes them, the same JSON the Mac window's
///   page is given. The court sends nothing until it is asked: a client
///   starts with `refresh` and `checkBackends`, as the Mac window does.
///   Any number of orders may be given in one session.
/// - When standard input closes, or the process is told to stop (SIGTERM,
///   SIGINT, SIGHUP), every session the court started is ended, as when the
///   app quits, and the process exits: 0, or 1 when a session would not end
///   in time. Work still running is on record and is taken up at the next start.
///
/// A line in may be up to `CourtGreeting.longestLine` bytes; a longer one is
/// passed over unread, so a client cannot make the court hold more than that.
///
/// Like `order`, it holds the court's records while it runs. What else it
/// would say (a line it could not read, say) goes to standard error.
enum Serve {
    static func run() async -> Never {
        let output = LineOutput()
        let input = AsyncStream<Input>.makeStream()
        listenForStop(input.continuation)
        readLines(into: input.continuation)

        let core: CourtCore
        do {
            var configuration = CourtCore.Configuration.standard()
            configuration.takesUpWork = true
            core = try CourtCore(configuration: configuration, notifier: nil)
        } catch {
            output.write(CourtGreeting.refused(reason: "\(error)"))
            exit(2)
        }
        let events = await core.events()
        output.write(CourtGreeting.hello(contractVersion: CourtContract.version))

        var lines = input.stream.makeAsyncIterator()
        let first: String
        switch await lines.next() {
        case .line(let line): first = line
        case .tooLong: first = "a line longer than \(CourtGreeting.longestLine) bytes"
        case .stop, nil: await end(core)
        }
        switch try? JSONDecoder().decode(CourtGreeting.self, from: Data(first.utf8)) {
        case .hello(CourtContract.version):
            break
        case .hello(let version):
            output.write(
                CourtGreeting.refused(
                    reason: "This court speaks contract \(CourtContract.version), and the client speaks \(version)."))
            await end(core, status: 2)
        default:
            output.write(CourtGreeting.refused(reason: "The client's first line was not a hello: \(shown(first))"))
            await end(core, status: 2)
        }

        let pump = Task {
            for await event in events {
                guard output.write(event) else {
                    // Nobody reads any more, so nobody could see the court at work.
                    input.continuation.yield(.stop)
                    return
                }
            }
        }
        reading: while let next = await lines.next() {
            switch next {
            case .line(let line):
                if line.allSatisfy(\.isWhitespace) { continue }
                do {
                    await core.send(try JSONDecoder().decode(CourtCommand.self, from: Data(line.utf8)))
                } catch {
                    note("A line is not a court command and was skipped: \(shown(line))")
                }
            case .tooLong:
                note("A line longer than \(CourtGreeting.longestLine) bytes was skipped unread.")
            case .stop:
                break reading
            }
        }
        await end(core, pump: pump)
    }

    enum Input: Sendable, Equatable {
        case line(String)
        /// A line longer than the court reads, passed over up to its end.
        case tooLong
        /// Standard input closed, the process was told to stop, or nobody reads its output.
        case stop
    }

    /// A line as a note shows it: its first 200 characters.
    private static func shown(_ line: String) -> String {
        line.count > 200 ? String(line.prefix(200)) + "…" : line
    }

    /// Ends every session the court started, then the process.
    private static func end(_ core: CourtCore, pump: Task<Void, Never>? = nil, status: Int32 = 0) async -> Never {
        let isClean = await core.shutdown()
        if let pump {
            // Cancelling a pump does not drop what is already buffered: it
            // still writes everything the court said up to the end of
            // shutdown, the sessions' ends among it, and then stops. Wait for
            // that, but for 2 seconds at most, as a client that does not read
            // its output could hold the pump in a write for good.
            pump.cancel()
            let done = AsyncStream<Void>.makeStream()
            let waiting = Task {
                await pump.value
                done.continuation.yield()
            }
            let giveUp = Task {
                try? await Task.sleep(for: .seconds(2))
                done.continuation.yield()
            }
            _ = await done.stream.first { _ in true }
            waiting.cancel()
            giveUp.cancel()
        }
        if !isClean { note("A session did not end in time.") }
        exit(isClean ? status : 1)
    }

    private static func note(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    /// Reads standard input on a thread of its own, so a wait for the client
    /// holds none of the threads the court works on.
    private static func readLines(into lines: AsyncStream<Input>.Continuation) {
        Thread.detachNewThread {
            var reader = LineReader(longest: CourtGreeting.longestLine)
            while let chunk = whatIsWaitingOnInput() {
                for line in reader.take(chunk) { lines.yield(line) }
            }
            if let last = reader.finish() { lines.yield(last) }
            lines.yield(.stop)
        }
    }

    /// What the client has written and the court has not yet read, as soon as
    /// there is any, or `nil` once standard input has ended.
    private static func whatIsWaitingOnInput() -> Data? {
        #if os(Windows)
            let data = FileHandle.standardInput.availableData
            return data.isEmpty ? nil : data
        #else
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(STDIN_FILENO, &buffer, buffer.count)
                if count > 0 { return Data(buffer[..<count]) }
                if count < 0, errno == EINTR { continue }
                return nil
            }
        #endif
    }

    /// Turns the signals that ask a process to stop into a stop, so that the
    /// sessions are ended first. A Windows client closes standard input instead.
    private static func listenForStop(_ lines: AsyncStream<Input>.Continuation) {
        #if !os(Windows)
            // A write to a client that has gone fails instead of ending the process.
            signal(SIGPIPE, SIG_IGN)
            stopSignals = [SIGTERM, SIGINT, SIGHUP].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { lines.yield(.stop) }
                source.resume()
                return source
            }
        #endif
    }

    #if !os(Windows)
        /// Kept for as long as the process runs: a source let go hears nothing.
        nonisolated(unsafe) private static var stopSignals: [any DispatchSourceSignal] = []
    #endif
}

/// Standard output, kept for the court's lines alone. Anything else in the
/// process that prints goes to standard error instead, so it cannot break a line.
private final class LineOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let encoder = JSONEncoder()

    init() {
        #if os(Windows)
            handle = .standardOutput
        #else
            let kept = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
            if kept >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 {
                handle = FileHandle(fileDescriptor: kept, closeOnDealloc: true)
            } else {
                handle = .standardOutput
            }
        #endif
    }

    /// Writes one value as one line. `false` when it could not be written.
    @discardableResult
    func write(_ value: some Encodable) -> Bool {
        lock.withLock {
            guard var line = try? encoder.encode(value) else { return true }
            line.append(UInt8(ascii: "\n"))
            do {
                try handle.write(contentsOf: line)
                return true
            } catch {
                return false
            }
        }
    }
}

/// Cuts what a client writes into lines, holding at most `longest` bytes of
/// one: the rest of a longer line is passed over up to its end. A line may
/// end in a carriage return and a newline, as a Windows client may write it.
struct LineReader {
    let longest: Int
    private var pending = Data()
    /// Within a line already too long, up to its end.
    private var skipping = false

    init(longest: Int) {
        self.longest = longest
    }

    /// Takes the next bytes read, and gives each line they end.
    mutating func take(_ chunk: Data) -> [Serve.Input] {
        var lines: [Serve.Input] = []
        var rest = chunk[...]
        while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(finishLine(with: rest[rest.startIndex..<end]))
            rest = rest[rest.index(after: end)...]
        }
        keep(rest)
        return lines
    }

    /// The last line, when the input ends before its newline.
    mutating func finish() -> Serve.Input? {
        guard skipping || !pending.isEmpty else { return nil }
        return finishLine(with: Data())
    }

    private mutating func keep(_ bytes: Data.SubSequence) {
        guard !skipping else { return }
        if pending.count + bytes.count > longest {
            pending = Data()
            skipping = true
        } else {
            pending.append(contentsOf: bytes)
        }
    }

    private mutating func finishLine(with bytes: Data.SubSequence) -> Serve.Input {
        keep(bytes)
        defer {
            pending = Data()
            skipping = false
        }
        guard !skipping else { return .tooLong }
        var line = pending
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        return .line(String(decoding: line, as: UTF8.self))
    }
}

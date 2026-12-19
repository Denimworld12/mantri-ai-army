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
        guard case .line(let first) = await lines.next() else { await end(core) }
        switch try? JSONDecoder().decode(CourtGreeting.self, from: Data(first.utf8)) {
        case .hello(CourtContract.version):
            break
        case .hello(let version):
            output.write(
                CourtGreeting.refused(
                    reason: "This court speaks contract \(CourtContract.version), and the client speaks \(version)."))
            await end(core, status: 2)
        default:
            output.write(CourtGreeting.refused(reason: "The client's first line was not a hello: \(first)"))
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
        while case .line(let line) = await lines.next() {
            if line.allSatisfy(\.isWhitespace) { continue }
            do {
                await core.send(try JSONDecoder().decode(CourtCommand.self, from: Data(line.utf8)))
            } catch {
                note("A line is not a court command and was skipped: \(line)")
            }
        }
        await end(core, pump: pump)
    }

    private enum Input: Sendable {
        case line(String)
        /// Standard input closed, the process was told to stop, or nobody reads its output.
        case stop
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
    /// holds none of the threads the court works on. A line may end in a
    /// carriage return and a newline, as a Windows client may write it.
    private static func readLines(into lines: AsyncStream<Input>.Continuation) {
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) { lines.yield(.line(line)) }
            lines.yield(.stop)
        }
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

#if os(Windows)
import Foundation

/// The court's tools for a GitHub Copilot session. On the Mac and Linux a
/// small tool server on a Unix socket, joined to Copilot by the system's
/// `nc` (see the other half of this file). Windows has no `nc`, and MANTRI
/// has no joining program of its own for Windows yet, so there no Copilot
/// session can reach the court's tools: Copilot is not ready on Windows,
/// and says why (`missingJoiner`), rather than work without them.
final class CourtRelay: @unchecked Sendable {
    /// One call of a court tool that came through the relay.
    struct Call: Sendable {
        var callID: String
        var tool: CourtTool
        var arguments: [String: String]
    }

    let socketPath = ""
    let key = ""

    init(folder: URL, offering tools: [CourtTool]) throws {
        throw RelayError.notOnWindows
    }

    /// There is no joining program on Windows.
    static let joiner = ""

    /// Why no Copilot session could reach the court's tools here: always, on Windows.
    static func missingJoiner(at path: String = joiner) -> String? {
        "Copilot reaches the court's tools through a small joining program that MANTRI does not have on Windows "
            + "yet, so Copilot cannot work on this PC. Claude Code and Codex can."
    }

    var serverDeclaration: [String: Any] { [:] }
    func start(onCall: @escaping @Sendable (Call) -> Void) {}
    func answer(callID: String, text: String, isError: Bool) {}
    func close() {}

    enum RelayError: Error, CustomStringConvertible {
        case notOnWindows

        var description: String {
            switch self {
            case .notOnWindows: "The court's relay for Copilot is not made on Windows."
            }
        }
    }
}
#else
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import CLinuxSystem
import Glibc
#endif
import Foundation

// The few calls whose names or types differ between macOS and Linux. The
// relay's own `close()`, `listen()` and `send(_:on:)` hide the C calls of
// the same names, so these reach the C library by its module's name.
//
// On Linux the relay's socket and each connection it takes are marked to be
// closed in every program started from this process as they are made: a
// program another thread started at that moment would otherwise keep a
// copy, and a connection whose other end is held that way never ends while
// that program runs. The Mac starts every program with only the files it
// is given (`Spawning`, `LineProcess`).
#if canImport(Darwin)
private let streamSocket = SOCK_STREAM
private func acceptConnection(_ listener: Int32) -> Int32 { accept(listener, nil, nil) }
private let shutBoth = SHUT_RDWR
private func closeDescriptor(_ descriptor: Int32) { _ = Darwin.close(descriptor) }
private func listenOn(_ descriptor: Int32, backlog: Int32) -> Int32 { Darwin.listen(descriptor, backlog) }
/// Writes without a SIGPIPE: on macOS the socket itself is set `SO_NOSIGPIPE` when it is taken.
private func writeNoSignal(_ descriptor: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
    Darwin.write(descriptor, pointer, count)
}
private func refuseSignalOnWrite(_ descriptor: Int32) {
    var noSignal: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
}
#elseif canImport(Glibc)
private let streamSocket = Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue)
private func acceptConnection(_ listener: Int32) -> Int32 { mantri_accept_closed_on_exec(listener) }
private let shutBoth = Int32(SHUT_RDWR)
private func closeDescriptor(_ descriptor: Int32) { _ = Glibc.close(descriptor) }
private func listenOn(_ descriptor: Int32, backlog: Int32) -> Int32 { Glibc.listen(descriptor, backlog) }
/// Writes without a SIGPIPE: Linux has no `SO_NOSIGPIPE`, so each write says `MSG_NOSIGNAL`.
private func writeNoSignal(_ descriptor: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
    Glibc.send(descriptor, pointer, count, Int32(MSG_NOSIGNAL))
}
private func refuseSignalOnWrite(_ descriptor: Int32) {}
#endif

/// The court's tools for a GitHub Copilot session: a small tool server (MCP)
/// that the app runs on a Unix socket of its own, one per session.
///
/// Copilot starts its tool servers as programs and talks to them over their
/// input and output. The program the court gives it is the system's own
/// `nc`, joined to this socket: it carries Copilot's lines here and the
/// answers back, so the app answers the court's tools itself, as it does
/// for Claude Code and Codex. The relay runs outside Copilot's sandbox
/// (`sandboxMcpServers` is off), because a sandboxed one cannot reach the
/// app: the sandbox has no network.
///
/// Only a program that knows the session's key may use the socket. The
/// relay sends it first; a connection that does not is closed. The socket
/// is made in a folder only this user can enter, outside every folder a
/// session may write in.
final class CourtRelay: @unchecked Sendable {
    /// One call of a court tool that came through the relay.
    struct Call: Sendable {
        var callID: String
        var tool: CourtTool
        var arguments: [String: String]
    }

    /// The longest socket path macOS takes.
    static let longestPath = 103

    let socketPath: String
    /// A folder made for the socket alone, removed when the relay closes.
    private let ownFolder: String?
    let key: String
    private let tools: [CourtTool]
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var connections: [Int32] = []
    /// Where each open call's answer goes: the connection and the tool message's id.
    private var openCalls: [String: (connection: Int32, id: Any)] = [:]
    private var nextCall = 1
    private var closed = false
    private var started = false
    /// Held while writing, so two answers never interleave on one connection.
    private let writeLock = NSLock()
    private var onCall: (@Sendable (Call) -> Void)?

    /// Makes the socket in `folder`, or, when that path would be too long
    /// for a socket, in a new folder under `/tmp` that only this user can
    /// enter and that is removed when the relay closes.
    init(folder: URL, offering tools: [CourtTool]) throws {
        self.tools = tools
        key = UUID().uuidString + UUID().uuidString
        let name = String(UUID().uuidString.prefix(8)).lowercased() + ".sock"
        let path = folder.appendingPathComponent(name).path
        if path.utf8.count > Self.longestPath {
            var template = Array("/tmp/mantri-court.XXXXXX".utf8CString)
            guard let made = mkdtemp(&template) else { throw RelayError.socket("mkdtemp", errno) }
            let own = String(cString: made)
            ownFolder = own
            socketPath = own + "/" + name
        } else {
            ownFolder = nil
            socketPath = path
        }
        do {
            try listen()
        } catch {
            if let ownFolder { rmdir(ownFolder) }
            throw error
        }
    }

    /// The program that joins Copilot's tool server to the socket. It must
    /// take `-U`, as the Mac's does and the OpenBSD one Ubuntu installs does.
    static let joiner = "/usr/bin/nc"

    /// Why no Copilot session could reach the court's tools here, if none
    /// could: `joiner` is missing. Every Mac has it; a Linux may not.
    static func missingJoiner(at path: String = joiner) -> String? {
        guard !FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return "Copilot reaches the court's tools through \(path), which is not here. "
            + "On Ubuntu or Debian, install it with: sudo apt-get install netcat-openbsd"
    }

    /// The tool server Copilot is told to start: `session/new`'s `mcpServers` entry.
    var serverDeclaration: [String: Any] {
        [
            "name": CourtTool.server,
            "command": "/bin/sh",
            "args": ["-c", #"{ printf '%s\n' "$MANTRI_COURT_KEY"; exec /bin/cat; } | exec "# + Self.joiner + #" -U "$MANTRI_COURT_SOCKET""#],
            "env": [
                ["name": "MANTRI_COURT_KEY", "value": key],
                ["name": "MANTRI_COURT_SOCKET", "value": socketPath],
            ],
        ]
    }

    /// Starts taking connections. `onCall` is told of each court tool call;
    /// it is answered through `answer`.
    func start(onCall: @escaping @Sendable (Call) -> Void) {
        let listener = lock.withLock { () -> Int32 in
            self.onCall = onCall
            started = !closed
            return started ? self.listener : -1
        }
        guard listener >= 0 else { return }
        let thread = Thread { [self] in acceptLoop(listener) }
        thread.name = "mantri.court-relay"
        thread.start()
    }

    /// Answers a call `onCall` was told of. A call already answered, or one
    /// whose connection has gone, is ignored.
    func answer(callID: String, text: String, isError: Bool) {
        lock.lock()
        let open = openCalls.removeValue(forKey: callID)
        lock.unlock()
        guard let open else { return }
        let result: [String: Any] = ["content": [["type": "text", "text": text]], "isError": isError]
        send(CodexRPC.response(id: open.id, result: result), on: open.connection)
    }

    /// Closes the socket and every connection, and removes the socket file.
    /// Safe to call more than once.
    func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        // A connection's own thread closes it once its read ends; the
        // listener is closed by the thread taking connections, if one started.
        for connection in connections { shutdown(connection, shutBoth) }
        openCalls = [:]
        if !started, listener >= 0 { closeDescriptor(listener) }
        lock.unlock()
        unlink(socketPath)
        if let ownFolder { rmdir(ownFolder) }
    }

    deinit { close() }

    // MARK: - The socket

    private func listen() throws {
        unlink(socketPath)
        let descriptor = socket(AF_UNIX, streamSocket, 0)
        guard descriptor >= 0 else { throw RelayError.socket("socket", errno) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
            buffer[bytes.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
        }
        guard bound == 0 else {
            let error = errno
            closeDescriptor(descriptor)
            throw RelayError.socket("bind", error)
        }
        chmod(socketPath, 0o600)
        guard listenOn(descriptor, backlog: 4) == 0 else {
            let error = errno
            closeDescriptor(descriptor)
            unlink(socketPath)
            throw RelayError.socket("listen", error)
        }
        listener = descriptor
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func acceptLoop(_ listener: Int32) {
        defer { closeDescriptor(listener) }
        while !isClosed {
            var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, 200)
            guard ready > 0 else {
                if ready < 0, errno != EINTR { return }
                continue
            }
            let connection = acceptConnection(listener)
            guard connection >= 0 else {
                if errno == EINTR || errno == EAGAIN { continue }
                return
            }
            refuseSignalOnWrite(connection)
            let accepted = lock.withLock { () -> Bool in
                guard !closed else { return false }
                connections.append(connection)
                return true
            }
            guard accepted else {
                closeDescriptor(connection)
                return
            }
            let thread = Thread { [self] in serve(connection) }
            thread.name = "mantri.court-relay.connection"
            thread.start()
        }
    }

    private func serve(_ connection: Int32) {
        defer {
            lock.withLock {
                connections.removeAll { $0 == connection }
                openCalls = openCalls.filter { $0.value.connection != connection }
            }
            closeDescriptor(connection)
        }
        var buffer = Data()
        var keyed = false
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(connection, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if !keyed {
                    // The first line is the key, or the connection is not the court's.
                    guard String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == key else {
                        return
                    }
                    keyed = true
                    continue
                }
                handle(line, on: connection)
            }
            // A line far longer than any tool message is not one.
            if buffer.count > 8_000_000 { return }
        }
    }

    private func handle(_ line: Data, on connection: Int32) {
        guard let message = CodexRPC.decode(line), let method = message["method"] as? String,
            let id = message["id"], !(id is NSNull)
        else { return }  // Notifications, and answers to nothing the relay asked.
        let parameters = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            send(
                CodexRPC.response(
                    id: id,
                    result: [
                        "protocolVersion": parameters["protocolVersion"] as? String ?? "2025-06-18",
                        "capabilities": ["tools": [String: Any]()],
                        "serverInfo": ["name": CourtTool.server, "version": "1"],
                    ]), on: connection)
        case "tools/list":
            let listed = tools.map { tool -> [String: Any] in
                ["name": tool.rawValue, "description": tool.summary, "inputSchema": tool.inputSchema]
            }
            send(CodexRPC.response(id: id, result: ["tools": listed]), on: connection)
        case "tools/call":
            let name = parameters["name"] as? String ?? ""
            guard let tool = CourtTool(rawValue: name), tools.contains(tool) else {
                let result: [String: Any] = ["content": [["type": "text", "text": "There is no tool named \(name)."]], "isError": true]
                send(CodexRPC.response(id: id, result: result), on: connection)
                return
            }
            let arguments = CourtTool.arguments(parameters["arguments"] as? [String: Any] ?? [:])
            lock.lock()
            let callID = "copilot-\(nextCall)"
            nextCall += 1
            openCalls[callID] = (connection, id)
            let onCall = self.onCall
            lock.unlock()
            onCall?(Call(callID: callID, tool: tool, arguments: arguments))
        default:
            // Anything else the court has nothing to say to (`ping`, discovery, ...).
            send(CodexRPC.response(id: id, result: [:]), on: connection)
        }
    }

    private func send(_ data: Data, on connection: Int32) {
        writeLock.lock()
        defer { writeLock.unlock() }
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var left = raw.count
            while left > 0 {
                let written = writeNoSignal(connection, pointer, left)
                if written < 0 {
                    if errno == EINTR { continue }
                    return
                }
                left -= written
                pointer = pointer.advanced(by: written)
            }
        }
    }

    enum RelayError: Error, CustomStringConvertible {
        case socket(String, Int32)

        var description: String {
            switch self {
            case .socket(let call, let code): "The court's relay could not be opened (\(call): \(String(cString: strerror(code))))."
            }
        }
    }
}
#endif

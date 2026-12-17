import Foundation

/// What GitHub Copilot writes into a session's folder, read as evidence of
/// how the session is confined.
///
/// Copilot's event stream (ACP) says neither which tools the model was
/// given nor whether the sandbox is on. Its session folder says both:
///
/// - `events.jsonl` holds `session.tool_baseline` events: every tool the
///   model was sent, "recorded when it changes so a resumed process sends
///   the same order" (Copilot's own schema). So the newest one, with any
///   `session.tool_update` after it, is what the model has, once a stretch
///   of work has sent its first request: a continued conversation records
///   none of its own. It also holds the tool's own name for each call.
/// - `policies/*.json` hold the sandbox policy that commands run under:
///   whether they may reach the network, and which folders they may write.
///
/// The log is read as it grows, from where the last read stopped. Shapes
/// read off real runs of Copilot 1.0.128.
final class CopilotSessionFolder: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    /// How far the log has been read, and a line it ended in the middle of.
    private var offset: UInt64 = 0
    private var partial = Data()
    /// Where the log stood when the current stretch of work was asked for.
    private var stretchStart: UInt64 = 0
    private var baselines: [(at: UInt64, tools: [String])] = []
    /// Tools added by updates since the newest baseline.
    private var updated: [String] = []
    /// Where the newest record that a request went to the model ends.
    private var lastRequest: UInt64 = 0
    private var names: [String: String] = [:]

    /// The records that show a request went to the model, or was about to.
    static let requestRecords: Set<String> = [
        "session.tool_baseline", "session.tool_update", "session.usage_record", "assistant.usage", "assistant.message",
        "assistant.turn_end", "tool.execution_start",
    ]
    /// A tool update whose tools could not be read is taken for one the court did not offer.
    static let unreadableUpdate = "unreadable-tool-update"

    init(folder: URL) {
        self.folder = folder
    }

    var eventsFile: URL { folder.appendingPathComponent("events.jsonl") }
    var policiesFolder: URL { folder.appendingPathComponent("policies") }

    /// Notes that a stretch of work is being asked for now: its tool list is
    /// the one written from here on.
    func markStretch() {
        lock.withLock {
            readNew()
            stretchStart = offset
        }
    }

    /// The tools the model has in this stretch of work, once its first
    /// request has gone out; `nil` before that, or if Copilot recorded none.
    func tools() -> [String]? {
        lock.withLock {
            readNew()
            guard lastRequest > stretchStart, let newest = baselines.last else { return nil }
            var tools = newest.tools
            for tool in updated where !tools.contains(tool) { tools.append(tool) }
            return tools
        }
    }

    /// The name of the tool behind the call `callID`, if Copilot has written it.
    func toolName(of callID: String) -> String? {
        lock.withLock {
            if let name = names[callID] { return name }
            readNew()
            return names[callID]
        }
    }

    /// Every sandbox policy Copilot wrote for the session, or `nil` while there is none.
    func policies() -> [[String: Any]]? {
        let files = (try? FileManager.default.contentsOfDirectory(at: policiesFolder, includingPropertiesForKeys: nil)) ?? []
        let policies = files.filter { $0.pathExtension == "json" }.compactMap {
            (try? JSONSerialization.jsonObject(with: Data(contentsOf: $0))) as? [String: Any]
        }
        return policies.isEmpty ? nil : policies
    }

    /// Whether every policy keeps commands off the network and writing only
    /// in the folders `allowed` accepts.
    static func isConfined(_ policies: [[String: Any]], allowed: (String) -> Bool) -> Bool {
        !policies.isEmpty
            && policies.allSatisfy { policy in
                let network = policy["network"] as? [String: Any] ?? [:]
                let egress = network["egress"] as? [String: Any] ?? [:]
                guard egress["default"] as? String == "deny", (egress["allow"] as? [Any] ?? []).isEmpty else { return false }
                let filesystem = policy["filesystem"] as? [String: Any] ?? [:]
                guard let writable = filesystem["readwritePaths"] as? [String] else { return false }
                return writable.allSatisfy(allowed)
            }
    }

    /// Every tool name in a provider's update blocks: a `name` beside a
    /// `description`, `parameters` or `input_schema`, at any depth.
    static func names(in value: Any) -> [String] {
        switch value {
        case let object as [String: Any]:
            var found: [String] = []
            if let name = object["name"] as? String,
                object["description"] != nil || object["parameters"] != nil || object["input_schema"] != nil
                    || object["inputSchema"] != nil
            {
                found.append(name)
            }
            for key in object.keys.sorted() { found += names(in: object[key]!) }
            return found
        case let array as [Any]:
            return array.flatMap { names(in: $0) }
        default:
            return []
        }
    }

    /// Reads what was added to the log since the last read. Call with the lock held.
    private func readNew() {
        guard let handle = try? FileHandle(forReadingFrom: eventsFile) else { return }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.readToEnd(), !data.isEmpty else { return }
        var buffer = partial + data
        var position = offset - UInt64(partial.count)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            position += UInt64(line.count + 1)
            buffer.removeSubrange(buffer.startIndex...newline)
            take(line, endingAt: position)
        }
        partial = buffer
        offset += UInt64(data.count)
    }

    private func take(_ line: Data, endingAt position: UInt64) {
        guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        let data = event["data"] as? [String: Any] ?? [:]
        let type = event["type"] as? String ?? ""
        if Self.requestRecords.contains(type) { lastRequest = position }
        switch type {
        case "session.tool_baseline":
            var tools = (data["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            for name in (data["updateDefinitions"] as? [String: Any] ?? [:]).keys.sorted() where !tools.contains(name) {
                tools.append(name)
            }
            baselines.append((position, tools))
            updated = []
        case "session.tool_update":
            let found = Self.names(in: data["blocks"] ?? [])
            updated += found.isEmpty ? [Self.unreadableUpdate] : found
        case "tool.execution_start":
            if let id = data["toolCallId"] as? String, let name = data["toolName"] as? String { names[id] = name }
        case "assistant.message":
            for request in data["toolRequests"] as? [[String: Any]] ?? [] {
                if let id = request["toolCallId"] as? String, let name = request["name"] as? String { names[id] = name }
            }
        default:
            break
        }
    }
}

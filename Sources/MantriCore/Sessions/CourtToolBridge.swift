import Foundation

/// Carries the court's tools over the `claude` CLI's own input and output.
///
/// The CLI can be told that a tool server lives in the program driving it
/// (`"type": "sdk"` in `--mcp-config`). It then sends each tool message as a
/// `control_request` line on standard output and waits for a
/// `control_response` line on standard input. So the tools need no helper
/// program and no socket: the app that reads the session's events is the
/// one that answers its tool calls.
///
/// The shapes here were read off real runs of CLI 2.1.346.
enum CourtToolBridge {
    /// What to do with one `control_request` line.
    enum Request {
        /// Answer straight away with this line: session set-up the core need not see.
        case reply(Data)
        /// The session called a court tool. The core answers through `answer`.
        case call(Call)
    }

    struct Call {
        /// The CLI's id for the request. Also used as the call id the core sees.
        var requestID: String
        /// The tool message's own id, echoed back in the answer.
        var messageID: Any?
        var tool: CourtTool
        var arguments: [String: String]
    }

    /// The `--mcp-config` value that declares the court's tools.
    static var configuration: String {
        #"{"mcpServers":{"\#(CourtTool.server)":{"type":"sdk","name":"\#(CourtTool.server)"}}}"#
    }

    /// The same, with the server of Context Mode's search tool beside the
    /// court's when a session is run with it. That one is a program of its
    /// own, which the CLI starts; the court's tools are still answered here.
    static func configuration(with contextMode: ContextMode?) throws -> String {
        guard let contextMode else { return configuration }
        let servers: [String: Any] = [
            CourtTool.server: ["type": "sdk", "name": CourtTool.server],
            ContextMode.server: contextMode.serverDeclaration,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// The first line a session is sent: it tells the CLI this program answers for the court's tools.
    static func openingLine() -> Data {
        line([
            "type": "control_request",
            "request_id": "court-open",
            "request": ["subtype": "initialize", "sdkMcpServers": [CourtTool.server]],
        ])
    }

    /// A message for the session, as one line of input.
    static func messageLine(_ text: String) -> Data {
        messageLine(content: [["type": "text", "text": text]])
    }

    /// A message of several content blocks: words, pictures, documents.
    static func messageLine(content: [[String: Any]]) -> Data {
        line([
            "type": "user",
            "message": ["role": "user", "content": content],
        ])
    }

    /// Reads a `control_request` line. `tools` are the ones this session's persona is offered.
    static func read(_ event: [String: Any], offering tools: [CourtTool]) -> Request? {
        guard
            event["type"] as? String == "control_request",
            let requestID = event["request_id"] as? String,
            let request = event["request"] as? [String: Any]
        else { return nil }

        guard
            request["subtype"] as? String == "mcp_message",
            request["server_name"] as? String == CourtTool.server,
            let message = request["message"] as? [String: Any],
            let method = message["method"] as? String
        else {
            return .reply(
                line([
                    "type": "control_response",
                    "response": ["subtype": "error", "request_id": requestID, "error": "The court does not answer this request."],
                ]))
        }
        let messageID = message["id"]
        let parameters = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return .reply(
                success(
                    requestID, messageID,
                    [
                        "protocolVersion": parameters["protocolVersion"] as? String ?? "2025-06-18",
                        "capabilities": ["tools": [String: Any]()],
                        "serverInfo": ["name": CourtTool.server, "version": "1"],
                    ]))
        case "tools/list":
            let listed = tools.map { tool -> [String: Any] in
                ["name": tool.rawValue, "description": tool.summary, "inputSchema": tool.inputSchema]
            }
            return .reply(success(requestID, messageID, ["tools": listed]))
        case "tools/call":
            let name = parameters["name"] as? String ?? ""
            guard let tool = CourtTool(rawValue: name), tools.contains(tool) else {
                return .reply(answer(requestID: requestID, messageID: messageID, text: "There is no tool named \(name).", isError: true))
            }
            var arguments: [String: String] = [:]
            for (key, value) in parameters["arguments"] as? [String: Any] ?? [:] {
                arguments[key] = value as? String ?? "\(value)"
            }
            return .call(Call(requestID: requestID, messageID: messageID, tool: tool, arguments: arguments))
        default:
            // Notifications and anything else the court has nothing to say to.
            return .reply(success(requestID, messageID, [String: Any]()))
        }
    }

    /// The line that answers a tool call.
    static func answer(requestID: String, messageID: Any?, text: String, isError: Bool) -> Data {
        success(requestID, messageID, ["content": [["type": "text", "text": text]], "isError": isError])
    }

    private static func success(_ requestID: String, _ messageID: Any?, _ result: [String: Any]) -> Data {
        line([
            "type": "control_response",
            "response": [
                "subtype": "success",
                "request_id": requestID,
                "response": ["mcp_response": ["jsonrpc": "2.0", "id": messageID ?? 0, "result": result]],
            ],
        ])
    }

    private static func line(_ object: [String: Any]) -> Data {
        // Every value above is a string, number, bool, array or dictionary, so this cannot fail.
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }
}

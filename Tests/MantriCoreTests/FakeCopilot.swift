import Foundation

/// A stand-in for `copilot`, written in Python, that speaks the Agent Client
/// Protocol over stdin and stdout the way Copilot 1.0.128 does (recorded
/// from live runs), and keeps a session folder as Copilot does. Every line
/// it is sent goes to `received.jsonl`, and each start's arguments and
/// environment to `runs.jsonl`.
///
/// Files beside it change what it does:
/// - `version`: the version it reports (1.0.128 when there is none).
/// - `signed-out`: nobody is signed in; `session/new` lists no models.
/// - `open-policy`: its sandbox policy lets commands reach the network.
/// - `no-policy`: it writes no sandbox policy.
/// - `extra-tool`: it gives the model a tool the court did not ask for.
/// - `tool-update`: it adds a tool by an update after its tool baseline.
/// - `extra-tool-later`: from its second stretch of work on, it gives the
///   model a tool the court did not ask for.
///
/// As Copilot does, it records the tools it sends (`session.tool_baseline`)
/// only when they change: a continued conversation records none of its own.
///
/// It starts the court's tool server the way Copilot does, from
/// `session/new`'s `mcpServers`, and lists its tools. Its own extras (`skill`)
/// are given to the model unless `--excluded-tools` names them. Its requests
/// to the app are numbered from 3, as the app's own are, so they collide.
///
/// - A prompt containing "wait" runs `ls -la` once allowed, has a file change
///   outside the folder refused by its own check, waits for a steering
///   message, then calls the court's `report` once allowed, and ends.
/// - A prompt containing "change files" asks to change a file outside the
///   folder, then one inside it, and ends whatever the answers.
/// - A prompt saying it is in its own copy of the King's folder, as a
///   SENAPATI task's does, hands back "Built on Copilot." with `report`.
/// - Any other prompt says hello and ends.
/// - `session/load` of `gone` fails as a lost conversation does.
enum FakeCopilot {
    static let script = #"""
        #!/usr/bin/env python3
        import json, os, signal, subprocess, sys, time, uuid
        here = os.path.dirname(os.path.abspath(__file__))
        def flag(name): return os.path.exists(os.path.join(here, name))
        args = sys.argv[1:]
        assert args and args[0] == "--acp", args
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        home = os.environ["COPILOT_HOME"]
        with open(os.path.join(here, "runs.jsonl"), "a") as f:
            f.write(json.dumps({"args": args, "COPILOT_HOME": home, "cwd": os.getcwd(),
                "GH_TOKEN": os.environ.get("GH_TOKEN"),
                "COPILOT_AUTO_UPDATE": os.environ.get("COPILOT_AUTO_UPDATE")}) + "\n")
        log = open(os.path.join(here, "received.jsonl"), "a")
        version = open(os.path.join(here, "version")).read().strip() if flag("version") else "1.0.128"
        model = args[args.index("--model") + 1] if "--model" in args else "claude-sonnet-5.5"
        excluded = args[args.index("--excluded-tools") + 1:] if "--excluded-tools" in args else []
        agent = args[args.index("--agent") + 1] if "--agent" in args else None
        backlog = []
        next_request = [3]
        state = {"sid": None, "events": None, "child": None, "court": [], "sent": None, "prompts": 0}

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
        def update(u):
            send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": state["sid"], "update": u}})
        def event(kind, data):
            state["events"].write(json.dumps({"type": kind, "data": data, "timestamp": time.time()}) + "\n")
            state["events"].flush()
        def read_line():
            raw = sys.stdin.readline()
            if not raw: sys.exit(0)
            log.write(raw); log.flush()
            return json.loads(raw)
        def read():
            return backlog.pop(0) if backlog else read_line()
        def ask(method, params):
            rid = next_request[0]; next_request[0] += 1
            send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
            while True:
                m = read_line()
                if m.get("id") == rid and "method" not in m: return m
                backlog.append(m)
        def mcp(method, params, rid=None):
            line = {"jsonrpc": "2.0", "method": method, "params": params}
            if rid is not None: line["id"] = rid
            state["child"].stdin.write(json.dumps(line) + "\n"); state["child"].stdin.flush()
            if rid is None: return None
            return json.loads(state["child"].stdout.readline())
        def models():
            available = ["gpt-6-luna", "claude-sonnet-5.5"]
            return {"availableModels": [{"modelId": m, "name": m} for m in available],
                    "currentModelId": model if model in available else "claude-sonnet-5.5"}
        def open_session(sid, servers, resumed=False):
            state["sid"] = sid
            folder = os.path.join(home, "session-state", sid)
            existed = os.path.exists(os.path.join(folder, "events.jsonl"))
            os.makedirs(os.path.join(folder, "policies"), exist_ok=True)
            state["folder"] = folder
            state["events"] = open(os.path.join(folder, "events.jsonl"), "a")
            event("session.start", {"copilotVersion": version, "selectedModel": model})
            if servers:
                server = servers[0]
                env = dict(os.environ)
                env.update({e["name"]: e["value"] for e in server["env"]})
                state["child"] = subprocess.Popen([server["command"]] + server["args"], stdin=subprocess.PIPE,
                                                  stdout=subprocess.PIPE, env=env, text=True, bufsize=1)
                mcp("server/discover", {}, 0)
                mcp("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "fake"}}, 1)
                mcp("notifications/initialized", {})
                listed = mcp("tools/list", {}, 2)["result"]["tools"]
                state["court"] = ["%s-%s" % (server["name"], t["name"]) for t in listed]
            if resumed and not existed:
                # The conversation's earlier stretches, as a process before this one recorded them.
                event("session.tool_baseline", {"tools": [{"name": t} for t in tools_sent()]})
            if resumed:
                state["sent"] = tools_sent()
                event("session.resume", {})
        def tools_sent():
            tools = []
            if agent:
                text = open(os.path.join(home, "agents", agent + ".agent.md")).read()
                line = [l for l in text.splitlines() if l.startswith("tools:")][0]
                names = {"shell": ["bash", "read_bash", "write_bash", "stop_bash", "list_bash"], "read": ["view"],
                         "search": ["rg", "glob"], "edit": ["apply_patch"], "web": ["web_fetch"]}
                for alias in json.loads(line[len("tools:"):]):
                    tools += state["court"] if alias == "court/*" else names[alias]
            later = flag("extra-tool-later") and state["prompts"] >= 2
            for extra in ["skill", "sql"] + (["mystery_tool"] if flag("extra-tool") or later else []):
                if extra not in excluded: tools.append(extra)
            return tools
        def stretch_begins():
            tools = tools_sent()
            event("user.message", {})
            event("assistant.turn_start", {})
            if tools != state["sent"]:
                event("session.tool_baseline", {"tools": [{"name": t} for t in tools]})
                state["sent"] = tools
            if flag("tool-update"):
                event("session.tool_update", {"baselineId": "b", "blocks": [{"type": "tool_addition",
                      "tool": {"name": "added_later", "description": "Added by an update.", "parameters": {}}}]})
            if not flag("no-policy"):
                policy = {"version": 1,
                          "network": {"egress": {"default": "allow" if flag("open-policy") else "deny"}, "ingress": {"default": "deny"}},
                          "filesystem": {"readonlyPaths": [], "readwritePaths": [os.getcwd(), os.path.join(state["folder"], "files")],
                                         "deniedPaths": []}}
                with open(os.path.join(state["folder"], "policies", uuid.uuid4().hex[:16] + ".json"), "w") as f:
                    json.dump(policy, f)
            event("session.usage_record", {})
        def allowed(answer):
            return answer.get("result", {}).get("outcome", {}).get("optionId") == "allow_once"
        def permission(call_id, kind, title, raw):
            return ask("session/request_permission", {"sessionId": state["sid"],
                "toolCall": {"toolCallId": call_id, "title": title, "kind": kind, "status": "pending", "rawInput": raw},
                "options": [{"optionId": "allow_once", "kind": "allow_once"}, {"optionId": "reject_once", "kind": "reject_once"}]})
        def report(call_id, text):
            event("assistant.message", {"toolRequests": [{"toolCallId": call_id, "name": "court-report"}]})
            update({"sessionUpdate": "tool_call", "toolCallId": call_id, "title": "report", "kind": "other",
                    "status": "pending", "rawInput": {"text": text}})
            if not allowed(permission(call_id, "other", "report", {"text": text})):
                update({"sessionUpdate": "tool_call_update", "toolCallId": call_id, "status": "failed"})
                return False
            answer = mcp("tools/call", {"name": "report", "arguments": {"text": text}}, 10)
            with open(os.path.join(here, "mcp.jsonl"), "a") as f: f.write(json.dumps(answer) + "\n")
            update({"sessionUpdate": "tool_call_update", "toolCallId": call_id, "status": "completed"})
            return True

        while True:
            msg = read()
            method, params, mid = msg.get("method"), msg.get("params") or {}, msg.get("id")
            if method is None:
                continue
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentInfo": {"name": "Copilot", "version": version},
                      "agentCapabilities": {"loadSession": True}, "_meta": {"steering": {"supported": tuple(int(x) for x in version.split(".")) >= (1, 0, 125)}}}})
            elif method == "session/new":
                open_session("ses-1", params.get("mcpServers") or [])
                result = {"sessionId": "ses-1"}
                if not flag("signed-out"): result["models"] = models()
                send({"jsonrpc": "2.0", "id": mid, "result": result})
            elif method == "session/load":
                if params["sessionId"] == "gone":
                    send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32002, "message": "Session gone not found"}}); continue
                open_session(params["sessionId"], params.get("mcpServers") or [], resumed=True)
                update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Words from before."}})
                send({"jsonrpc": "2.0", "id": mid, "result": {"models": models()}})
            elif method == "session/prompt":
                text = " ".join(p.get("text", "") for p in params["prompt"])
                state["prompts"] += 1
                stretch_begins()
                if "wait" in text:
                    event("assistant.message", {"toolRequests": [{"toolCallId": "c1", "name": "bash"}]})
                    update({"sessionUpdate": "tool_call", "toolCallId": "c1", "title": "ls -la", "kind": "execute",
                            "status": "pending", "rawInput": {"command": "ls -la"}})
                    if not allowed(permission("c1", "execute", "ls -la", {"command": "ls -la"})):
                        update({"sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "failed"})
                        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}); continue
                    update({"sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "completed"})
                    event("assistant.message", {"toolRequests": [{"toolCallId": "c2", "name": "apply_patch"}]})
                    update({"sessionUpdate": "tool_call", "toolCallId": "c2", "title": "Create file", "kind": "edit",
                            "status": "pending", "rawInput": {"fileName": "/etc/mantri-outside"}})
                    update({"sessionUpdate": "tool_call_update", "toolCallId": "c2", "status": "failed",
                            "rawOutput": {"message": "Outside the sandbox's writable paths.", "remediation": "review_sandbox_policy"}})
                    while True:
                        steer = read()
                        if steer.get("method") == "session/cancel":
                            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "cancelled"}}); sys.exit(0)
                        if steer.get("method") == "_session/steering": break
                    send({"jsonrpc": "2.0", "id": steer["id"], "result": {"outcome": "injected"}})
                    update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Heard: "}})
                    update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": steer["params"]["prompt"][0]["text"]}})
                    report("c3", "All done.")
                    update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Reported."}})
                elif "change files" in text:
                    for call_id, path in [("e1", "/etc/mantri-outside"), ("e2", os.path.join(os.getcwd(), "inside.txt"))]:
                        event("assistant.message", {"toolRequests": [{"toolCallId": call_id, "name": "apply_patch"}]})
                        update({"sessionUpdate": "tool_call", "toolCallId": call_id, "title": "Create file", "kind": "edit",
                                "status": "pending", "rawInput": {"fileName": path}})
                        ok = allowed(permission(call_id, "edit", "Create file", {"fileName": path}))
                        update({"sessionUpdate": "tool_call_update", "toolCallId": call_id, "status": "completed" if ok else "failed"})
                elif "your own copy of the King's working folder" in text:
                    report("c4", "Built on Copilot.")
                    update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Reported."}})
                else:
                    update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Hello again: " + text}})
                send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn", "usage": {"totalTokens": 1}}})
            elif method == "session/cancel":
                continue
            elif mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "unknown " + method}})
        """#

    /// Writes the stand-in into `folder` and returns the program's path.
    static func install(in folder: URL) throws -> URL {
        let program = folder.appendingPathComponent("copilot")
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return program
    }

    /// Makes the stand-in behave as one of the files in its description says.
    static func set(_ name: String, _ text: String = "", in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    static func lines(_ name: String, in folder: URL) throws -> [[String: Any]] {
        let url = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    /// Every message the stand-in was sent, in order.
    static func received(in folder: URL) throws -> [[String: Any]] { try lines("received.jsonl", in: folder) }

    /// The arguments and environment of each start.
    static func runs(in folder: URL) throws -> [[String: Any]] { try lines("runs.jsonl", in: folder) }
}

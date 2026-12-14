import CourtContract
import Foundation
import MantriCore

// A second, windowless client of the court seam. It sends the same commands
// the Mac app sends and prints the events that come back, which makes it the
// quickest way to check the core against a real `claude` install.
//
//   mantri-court check
//   mantri-court show
//   mantri-court folder <folder>
//   mantri-court order --workspace <folder> "<order>"
//
// Records are kept where the app keeps them unless MANTRI_DATA_DIR is set.
//
// Only `order` carries work out. `check`, `show` and `folder` look and never
// take up what the app left unfinished: that would start sessions this
// command does not stay to watch, and would change the orders it is showing.
//
// Like the app, `order` holds the court's records while it runs, and refuses
// to start while the app or another `order` is at work on them, so the same
// unfinished work is never taken up twice. The others need no such hold.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let usage = """
    usage:
      mantri-court check
      mantri-court show
      mantri-court folder <folder>
      mantri-court order --workspace <folder> "<order>"
    """

var arguments = Array(CommandLine.arguments.dropFirst())
guard let verb = arguments.first else { fail(usage) }
arguments.removeFirst()

// Settled before the records are opened, so asking for help or mistyping a
// command creates and changes nothing.
if ["help", "--help", "-h"].contains(verb) {
    print(usage)
    exit(0)
}
switch verb {
case "check", "show":
    guard arguments.isEmpty else { fail(usage) }
case "folder":
    guard arguments.count == 1 else { fail(usage) }
case "order":
    guard arguments.count == 3, arguments[0] == "--workspace" else { fail(usage) }
default:
    fail(usage)
}

let core: CourtCore
do {
    var configuration = CourtCore.Configuration.standard()
    configuration.takesUpWork = verb == "order"
    core = try CourtCore(configuration: configuration, notifier: nil)
} catch {
    fail("\(error)")
}

func line(_ label: String, _ text: String) {
    print("[\(label)] \(text)")
}

func describe(_ readiness: ClaudeReadiness) -> String {
    switch readiness {
    case .unknown: "not checked"
    case .checking: "checking"
    case .ready(let version, let path): "ready: \(version) at \(path)"
    case .notInstalled: "Claude Code is not installed"
    case .notSignedIn(let version, let path): "not signed in: \(version) at \(path)"
    case .unusable(let reason): "unusable: \(reason)"
    }
}

func printRecord(_ record: OrderRecord, names: [PersonaID: String]) {
    line("ORDER", "\(record.order.status.rawValue): \(record.order.text)")
    for delegation in record.delegations {
        line(names[delegation.persona] ?? "?", "\(delegation.status.rawValue): \(delegation.summary)")
        if let result = delegation.result { print(result) }
        if let outcome = delegation.outcome { line("FILES", outcome) }
    }
    if let report = record.report {
        line("REPORT", "")
        print(report.text)
    }
    if let failure = record.order.failure { line("ENDED", failure) }
}

let events = await core.events()

switch verb {
case "check":
    await core.send(.checkClaude)
    for await event in events {
        if case .claudeChanged(let readiness) = event, readiness != .checking {
            print(describe(readiness))
            print(await core.contextModeStatus())
            exit(readiness.isReady ? 0 : 1)
        }
    }

case "show":
    await core.send(.refresh)
    for await event in events {
        guard case .snapshot(let snapshot) = event else { continue }
        let names = Dictionary(uniqueKeysWithValues: snapshot.court.map { ($0.id, $0.name) })
        line("FOLDER", snapshot.workspacePath ?? "none chosen")
        for record in snapshot.orders { printRecord(record, names: names) }
        for kept in snapshot.keptWorktrees {
            line("KEPT", "\(names[kept.persona] ?? "?") \(kept.status.rawValue): \(kept.summary) at \(kept.path) on \(kept.branch)")
        }
        exit(0)
    }

case "folder":
    await core.send(.chooseWorkspace(path: arguments[0]))
    for await event in events {
        switch event {
        case .workspaceChanged(let path):
            print(path ?? "none chosen")
            exit(0)
        case .notice(let text):
            fail(text)
        default:
            break
        }
    }

case "order":
    let (folder, text) = (arguments[1], arguments[2])

    await core.send(.checkClaude)
    await core.send(.chooseWorkspace(path: folder))
    await core.send(.refresh)
    var names: [PersonaID: String] = [:]
    var orderID: String?
    var sent = false
    var accepted: String?

    for await event in events {
        switch event {
        case .snapshot(let snapshot):
            names = Dictionary(uniqueKeysWithValues: snapshot.court.map { ($0.id, $0.name) })
            guard !sent else { break }
            guard snapshot.claude.isReady else { fail(describe(snapshot.claude)) }
            guard let accepted, snapshot.workspacePath == accepted else {
                // Work left by an earlier launch may already have been taken up
                // again in another folder, which keeps the folder as it was.
                await core.shutdown()
                fail("The working folder was not accepted.")
            }
            sent = true
            await core.send(.issueOrder(text: text))
        case .orderChanged(let order):
            // Work left by an earlier launch is taken up again alongside this
            // order; only this order decides when the command is done.
            if orderID == nil, sent, order.status == .running,
                order.text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            {
                orderID = order.id
            }
            line("ORDER", "\(order.status.rawValue): \(order.text)")
            if order.id == orderID, order.status != .running, order.status != .reported {
                // Stops whatever else is still at work, so nothing outlives this command.
                await core.shutdown()
                exit(1)
            }
        case .personaChanged(let state):
            line("COURT", "\(names[state.persona] ?? "?") is \(state.status.rawValue)\(state.detail.isEmpty ? "" : ": \(state.detail)")")
        case .activity(let activity):
            line("\(names[activity.persona] ?? "?") \(activity.kind.rawValue)", activity.text)
        case .delegationChanged(let delegation):
            line(
                "TASK \(delegation.id)",
                "\(names[delegation.persona] ?? "?") \(delegation.status.rawValue): \(delegation.summary)"
                    + (delegation.outcome.map { " (\($0))" } ?? ""))
        case .stallsChanged(let flags):
            line(
                "STALL",
                flags.isEmpty
                    ? "cleared"
                    : flags.map { "\(names[$0.persona] ?? "?") quiet for \($0.quietSeconds)s" }.joined(separator: ", "))
        case .reportArrived(let report):
            line("REPORT", "")
            print(report.text)
        case .notice(let text):
            line("NOTICE", text)
        case .workspaceChanged(let path):
            accepted = path
        case .keptWorktreesChanged(let kept):
            if !kept.isEmpty { line("KEPT", "\(kept.count) task folder(s) kept aside") }
        case .claudeChanged, .orderLoaded, .orderDeleted:
            break
        }
        // DOOT's delivery note is the last thing that happens for an order.
        if case .activity(let activity) = event, activity.persona == .doot, activity.orderID == orderID {
            await core.shutdown()
            exit(0)
        }
    }

default:
    fail(usage)
}

import CourtContract
import Foundation
import MantriCore

// A second, windowless client of the court seam. It sends the same commands
// the Mac app sends and prints the events that come back, which makes it the
// quickest way to check the core against a real `claude` or `codex` install.
//
//   mantri-court check
//   mantri-court backends
//   mantri-court use <court|mantri|acharya|senapati> <claude|codex|default>
//   mantri-court switching <on|off>
//   mantri-court account add <claude|codex> <label> <folder>
//   mantri-court account remove <account id>
//   mantri-court show
//   mantri-court folder <folder>
//   mantri-court order --workspace <folder> "<order>"
//   mantri-court probe [--json]
//
// Records are kept where the app keeps them unless MANTRI_DATA_DIR is set. A
// debug build refuses the app's own records unless MANTRI_USE_APP_RECORDS=1.
//
// `use`, `switching` and `account` change the court's settings; the app reads
// them when it opens, so make them while it is closed. They exit 1 when the
// court refuses the change, and `use` and `switching` show the saved choice
// even while MANTRI_BACKEND is set. `switching` lets a persona whose tool has
// no account left to use (every one at its limit, or none signed in) go on on
// another tool, or keeps every persona on its own tool.
//
// Only `order` carries work out. `check`, `show` and `folder` look and never
// take up what the app left unfinished: that would start sessions this
// command does not stay to watch, and would change the orders it is showing.
// `check` may also forget that accounts were resting at their limit, as Check
// Again does in the app, so the next order can try them.
//
// Like the app, `order` holds the court's records while it runs, and refuses
// to start while the app or another `order` is at work on them, so the same
// unfinished work is never taken up twice. The others need no such hold.
//
// `probe` proves whether a command run here can start a Windows program, as
// the court does each time it opens: in WSL2 a Windows program runs outside
// the sandbox, so SENAPATI is refused unless none can. It opens no records,
// prints what it found (as JSON with --json, for MANTRI's installer for
// Windows), and exits 0 when no Windows program can be started, else 1.
//
// Closing the terminal, Ctrl-C and `kill` end the command the way a finished
// order does: the court is shut down first, which stops every session it
// started. Only a kill that cannot be caught (`kill -9`) leaves them running;
// the next `order` or the app ends them then.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let usage = """
    usage:
      mantri-court check
      mantri-court backends
      mantri-court use <court|mantri|acharya|senapati> <claude|codex|default>
      mantri-court switching <on|off>
      mantri-court account add <claude|codex> <label> <folder>
      mantri-court account remove <account id>
      mantri-court show
      mantri-court folder <folder>
      mantri-court order --workspace <folder> "<order>"
      mantri-court probe [--json]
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
case "check", "show", "backends":
    guard arguments.isEmpty else { fail(usage) }
case "use":
    guard arguments.count == 2 else { fail(usage) }
case "switching":
    guard arguments.count == 1, ["on", "off"].contains(arguments[0]) else { fail(usage) }
case "account":
    guard (arguments.first == "add" && arguments.count == 4) || (arguments.first == "remove" && arguments.count == 2) else {
        fail(usage)
    }
case "folder":
    guard arguments.count == 1 else { fail(usage) }
case "probe":
    guard arguments.isEmpty || arguments == ["--json"] else { fail(usage) }
    let finding: WindowsPrograms.Finding
    do {
        finding = try CourtCore.probeWindowsPrograms(configuration: .standard())
    } catch {
        fail("\(error)")
    }
    if arguments == ["--json"] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(decoding: (try? encoder.encode(finding)) ?? Data(), as: UTF8.self))
    } else {
        print(finding.summary)
        for attempt in finding.attempts {
            print("  \(attempt.program) (\(attempt.way.rawValue)): \(attempt.detail)")
        }
    }
    exit(finding.shut ? 0 : 1)
case "order":
    guard arguments.count == 3, arguments[0] == "--workspace" else { fail(usage) }
    // The court takes no blank order and says nothing of it, so there would be nothing to wait for.
    guard !arguments[2].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        fail("The order is empty. Say what MANTRI is to do.")
    }
default:
    fail(usage)
}

let core: CourtCore
do {
    var configuration = CourtCore.Configuration.standard()
    configuration.takesUpWork = verb == "order"
    // `use` and `switching` change the saved choice, so it is the saved choice
    // that must show whether the change was made; MANTRI_BACKEND would hide it.
    if verb == "use" || verb == "switching" { configuration.backendOverride = nil }
    core = try CourtCore(configuration: configuration, notifier: nil)
} catch {
    fail("\(error)")
}

// Each session runs in a process group of its own, so neither a closed
// terminal (SIGHUP) nor Ctrl-C (SIGINT) nor `kill` (SIGTERM) reaches it. Each
// shuts the court down, which stops the sessions with everything they
// started, and only then ends the command. With the terminal or a pipe gone,
// printing must fail quietly, not end the command before that (SIGPIPE).
#if os(macOS) || os(Linux)
signal(SIGPIPE, SIG_IGN)
let endingSignals = [SIGHUP, SIGINT, SIGTERM]
let ending = NSLock()
nonisolated(unsafe) var endingBy: Int32?
let signalSources = endingSignals.map { number in
    signal(number, SIG_IGN)
    // On the main queue: this file's code belongs to the main actor, and the
    // Mac's runtime stops a process whose main-actor code runs elsewhere.
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        let first = ending.withLock {
            guard endingBy == nil else { return false }
            endingBy = number
            return true
        }
        guard first else { return }
        Task {
            await core.shutdown()
            exit(128 + number)
        }
    }
    source.resume()
    return source
}
#else
#error("Shut the court down when this platform's terminal closes or the command is stopped.")
#endif

func line(_ label: String, _ text: String) {
    print("[\(label)] \(text)")
}

/// Says once what is missing when Claude Code could not confine a session
/// of `persona` to the working folder. Nothing on the Mac.
var sandboxHelpGiven = false
@MainActor func helpIfNotConfined(_ failure: String?, persona: PersonaID, choice: BackendChoice?) {
    guard !sandboxHelpGiven, failure == SandboxHelp.notConfined, choice?.backend(for: persona) ?? .claude == .claude,
        let help = SandboxHelp.afterStop()
    else { return }
    sandboxHelpGiven = true
    line("HELP", help)
}

func describe(_ readiness: BackendReadiness) -> String {
    switch readiness {
    case .unknown: "not checked"
    case .checking: "checking"
    case .ready(let version, let path): "ready: \(version) at \(path)"
    case .notInstalled: "not installed"
    case .notSignedIn(let version, let path): "not signed in: \(version) at \(path)"
    case .unusable(let reason): "unusable: \(reason)"
    case .badProgramSetting(let variable, let path): "unusable: \(variable) is set to \(path), which is not a program that can be run"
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

func printBackends(_ backends: [BackendStatus], _ choice: BackendChoice, court: [PersonaInfo]) {
    for backend in backends {
        line(backend.displayName, "\(backend.id.rawValue): \(describe(backend.readiness))")
        for account in backend.accounts {
            var detail = "\(account.label) [\(account.id)]: \(describe(account.readiness))"
            if let room = account.room { detail += ", \(Int((room * 100).rounded()))% left" }
            if let cooling = account.coolingUntil { detail += ", at its limit until \(cooling)" }
            if let folder = account.configPath { detail += ", in \(folder)" }
            line("ACCOUNT", detail)
        }
        if !backend.models.isEmpty { line("MODELS", backend.models.map(\.id).joined(separator: ", ")) }
    }
    line("DEFAULT", choice.courtDefault.rawValue)
    for persona in court where persona.kind != .service {
        line(persona.name, choice.backend(for: persona.id).rawValue + (choice.overrides[persona.id] == nil ? "" : " (chosen for it)"))
    }
    line(
        "SWITCHING",
        choice.switchesTools
            ? "on: a persona whose tool has no account left goes on on another tool that can take the work"
            : "off: every persona stays on its own tool")
}

let events = await core.events()

switch verb {
case "check":
    await core.send(.checkBackendsAgain)
    for await event in events {
        if case .readinessChanged(let readiness) = event, readiness != .checking {
            print(describe(readiness))
            print(await core.contextModeStatus())
            if let windows = await core.windowsProgramsStatus() { print(windows) }
            if let help = SandboxHelp.whatToInstall() { print(help) }
            exit(readiness.isReady ? 0 : 1)
        }
    }

case "backends":
    await core.send(.checkBackends)
    await core.send(.refresh)
    for await event in events {
        guard case .snapshot(let snapshot) = event else { continue }
        printBackends(snapshot.backends, snapshot.backendChoice, court: snapshot.court)
        exit(0)
    }

case "use":
    let persona: PersonaID?
    if arguments[0] == "court" {
        persona = nil
    } else if let named = PersonaID(rawValue: arguments[0].lowercased()) {
        persona = named
    } else {
        fail(usage)
    }
    let backend = arguments[1] == "default" ? nil : BackendID(arguments[1].lowercased())
    if persona == nil, backend == nil { fail(usage) }
    await core.send(.chooseBackend(persona: persona, backend: backend))
    await core.send(.refresh)
    var refused = false
    for await event in events {
        if case .notice(let text) = event {
            line("NOTICE", text)
            refused = true
        }
        guard case .snapshot(let snapshot) = event else { continue }
        printBackends(snapshot.backends, snapshot.backendChoice, court: snapshot.court)
        // A notice may only be a warning about the tool chosen, so the choice
        // itself says whether the court made the change.
        let made =
            if let persona { snapshot.backendChoice.overrides[persona] == backend } else { snapshot.backendChoice.courtDefault == backend }
        guard made else {
            if !refused { line("NOTICE", "\(arguments[0]) does not run on a tool of its own, so there is nothing to choose for it.") }
            exit(1)
        }
        if let set = ProcessInfo.processInfo.environment["MANTRI_BACKEND"], !set.isEmpty {
            line("NOTICE", "MANTRI_BACKEND is set, so every persona runs on \(set) until it is removed.")
        }
        exit(0)
    }

case "switching":
    let allowed = arguments[0] == "on"
    await core.send(.allowToolSwitching(allowed: allowed))
    await core.send(.refresh)
    for await event in events {
        if case .notice(let text) = event { line("NOTICE", text) }
        guard case .snapshot(let snapshot) = event else { continue }
        printBackends(snapshot.backends, snapshot.backendChoice, court: snapshot.court)
        if let set = ProcessInfo.processInfo.environment["MANTRI_BACKEND"], !set.isEmpty {
            line("NOTICE", "MANTRI_BACKEND is set, so every persona runs on \(set), and switches to no other tool, until it is removed.")
        }
        exit(snapshot.backendChoice.switchesTools == allowed ? 0 : 1)
    }

case "account":
    func accountIDs(_ snapshot: CourtSnapshot) -> Set<String> {
        Set(snapshot.backends.flatMap { $0.accounts.map(\.id) })
    }
    // Adding an account can bring a notice that is not a refusal (nobody is
    // signed in to it yet), so the accounts before and after say whether the
    // court made the change.
    var stream = events.makeAsyncIterator()
    await core.send(.refresh)
    var before: Set<String>?
    while before == nil, let event = await stream.next() {
        if case .snapshot(let snapshot) = event { before = accountIDs(snapshot) }
    }
    guard let before else { fail("The court closed before it showed its accounts.") }
    if arguments[0] == "add" {
        await core.send(.addAccount(backend: BackendID(arguments[1].lowercased()), label: arguments[2], configPath: arguments[3]))
    } else {
        await core.send(.removeAccount(accountID: arguments[1]))
    }
    await core.send(.refresh)
    while let event = await stream.next() {
        if case .notice(let text) = event { line("NOTICE", text) }
        guard case .snapshot(let snapshot) = event else { continue }
        printBackends(snapshot.backends, snapshot.backendChoice, court: snapshot.court)
        let after = accountIDs(snapshot)
        let made = arguments[0] == "add" ? !after.subtracting(before).isEmpty : before.contains(arguments[1]) && !after.contains(arguments[1])
        exit(made ? 0 : 1)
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
        case .notice(let text), .folderRefused(let text):
            fail(text)
        default:
            break
        }
    }

case "order":
    let (folder, text) = (arguments[1], arguments[2])

    await core.send(.checkBackends)
    await core.send(.chooseWorkspace(path: folder))
    await core.send(.refresh)
    var names: [PersonaID: String] = [:]
    var choice: BackendChoice?
    var orderID: String?
    var sent = false
    var accepted: String?

    for await event in events {
        switch event {
        case .snapshot(let snapshot):
            names = Dictionary(uniqueKeysWithValues: snapshot.court.map { ($0.id, $0.name) })
            choice = snapshot.backendChoice
            guard !sent else {
                // The tool was signed out under another order's work, so
                // nothing will take this one up while this command waits.
                if case .notSignedIn = snapshot.readiness, let orderID, snapshot.runningOrderIDs.contains(orderID),
                    snapshot.orders.first(where: { $0.id == orderID })?.delegations.contains(where: { $0.status == .running }) == false
                {
                    await core.shutdown()
                    fail("\(describe(snapshot.readiness)). The order is on record and is taken up once you have signed in.")
                }
                break
            }
            guard snapshot.readiness.isReady else { fail(describe(snapshot.readiness)) }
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
            if let failure = order.failure { line("ORDER", failure) }
            helpIfNotConfined(order.failure, persona: .mantri, choice: choice)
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
            helpIfNotConfined(delegation.result, persona: delegation.persona, choice: choice)
            if delegation.orderID == orderID, delegation.status != .running { await core.send(.refresh) }
        case .stallsChanged(let flags):
            line(
                "STALL",
                flags.isEmpty
                    ? "cleared"
                    : flags.map { "\(names[$0.persona] ?? "?") quiet for \($0.quietSeconds)s" }.joined(separator: ", "))
        case .reportArrived(let report):
            line("REPORT", "")
            print(report.text)
        case .notice(let text), .folderRefused(let text), .orderRefused(_, let text):
            line("NOTICE", text)
            // A notice before the order is on record is the court refusing it
            // (every account at its limit, say): nothing will follow.
            if sent, orderID == nil {
                await core.shutdown()
                exit(1)
            }
        case .workspaceChanged(let path):
            accepted = path
        case .keptWorktreesChanged(let kept):
            if !kept.isEmpty { line("KEPT", "\(kept.count) task folder(s) kept aside") }
        case .waitingOrdersChanged(let orderIDs):
            if let orderID, orderIDs.contains(orderID) { line("ORDER", "waiting for \(names[.mantri] ?? "MANTRI")") }
        case .readinessChanged(.notSignedIn) where orderID != nil:
            await core.send(.refresh)
        case .readinessChanged, .backendsChanged, .orderLoaded, .orderDeleted:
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

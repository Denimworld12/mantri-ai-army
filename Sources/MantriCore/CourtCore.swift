import CourtContract
import Foundation

/// The court with no window: the one object a client talks to.
///
/// Commands come in through `send`, everything that happens goes out through
/// `events`. Nothing else about the core is visible to a client.
public actor CourtCore: CourtClient {
    public struct Configuration: Sendable {
        /// Where the court's records are kept.
        public var databaseURL: URL
        /// How long a task may be silent before SARATHI flags it.
        public var stallAfter: TimeInterval
        /// Use this exact `claude` program instead of searching for one.
        public var claudePath: String?
        /// Run every persona on this model instead of its own. For cheap test runs.
        public var modelOverride: String?

        public init(
            databaseURL: URL, stallAfter: TimeInterval = 120, claudePath: String? = nil, modelOverride: String? = nil
        ) {
            self.databaseURL = databaseURL
            self.stallAfter = stallAfter
            self.claudePath = claudePath
            self.modelOverride = modelOverride
        }

        /// The configuration the app runs with. Developer overrides, all optional:
        /// `MANTRI_DATA_DIR`, `MANTRI_STALL_SECONDS`, `MANTRI_CLAUDE_PATH`, `MANTRI_MODEL`.
        public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> Configuration {
            let folder: URL
            if let override = environment["MANTRI_DATA_DIR"], !override.isEmpty {
                folder = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            } else {
                folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("MANTRI AI Army")
            }
            var configuration = Configuration(databaseURL: folder.appendingPathComponent("court.sqlite"))
            if let seconds = environment["MANTRI_STALL_SECONDS"].flatMap(TimeInterval.init), seconds > 0 {
                configuration.stallAfter = seconds
            }
            configuration.claudePath = environment["MANTRI_CLAUDE_PATH"].flatMap { $0.isEmpty ? nil : $0 }
            configuration.modelOverride = environment["MANTRI_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
            return configuration
        }
    }

    private let court: CourtDefinition
    private let store: CourtStore
    private let backend: any SessionBackend
    private let dispatch: Dispatch
    private let now: @Sendable () -> Date

    /// How long `shutdown` waits for a session to end. Longer than the time
    /// a stopped process is given before it is killed and its output drained.
    private let shutdownTimeout: TimeInterval

    private var supervisor: Supervisor
    private var personas: [PersonaID: PersonaState] = [:]
    private var claude: ClaudeReadiness = .unknown
    private var workspace: Workspace?
    private var active: ActiveRun?
    private var ticker: Task<Void, Never>?
    private var listeners: [UUID: AsyncStream<CourtEvent>.Continuation] = [:]

    /// The order being worked on and what is known about its session so far.
    private struct ActiveRun {
        /// Tells this run's events apart from a run that was replaced.
        var token = UUID()
        var order: Order
        var run: SessionRun
        /// The run continued an earlier conversation.
        var resumed: Bool
        /// The conversation it tried to continue no longer exists.
        var conversationLost = false
        var stopRequested = false
        /// What the order's record says about why it stopped.
        var stopReason = "Stopped before it finished."
        /// Set when a safety check on the session failed; the order fails with it.
        var guardFailure: String?
        var lastResult: (text: String, isError: Bool)?
        var lastOrchestratorWords: String?
        var delegations: [String: Delegation] = [:]
        /// The latest thing each delegate said, by delegation id.
        var lastWords: [String: String] = [:]
    }

    /// Opens the court with its bundled personas, its records at
    /// `configuration.databaseURL`, and the user's `claude` CLI as the model.
    public init(configuration: Configuration, notifier: (any NotificationPosting)?) throws {
        try self.init(
            court: CourtDefinition.load(from: CourtDefinition.bundledDirectory()),
            store: CourtStore(url: configuration.databaseURL),
            backend: ClaudeCLIBackend(
                locator: ClaudeLocator(explicitPath: configuration.claudePath),
                modelOverride: configuration.modelOverride),
            notifier: notifier,
            stallAfter: configuration.stallAfter)
    }

    init(
        court: CourtDefinition, store: sending CourtStore, backend: any SessionBackend,
        notifier: (any NotificationPosting)?, stallAfter: TimeInterval,
        shutdownTimeout: TimeInterval = LineProcess.killGrace + LineProcess.drainGrace + 5,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.shutdownTimeout = shutdownTimeout
        self.court = court
        self.store = store
        self.backend = backend
        self.dispatch = Dispatch(poster: notifier)
        self.now = now
        self.supervisor = Supervisor(stallAfter: stallAfter)

        let start = now()
        for info in court.infos {
            personas[info.id] = PersonaState(persona: info.id, status: .idle, detail: "", since: start)
        }
        // An order still marked running belongs to a session that died with the last launch.
        try store.closeInterruptedOrders(at: start, reason: "The app closed while this order was running.")
        if let saved = try store.workspacePath {
            workspace = try? Workspace.validated(path: saved)
        }
    }

    // MARK: - The seam

    public func events() -> AsyncStream<CourtEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<CourtEvent>.makeStream(bufferingPolicy: .unbounded)
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        return stream
    }

    public func send(_ command: CourtCommand) async {
        switch command {
        case .refresh:
            emit(.snapshot(snapshot()))
        case .checkClaude:
            await checkClaude()
        case .chooseWorkspace(let path):
            chooseWorkspace(path: path)
        case .issueOrder(let text):
            issueOrder(text: text)
        case .stopOrder(let orderID):
            stopOrder(orderID: orderID)
        }
    }

    /// Stops any running session and waits until its `claude` process is
    /// really gone and the order is settled. Call before the app exits.
    ///
    /// The wait matters: a session that ignores the polite stop is only
    /// killed a few seconds later, by code in this process. An app that quit
    /// straight after asking would exit before that could happen and leave
    /// the session running with nobody watching it.
    ///
    /// Returns `false` if the session was still there when the wait ran out.
    @discardableResult
    public func shutdown() async -> Bool {
        guard var run = active else { return true }
        if !run.stopRequested {
            run.stopRequested = true
            run.stopReason = "The app closed while this order was running."
            active = run
            run.run.stop()
        }
        let deadline = Date().addingTimeInterval(shutdownTimeout)
        while active != nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return active == nil
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    private func emit(_ event: CourtEvent) {
        for listener in listeners.values { listener.yield(event) }
    }

    private func snapshot() -> CourtSnapshot {
        var orders: [OrderRecord] = []
        persist { orders = try store.loadRecords() }
        return CourtSnapshot(
            court: court.infos,
            personas: court.infos.compactMap { personas[$0.id] },
            claude: claude,
            workspacePath: workspace?.path,
            orders: orders,
            runningOrderID: active?.order.id,
            stall: supervisor.running?.flag)
    }

    // MARK: - Commands

    private func checkClaude() async {
        claude = .checking
        emit(.claudeChanged(claude))
        claude = await backend.checkReadiness()
        emit(.claudeChanged(claude))
    }

    private func chooseWorkspace(path: String) {
        guard active == nil else {
            emit(.notice("The working folder cannot change while an order is running."))
            return
        }
        do {
            let chosen = try Workspace.validated(path: path)
            workspace = chosen
            persist { try store.setWorkspacePath(chosen.path) }
            emit(.workspaceChanged(path: chosen.path))
        } catch {
            emit(.notice("\(error)"))
        }
    }

    private func issueOrder(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard active == nil else {
            emit(.notice("\(name(.mantri)) is still working on the previous order."))
            return
        }
        guard claude.isReady else {
            emit(.notice("Claude Code is not ready yet, so \(name(.mantri)) cannot take an order."))
            return
        }
        guard let workspace else {
            emit(.notice("Choose a working folder before giving an order."))
            return
        }

        let order = Order(
            id: UUID().uuidString, text: text, workspacePath: workspace.path, status: .running, createdAt: now())
        persist { try store.save(order) }
        emit(.orderChanged(order))

        var sessionID: String?
        persist { sessionID = try store.sessionID(forWorkspace: workspace.path) }
        start(order: order, in: workspace, resuming: sessionID)
    }

    private func stopOrder(orderID: String) {
        guard var run = active, run.order.id == orderID, !run.stopRequested else { return }
        run.stopRequested = true
        active = run
        note(.sarathi, "Stopping the order.", orderID: orderID)
        run.run.stop()
    }

    // MARK: - Running an order

    private func start(order: Order, in workspace: Workspace, resuming sessionID: String?) {
        let request = SessionRequest(
            orderText: order.text, workspace: workspace.url, resumeSessionID: sessionID, court: court)
        let run: SessionRun
        do {
            run = try backend.run(request)
        } catch {
            close(order, as: .failed, failure: "The order could not be sent: \(error)")
            return
        }

        let activeRun = ActiveRun(order: order, run: run, resumed: sessionID != nil)
        active = activeRun
        supervisor.begin(orderID: order.id, at: now())
        set(.mantri, .working, "Considering the order")
        updateSarathi()
        startTicker()

        let token = activeRun.token
        Task {
            for await event in run.events {
                await self.handle(event, token: token)
            }
        }
    }

    private func handle(_ event: SessionEvent, token: UUID) async {
        guard var run = active, run.token == token else { return }
        let orderID = run.order.id

        if supervisor.noteEvent(at: now()) {
            emit(.stallChanged(nil))
            // The session's last gasp after Stop is not the court moving again.
            if !run.stopRequested {
                note(.sarathi, "The court is moving again.", orderID: orderID)
                updateSarathi()
            }
        }

        switch event {
        case .started(let sessionID, let tools, let sandboxed):
            let extraTools = tools.filter { !ClaudeCLIBackend.delegationToolNames.contains($0) }
            if !extraTools.isEmpty {
                run.guardFailure =
                    "Stopped for safety: \(name(.mantri)) was offered tools beyond delegation (\(extraTools.joined(separator: ", ")))."
            } else if !sandboxed {
                run.guardFailure =
                    "Stopped for safety: commands could not be confined to the working folder."
            }
            if run.guardFailure != nil {
                active = run
                run.run.stop()
                return
            }
            persist { try store.saveSessionID(sessionID, forWorkspace: run.order.workspacePath, at: now()) }

        case .said(let actor, let text):
            switch actor {
            case .orchestrator:
                run.lastOrchestratorWords = text
                record(.mantri, .said, text, orderID: orderID)
            case .delegate(let id):
                guard let delegation = run.delegations[id] else { break }
                run.lastWords[id] = text
                record(delegation.persona, .said, text, orderID: orderID)
            }

        case .delegated(let id, let agentType, let summary, let brief):
            guard let persona = court.agent(named: agentType) else {
                note(.mantri, "Tried to delegate to \"\(agentType)\", who is not a member of the court.", orderID: orderID)
                break
            }
            let delegation = Delegation(
                id: id, orderID: orderID, persona: persona, summary: summary, brief: brief,
                status: .running, startedAt: now())
            run.delegations[id] = delegation
            persist { try store.save(delegation) }
            emit(.delegationChanged(delegation))
            record(persona, .assigned, summary.isEmpty ? "Given work by \(name(.mantri))" : summary, orderID: orderID)
            set(persona, .working, summary)
            set(.mantri, .waiting, "Waiting for \(name(persona))")
            updateSarathi(for: run)

        case .delegateStarted:
            break

        case .delegateRejected(let id, let reason):
            finishDelegation(id, in: &run, as: .failed, result: reason)

        case .delegateFinished(let id, let succeeded, let summary):
            let result = run.lastWords[id] ?? summary
            finishDelegation(id, in: &run, as: succeeded ? .completed : .failed, result: result)

        case .toolUsed(let actor, let tool, let detail):
            switch actor {
            case .orchestrator:
                // MANTRI is offered no tool but delegation, so this cannot
                // happen unless the CLI changed underneath us. Do not carry on.
                run.guardFailure = "Stopped for safety: \(name(.mantri)) tried to use \(tool) directly."
                active = run
                run.run.stop()
                return
            case .delegate(let id):
                guard let delegation = run.delegations[id] else { break }
                // Paths inside the working folder read better without it in front.
                let shown = detail.replacingOccurrences(of: run.order.workspacePath + "/", with: "")
                let text = shown.isEmpty ? tool : "\(tool): \(shown)"
                record(delegation.persona, .tool, text, orderID: orderID)
                set(delegation.persona, .working, text)
            }

        case .toolRefused(let actor, let reason):
            switch actor {
            case .orchestrator:
                record(.mantri, .refused, reason, orderID: orderID)
            case .delegate(let id):
                guard let delegation = run.delegations[id] else { break }
                record(delegation.persona, .refused, reason, orderID: orderID)
            }

        case .heartbeat:
            break

        case .conversationLost:
            run.conversationLost = true

        case .turnResult(let text, let isError):
            run.lastResult = (text, isError)

        case .ended(let exitCode, let errorOutput):
            active = run
            await finish(exitCode: exitCode, errorOutput: errorOutput)
            return
        }
        active = run
    }

    private func finishDelegation(_ id: String, in run: inout ActiveRun, as status: DelegationStatus, result: String?) {
        guard var delegation = run.delegations[id], delegation.status == .running else { return }
        delegation.status = status
        delegation.result = result
        delegation.endedAt = now()
        run.delegations[id] = delegation
        persist { try store.save(delegation) }
        emit(.delegationChanged(delegation))

        let orderID = run.order.id
        switch status {
        case .completed: record(delegation.persona, .finished, "Handed the work back to \(name(.mantri)).", orderID: orderID)
        case .failed: record(delegation.persona, .refused, result ?? "The work did not finish.", orderID: orderID)
        case .stopped: record(delegation.persona, .note, "Stopped before finishing.", orderID: orderID)
        case .running: break
        }

        let stillWorking = run.delegations.values.contains { $0.persona == delegation.persona && $0.status == .running }
        if !stillWorking { set(delegation.persona, .idle, "") }
        if let waitingOn = run.delegations.values.first(where: { $0.status == .running }) {
            set(.mantri, .waiting, "Waiting for \(name(waitingOn.persona))")
        } else if active != nil {
            set(.mantri, .working, "Reading what the court handed back")
        }
        updateSarathi(for: run)
    }

    /// The session process is gone: settle the order one way or another.
    private func finish(exitCode: Int32, errorOutput: String) async {
        guard var run = active else { return }

        // A conversation that can no longer be continued (its transcript was
        // removed, say) must not block the King: start a fresh one, once.
        if run.resumed, run.conversationLost, !run.stopRequested, let workspace {
            persist { try store.forgetSession(forWorkspace: run.order.workspacePath) }
            note(.mantri, "The earlier conversation could not be continued, so this order starts a new one.", orderID: run.order.id)
            active = nil
            supervisor.end()
            start(order: run.order, in: workspace, resuming: nil)
            return
        }

        let endStatus: DelegationStatus = run.stopRequested ? .stopped : .failed
        for id in run.delegations.keys.sorted() where run.delegations[id]?.status == .running {
            finishDelegation(id, in: &run, as: endStatus, result: run.lastWords[id])
        }

        let order = run.order
        let wasFlagged = supervisor.running?.flag != nil
        active = nil
        supervisor.end()
        ticker?.cancel()
        ticker = nil
        if wasFlagged { emit(.stallChanged(nil)) }

        if run.stopRequested {
            close(order, as: .stopped, failure: run.stopReason)
        } else if let guardFailure = run.guardFailure {
            close(order, as: .failed, failure: guardFailure)
        } else if let result = run.lastResult, !result.isError,
            let text = [result.text, run.lastOrchestratorWords ?? ""].first(where: { !$0.isEmpty })
        {
            let report = Report(id: UUID().uuidString, orderID: order.id, text: text, createdAt: now())
            persist { try store.save(report) }
            close(order, as: .reported, failure: nil)
            emit(.reportArrived(report))
            await deliver(report, for: order)
        } else {
            let reason: String
            if let result = run.lastResult, result.isError, !result.text.isEmpty {
                reason = result.text
            } else if !errorOutput.isEmpty {
                reason = errorOutput
            } else {
                reason = "Claude Code ended without a report (exit code \(exitCode))."
            }
            close(order, as: .failed, failure: reason)
        }
    }

    /// Writes the order's final state and stands the court down.
    private func close(_ order: Order, as status: OrderStatus, failure: String?) {
        var order = order
        order.status = status
        order.endedAt = now()
        order.failure = failure
        persist { try store.save(order) }
        emit(.orderChanged(order))
        if let failure { note(.mantri, failure, orderID: order.id) }
        for persona in [PersonaID.mantri, .acharya, .senapati, .sarathi] {
            set(persona, .idle, "")
        }
    }

    private func deliver(_ report: Report, for order: Order) async {
        set(.doot, .working, "Carrying \(name(.mantri))'s report")
        let posted = await dispatch.deliver(report, for: order, from: court.orchestrator.info)
        note(
            .doot,
            posted ? "Posted a notification for the report." : "Could not post a notification; the report is in the window.",
            orderID: order.id)
        set(.doot, .idle, posted ? "Delivered the last report" : "Last report not notified")
    }

    // MARK: - SARATHI

    private func startTicker() {
        ticker?.cancel()
        let interval = max(0.05, min(1, supervisor.stallAfter / 4))
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                await self?.tick()
            }
        }
    }

    private func tick() {
        guard let run = active, let flag = supervisor.check(at: now()) else { return }
        emit(.stallChanged(flag))
        set(.sarathi, .flagged, "No word from the court for \(flag.quietSeconds) seconds")
        note(.sarathi, "Flagged: nothing has happened for \(flag.quietSeconds) seconds.", orderID: run.order.id)
    }

    /// SARATHI's line says who is at work on the running order.
    private func updateSarathi(for run: ActiveRun? = nil) {
        guard let run = run ?? active, supervisor.running?.flag == nil else { return }
        let atWork = run.delegations.values
            .filter { $0.status == .running }
            .sorted { $0.startedAt < $1.startedAt }
            .map { name($0.persona) }
        let who = atWork.isEmpty ? name(.mantri) : atWork.joined(separator: ", ")
        set(.sarathi, .working, "Watching the order: \(who) at work")
    }

    // MARK: - Helpers

    private func name(_ persona: PersonaID) -> String {
        court.persona(persona)?.info.name ?? persona.rawValue.uppercased()
    }

    private func set(_ persona: PersonaID, _ status: PersonaStatus, _ detail: String) {
        guard let current = personas[persona], current.status != status || current.detail != detail else { return }
        let since = current.status == status ? current.since : now()
        let state = PersonaState(persona: persona, status: status, detail: detail, since: since)
        personas[persona] = state
        emit(.personaChanged(state))
    }

    /// Saves one line of activity and tells the clients.
    private func record(_ persona: PersonaID, _ kind: ActivityKind, _ text: String, orderID: String) {
        let activity = Activity(
            id: UUID().uuidString, orderID: orderID, persona: persona, kind: kind, text: text, at: now())
        persist { try store.save(activity) }
        emit(.activity(activity))
    }

    private func note(_ persona: PersonaID, _ text: String, orderID: String) {
        record(persona, .note, text, orderID: orderID)
    }

    /// Runs a store operation; a failure is told to the King, not swallowed.
    private func persist(_ body: () throws -> Void) {
        do {
            try body()
        } catch {
            emit(.notice("\(error)"))
        }
    }
}

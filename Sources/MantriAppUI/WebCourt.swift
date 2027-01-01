import AppKit
import CourtContract
import LocalTerminal
import Observation
import WebKit
import os

/// The window's link to the court. The window is a web page shipped with
/// the app, so that one window can later serve every system; this carries
/// commands and events between the page and the court, inside the app. No port
/// is opened and no server runs.
///
/// The page is a client like any other: it knows the contract and nothing
/// behind it. What only the app can do for it is listed in `PageMessage`.
@MainActor
@Observable
public final class WebCourt: NSObject {
    /// The folder dialog is open.
    var isChoosingFolder = false
    /// The window is up, on the screen or in the Dock.
    var isOnShow = false
    /// Why the page could not be shown, when it could not.
    private(set) var failure: String?
    /// The menu commands the page can take now.
    private var usableCommands: Set<MenuCommand> = []
    /// The menu commands left out of the menu bar, for features the King has not been introduced to yet (welcome.js).
    private var hiddenCommands: Set<MenuCommand> = []
    private var orderToShow: String?
    /// When the page stopped lately, within `lossWindow`.
    @ObservationIgnored private var losses: [Date] = []
    /// When the page last stopped, until the page loaded again has been told.
    @ObservationIgnored private var lostAt: Date?
    /// The size the page is shown at, as a share of its own: one of `PageSize.steps`. Set by `changePageSize`.
    var pageSize: Double
    /// The keys the King gave the window's commands in Settings > Keyboard, as `WindowMemory.keys` has them. Set by `keepKeys`.
    var keys: [String: String]

    @ObservationIgnored private let client: any CourtClient
    @ObservationIgnored private let copyText: @MainActor (String) -> Void
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private let settings: any MacSettings
    /// Tells the King outside the window that a card came back from sleep. The app's notifier, behind the
    /// switch in Settings, General; none in most tests.
    @ObservationIgnored private let notifier: (any NotificationPosting)?
    /// Plays one of the window's sounds; only asked while the King's Sounds switch is on.
    @ObservationIgnored private let ring: @MainActor (Chime) -> Void
    /// Downloads and the clipboard, for the file viewer.
    @ObservationIgnored let files: FileHands
    /// The PDF whose pages the file viewer shows, while it shows one.
    @ObservationIgnored var heldPDF: HeldPDF?
    /// Why the last change to a Mac setting did not take, by the setting's name.
    @ObservationIgnored private var refusals: [String: String] = [:]
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// What the window keeps between launches, and the file it is kept in.
    @ObservationIgnored var memory: WindowMemory
    @ObservationIgnored let memoryFile: URL?
    /// Whether the King's Sounds switch is on.
    public var chimes: Bool { memory.sounds }
    @ObservationIgnored private var commands: AsyncStream<CourtCommand>.Continuation
    /// The King's own shells, shown in the page's terminal pane. Never the court's.
    @ObservationIgnored let terminals: TerminalRoom
    /// Room on the disks the court writes to, and memory: told to the page when either runs short.
    @ObservationIgnored let machine: MachineWatch?
    /// The King is away from the window: the app is in the background, or its window is in the Dock.
    /// What comes meanwhile stays new until the King is back (see `setAway` in notify.js).
    @ObservationIgnored private var isAppActive = true
    @ObservationIgnored private var isMinimized = false
    /// VoiceOver runs: the terminal pane then keeps a copy of its lines VoiceOver can read (see `setScreenReader` in terminal.js).
    @ObservationIgnored private(set) var isScreenReaderOn = NSWorkspace.shared.isVoiceOverEnabled
    @ObservationIgnored private var voiceOverWatch: NSKeyValueObservation?
    /// Written only on the main actor, in `watchAway`; read once more as the window goes, in `deinit`.
    @ObservationIgnored nonisolated(unsafe) private var watchers: [any NSObjectProtocol] = []
    @ObservationIgnored private(set) lazy var webView = makeWebView()

    private static let log = Logger(subsystem: "MantriAppUI", category: "WebCourt")
    /// The page is loaded again by itself after it stops, unless it stopped this many times within `lossWindow`.
    static let lossLimit = 3
    static let lossWindow: TimeInterval = 60

    /// `memoryFile` is where the window keeps unsent words and its page size
    /// between launches; with none, it keeps them only while the app runs.
    /// `notifier` tells the King of a card that came back from sleep.
    public convenience init(client: any CourtClient, memoryFile: URL? = nil, notifier: (any NotificationPosting)? = nil) {
        self.init(
            client: client, memoryFile: memoryFile, notifier: notifier,
            copyText: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            openURL: { NSWorkspace.shared.open($0) },
            settings: SystemMacSettings(),
            // Task copies are kept beside the records, as the window's memory is.
            machine: MachineWatch(tasksFolder: memoryFile?.deletingLastPathComponent()), ring: { Chime.play($0) },
            welcome: WelcomeStart.of(memoryFile: memoryFile))
    }

    /// Tests put copied text, opened links, saved files, sounds and the Mac's settings elsewhere, and may give the terminal pane shells of their own.
    /// Unless a test asks for them, its sounds go nowhere, so a run of the tests is silent.
    /// `welcome` is where a memory with no welcome on record starts from: unless a test asks, as a King who has seen it all.
    init(
        client: any CourtClient, memoryFile: URL? = nil, notifier: (any NotificationPosting)? = nil,
        copyText: @escaping @MainActor (String) -> Void,
        openURL: @escaping @MainActor (URL) -> Void, settings: any MacSettings = SystemMacSettings(),
        terminals: TerminalRoom = TerminalRoom(), files: FileHands = .mac, machine: MachineWatch? = nil,
        ring: @escaping @MainActor (Chime) -> Void = { _ in }, welcome: WelcomeStart = .settled
    ) {
        self.client = client
        self.memoryFile = memoryFile
        self.notifier = notifier
        var memory = WindowMemory.read(from: memoryFile)
        if memory.welcome == nil {
            memory.welcome = welcome.memory(version: settings.version)
            // Kept at once: a file written later for any other reason must not make a new King look like an old one.
            if welcome != .settled { memory.write(to: memoryFile) }
        }
        self.memory = memory
        pageSize = memory.pageSize
        keys = memory.keys
        self.copyText = copyText
        self.openURL = openURL
        self.settings = settings
        self.terminals = terminals
        self.ring = ring
        self.files = files
        self.machine = machine
        commands = Self.commandLine(to: client)
        super.init()
        machine?.changed = { [weak self] strain in self?.tellMachine(strain) }
        watchAway()
        watchVoiceOver()
        terminals.callPage = { [weak self] script, arguments in
            guard let self else { return }
            _ = try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
        }
    }

    /// Hangs up the King's shells as the app quits, and waits until they have gone.
    public func closeTerminals() async {
        await terminals.closeAllAndWait()
    }

    /// Carries commands to the court one at a time, so it hears them in the
    /// order the King gave them.
    private static func commandLine(to client: any CourtClient) -> AsyncStream<CourtCommand>.Continuation {
        let (stream, continuation) = AsyncStream<CourtCommand>.makeStream()
        Task { for await command in stream { await client.send(command) } }
        return continuation
    }

    deinit {
        commands.finish()
        for watcher in watchers { NotificationCenter.default.removeObserver(watcher) }
    }

    // MARK: To the page

    /// The page has loaded: for the first time, or again after its process ended.
    private func pageIsReady() {
        failure = nil
        // A page loaded again knows nothing of the Mac until it is told.
        tellAway()
        tellScreenReader()
        if let machine {
            machine.start()
            if machine.strain != MachineStrain() { tellMachine(machine.strain) }
        }
        // A page that loaded again has no terminal open: the shells it showed go.
        terminals.closeAll()
        if let lostAt {
            self.lostAt = nil
            webView.callAsyncJavaScript(
                "windowWasReopened(at)", arguments: ["at": lostAt.timeIntervalSince1970 * 1000], in: nil, in: .page)
        }
        guard listening == nil else {
            commands.yield(.refresh)
            return
        }
        listen(checkingTools: true)
    }

    private func listen(checkingTools: Bool) {
        listening = Task { [weak self, client, commands] in
            let events = await client.events()
            commands.yield(.refresh)
            if checkingTools {
                commands.yield(.checkBackends)
                commands.yield(.checkGitHub)
            }
            for await event in events {
                await self?.deliver(event)
            }
        }
    }

    /// The page has waited too long for the court's first answer. A command
    /// the court is still busy with holds up every one after it, and the ask
    /// for everything may be one of those; so the page gets a new line for its
    /// commands and a new stream of events, and the court is asked again. What
    /// was already sent on the old line still reaches the court, after the
    /// command it is busy with.
    private func reconnect() {
        listening?.cancel()
        commands.finish()
        commands = Self.commandLine(to: client)
        listen(checkingTools: false)
    }

    /// Loads the page again: the failure view's Try Again, or the page's own
    /// Reload after it was opened again. Stops that came before are forgiven.
    func tryAgain() {
        failure = nil
        losses = []
        usableCommands = []
        // The page comes back with what was typed in it, as after a stop.
        installStartScript(in: webView)
        webView.load(URLRequest(url: PageFiles.start))
    }

    private func deliver(_ event: CourtEvent) async {
        switch event {
        case .snapshot(let snapshot): machine?.workingFolder = snapshot.workspacePath
        case .workspaceChanged(let path): machine?.workingFolder = path
        case .courtReset:
            // The page is loaded again with nothing kept, and asks for everything afresh.
            forgetWindowMemory()
            return
        default: break
        }
        do {
            let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
            _ = try await webView.callAsyncJavaScript("receive(json)", arguments: ["json": json], contentWorld: .page)
            await showWaitingOrder()
        } catch {
            // While the page loads again it hears nothing, and then asks for everything.
            Self.log.error("An event did not reach the window: \(error)")
        }
    }

    /// Takes the folder dialog's outcome, as `CourtViewModel` does: the court
    /// never hears of a failure of the dialog itself, so it is told here.
    func folderChoiceEnded(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            commands.yield(.chooseWorkspace(path: url.path))
        case .failure(let error):
            Task { await deliver(.notice("The folder could not be chosen: \(error.localizedDescription)")) }
        }
    }

    // MARK: From the page

    private func take(_ message: PageMessage) {
        switch message {
        case .ready: pageIsReady()
        case .send(let command): commands.yield(command)
        case .menuChanged(let commands): usableCommands = commands
        case .hideCommands(let commands): hiddenCommands = commands
        case .keepWelcome(let welcome): keepWelcome(welcome)
        case .chooseFolder: isChoosingFolder = true
        case .copy(let text): copyText(text)
        case .reveal(let path): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .openLink(let address):
            guard let url = URL(string: address), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
            openURL(url)
        case .titleBarPressed(let clicks): titleBarPressed(clicks: clicks)
        case .openTerminal(let id, let folder, let columns, let rows):
            terminals.openTerminal(id: id, folder: folder, size: .init(columns: columns, rows: rows))
        case .terminalInput(let id, let data): terminals.input(id: id, base64: data)
        case .resizeTerminal(let id, let columns, let rows): terminals.resize(id: id, size: .init(columns: columns, rows: rows))
        case .closeTerminal(let id): terminals.close(id: id)
        case .reconnect: reconnect()
        case .reloadWindow: tryAgain()
        case .keepDraft(let box, let text): keepDraft(text, in: box)
        case .changePageSize(let change): changePageSize(change)
        case .setSounds(let isOn): keepLooks { $0.sounds = isOn }
        case .setFigureLabel(let label): keepLooks { $0.figureLabel = label }
        case .setSendKey(let key): keepLooks { $0.sendKey = key }
        case .setFonts(let fonts): keepLooks { $0.fonts = fonts }
        case .setCardSize(let size): keepLooks { $0.cardSize = size }
        case .setKeepsCardsLarge(let isOn): keepLooks { $0.keepsCardsLarge = isOn }
        case .chime(let chime): if memory.sounds { ring(chime) }
        case .setKeys(let keys): keepKeys(keys)
        case .keepSleeping(let cards): keepSleeping(cards)
        case .cardWoke(let title, let body, let orderID, let identifier):
            guard let notifier else { return }
            Task { _ = await notifier.post(title: title, body: body, identifier: identifier, orderID: orderID) }
        case .loadGeneral:
            refusals["opensAtLogin"] = nil
            Task { await tellGeneral() }
        case .setOpensAtLogin(let isOn): setOpensAtLogin(isOn)
        case .setNotifies(let isOn):
            refusals["notifies"] = nil
            settings.notifies = isOn
            Task { await tellGeneral() }
        case .openSystemSettings(let pane): settings.open(pane)
        case .openPDF(let id, let data): openPDF(id: id, base64: data)
        case .drawPDFPage(let id, let page, let width): drawPDFPage(id: id, page: page, width: width)
        case .closePDF(let id): closePDF(id: id)
        case .saveToDownloads(let name, let data): saveToDownloads(name: name, base64: data)
        case .copyPicture(let data): copyPicture(base64: data)
        }
    }

    // MARK: Away, and what the Mac is short of

    /// Follows the app into the background and back, and its window into the Dock and back.
    private func watchAway() {
        let center = NotificationCenter.default
        let app: [(Notification.Name, Bool)] = [
            (NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false),
        ]
        for (name, isActive) in app {
            watchers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.appActivityChanged(isActive: isActive) }
                })
        }
        let window: [(Notification.Name, Bool)] = [
            (NSWindow.didMiniaturizeNotification, true), (NSWindow.didDeminiaturizeNotification, false),
        ]
        for (name, isMinimized) in window {
            watchers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let window = note.object as? NSWindow
                    MainActor.assumeIsolated {
                        guard let self, let window, window === self.webView.window else { return }
                        self.windowMinimized(isMinimized)
                    }
                })
        }
    }

    func appActivityChanged(isActive: Bool) {
        guard isAppActive != isActive else { return }
        isAppActive = isActive
        tellAway()
    }

    func windowMinimized(_ isMinimized: Bool) {
        guard self.isMinimized != isMinimized else { return }
        self.isMinimized = isMinimized
        tellAway()
    }

    var isAway: Bool { !isAppActive || isMinimized }

    private func tellAway() {
        webView.callAsyncJavaScript("setAway(isAway)", arguments: ["isAway": isAway], in: nil, in: .page)
    }

    /// Follows VoiceOver being turned on and off.
    private func watchVoiceOver() {
        voiceOverWatch = NSWorkspace.shared.observe(\.isVoiceOverEnabled, options: [.new]) { [weak self] _, change in
            let isOn = change.newValue ?? NSWorkspace.shared.isVoiceOverEnabled
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.screenReaderChanged(isOn: isOn) } }
        }
    }

    func screenReaderChanged(isOn: Bool) {
        guard isScreenReaderOn != isOn else { return }
        isScreenReaderOn = isOn
        tellScreenReader()
    }

    private func tellScreenReader() {
        webView.callAsyncJavaScript("setScreenReader(isOn)", arguments: ["isOn": isScreenReaderOn], in: nil, in: .page)
    }

    private func tellMachine(_ strain: MachineStrain) {
        let json = String(decoding: (try? JSONEncoder().encode(strain)) ?? Data("{}".utf8), as: UTF8.self)
        webView.callAsyncJavaScript("machineChanged(json)", arguments: ["json": json], in: nil, in: .page)
    }

    // MARK: The Mac's own settings

    /// A refusal is said beside the setting, and the switch shows what macOS has now.
    private func setOpensAtLogin(_ isOn: Bool) {
        refusals["opensAtLogin"] = nil
        do {
            try settings.setOpensAtLogin(isOn)
        } catch {
            refusals["opensAtLogin"] = Self.refusalWords(error, turningOn: isOn)
        }
        Task { await tellGeneral() }
    }

    static func refusalWords(_ error: any Error, turningOn isOn: Bool) -> String {
        if let refusal = error as? MacSettingRefusal { return refusal.localizedDescription }
        let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let attempt = isOn ? "macOS did not add MANTRI AI Army to the apps that open at login" : "macOS did not take MANTRI AI Army off the apps that open at login"
        guard !reason.isEmpty else { return "\(attempt)." }
        return reason.hasSuffix(".") ? "\(attempt): \(reason)" : "\(attempt): \(reason)."
    }

    /// The app's version and build, as the King reads it in Settings, General.
    var appVersion: String { settings.version }
    /// The version changes are told by: none for a copy built from source, which has no release to speak of.
    var releaseVersion: String { appVersion == SystemMacSettings.builtFromSource ? "" : appVersion }

    func generalSettings() async -> GeneralSettings {
        GeneralSettings(
            opensAtLogin: settings.opensAtLogin, notifies: settings.notifies,
            permission: await settings.notificationPermission(), version: settings.version, refusals: refusals)
    }

    private func tellGeneral() async {
        do {
            let json = String(decoding: try JSONEncoder().encode(await generalSettings()), as: UTF8.self)
            _ = try await webView.callAsyncJavaScript("generalChanged(json)", arguments: ["json": json], contentWorld: .page)
        } catch {
            Self.log.error("The General settings did not reach the window: \(error)")
        }
    }

    /// The page covers the title bar, so a press on the empty part of its top
    /// strip does what a press on a title bar does.
    private func titleBarPressed(clicks: Int) {
        guard let window = webView.window else { return }
        guard clicks == 2 else {
            if let event = NSApp.currentEvent { window.performDrag(with: event) }
            return
        }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": window.performMiniaturize(nil)
        default: window.performZoom(nil)
        }
    }

    // MARK: The page

    private func makeWebView() -> WKWebView {
        Self.typedAsWritten()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(PageFiles(), forURLScheme: PageFiles.scheme)
        configuration.preferences.tabFocusesLinks = true
        configuration.userContentController.add(WeakHandler(self), name: "court")
        let view = PageView(frame: .zero, configuration: configuration)
        view.folderDropped = { [weak self] folder, files in self?.folderDropped(folder, files: files) }
        installStartScript(in: view)
        view.pageZoom = pageSize
        view.navigationDelegate = self
        view.uiDelegate = self
        view.underPageBackgroundColor = .black
        view.setAccessibilityIdentifier("webCourt")
        view.load(URLRequest(url: PageFiles.start))
        return view
    }

    /// What the King types goes to the court as typed: `--flag` is not made a
    /// dash, quotes are not curled, and no word is corrected or replaced, for
    /// orders and directions are read by coding tools. Web views take these
    /// from the app's defaults once, before the first is made; registered
    /// here, they are written nowhere.
    static func typedAsWritten() {
        UserDefaults.standard.register(defaults: [
            "WebAutomaticDashSubstitutionEnabled": false,
            "WebAutomaticQuoteSubstitutionEnabled": false,
            "WebAutomaticTextReplacementEnabled": false,
            "WebAutomaticSpellingCorrectionEnabled": false,
        ])
    }

    /// The Mac's language and region for the page's dates and times, with its
    /// own choice of a 12- or 24-hour clock.
    static var locale: String {
        let id = Locale.current.identifier(.bcp47).prefix { $0 != "@" }.components(separatedBy: "-u-")[0]
        let cycle = [.zeroToTwentyThree, .oneToTwentyFour].contains(Locale.current.hourCycle) ? "h23" : "h12"
        return "\(id)-u-hc-\(cycle)"
    }
}

extension WebCourt: CourtMenuTarget {
    func canDo(_ command: MenuCommand) -> Bool {
        !isChoosingFolder && usableCommands.contains(command)
    }

    func isShown(_ command: MenuCommand) -> Bool {
        !hiddenCommands.contains(command)
    }

    func perform(_ command: MenuCommand) {
        guard canDo(command) else { return }
        webView.window?.makeFirstResponder(webView)
        webView.callAsyncJavaScript("runCommand(name)", arguments: ["name": command.rawValue], in: nil, in: .page)
    }

    /// A click on a notification can come before the page has loaded and heard
    /// the court, so the order waits until it has.
    func showOrder(_ orderID: String) {
        webView.window?.makeFirstResponder(webView)
        orderToShow = orderID
        Task { await showWaitingOrder() }
    }

    private func showWaitingOrder() async {
        guard let id = orderToShow else { return }
        let isShown = try? await webView.callAsyncJavaScript("return showOrder(id)", arguments: ["id": id], contentWorld: .page) as? Bool
        if isShown == true, orderToShow == id { orderToShow = nil }
    }
}

/// Everything the page may ask of the app. It is written in the page as
/// `post(name, values)`, in the same JSON that Swift makes of an enum.
enum PageMessage: Decodable {
    /// The page has loaded and can take events.
    case ready
    case send(CourtCommand)
    /// The menu commands that can be used now, whenever they change.
    case menuChanged(Set<MenuCommand>)
    /// The menu commands to leave out of the menu bar, whenever they change: features still to come (welcome.js).
    case hideCommands(Set<MenuCommand>)
    /// What the King has now seen of the tour, the notes and the later features.
    case keepWelcome(WelcomeMemory)
    case chooseFolder
    case copy(String)
    /// Show a folder in Finder.
    case reveal(path: String)
    case openLink(String)
    case titleBarPressed(clicks: Int)
    /// Start the King's own shell for the terminal pane, in `folder` (the
    /// working folder), or in the home folder when there is none.
    case openTerminal(id: String, folder: String?, columns: Int, rows: Int)
    /// What the King typed into it, as base64 bytes.
    case terminalInput(id: String, data: String)
    case resizeTerminal(id: String, columns: Int, rows: Int)
    /// Hang it up.
    case closeTerminal(id: String)
    /// The court has not answered the page; open the way to it again.
    case reconnect
    /// Load the page again.
    case reloadWindow
    /// The words in a box changed: kept so that they are there after a restart.
    case keepDraft(box: String, text: String)
    /// A key for the page size that the menu bar does not hold.
    case changePageSize(PageSize.Change)
    /// The King turned the window's sounds on or off.
    case setSounds(isOn: Bool)
    /// The King chose what shows under each figure.
    case setFigureLabel(FigureLabel)
    /// The King chose the key that gives an order from the order box.
    case setSendKey(SendKey)
    /// The King chose the letters for the window, for reading or for code: all three as they are now.
    case setFonts(Fonts)
    /// The King chose how wide cards open.
    case setCardSize(CardSize)
    /// The King chose whether a card made to fill the window leaves the next ones filling it.
    case setKeepsCardsLarge(isOn: Bool)
    /// Something happened that has a sound: played if sounds are on.
    case chime(Chime)
    /// The King changed a command's keys: every change there is now, as `WindowMemory.keys` keeps them.
    case setKeys(keys: [String: String])
    /// The cards put to sleep, whenever they change: kept so they come back after a restart.
    case keepSleeping(cards: [String: SleepingCard])
    /// A card came back from sleep: the King is told outside the window too. A click opens `orderID`.
    case cardWoke(title: String, body: String, orderID: String, identifier: String)
    /// The General settings are on show, or have been looked at again: say what they are.
    case loadGeneral
    case setOpensAtLogin(isOn: Bool)
    case setNotifies(isOn: Bool)
    case openSystemSettings(pane: SystemPane)
    /// Hold a PDF sent with an order, to draw its pages: `data` is its bytes as base64.
    case openPDF(id: String, data: String)
    /// Draw one page of it, counted from 0, `width` pixels wide.
    case drawPDFPage(id: String, page: Int, width: Int)
    /// The viewer has let it go.
    case closePDF(id: String)
    /// Save a file sent with an order into Downloads, under its own name.
    case saveToDownloads(name: String, data: String)
    /// Put a picture sent with an order on the clipboard.
    case copyPicture(data: String)
}

extension WebCourt: WKScriptMessageHandler {
    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let json = message.body as? String else { return }
        do {
            take(try JSONDecoder().decode(PageMessage.self, from: Data(json.utf8)))
        } catch {
            Self.log.fault("The window asked for something the app does not know: \(error)")
        }
    }
}

extension WebCourt: WKNavigationDelegate {
    /// The page stays where it is: it is shown once and never leaves.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url == PageFiles.start ? .allow : .cancel
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failure = error.localizedDescription
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failure = error.localizedDescription
    }

    /// The page stopped. It is loaded again, and told so; but a page that
    /// keeps stopping is left for the King to try again.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        usableCommands = []
        terminals.closeAll()
        // The page comes back with what was typed in it up to the moment it was lost.
        installStartScript(in: webView)
        let now = Date()
        losses = losses.filter { now.timeIntervalSince($0) < Self.lossWindow } + [now]
        guard losses.count < Self.lossLimit else {
            lostAt = nil
            failure = "Its page stopped \(losses.count) times within a minute, so it was not loaded again by itself."
            return
        }
        lostAt = now
        webView.load(URLRequest(url: PageFiles.start))
    }
}

/// `WKUserContentController` keeps its handler alive, and the web view keeps
/// the controller: held directly, neither would ever be let go.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var handler: (any WKScriptMessageHandler)?

    init(_ handler: any WKScriptMessageHandler) {
        self.handler = handler
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        handler?.userContentController(controller, didReceive: message)
    }
}

/// A web view that takes the keyboard as soon as it is in a window, leaves
/// a browser's own commands out of its context menu, and takes a dropped
/// folder itself, since the page is never told where a dropped folder is.
private final class PageView: WKWebView {
    /// A folder was dropped: the first one, and how many files came with it.
    var folderDropped: ((URL, Int) -> Void)?

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls =
            sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let dropped = DroppedItems(urls)
        guard let folder = dropped.folders.first, let folderDropped else { return super.performDragOperation(sender) }
        folderDropped(folder, dropped.files.count)
        return true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let browsing: Set = ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward"]
        menu.items.removeAll { browsing.contains($0.identifier?.rawValue ?? "") }
    }
}

/// Hands the page its own files, and nothing else on the Mac.
final class PageFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "mantri-window"
    static let start = URL(string: "\(scheme)://court/index.html")!

    private static let types = [
        "html": "text/html", "css": "text/css", "js": "text/javascript", "woff": "font/woff",
    ]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let data = Self.data(at: url.path) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = Self.types[url.pathExtension] ?? "application/octet-stream"
        task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    static func data(at path: String) -> Data? {
        let folder = directory.standardizedFileURL
        let file = folder.appendingPathComponent(path).standardizedFileURL
        guard file.path.hasPrefix(folder.path + "/") else { return nil }
        return try? Data(contentsOf: file)
    }

    /// The page's files. Inside the `.app` they sit in `Contents/Resources`;
    /// under `swift build` and `swift test` they come from the package's
    /// resource bundle.
    static let directory: URL = {
        if let inApp = Bundle.main.resourceURL?.appendingPathComponent("MantriAIArmy_MantriAppUI.bundle"),
            let files = Bundle(url: inApp)?.url(forResource: "Web", withExtension: nil)
        {
            return files
        }
        return Bundle.module.url(forResource: "Web", withExtension: nil)!
    }()
}

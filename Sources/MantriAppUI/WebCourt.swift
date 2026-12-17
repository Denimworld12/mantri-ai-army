import AppKit
import CourtContract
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
    /// Why the page could not be shown, when it could not.
    private(set) var failure: String?
    /// The menu commands the page can take now.
    private var usableCommands: Set<MenuCommand> = []
    private var orderToShow: String?

    @ObservationIgnored private let client: any CourtClient
    @ObservationIgnored private let copyText: @MainActor (String) -> Void
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private let settings: any MacSettings
    /// Why the last change to a Mac setting did not take, by the setting's name.
    @ObservationIgnored private var refusals: [String: String] = [:]
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private let commands: AsyncStream<CourtCommand>.Continuation
    @ObservationIgnored private(set) lazy var webView = makeWebView()

    private static let log = Logger(subsystem: "MantriAppUI", category: "WebCourt")

    public convenience init(client: any CourtClient) {
        self.init(
            client: client,
            copyText: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            openURL: { NSWorkspace.shared.open($0) },
            settings: SystemMacSettings())
    }

    /// Tests put copied text, opened links and the Mac's settings elsewhere.
    init(
        client: any CourtClient, copyText: @escaping @MainActor (String) -> Void, openURL: @escaping @MainActor (URL) -> Void,
        settings: any MacSettings
    ) {
        self.client = client
        self.copyText = copyText
        self.openURL = openURL
        self.settings = settings
        // One at a time, so the court hears them in the order the King gave them.
        let (stream, continuation) = AsyncStream<CourtCommand>.makeStream()
        commands = continuation
        Task { for await command in stream { await client.send(command) } }
        super.init()
    }

    deinit {
        commands.finish()
    }

    // MARK: To the page

    /// The page has loaded: for the first time, or again after its process ended.
    private func pageIsReady() {
        failure = nil
        guard listening == nil else {
            commands.yield(.refresh)
            return
        }
        listening = Task { [weak self, client, commands] in
            let events = await client.events()
            commands.yield(.refresh)
            commands.yield(.checkBackends)
            for await event in events {
                await self?.deliver(event)
            }
        }
    }

    private func deliver(_ event: CourtEvent) async {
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
        case .chooseFolder: isChoosingFolder = true
        case .copy(let text): copyText(text)
        case .reveal(let path): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .openLink(let address):
            guard let url = URL(string: address), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
            openURL(url)
        case .titleBarPressed(let clicks): titleBarPressed(clicks: clicks)
        case .loadGeneral:
            refusals["opensAtLogin"] = nil
            Task { await tellGeneral() }
        case .setOpensAtLogin(let isOn): setOpensAtLogin(isOn)
        case .setNotifies(let isOn):
            refusals["notifies"] = nil
            settings.notifies = isOn
            Task { await tellGeneral() }
        case .openSystemSettings(let pane): settings.open(pane)
        }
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
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(PageFiles(), forURLScheme: PageFiles.scheme)
        configuration.preferences.tabFocusesLinks = true
        configuration.userContentController.add(WeakHandler(self), name: "court")
        configuration.userContentController.addUserScript(
            WKUserScript(source: "window.hostLocale = '\(Self.locale)';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = PageView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.underPageBackgroundColor = .black
        view.setAccessibilityIdentifier("webCourt")
        view.load(URLRequest(url: PageFiles.start))
        return view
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
    case chooseFolder
    case copy(String)
    /// Show a folder in Finder.
    case reveal(path: String)
    case openLink(String)
    case titleBarPressed(clicks: Int)
    /// The General settings are on show, or have been looked at again: say what they are.
    case loadGeneral
    case setOpensAtLogin(isOn: Bool)
    case setNotifies(isOn: Bool)
    case openSystemSettings(pane: SystemPane)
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

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        usableCommands = []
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

/// A web view that takes the keyboard as soon as it is in a window, and leaves
/// a browser's own commands out of its context menu.
private final class PageView: WKWebView {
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

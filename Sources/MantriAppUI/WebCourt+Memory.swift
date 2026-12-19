import Foundation
import WebKit

/// What the window keeps between launches, and the page size.
extension WebCourt {
    /// What the page is given before its own scripts run: the Mac's language
    /// and clock, the words it was left with, the keys the King gave its
    /// commands, the cards it put to sleep, and how far the welcome has come. Put in again before the page loads again, so it comes back
    /// with what was typed and chosen up to then.
    func installStartScript(in view: WKWebView) {
        func json(_ value: some Encodable) -> String {
            (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        let looks = Looks(
            sounds: memory.sounds, figureLabel: memory.figureLabel, sendKey: memory.sendKey, fonts: memory.fonts,
            cardSize: memory.cardSize, keepsCardsLarge: memory.keepsCardsLarge)
        let launchWelcome = LaunchWelcome(memory.welcome ?? WelcomeStart.settled.memory(version: appVersion), version: releaseVersion)
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(
            WKUserScript(
                source: "window.hostLocale = '\(Self.locale)'; window.launchDrafts = \(json(memory.drafts)); window.launchLooks = \(json(looks)); window.launchKeys = \(json(keys)); window.launchSleeping = \(json(memory.sleeping)); window.launchWelcome = \(json(launchWelcome));",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// The window's own choices, as the page is given them: see `looks` in motion.js and appearance.js.
    private struct Looks: Encodable {
        var sounds: Bool
        var figureLabel: FigureLabel
        var sendKey: SendKey
        var fonts: Fonts
        var cardSize: CardSize
        var keepsCardsLarge: Bool
    }

    /// Keeps a change to the window's own choices. The page is given them again whenever it loads again.
    func keepLooks(_ change: (inout WindowMemory) -> Void) {
        var changed = memory
        change(&changed)
        guard changed != memory else { return }
        memory = changed
        memory.write(to: memoryFile)
    }

    /// The court was reset: the window forgets what it kept as well (unsent
    /// words, page size, sounds, letters, card sizes, what shows under each
    /// figure, keys), and
    /// the page is loaded again with none of it.
    func forgetWindowMemory() {
        memory = WindowMemory()
        memory.write(to: memoryFile)
        keys = [:]
        pageSize = 1
        webView.pageZoom = 1
        tryAgain()
    }

    /// Keeps the keys the King changed, and puts the menu bar's commands on them.
    func keepKeys(_ changed: [String: String]) {
        guard changed != keys else { return }
        keys = changed
        memory.keys = changed
        memory.write(to: memoryFile)
    }

    /// Keeps the cards put to sleep, and when each comes back.
    func keepSleeping(_ cards: [String: SleepingCard]) {
        guard cards != memory.sleeping else { return }
        memory.sleeping = cards
        memory.write(to: memoryFile)
    }

    /// Keeps the words in a box, or forgets them once the box is empty.
    func keepDraft(_ text: String, in box: String) {
        guard memory.drafts[box, default: ""] != text else { return }
        memory.drafts[box] = text.isEmpty ? nil : text
        memory.write(to: memoryFile)
    }

    /// The words kept for a box, as the page will have them after a restart.
    func keptDraft(in box: String) -> String { memory.drafts[box, default: ""] }

    func canChangePageSize(_ change: PageSize.Change) -> Bool {
        PageSize.size(after: change, from: pageSize) != nil
    }

    /// Shows the page larger, smaller or at its own size, and says so for a moment.
    func changePageSize(_ change: PageSize.Change) {
        guard let size = PageSize.size(after: change, from: pageSize) else { return }
        pageSize = size
        webView.pageZoom = size
        memory.pageSize = size
        memory.write(to: memoryFile)
        webView.callAsyncJavaScript(
            "toast(text)", arguments: ["text": "Page size \(PageSize.words(size))"], in: nil, in: .page)
    }
}

import Foundation
import WebKit

/// What the window keeps between launches, and the page size.
extension WebCourt {
    /// What the page is given before its own scripts run: the Mac's language
    /// and clock, the words it was left with, and the keys the King gave its
    /// commands. Put in again before the page loads again, so it comes back
    /// with what was typed and chosen up to then.
    func installStartScript(in view: WKWebView) {
        let json = { (value: [String: String]) in (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(
            WKUserScript(
                source: "window.hostLocale = '\(Self.locale)'; window.launchDrafts = \(json(memory.drafts)); window.launchKeys = \(json(keys));",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// Keeps the keys the King changed, and puts the menu bar's commands on them.
    func keepKeys(_ changed: [String: String]) {
        guard changed != keys else { return }
        keys = changed
        memory.keys = changed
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

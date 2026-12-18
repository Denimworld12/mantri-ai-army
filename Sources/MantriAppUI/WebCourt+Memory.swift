import Foundation
import WebKit

/// What the window keeps between launches, and the page size.
extension WebCourt {
    /// What the page is given before its own scripts run: the Mac's language
    /// and clock, and the words it was left with. Put in again before the
    /// page loads again, so it comes back with what was typed up to then.
    func installStartScript(in view: WKWebView) {
        let drafts = (try? JSONEncoder().encode(memory.drafts)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(
            WKUserScript(
                source: "window.hostLocale = '\(Self.locale)'; window.launchDrafts = \(drafts);", injectionTime: .atDocumentStart,
                forMainFrameOnly: true))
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

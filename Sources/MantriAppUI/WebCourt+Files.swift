import AppKit
import WebKit

/// The clip in the order box asks for files: the page cannot reach the Mac's
/// files itself, so the app shows its own Open panel and hands the page only
/// the files the King chose.
extension WebCourt: WKUIDelegate {
    public func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.prompt = "Add"
        panel.message = "Choose files to send with your order: pictures, text files, PDFs."
        guard let window = webView.window else {
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
            return
        }
        panel.beginSheetModal(for: window) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }
}

/// What was dropped on the window, told apart: folders, which may become the
/// working folder, and files, which go with an order. A package, such as an
/// app, is a file here, as Finder shows it.
struct DroppedItems: Equatable {
    var folders: [URL] = []
    var files: [URL] = []

    init(_ urls: [URL]) {
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true, values?.isPackage != true {
                folders.append(url)
            } else {
                files.append(url)
            }
        }
    }
}

extension WebCourt {
    /// A folder dropped on the window: the page offers to make it the working folder.
    func folderDropped(_ folder: URL, files: Int) {
        webView.callAsyncJavaScript(
            "folderDropped(path, files)", arguments: ["path": folder.path, "files": files], in: nil, in: .page)
    }
}

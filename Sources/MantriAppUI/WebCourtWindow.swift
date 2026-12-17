import SwiftUI
import WebKit

/// The new window: the court as a moving scene, on one web page that fills
/// the window to its edges. Off unless the King turns it on; `CourtWindow`
/// stays the one shown otherwise.
public struct WebCourtWindow: View {
    /// The setting that shows this window in place of `CourtWindow`.
    public static let settingKey = "showsNewWindow"

    @Bindable private var court: WebCourt

    public init(court: WebCourt) {
        self.court = court
    }

    public var body: some View {
        Group {
            if let failure = court.failure {
                VStack(spacing: 8) {
                    Text("The new window could not be opened")
                        .font(.title2.weight(.semibold))
                    Text(failure)
                        .textSelection(.enabled)
                    Text("Turn off New Window in the View menu to go on with the other one.")
                        .foregroundStyle(.secondary)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Page(view: court.webView)
                    .ignoresSafeArea()
            }
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(.black)
        // The page draws its own top strip; only the window's buttons stay.
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $court.isChoosingFolder, allowedContentTypes: [.folder]) { court.folderChoiceEnded($0) }
    }

    private struct Page: NSViewRepresentable {
        var view: WKWebView

        func makeNSView(context: Context) -> WKWebView { view }
        func updateNSView(_ view: WKWebView, context: Context) {}
    }
}

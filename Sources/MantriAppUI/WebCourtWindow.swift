import SwiftUI
import WebKit

/// The window: the court as a moving scene, on one web page that fills the
/// window to its edges. `CourtWindow` is shown instead only as a hidden
/// fallback, which the failure view below offers.
public struct WebCourtWindow: View {
    @Bindable private var court: WebCourt
    @AppStorage(CourtWindow.settingKey) private var usesPreviousWindow = false

    public init(court: WebCourt) {
        self.court = court
    }

    public var body: some View {
        Group {
            if let failure = court.failure {
                VStack(spacing: 8) {
                    Text("The window could not be opened")
                        .font(.title2.weight(.semibold))
                    Text(failure)
                        .textSelection(.enabled)
                    Button("Use the Older Window") { usesPreviousWindow = true }
                        .padding(.top, 8)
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

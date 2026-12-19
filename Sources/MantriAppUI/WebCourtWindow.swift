import SwiftUI
import WebKit

/// The app's window: the court as a moving scene, on one web page that fills
/// the window to its edges. `CourtWindow` takes its place only when its hidden
/// setting is turned on.
public struct WebCourtWindow: View {
    @Bindable private var court: WebCourt
    @AppStorage(CourtWindow.settingKey) private var usesFallbackWindow = CourtWindow.isOnByDefault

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
                    HStack {
                        Button("Try Again") { court.tryAgain() }
                            .keyboardShortcut(.defaultAction)
                        Button("Use the Fallback Window") { usesFallbackWindow = true }
                    }
                    .padding(.top, 8)
                    Text("It shows the same court. Turn it off in the View menu to come back.")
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
        .onAppear { court.isOnShow = true }
        .onDisappear { court.isOnShow = false }
    }

    private struct Page: NSViewRepresentable {
        var view: WKWebView

        func makeNSView(context: Context) -> WKWebView { view }
        func updateNSView(_ view: WKWebView, context: Context) {}
    }
}

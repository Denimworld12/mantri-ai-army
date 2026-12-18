import SwiftUI

/// What the app has to show once it has tried to open the court.
@MainActor
public enum CourtLaunch {
    /// Either window can be shown; each starts listening to the court when it first is.
    case ready(CourtViewModel, WebCourt)
    case failed(String)

    public var model: CourtViewModel? {
        if case .ready(let model, _) = self { model } else { nil }
    }

    public var webCourt: WebCourt? {
        if case .ready(_, let webCourt) = self { webCourt } else { nil }
    }
}

/// The content of the app's one window: `WebCourtWindow`, or `CourtWindow`
/// when its hidden setting is turned on, or why the court could not open.
public struct MainWindow: View {
    /// Which of the three the window shows.
    enum Choice {
        case app(WebCourt)
        case fallback(CourtViewModel)
        case failed(String)
    }

    private let launch: CourtLaunch
    private let usesFallbackWindow: Bool

    public init(launch: CourtLaunch, usesFallbackWindow: Bool) {
        self.launch = launch
        self.usesFallbackWindow = usesFallbackWindow
    }

    static func choice(_ launch: CourtLaunch, usesFallbackWindow: Bool) -> Choice {
        switch launch {
        case .ready(let model, _) where usesFallbackWindow: .fallback(model)
        case .ready(_, let webCourt): .app(webCourt)
        case .failed(let reason): .failed(reason)
        }
    }

    public var body: some View {
        switch Self.choice(launch, usesFallbackWindow: usesFallbackWindow) {
        case .app(let webCourt): WebCourtWindow(court: webCourt)
        case .fallback(let model): CourtWindow(model: model)
        case .failed(let reason): LaunchFailureView(reason: reason)
        }
    }
}

struct LaunchFailureView: View {
    var reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The court could not open")
                .font(.title2.weight(.semibold))
            Text(reason)
                .textSelection(.enabled)
        }
        .padding(32)
        .frame(minWidth: 520, minHeight: 240)
    }
}

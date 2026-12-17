import AppKit
import CourtContract
import MantriAppUI
import MantriCore
import SwiftUI

/// The composition root, and the only place the app touches MantriCore: it
/// builds the core, hands it to the window as a `CourtClient`, and stops it
/// on quit. Everything the window draws comes through the contract.
@main
struct MantriApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage(CourtWindow.settingKey) private var usesFallbackWindow = false

    var body: some Scene {
        Window("MANTRI AI Army", id: CourtCommands.windowID) {
            switch delegate.launch {
            case .ready(let model, _) where usesFallbackWindow:
                CourtWindow(model: model)
            case .ready(_, let webCourt):
                WebCourtWindow(court: webCourt)
            case .failed(let reason):
                LaunchFailureView(reason: reason)
            }
        }
        .defaultSize(width: 1180, height: 760)
        // One window, always there at launch: without these, quitting with the
        // window closed makes the next launch come up with no window at all.
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .commands {
            CourtCommands(
                model: delegate.launch.model, webCourt: delegate.launch.webCourt,
                usesFallbackWindow: $usesFallbackWindow)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    enum Launch {
        /// Either window can be shown; each starts listening to the court when it first is.
        case ready(CourtViewModel, WebCourt)
        case failed(String)

        var model: CourtViewModel? {
            if case .ready(let model, _) = self { model } else { nil }
        }

        var webCourt: WebCourt? {
            if case .ready(_, let webCourt) = self { webCourt } else { nil }
        }
    }

    let launch: Launch
    private let core: CourtCore?
    private let notifier = MacNotifier()

    override init() {
        do {
            let configuration = CourtCore.Configuration.standard()
            let core = try CourtCore(configuration: configuration, notifier: notifier, desktop: MacDesktop())
            self.core = core
            // Beside the records, which the core has made sure are there.
            let memory = configuration.databaseURL.deletingLastPathComponent().appendingPathComponent("window.json")
            launch = .ready(CourtViewModel(client: core), WebCourt(client: core, memoryFile: memory))
        } catch {
            core = nil
            launch = .failed("\(error)")
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        notifier.openOrder = { [weak self] orderID in self?.showOrder(orderID) }
        notifier.prepare()
        NSApp.activate()
    }

    /// Brings the window forward, out of the Dock if need be, with the order on show.
    private func showOrder(_ orderID: String) {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        CourtCommands.showOrder(
            orderID, model: launch.model, webCourt: launch.webCourt,
            usesFallbackWindow: UserDefaults.standard.bool(forKey: CourtWindow.settingKey))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Waits for the core to stop its `claude` process, and for the King's own
    /// shells in the terminal pane to be hung up, so none is left behind.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let core else { return .terminateNow }
        let webCourt = launch.webCourt
        Task {
            async let shells: Void = webCourt?.closeTerminals() ?? ()
            await core.shutdown()
            await shells
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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

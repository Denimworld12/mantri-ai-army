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
    @AppStorage(CourtWindow.settingKey) private var usesFallbackWindow = CourtWindow.isOnByDefault

    var body: some Scene {
        Window("MANTRI AI Army", id: CourtCommands.windowID) {
            MainWindow(launch: delegate.launch, usesFallbackWindow: usesFallbackWindow)
        }
        .defaultSize(width: 1180, height: 760)
        // One window, always there at launch: without these, quitting with the
        // window closed makes the next launch come up with no window at all.
        // `WindowAtLaunch` covers the launches these do not.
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
    let launch: CourtLaunch
    private let core: CourtCore?
    private let notifier = MacNotifier()

    override init() {
        do {
            let configuration = CourtCore.Configuration.standard()
            let notifications = SwitchedNotifier(notifier)
            let core = try CourtCore(configuration: configuration, notifier: notifications, desktop: MacDesktop())
            self.core = core
            // Beside the records, which the core has made sure are there.
            let memory = configuration.databaseURL.deletingLastPathComponent().appendingPathComponent("window.json")
            launch = .ready(CourtViewModel(client: core), WebCourt(client: core, memoryFile: memory, notifier: notifications))
        } catch {
            core = nil
            launch = .failed("\(error)")
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        notifier.openOrder = { [weak self] orderID in self?.showOrder(orderID) }
        notifier.windowChimes = { [weak self] in self?.launch.webCourt?.chimes ?? false }
        notifier.prepare()
        NSApp.activate()
        Task { await WindowAtLaunch.check() }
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

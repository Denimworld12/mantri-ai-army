import AppKit
import os

/// The app's one window is up at every launch. SwiftUI puts it up when Launch
/// Services starts the app (Finder, the Dock, `open`), but not when its binary
/// is started directly a second time (from Terminal, `swift run` or a script):
/// that launch has no window at all. So the app looks once it has launched, and
/// asks for the window when it is not up.
@MainActor
public enum WindowAtLaunch {
    /// How long SwiftUI is given to put the window up by itself.
    static let wait = Duration.seconds(1)

    /// Whether the court's window is up: on the screen or in the Dock. The
    /// menu bar's own windows and the app's panels do not count.
    static func isUp(among windows: [any LaunchWindow]) -> Bool {
        windows.contains { isCourtWindow($0) && ($0.isVisible || $0.isMiniaturized) }
    }

    /// SwiftUI names the window after the scene's id: "court", or "court-" and a number.
    static func isCourtWindow(_ window: any LaunchWindow) -> Bool {
        guard let id = window.identifier?.rawValue else { return false }
        return id == CourtCommands.windowID || id.hasPrefix(CourtCommands.windowID + "-")
    }

    /// Asks for the window when it is not up among `windows`; says whether it asked.
    @discardableResult
    static func askIfNotUp(among windows: [any LaunchWindow], ask: () -> Void) -> Bool {
        guard !isUp(among: windows) else { return false }
        ask()
        return true
    }

    /// Waits for SwiftUI, then brings the window up if it is not.
    public static func check() async {
        try? await Task.sleep(for: wait)
        askIfNotUp(among: NSApp.windows, ask: askForTheWindow)
    }

    /// What a click on the Dock icon sends the app. SwiftUI answers it by putting
    /// the one window up; it never makes a second.
    private static func askForTheWindow() {
        let reopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        do {
            _ = try reopen.sendEvent(options: [.noReply], timeout: 5)
        } catch {
            // Window > MANTRI AI Army and the Dock icon still bring it up.
            log.error("The window could not be asked for: \(error)")
        }
    }

    private static let log = Logger(subsystem: "MantriAppUI", category: "WindowAtLaunch")
}

/// What the check reads of a window: an `NSWindow`, or a stand-in in the tests.
@MainActor
protocol LaunchWindow {
    var identifier: NSUserInterfaceItemIdentifier? { get }
    var isVisible: Bool { get }
    var isMiniaturized: Bool { get }
}

extension NSWindow: LaunchWindow {}

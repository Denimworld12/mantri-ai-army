import AppKit
import Testing

@testable import MantriAppUI

/// A window as the launch check reads it.
private struct Seen: LaunchWindow {
    var identifier: NSUserInterfaceItemIdentifier?
    var isVisible = false
    var isMiniaturized = false

    init(_ id: String?, isVisible: Bool = false, isMiniaturized: Bool = false) {
        identifier = id.map { NSUserInterfaceItemIdentifier($0) }
        self.isVisible = isVisible
        self.isMiniaturized = isMiniaturized
    }
}

@Suite @MainActor struct WindowAtLaunchTests {
    /// What a launch from the binary left: the menu bar's windows, and no court window.
    private let menuBar = [Seen(nil, isVisible: true), Seen("NSStatusBarWindow", isVisible: true)]

    @Test func theWindowIsAskedForWhenALaunchLeftNoneUp() {
        var asked = 0
        #expect(WindowAtLaunch.askIfNotUp(among: menuBar) { asked += 1 })
        // Made and then taken down is not up either.
        #expect(WindowAtLaunch.askIfNotUp(among: menuBar + [Seen("court-AppWindow-1")]) { asked += 1 })
        // Another window of the app's, such as the folder dialog, is not the court's.
        #expect(WindowAtLaunch.askIfNotUp(among: [Seen("GoToSheet", isVisible: true)]) { asked += 1 })
        #expect(asked == 3)
    }

    @Test func aWindowThatIsUpIsLeftAlone() {
        var asked = 0
        for court in [Seen("court", isVisible: true), Seen("court-AppWindow-1", isVisible: true), Seen("court", isMiniaturized: true)] {
            #expect(!WindowAtLaunch.askIfNotUp(among: menuBar + [court]) { asked += 1 })
        }
        #expect(asked == 0)
    }

    @Test func theCourtsWindowIsKnownByItsScenesID() {
        #expect(CourtCommands.windowID == "court")
        #expect(WindowAtLaunch.isCourtWindow(Seen("court")))
        #expect(WindowAtLaunch.isCourtWindow(Seen("court-AppWindow-2")))
        #expect(!WindowAtLaunch.isCourtWindow(Seen("courtyard")))
        #expect(!WindowAtLaunch.isCourtWindow(Seen(nil)))
    }

    @Test func anNSWindowIsReadAsItIs() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(CourtCommands.windowID)
        // Never put on the screen: there is a court window, and it is not up.
        #expect(WindowAtLaunch.isCourtWindow(window))
        #expect(!WindowAtLaunch.isUp(among: [window]))
    }
}

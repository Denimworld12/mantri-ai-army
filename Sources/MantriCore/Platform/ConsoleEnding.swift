#if os(Windows)
import Foundation
import WinSDK

/// Windows' stand-in for the hang-up, interrupt and terminate signals: the
/// console window closing, Ctrl-C and Ctrl-Break, the user signing out, and
/// Windows shutting down.
///
/// Windows ends the process as soon as its handler returns from a close,
/// sign-out or shut-down, and allows it a few seconds at most, so for those
/// the handler waits while the court shuts down. Whatever is still running
/// when Windows ends the process is ended with it, since every session is in
/// a job object that ends its processes when this one ends (see `LineProcess`).
public enum ConsoleEnding {
    nonisolated(unsafe) private static var handler: (@MainActor @Sendable () -> Void)?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var ended = false

    /// How long the handler holds Windows back after a close, sign-out or
    /// shut-down. Windows gives a closing console five seconds.
    private static let closeWait: DWORD = 4_500

    /// Calls `handler` once, on the main actor, when the console says the
    /// command is to end.
    public static func onEnd(_ handler: @escaping @MainActor @Sendable () -> Void) {
        self.handler = handler
        SetConsoleCtrlHandler(
            { event in
                let first = ConsoleEnding.lock.withLock {
                    defer { ConsoleEnding.ended = true }
                    return !ConsoleEnding.ended
                }
                if first, let handler = ConsoleEnding.handler {
                    DispatchQueue.main.async { MainActor.assumeIsolated { handler() } }
                }
                switch event {
                case DWORD(CTRL_CLOSE_EVENT), DWORD(CTRL_LOGOFF_EVENT), DWORD(CTRL_SHUTDOWN_EVENT):
                    Sleep(ConsoleEnding.closeWait)
                default:
                    break
                }
                return true
            }, true)
    }
}
#endif

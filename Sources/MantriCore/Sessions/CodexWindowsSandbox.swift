/// Codex's sandbox on native Windows, which MANTRI requires there before
/// Codex may work.
///
/// Codex confines commands on Windows in one of two ways. The *elevated*
/// sandbox runs every command as a separate local Windows account that
/// Codex makes for the purpose, with firewall rules that keep it off the
/// network; setting it up asks once for administrator rights. The
/// *unelevated* one runs commands in the user's own account under a
/// restricted token, which keeps much less out. MANTRI uses only the
/// elevated one, and refuses Codex on Windows until it is set up: Codex
/// never builds unconfined or under the weaker sandbox.
///
/// Codex keeps the record that it was set up in its `CODEX_HOME`, so each
/// of the court's Codex homes (one per account, see `CodexHome`) is set up
/// once, and stays where it is.
///
/// The `app-server` methods and their answers were read off Codex 0.166.0
/// (`codex app-server generate-ts`); they have not yet been tried on a
/// Windows PC.
enum CodexWindowsSandbox {
    /// The only sandbox MANTRI uses on Windows. Written to the court's Codex
    /// configuration as `[windows] sandbox`, and asked for when it is set up.
    static let form = "elevated"

    /// The sandbox Codex must use on this computer: `form` on native
    /// Windows, none elsewhere, where Codex's own sandbox needs no setting up.
    static var current: String? { Host.isNativeWindows ? form : nil }

    /// Asks whether the sandbox is set up. No parameters; answers
    /// `{"status": "ready" | "notConfigured" | "updateRequired"}`.
    static let readinessMethod = "windowsSandbox/readiness"
    /// Starts setting it up: `{"mode": "elevated", "cwd": ...}`, answered
    /// with `{"started": bool}`, then `setupCompleted` when it is done.
    static let setupMethod = "windowsSandbox/setupStart"
    /// `{"mode", "success": bool, "error": string | null}`.
    static let setupCompleted = "windowsSandbox/setupCompleted"
    static let ready = "ready"

    /// How long setting up may take: Windows asks the user to allow it.
    static let setupTimeout: Double = 600

    /// The command that sets it up.
    static let setupCommand = "mantri-court codex-sandbox setup"

    /// Why Codex may not work yet, given what `readinessMethod` answered
    /// (`nil` for no answer).
    static func notReady(status: String?) -> String {
        let fix =
            "Run `\(setupCommand)` and allow the Windows prompt; it asks for administrator rights once. "
            + "Until then MANTRI does not let Codex work on this PC."
        switch status {
        case "notConfigured"?:
            return "Codex's Windows sandbox, which keeps its commands inside your folder, is not set up on this PC. " + fix
        case "updateRequired"?:
            return "Codex's Windows sandbox, which keeps its commands inside your folder, needs to be set up again "
                + "after a Codex update. " + fix
        case let other?:
            return "Codex says its Windows sandbox is \(other), not ready. " + fix
        case nil:
            return "This Codex did not say whether its Windows sandbox is set up, so MANTRI does not let it work on "
                + "this PC. Update Codex, then run `\(setupCommand)`."
        }
    }
}

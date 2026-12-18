import CourtContract
import Foundation

/// Signing in from the window, so that nobody has to know a command.
///
/// Where a tool can sign in from the app (Codex), its sign-in page opens in
/// the King's browser and the court checks again by itself when the tool
/// says it is done. For the others (Claude Code, GitHub Copilot and `gh`),
/// the Terminal opens with the tool's own sign-in command, the same one the
/// Accounts page shows, for the King to finish; then Check again. Either
/// way the sign-in stays where the tool keeps it, and the app never sees it.
extension CourtCore {
    /// Starts signing in to one account of a tool.
    func signIn(accountID: String) async {
        guard let account = account(id: accountID), let backend = registry.backend(account.backend) else {
            emit(.notice("That account is no longer there, so there is nothing to sign in to."))
            return
        }
        let command = backend.signInCommand(folder: account.configDirectory?.path)
        guard let desktop else {
            emit(.notice("Sign in to \(backend.displayName) from the Terminal: \(command)"))
            return
        }
        signInsUnderWay.removeValue(forKey: accountID)?.cancel()
        if let start = await backend.startAppSignIn(account: account) {
            switch start {
            case .started(let signIn):
                signInsUnderWay[accountID] = signIn
                guard await desktop.openInBrowser(signIn.address) else {
                    signIn.cancel()
                    signInsUnderWay[accountID] = nil
                    return await openTerminal(
                        for: accountID, running: command,
                        before: "The browser could not be opened for \(backend.displayName)'s sign-in page.")
                }
                setSignIn(
                    SignInProgress(
                        id: accountID, stage: .inBrowser, address: signIn.address.absoluteString,
                        detail: "Finish signing in on the \(backend.displayName) page that opened in your browser. "
                            + "The court checks again by itself when \(backend.displayName) says you are done.",
                        at: now()))
                Task { [weak self] in
                    let failure = await signIn.finished()
                    await self?.appSignInEnded(accountID: accountID, signIn: signIn, failure: failure)
                }
                return
            case .failed(let reason):
                return await openTerminal(
                    for: accountID, running: command,
                    before: "\(backend.displayName) could not sign in from the app (\(reason)).")
            }
        }
        await openTerminal(for: accountID, running: command, before: nil)
    }

    /// Opens the Terminal with `gh auth login`.
    func signInToGitHub() async {
        let command = "gh auth login"
        guard desktop != nil else {
            emit(.notice("Sign in to GitHub from the Terminal: \(command)"))
            return
        }
        await openTerminal(for: SignInProgress.githubID, running: command, before: nil)
    }

    private func openTerminal(for id: String, running command: String, before: String?) async {
        let opened = await desktop?.openTerminal(running: command) ?? false
        let lead = before.map { $0 + " " } ?? ""
        setSignIn(
            opened
                ? SignInProgress(
                    id: id, stage: .inTerminal, command: command,
                    detail: lead + "Finish signing in in the Terminal window that opened, then choose Check again.", at: now())
                : SignInProgress(
                    id: id, stage: .failed, command: command,
                    detail: lead + "The Terminal could not be opened. Run this in the Terminal yourself, then choose Check again: "
                        + command, at: now()))
    }

    private func appSignInEnded(accountID: String, signIn: AppSignIn, failure: String?) async {
        // A newer sign-in to the same account replaced this one.
        guard let current = signInsUnderWay[accountID], current.address == signIn.address else { return }
        signInsUnderWay[accountID] = nil
        let name = account(id: accountID).flatMap { registry.backend($0.backend)?.displayName } ?? "The tool"
        setSignIn(
            SignInProgress(
                id: accountID, stage: failure == nil ? .done : .failed,
                detail: failure.map { "\(name) did not sign in: \($0)" } ?? "\(name) says you are signed in.", at: now()))
        await checkBackends(retryingResting: true)
    }

    private func setSignIn(_ progress: SignInProgress) {
        signIns[progress.id] = progress
        emit(.signInChanged(progress))
    }

    /// Gives up every in-app sign-in. Called when the court shuts down.
    func cancelSignIns() {
        for signIn in signInsUnderWay.values { signIn.cancel() }
        signInsUnderWay = [:]
    }
}

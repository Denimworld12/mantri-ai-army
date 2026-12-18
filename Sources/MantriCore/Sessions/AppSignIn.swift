import Foundation

/// A sign-in to a tool that the app starts itself, for a tool that can sign
/// in without the Terminal: its sign-in page opens in the King's browser,
/// and the tool says when it is done. The tool keeps the sign-in where it
/// always does; the app never sees it.
struct AppSignIn: Sendable {
    /// The sign-in page to open.
    var address: URL
    /// Waits until the tool says the sign-in has ended. `nil` when it
    /// succeeded; otherwise why it did not.
    var finished: @Sendable () async -> String?
    /// Gives the sign-in up.
    var cancel: @Sendable () -> Void
}

/// How starting an in-app sign-in went.
enum AppSignInStart: Sendable {
    case started(AppSignIn)
    /// It could not be started; the Terminal is the way instead.
    case failed(String)
}

extension SessionBackend {
    /// Starts signing in to `account` from the app, where the tool can.
    /// `nil` for a tool that signs in only from the Terminal.
    func startAppSignIn(account: BackendAccount) async -> AppSignInStart? { nil }
    var signsInFromApp: Bool { false }
}

extension CodexAppServerBackend {
    /// How long the King has to finish on the sign-in page.
    static let appSignInLimit: TimeInterval = 15 * 60

    var signsInFromApp: Bool { true }

    /// Codex signs in from the app: `account/login/start` over its own
    /// `app-server` answers with the sign-in page, and
    /// `account/login/completed` says when it is done. The `app-server` runs
    /// in the account's own Codex folder (the King's `~/.codex` for the
    /// ordinary account), where `codex login` would write the sign-in, so
    /// the app-owned folder's link finds it there afterwards.
    func startAppSignIn(account: BackendAccount) async -> AppSignInStart? {
        guard let program = await locator.locate() else { return .failed("Codex was not found on this Mac.") }
        let folder = home(for: account).signInFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var environment = locator.environment
        environment["PATH"] = locator.searchPath(for: program)
        environment["CODEX_HOME"] = folder.path
        for name in ["CODEX_API_KEY", "CODEX_ACCESS_TOKEN"] { environment[name] = nil }
        let process: LineProcess
        do {
            process = try LineProcess(
                executable: program, arguments: ["app-server"], environment: environment, workingDirectory: folder,
                input: nil, keepInputOpen: true)
        } catch {
            return .failed("Codex could not be started: \(error.localizedDescription)")
        }

        let (starts, starter) = AsyncStream<Result<URL, CodexSignInRefusal>>.makeStream()
        let (ends, ender) = AsyncStream<String?>.makeStream()
        Task {
            var answered = false
            for await item in process.output {
                switch item {
                case .line(let line):
                    guard let message = CodexRPC.decode(line) else { continue }
                    if message["method"] == nil, CodexRPC.id(of: message) == "2" {
                        answered = true
                        if let result = message["result"] as? [String: Any], let text = result["authUrl"] as? String,
                            let url = URL(string: text), url.scheme == "https"
                        {
                            starter.yield(.success(url))
                        } else {
                            let error = (message["error"] as? [String: Any])?["message"] as? String
                            starter.yield(.failure(CodexSignInRefusal(reason: error ?? "Codex gave no sign-in page.")))
                        }
                        starter.finish()
                    } else if message["method"] as? String == "account/login/completed" {
                        let params = message["params"] as? [String: Any] ?? [:]
                        let succeeded = params["success"] as? Bool ?? false
                        ender.yield(succeeded ? nil : (params["error"] as? String ?? "Codex says the sign-in did not finish."))
                        ender.finish()
                        process.closeInput()
                        process.stop()
                    }
                case .exit:
                    if !answered {
                        starter.yield(.failure(CodexSignInRefusal(reason: "Codex ended before it gave a sign-in page.")))
                    }
                    starter.finish()
                    ender.yield("The sign-in was given up before Codex said it was done.")
                    ender.finish()
                }
            }
        }
        let limit = Self.appSignInLimit
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            process.stop()
        }
        _ = process.write(CodexRPC.request(id: 1, "initialize", Self.initializeParameters))
        _ = process.write(CodexRPC.notification("initialized"))
        _ = process.write(CodexRPC.request(id: 2, "account/login/start", ["type": "chatgpt"]))

        // The page comes at once, or not at all.
        let starting = Task {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            process.stop()
        }
        var started: Result<URL, CodexSignInRefusal>?
        for await first in starts {
            started = first
            break
        }
        starting.cancel()
        switch started {
        case .success(let url):
            return .started(
                AppSignIn(
                    address: url,
                    finished: {
                        defer { watchdog.cancel() }
                        for await end in ends { return end }
                        return "The sign-in was given up before Codex said it was done."
                    },
                    cancel: {
                        watchdog.cancel()
                        process.stop()
                    }))
        case .failure(let refusal):
            watchdog.cancel()
            process.stop()
            return .failed(refusal.reason)
        case nil:
            watchdog.cancel()
            process.stop()
            return .failed("Codex did not answer.")
        }
    }
}

struct CodexSignInRefusal: Error, Sendable {
    var reason: String
}

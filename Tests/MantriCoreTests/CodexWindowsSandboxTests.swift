import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Codex as MANTRI runs it on native Windows: its elevated Windows sandbox
/// must be set up before Codex may work, every session asks again, and the
/// sign-in is hard linked rather than symbolically linked. Played on any computer against the
/// stand-in `codex` (see `FakeCodex`), with Windows' settings given to the
/// backend.
@Suite(.serialized, .removesItsFolders)
struct CodexWindowsSandboxTests {
    let folder: URL
    let signIn: URL
    let backend: CodexAppServerBackend

    init() throws {
        folder = try TestSupport.temporaryFolder()
        let program = try FakeCodex.install(in: folder)
        signIn = folder.appendingPathComponent("user-codex")
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: true)
        try Data("{\"tokens\":\"secret\"}".utf8).write(to: signIn.appendingPathComponent("auth.json"))
        backend = CodexAppServerBackend(
            locator: ProgramLocator(
                program: "codex", explicitPath: program.path,
                environment: ["CODEX_HOME": signIn.path, "PATH": "/usr/bin:/bin"], homeDirectory: folder),
            homesFolder: folder.appendingPathComponent("homes"), windowsSandbox: CodexWindowsSandbox.form, hardLinksSignIn: true)
    }

    private var home: CodexHome { backend.home(for: .ordinary(.codex)) }

    private func request(_ id: PersonaID, _ message: String) throws -> SessionRequest {
        SessionRequest(
            persona: try #require(TestSupport.court().persona(id)), message: message, folder: folder, account: .ordinary(.codex))
    }

    private func methods() throws -> [String] {
        try FakeCodex.received(in: folder).compactMap { $0["method"] as? String }
    }

    private func collect(_ run: SessionRun) async throws -> [SessionEvent] {
        try await withThrowingTaskGroup(of: [SessionEvent].self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(TestSupport.timeout))
                throw TimedOut()
            }
            var events: [SessionEvent] = []
            for await event in run.events { events.append(event) }
            group.cancelAll()
            return events
        }
    }

    @Test func codexIsNotReadyUntilItsWindowsSandboxIsSetUp() async throws {
        let readiness = await backend.checkReadiness(account: .ordinary(.codex))
        #expect(readiness == .unusable(reason: CodexWindowsSandbox.notReady(status: "notConfigured")))
        #expect(CodexWindowsSandbox.notReady(status: "notConfigured").contains("`mantri-court codex-sandbox setup`"))
    }

    @Test func aSandboxThatNeedsSettingUpAgainSaysSo() async throws {
        try "updateRequired".write(to: folder.appendingPathComponent("windows-sandbox"), atomically: true, encoding: .utf8)
        let readiness = await backend.checkReadiness(account: .ordinary(.codex))
        guard case .unusable(let reason) = readiness else {
            Issue.record("Expected Codex to be unusable, got \(readiness)")
            return
        }
        #expect(reason.contains("set up again after a Codex update"))
    }

    @Test func aSessionStopsBeforeItsThreadOpensWhileTheSandboxIsNotSetUp() async throws {
        let events = try await collect(try backend.run(request(.senapati, "Build it")))

        #expect(!events.contains { if case .started = $0 { true } else { false } })
        let ended = try #require(events.compactMap { event -> String? in
            if case .ended(_, let errorOutput) = event { return errorOutput }
            return nil
        }.last)
        #expect(ended == "Stopped for safety: " + CodexWindowsSandbox.notReady(status: "notConfigured"))
        let asked = try methods()
        #expect(asked.contains(CodexWindowsSandbox.readinessMethod))
        #expect(!asked.contains("skills/list"))
        #expect(!asked.contains("thread/start"))
    }

    @Test func settingUpTheSandboxAsksForTheElevatedOneInTheAccountsOwnHome() async throws {
        #expect(await backend.setUpWindowsSandbox(account: .ordinary(.codex)) == nil)

        let setup = try #require(try FakeCodex.received(in: folder).first { $0["method"] as? String == CodexWindowsSandbox.setupMethod })
        let params = try #require(setup["params"] as? [String: Any])
        #expect(params["mode"] as? String == "elevated")
        #expect(params["cwd"] as? String == home.folder.path)
        #expect(await backend.checkReadiness(account: .ordinary(.codex)) == .ready(version: "0.166.0", path: folder.appendingPathComponent("codex").path))
    }

    @Test func onceSetUpASessionAsksAgainThenWorks() async throws {
        #expect(await backend.setUpWindowsSandbox(account: .ordinary(.codex)) == nil)
        let events = try await collect(try backend.run(request(.acharya, "Hello")))

        #expect(events.contains { if case .started(_, _, true) = $0 { true } else { false } })
        let asked = try methods()
        let readiness = try #require(asked.lastIndex(of: CodexWindowsSandbox.readinessMethod))
        let thread = try #require(asked.firstIndex(of: "thread/start"))
        #expect(readiness < thread)
    }

    @Test func aDeclinedSetupSaysWhy() async throws {
        try Data().write(to: folder.appendingPathComponent("windows-setup-fails"))
        let failure = try #require(await backend.setUpWindowsSandbox(account: .ordinary(.codex)))
        #expect(failure == "Setting up Codex's Windows sandbox failed: The Windows prompt was declined.")
        #expect(await backend.checkReadiness(account: .ordinary(.codex)) != .ready(version: "0.166.0", path: folder.appendingPathComponent("codex").path))
    }

    @Test func theConfigurationNamesTheElevatedSandbox() throws {
        #expect(home.prepare())
        let written = try String(contentsOf: home.configFile, encoding: .utf8)
        #expect(written.hasPrefix(CodexHome.configuration))
        #expect(written.hasSuffix("\n[windows]\nsandbox = \"elevated\"\n"))
        // Elsewhere the configuration is as it always was.
        var plain = home
        plain.windowsSandbox = nil
        #expect(plain.configurationText == CodexHome.configuration)
    }

    @Test func theSignInIsOneFileWithTheAccountsOwnByAHardLink() throws {
        let manager = FileManager.default
        #expect(home.prepare())
        // A hard link, not a symbolic one: Windows makes symbolic links only with Developer Mode.
        #expect((try? manager.destinationOfSymbolicLink(atPath: home.authFile.path)) == nil)
        #expect(FileSystem.sameFile(home.authFile.path, home.signInFile.path))
        #expect(manager.contents(atPath: home.authFile.path) == Data("{\"tokens\":\"secret\"}".utf8))

        // Codex refreshes the sign-in in place during a session: the user's own Codex
        // has the new refresh token at once, so neither spends one the other used.
        let file = try FileHandle(forWritingTo: home.authFile)
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: Data("{\"tokens\":\"refreshed\"}".utf8))
        try file.close()
        #expect(manager.contents(atPath: home.signInFile.path) == Data("{\"tokens\":\"refreshed\"}".utf8))
        home.relink()
        #expect(FileSystem.sameFile(home.authFile.path, home.signInFile.path))

        // A Codex that writes its sign-in anew, in the link's place: carried back and linked again.
        try manager.removeItem(at: home.authFile)
        try Data("{\"tokens\":\"rewritten\"}".utf8).write(to: home.authFile)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: home.authFile.path)
        #expect(!FileSystem.sameFile(home.authFile.path, home.signInFile.path))
        home.relink()
        #expect(manager.contents(atPath: home.signInFile.path) == Data("{\"tokens\":\"rewritten\"}".utf8))
        #expect(FileSystem.sameFile(home.authFile.path, home.signInFile.path))

        // An older file in the link's place never overwrites the account's newer sign-in.
        try manager.removeItem(at: home.authFile)
        try Data("{\"tokens\":\"stale\"}".utf8).write(to: home.authFile)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: home.authFile.path)
        home.relink()
        #expect(manager.contents(atPath: home.signInFile.path) == Data("{\"tokens\":\"rewritten\"}".utf8))
        #expect(FileSystem.sameFile(home.authFile.path, home.signInFile.path))

        // Signed out: the link goes too, so it cannot keep the sign-in alive.
        try manager.removeItem(at: home.signInFile)
        home.relink()
        #expect(!manager.fileExists(atPath: home.authFile.path))
    }

    @Test func withNoHardLinkPossibleTheSignInIsCopiedAndARefreshedCopyIsCarriedBack() throws {
        let manager = FileManager.default
        // As when the account's folder is on another drive.
        var home = self.home
        home.mayHardLink = false
        #expect(home.prepare())
        #expect(!FileSystem.sameFile(home.authFile.path, home.signInFile.path))
        #expect(manager.contents(atPath: home.authFile.path) == Data("{\"tokens\":\"secret\"}".utf8))

        // Codex refreshes the sign-in in its home during a session.
        try Data("{\"tokens\":\"refreshed\"}".utf8).write(to: home.authFile)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: home.authFile.path)
        home.relink()
        #expect(manager.contents(atPath: home.signInFile.path) == Data("{\"tokens\":\"refreshed\"}".utf8))

        // The user signs in again outside MANTRI: the next session takes it up.
        try Data("{\"tokens\":\"new\"}".utf8).write(to: home.signInFile)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: home.signInFile.path)
        home.relink()
        #expect(manager.contents(atPath: home.authFile.path) == Data("{\"tokens\":\"new\"}".utf8))

        // Signed out: the copy goes too.
        try manager.removeItem(at: home.signInFile)
        home.relink()
        #expect(!manager.fileExists(atPath: home.authFile.path))
    }

    @Test func onlyNativeWindowsAsksForTheSandbox() {
        #if os(Windows)
        #expect(CodexWindowsSandbox.current == "elevated")
        #else
        #expect(CodexWindowsSandbox.current == nil)
        #endif
    }
}

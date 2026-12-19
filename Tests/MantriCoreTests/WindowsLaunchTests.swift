import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// What MANTRI works out as text for Windows, checked on any computer: the
/// command line and variables a program is started with, the name patterns
/// that keep secrets out of a task's copy, the wrappers Codex's commands
/// come in, and Claude Code's settings there.
@Suite(.removesItsFolders) struct WindowsLaunchTests {
    /// The arguments a program reads back from `line`, by the C runtime's
    /// rules (as `CommandLineToArgvW` reads all but the first).
    private func parse(_ line: String) -> [String] {
        var arguments: [String] = []
        var current = ""
        var inQuotes = false
        var started = false
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                var count = 0
                while index < characters.count, characters[index] == "\\" {
                    count += 1
                    index += 1
                }
                if index < characters.count, characters[index] == "\"" {
                    current += String(repeating: "\\", count: count / 2)
                    if count % 2 == 1 {
                        current += "\""
                        index += 1
                    }
                } else {
                    current += String(repeating: "\\", count: count)
                }
                started = true
                continue
            }
            if character == "\"" {
                if inQuotes, index + 1 < characters.count, characters[index + 1] == "\"" {
                    current += "\""
                    index += 2
                } else {
                    inQuotes.toggle()
                    index += 1
                }
                started = true
                continue
            }
            if character == " " || character == "\t", !inQuotes {
                if started { arguments.append(current) }
                current = ""
                started = false
                index += 1
                continue
            }
            current.append(character)
            started = true
            index += 1
        }
        if started { arguments.append(current) }
        return arguments
    }

    @Test func argumentsAreQuotedAsWindowsProgramsReadThem() {
        #expect(WindowsLaunch.quoted("plain") == "plain")
        #expect(WindowsLaunch.quoted("") == #""""#)
        #expect(WindowsLaunch.quoted("two words") == #""two words""#)
        #expect(WindowsLaunch.quoted(#"say "hi""#) == #""say \"hi\"""#)
        #expect(WindowsLaunch.quoted(#"C:\Program Files\"#) == #""C:\Program Files\\""#)
        #expect(WindowsLaunch.quoted(#"C:\plain\path"#) == #"C:\plain\path"#)
    }

    @Test(arguments: [
        ["-p", "--agents", #"{"senapati":{"prompt":"Say \"done\" when done.\nThen stop."}}"#],
        [#"C:\Users\King\My Folder\"#, #"\\server\share\"#, #"a\\"b"#, #"\""#, ""],
        ["tab\there", "new\nline", "trailing space ", " leading", #"\\\"#],
    ])
    func everyArgumentComesBackAsItWasGiven(_ arguments: [String]) {
        let line = WindowsLaunch.commandLine(program: #"C:\Users\King\.local\bin\claude.exe"#, arguments: arguments)
        #expect(parse(line) == [#"C:\Users\King\.local\bin\claude.exe"#] + arguments)
    }

    @Test func scriptsForCmdAreNeverStarted() {
        #expect(WindowsLaunch.refusal(toStart: #"C:\Users\King\AppData\Roaming\npm\codex.cmd"#) != nil)
        #expect(WindowsLaunch.refusal(toStart: #"C:\tools\RUN.BAT"#) != nil)
        #expect(WindowsLaunch.refusal(toStart: #"C:\Users\King\.local\bin\claude.exe"#) == nil)
    }

    @Test func variablesAreSortedWithOneOfEachNameAndTheBlockEndsInTwoZeros() {
        let block = WindowsLaunch.environmentBlock(
            ["Path": #"C:\old"#, "PATH": #"C:\new"#, "zeta": "1", "Alpha": "2", "bad=name": "x"], inherited: [:])
        #expect(block == "Alpha=2\u{0}PATH=C:\\new\u{0}zeta=1\u{0}\u{0}")
    }

    @Test func windowsOwnVariablesAreCarriedOverWhenLeftOut() {
        let block = WindowsLaunch.environmentBlock(
            ["PATH": #"C:\bin"#, "TEMP": #"D:\mine"#],
            inherited: ["SYSTEMROOT": #"C:\Windows"#, "Temp": #"C:\Temp"#, "SECRET": "no"])
        #expect(block.contains("SystemRoot=C:\\Windows\u{0}"))
        #expect(block.contains("TEMP=D:\\mine\u{0}"))
        #expect(!block.contains(#"C:\Temp"#))
        #expect(!block.contains("SECRET"))
        #expect(WindowsLaunch.environmentBlock([:], inherited: [:]) == "\u{0}\u{0}")
    }

    #if !os(Windows)
    /// Windows has no `fnmatch`; its stand-in must agree with it on every
    /// pattern the court uses.
    @Test func theWildcardMatcherAgreesWithFnmatchOnTheCourtsPatterns() {
        let names = [
            ".env", ".env.local", ".env.example", "prod.env", "env", "server.key", "key", "id_rsa", "id_rsa.pub",
            "credentials", "credentials.json", "a.pem", ".pem", "store.keystore", "x.p12", "notes.txt", ".npmrc", "",
        ]
        let patterns = (Workspace.privateFiles + Workspace.secretFiles).map { $0.hasPrefix("!") ? String($0.dropFirst()) : $0 }
        for pattern in patterns {
            for name in names {
                let theirs = fnmatch(pattern, name, 0) == 0
                let ours = FileSystem.wildcard(Array(pattern.unicodeScalars)[...], matches: Array(name.unicodeScalars)[...])
                #expect(ours == theirs, "\(pattern) against \(name)")
            }
        }
    }
    #endif

    @Test func codexsWindowsShellWrappersAreTakenOff() {
        let powershell = #""C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "Get-ChildItem""#
        #expect(CodexEventParser.windowsShellBody(powershell) == "Get-ChildItem")
        #expect(CodexEventParser.windowsShellBody("pwsh -c npm test") == "npm test")
        #expect(CodexEventParser.windowsShellBody(#"cmd.exe /d /c "dir /b""#) == "dir /b")
        #expect(CodexEventParser.windowsShellBody("powershell.exe Get-Date") == nil)
        #expect(CodexEventParser.windowsShellBody("git status") == nil)
        #expect(CodexEventParser.command("pwsh.exe -Command swift build") == "swift build")
        // As before, elsewhere.
        #expect(CodexEventParser.command("/bin/zsh -lc 'ls -la'") == "ls -la")
    }

    /// Claude Code refuses to start without its sandbox (`failIfUnavailable`)
    /// everywhere but for MANTRI and ACHARYA on native Windows, where MANTRI
    /// does not rely on that sandbox and they run no commands.
    @Test func onlyAPersonaWithNoCommandsMayStartClaudeCodeWithoutItsSandboxAndOnlyOnWindows() throws {
        let court = try TestSupport.court()
        func failsWithoutSandbox(_ id: PersonaID, onNativeWindows: Bool) throws -> Bool? {
            let persona = try #require(court.persona(id))
            let request = SessionRequest(persona: persona, message: "Go.", folder: URL(fileURLWithPath: "/tmp"))
            let arguments = try ClaudeCLIBackend.arguments(for: request, onNativeWindows: onNativeWindows)
            let value = try #require(arguments.firstIndex(of: "--settings").map { arguments[$0 + 1] })
            let settings = try #require(try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
            let sandbox = try #require(settings["sandbox"] as? [String: Any])
            #expect(sandbox["enabled"] as? Bool == true)
            #expect(sandbox["allowUnsandboxedCommands"] as? Bool == false)
            return sandbox["failIfUnavailable"] as? Bool
        }
        for id in [PersonaID.mantri, .acharya, .senapati] {
            #expect(try failsWithoutSandbox(id, onNativeWindows: false) == true)
        }
        #expect(try failsWithoutSandbox(.mantri, onNativeWindows: true) == false)
        #expect(try failsWithoutSandbox(.acharya, onNativeWindows: true) == false)
        #expect(try failsWithoutSandbox(.senapati, onNativeWindows: true) == true)
        #expect(try ClaudeCLIBackend.settings(with: nil) == ClaudeCLIBackend.sandboxSettings)
    }

    /// What Finder leaves is cleared by these two, and nothing more: a file
    /// is never taken for a folder, nor a folder with something in it removed.
    @Test func aFileOrAnEmptyFolderIsRemovedAndNothingElse() throws {
        let folder = try TestSupport.temporaryFolder()
        let inner = folder.appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
        let file = inner.appendingPathComponent(".DS_Store")
        try Data("x".utf8).write(to: file)
        #expect(!FileSystem.removeFile(inner.path))
        #expect(!FileSystem.removeEmptyFolder(inner.path))
        #expect(FileSystem.exists(file.path))
        #expect(FileSystem.removeFile(file.path))
        #expect(!FileSystem.exists(file.path))
        #expect(!FileSystem.removeFile(file.path))
        #expect(FileSystem.removeEmptyFolder(inner.path))
        #expect(!FileSystem.exists(inner.path))
    }

    /// The room for a heavy task can be read on every computer the engine runs on.
    @Test func theRoomOnThisComputerCanBeRead() throws {
        let room = try #require(MachineRoom.measure())
        #expect(room.freeMemory > 0)
        #expect(room.processors > 0)
    }

    @Test func windowsInstallFoldersAreLookedIn() {
        let folders = ProgramLocator.usualWindowsFolders(
            home: #"C:\Users\King"#, environment: ["LocalAppData": #"C:\Users\King\AppData\Local"#])
        #expect(folders.contains(#"C:\Users\King/.local/bin"#))
        #expect(folders.contains(#"C:\Users\King\AppData\Local/Programs/OpenAI/Codex/bin"#) == Host.isNativeWindows)
        #expect(folders.contains(#"C:\Users\King/AppData/Roaming/npm/node_modules/@openai/codex/vendor/x86_64-pc-windows-msvc/codex"#))
    }
}

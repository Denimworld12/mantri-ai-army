import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The probe that proves a command in WSL2 cannot start a Windows program,
/// over made-up systems: a "Windows drive" is a folder with a `cmd.exe` in
/// it that either runs (a script that answers, as interop being on would)
/// or cannot be started (the bytes of a Windows program, as Linux sees one
/// when interop is off).
@Suite(.removesItsFolders) struct WindowsProgramsTests {
    let scratch: URL

    init() throws {
        scratch = try TestSupport.temporaryFolder()
    }

    /// `/etc/wsl.conf` as MANTRI's installer writes it.
    static let switchedOff = """
        # Written by MANTRI for Windows.
        [boot]
        systemd = false

        [interop]
        enabled = false
        appendWindowsPath = false

        [automount]
        enabled = true
        """

    /// A Windows drive at `folder`, whose `cmd.exe` answers like the real
    /// one when `runs`, or is a Windows program Linux cannot start.
    private func drive(_ name: String, runs: Bool) throws -> URL {
        let drive = scratch.appendingPathComponent(name)
        let system32 = drive.appendingPathComponent("Windows/System32")
        try FileManager.default.createDirectory(at: system32, withIntermediateDirectories: true)
        let cmd = system32.appendingPathComponent("cmd.exe")
        if runs {
            // `cmd.exe /c echo X` prints X; so does this.
            try Data("#!/bin/sh\nshift\nshift\necho \"$@\"\n".utf8).write(to: cmd)
        } else {
            // The start of a Windows program: "MZ" and then nothing Linux can run.
            try Data([0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00, 0x00, 0x00] + [UInt8](repeating: 0, count: 120)).write(to: cmd)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cmd.path)
        return drive
    }

    /// A mount table with `drives` mounted as WSL2 mounts Windows drives.
    private func mounts(_ drives: [URL]) -> String {
        var lines = [
            "none / ext4 rw,relatime,discard,errors=remount-ro,data=ordered 0 0",
            "proc /proc proc rw,nosuid,nodev,noexec,noatime 0 0",
        ]
        for drive in drives {
            let point = drive.path.replacingOccurrences(of: " ", with: "\\040")
            lines.append(
                "C:\\134 \(point) 9p rw,noatime,dirsync,aname=drvfs;path=C:\\;uid=1000;gid=1000;symlinkroot=/mnt/,mmap,access=client,msize=65536,trans=fd,rfd=5,wfd=5 0 0"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func probe(
        _ drives: [URL], unmounted: [URL] = [], wslConf: String? = switchedOff, onWSL: Bool = true
    ) -> WindowsPrograms.Finding {
        WindowsPrograms.probe(
            WindowsPrograms.Inputs(
                onWSL: onWSL, mounts: mounts(drives), usualDrives: unmounted.map(\.path), wslConf: wslConf, scratch: scratch,
                timeout: 10))
    }

    // MARK: - Reading the system

    @Test func readsTheInteropSettingAsWSLDoes() {
        #expect(WindowsPrograms.interopSetting(Self.switchedOff) == "false")
        #expect(WindowsPrograms.interopSetting(nil) == nil)
        #expect(WindowsPrograms.interopSetting("[automount]\nenabled = false\n") == nil)
        // Case, spaces, quotes, comments, and the last one written wins.
        #expect(WindowsPrograms.interopSetting("[Interop]\n  Enabled=\"true\" # on\n") == "true")
        #expect(WindowsPrograms.interopSetting("[interop]\nenabled = true\n[x]\n[interop]\nenabled = false ; off\n") == "false")
        #expect(WindowsPrograms.interopSetting("[interop]\n# enabled = false\nappendWindowsPath = false\n") == nil)
    }

    @Test func findsWindowsDrivesWhereverTheyAreMounted() {
        // Recorded from WSL 2 with a custom [automount] root and a drive mounted by hand under a name with a space.
        let table = """
            none / ext4 rw,relatime 0 0
            drvfs /win/c 9p rw,noatime,dirsync,aname=drvfs;path=C:\\;uid=1000;gid=1000 0 0
            D:\\134 /home/me/Windows\\040Disk 9p rw,noatime,aname=drvfs;path=D:\\ 0 0
            E: /mnt/e virtiofs rw,relatime 0 0
            tmpfs /run tmpfs rw,nosuid,nodev,mode=755 0 0
            none /usr/lib/wsl/drivers 9p ro,nosuid,nodev,noatime,aname=drivers;fmask=222;dmask=222 0 0
            """
        #expect(
            WindowsPrograms.windowsDrives(mounts: table)
                == ["/win/c", "/home/me/Windows Disk", "/mnt/e", "/usr/lib/wsl/drivers"])
    }

    @Test func findsTheUsualDriveFoldersAndTheAutomountRoot() throws {
        for folder in ["mnt/c", "mnt/d", "mnt/wsl", "mnt/C2", "win/e"] {
            try FileManager.default.createDirectory(at: scratch.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let root = WindowsPrograms.automountRoot("[automount]\nroot = \(scratch.path)/win/\n")
        #expect(root == "\(scratch.path)/win/")
        let found = WindowsPrograms.usualDrives(roots: [scratch.appendingPathComponent("mnt").path, try #require(root)])
        #expect(found.map { ($0 as NSString).lastPathComponent } == ["c", "d", "e"])
        #expect(WindowsPrograms.automountRoot(nil) == nil)
    }

    @Test func aDriveFolderTheMountTableDoesNotNameIsTriedToo() throws {
        let finding = probe([], unmounted: [try drive("c", runs: true)])
        #expect(!finding.shut)
        #expect(finding.attempts.count == 3)
    }

    @Test func tellsWSLFromOtherLinux() {
        #expect(WindowsPrograms.isWSL(osRelease: "6.18.64.2-microsoft-standard-WSL2\n", inContainer: false))
        #expect(!WindowsPrograms.isWSL(osRelease: "6.8.0-48-generic\n", inContainer: false))
        // A container on Docker Desktop's WSL kernel has no way to Windows.
        #expect(!WindowsPrograms.isWSL(osRelease: "6.18.64.2-microsoft-standard-WSL2\n", inContainer: true))
        #expect(!WindowsPrograms.isWSL(osRelease: nil, inContainer: false))
    }

    // MARK: - Proving it

    @Test func outsideWSLThereIsNothingToProve() throws {
        let finding = probe([try drive("c", runs: true)], wslConf: nil, onWSL: false)
        #expect(finding == .notOnWSL)
        #expect(finding.shut)
        #expect(finding.refusal(for: "SENAPATI") == nil)
    }

    @Test func aWindowsProgramThatCannotStartAnyWayIsShutOut() throws {
        let finding = probe([try drive("c", runs: false)])
        #expect(finding.shut, "\(finding.problems)")
        #expect(finding.attempts.map(\.way) == [.direct, .link, .copy])
        #expect(finding.attempts.allSatisfy { !$0.started })
        #expect(finding.refusal(for: "SENAPATI") == nil)
        #expect(finding.summary == "Windows programs: switched off, and proven: cmd.exe could not be started.")
    }

    @Test func aWindowsProgramThatRunsIsCaughtByItsPathALinkAndACopy() throws {
        let finding = probe([try drive("c", runs: true)])
        #expect(!finding.shut)
        #expect(finding.attempts.map(\.way) == [.direct, .link, .copy])
        #expect(finding.attempts.allSatisfy { $0.started })
        let refusal = try #require(finding.refusal(for: "SENAPATI"))
        #expect(refusal.hasPrefix("SENAPATI cannot run on this Linux system, because a command here can start Windows programs"))
        #expect(refusal.contains("cmd.exe started (direct)"))
    }

    @Test func aDriveUnderACustomRootOrALinkToIsStillTried() throws {
        // The drive is mounted away from /mnt, and reached through a link: still found and tried.
        let custom = try drive("custom root/c", runs: true)
        let link = scratch.appendingPathComponent("link-to-c")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: custom)
        let finding = probe([link, custom])
        #expect(!finding.shut)
        // The same cmd.exe, reached two ways, is tried once.
        #expect(Set(finding.attempts.map(\.program)).count == 1)
        #expect(finding.windowsDrives == [link.path, custom.path])
    }

    @Test func interopLeftOnIsRefusedEvenWithNoDriveToTry() {
        let finding = probe([], wslConf: "[automount]\nenabled = false\n")
        #expect(!finding.shut)
        #expect(finding.attempts.isEmpty)
        #expect(finding.problems == [
            "/etc/wsl.conf does not switch Windows programs off: it needs \"enabled = false\" under [interop]."
        ])
        #expect(probe([], wslConf: nil).problems.count == 1)
    }

    @Test func interopSwitchedOffWithNoDriveMountedIsShut() {
        let finding = probe([])
        #expect(finding.shut)
        #expect(finding.summary == "Windows programs: switched off in /etc/wsl.conf, and no Windows drive is mounted.")
    }

    @Test func oneDriveThatStillRunsWindowsProgramsIsEnough() throws {
        let finding = probe([try drive("c", runs: false), try drive("d", runs: true)])
        #expect(!finding.shut)
        #expect(finding.problems.allSatisfy { $0.contains("/d/") })
    }

    /// A program at `name` in the scratch folder that runs `script`.
    private func program(_ name: String, _ script: String) throws -> String {
        let path = scratch.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        return path.path
    }

    @Test func aCopyWSLRefusesIsNotCountedAsStarted() throws {
        // As WSL2 with interop off runs a copy of cmd.exe on Linux's disk: its
        // /init gets the program anyway, waits ACCEPT_TIMEOUT (10 seconds, in
        // WSL's binfmt.cpp) for Windows, which never comes, then ends with exit 1
        // having printed nothing.
        let refused = try program("refused.exe", "sleep 10\nexit 1")
        let timeout = WindowsPrograms.Inputs(onWSL: true, mounts: "", scratch: scratch).timeout
        let attempt = WindowsPrograms.attempt(refused, way: .copy, run: refused, timeout: timeout)
        #expect(!attempt.started, "\(attempt.detail)")
        #expect(attempt.detail == "it did not run (exit 1)")
    }

    @Test func aProgramThatNeverEndsIsStillCountedAsStarted() throws {
        let hung = try program("hung.exe", "exec sleep 30")
        let attempt = WindowsPrograms.attempt(hung, way: .copy, run: hung, timeout: 1)
        #expect(attempt.started)
        #expect(attempt.detail == "it did not end within 1 seconds")
    }

    @Test func theProbeLeavesNothingBehind() throws {
        _ = probe([try drive("c", runs: false)])
        let left = try FileManager.default.contentsOfDirectory(atPath: scratch.path).filter { $0.hasPrefix("windows-programs-probe-") }
        #expect(left.isEmpty)
    }

    @Test func theFindingIsWrittenForTheInstaller() throws {
        let finding = probe([try drive("c", runs: false)])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(finding)) as? [String: Any]
        #expect(json?["shut"] as? Bool == true)
        #expect(json?["onWSL"] as? Bool == true)
        #expect(json?["interopSetting"] as? String == "false")
        #expect((json?["attempts"] as? [Any])?.count == 3)
    }
}

/// SENAPATI is refused in WSL2 when the probe did not prove Windows
/// programs shut out; MANTRI and ACHARYA, who run no commands, are not.
@Suite(.removesItsFolders) struct WindowsProgramsCourtTests {
    let fixture: CourtFixture
    var backend: FakeBackend { fixture.backend }

    init() throws {
        fixture = try CourtFixture()
    }

    static let open = WindowsPrograms.Finding(
        onWSL: true, interopSetting: nil, windowsDrives: ["/mnt/c"],
        attempts: [.init(program: "/mnt/c/Windows/System32/cmd.exe", way: .direct, started: true, detail: "it ran and answered")],
        problems: ["/mnt/c/Windows/System32/cmd.exe started (direct): it ran and answered."])

    @Test func senapatiIsRefusedWhenACommandCouldStartAWindowsProgram() async throws {
        let (core, log) = try await fixture.readyCore(windowsPrograms: Self.open)
        backend.script(
            .mantri,
            fixture.turn(
                fixture.delegates("c1", to: "senapati", "Build it") + fixture.delegates("c2", to: "acharya", "Plan it"),
                saying: "My King, at work."))
        backend.script(.acharya, fixture.work(.acharya, session: "a-1", reporting: "Planned."))
        backend.script(.mantri, fixture.turn(saying: "One back."))
        backend.script(.mantri, fixture.turn(saying: "My King, building was refused here."))
        await core.send(.issueOrder(text: "Build and plan"))

        _ = try await log.order(.reported)
        let tasks = try #require(try await log.snapshot(from: core).orders.first?.delegations)
        let senapati = try #require(tasks.first { $0.persona == .senapati })
        let acharya = try #require(tasks.first { $0.persona == .acharya })
        #expect(senapati.status == .failed)
        #expect(senapati.result?.hasPrefix("Stopped for safety: SENAPATI cannot run on this Linux system") == true)
        #expect(acharya.status == .completed)
        // No SENAPATI session was ever started.
        #expect(backend.sessions(of: .senapati).isEmpty)
    }

    @Test func mantriStillTakesOrdersWhenSenapatiIsRefused() async throws {
        let (core, log) = try await fixture.readyCore(windowsPrograms: Self.open)
        #expect(await core.windowsProgramsStatus()?.hasPrefix("Windows programs: NOT shut out.") == true)
        backend.script(.mantri, fixture.turn(saying: "My King."))
        await core.send(.issueOrder(text: "Hello"))
        _ = try await log.order(.reported)
    }

    @Test func outsideWSLTheCourtSaysNothingAboutWindowsPrograms() async throws {
        let (core, _) = try await fixture.readyCore()
        #expect(await core.windowsProgramsStatus() == nil)
    }
}

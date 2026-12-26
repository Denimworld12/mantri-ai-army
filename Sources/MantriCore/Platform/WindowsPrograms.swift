import Foundation

/// Whether a command run in WSL2 can start a Windows program.
///
/// In WSL2, Linux can start a Windows program, such as `cmd.exe`, by its
/// path. The Windows program runs as the Windows user, outside Linux, so
/// outside any sandbox a session's commands run in. WSL calls this interop.
/// MANTRI's own Linux system for Windows switches it off in `/etc/wsl.conf`
/// (`[interop] enabled = false`), and this proves it is off by trying.
///
/// The probe runs as the same Linux user the sessions run as, with nothing
/// taken away. A sandboxed command can do no more than that, so if this
/// cannot start a Windows program, a command in a session's sandbox cannot
/// either. It tries every `cmd.exe` it finds on a Windows drive, three ways:
///
/// - by its path where the drive is mounted;
/// - through a link to it in a folder of MANTRI's own;
/// - as a copy in that folder, which is on Linux's own disk. Only interop
///   being off stops the copy, so this still proves it when a drive is
///   mounted with programs barred from starting there.
///
/// Every route to a Windows file goes through a mount of a Windows drive,
/// wherever `[automount] root` puts it and whatever links point into it, so
/// the drives are taken from the mount table, not only from where they
/// usually are; the single-letter folders in `/mnt` and in the automount
/// root are tried too, in case WSL ever names its mounts differently. When
/// no drive is found there is nothing to try; `wsl.conf` must then still
/// switch interop off.
///
/// Outside WSL2 there is nothing to prove, and the finding is `shut`,
/// unless `MANTRI_PROBE_WINDOWS_PROGRAMS=1` asks for the probe anyway. That
/// can only make it stricter; it is how the proof is run in a Linux
/// container that stands in for WSL2.
public enum WindowsPrograms {
    /// One try at starting a Windows program.
    public struct Attempt: Codable, Sendable, Equatable {
        public enum Way: String, Codable, Sendable {
            /// By its path where the drive is mounted.
            case direct
            /// Through a link to it.
            case link
            /// As a copy on Linux's own disk.
            case copy
        }

        /// The program as found on the drive.
        public var program: String
        public var way: Way
        /// The program ran: it ended well or printed what it was asked to.
        public var started: Bool
        /// What happened, in words.
        public var detail: String
    }

    /// What the probe found.
    public struct Finding: Codable, Sendable, Equatable {
        /// Running in WSL2, where a Windows program can be within reach.
        public var onWSL: Bool
        /// No Windows program can be started from here: always outside WSL2.
        public var shut: Bool
        /// `enabled` under `[interop]` in `/etc/wsl.conf`, as written there.
        public var interopSetting: String?
        /// The folders where a Windows drive is mounted.
        public var windowsDrives: [String]
        public var attempts: [Attempt]
        /// Why Windows programs are not shut out, in plain words. Empty when they are.
        public var problems: [String]

        public init(onWSL: Bool, interopSetting: String?, windowsDrives: [String], attempts: [Attempt], problems: [String]) {
            self.onWSL = onWSL
            self.shut = !onWSL || problems.isEmpty
            self.interopSetting = interopSetting
            self.windowsDrives = windowsDrives
            self.attempts = attempts
            self.problems = onWSL ? problems : []
        }

        /// Outside WSL2.
        public static let notOnWSL = Finding(onWSL: false, interopSetting: nil, windowsDrives: [], attempts: [], problems: [])

        /// Why `persona`, whose commands must stay in the working folder,
        /// may not run here; `nil` when it may.
        public func refusal(for persona: String) -> String? {
            guard !shut else { return nil }
            return "\(persona) cannot run on this Linux system, because a command here can start Windows programs, "
                + "which run outside the sandbox. "
                + "MANTRI's own Linux system, set up by MANTRI for Windows, has this switched off. "
                + problems.joined(separator: " ")
        }

        /// One line for `mantri-court check` and the setup screen.
        public var summary: String {
            if !onWSL { return "Windows programs: not in WSL2, nothing to shut out." }
            if shut {
                let tried = Set(attempts.map(\.program)).count
                return tried == 0
                    ? "Windows programs: switched off in /etc/wsl.conf, and no Windows drive is mounted."
                    : "Windows programs: switched off, and proven: \(tried == 1 ? "cmd.exe" : "\(tried) copies of cmd.exe") could not be started."
            }
            return "Windows programs: NOT shut out. " + problems.joined(separator: " ")
        }
    }

    /// What the probe looks at, so tests can give it a made-up system.
    struct Inputs {
        var onWSL: Bool
        /// The mount table, as `/proc/self/mounts` gives it.
        var mounts: String
        /// Single-letter folders where a drive would usually be, mounted or not.
        var usualDrives: [String] = []
        /// `/etc/wsl.conf`, or `nil` when there is none.
        var wslConf: String?
        /// A folder of MANTRI's own on Linux's disk, for the link and the copy.
        var scratch: URL
        /// How long one try may take before it is stopped and counted as started.
        /// It must outlast `WindowsPrograms.wslWaitForWindows`, or a try that
        /// WSL refuses is stopped while WSL is still waiting, and counted as started.
        var timeout: TimeInterval = 3 * WindowsPrograms.wslWaitForWindows
    }

    /// How long WSL2 itself waits for Windows to take up a Windows program
    /// it was asked to start: `ACCEPT_TIMEOUT` in WSL's `binfmt.cpp`.
    ///
    /// WSL2 hands every Windows program, wherever it is, to `/init`,
    /// whatever `wsl.conf` says: the rule that does it is set for the whole
    /// WSL2 machine, not per Linux system. With interop off, `/init` asks
    /// the Linux system's own init to start the program, init has no line
    /// to Windows and drops the request, and `/init` waits this long for
    /// Windows to connect, prints nothing, and ends with exit 1. A copy of
    /// `cmd.exe` on Linux's disk therefore stays silent this long before it
    /// is proven not to run.
    static let wslWaitForWindows: TimeInterval = 10

    /// Probes this computer, using a folder in `scratch` for the link and copy.
    public static func probe(
        scratch: URL, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Finding {
        #if os(macOS) || os(Windows)
        return .notOnWSL
        #elseif os(Linux)
        guard isWSL() || environment["MANTRI_PROBE_WINDOWS_PROGRAMS"] == "1" else { return .notOnWSL }
        let wslConf = try? String(contentsOfFile: "/etc/wsl.conf", encoding: .utf8)
        return probe(
            Inputs(
                onWSL: true,
                mounts: (try? String(contentsOfFile: "/proc/self/mounts", encoding: .utf8)) ?? "",
                usualDrives: usualDrives(roots: ["/mnt", automountRoot(wslConf)].compactMap { $0 }),
                wslConf: wslConf,
                scratch: scratch))
        #else
        #error("Say whether a command on this platform can start a program outside its sandbox.")
        #endif
    }

    /// Whether this Linux runs in WSL, from the kernel's own name for
    /// itself. A container on a WSL kernel is not WSL: nothing in it can
    /// reach WSL's Windows side.
    static func isWSL(
        osRelease: String? = try? String(contentsOfFile: "/proc/sys/kernel/osrelease", encoding: .utf8),
        inContainer: Bool = FileManager.default.fileExists(atPath: "/.dockerenv")
            || FileManager.default.fileExists(atPath: "/run/.containerenv")
    ) -> Bool {
        guard let osRelease, !inContainer else { return false }
        let name = osRelease.lowercased()
        return name.contains("microsoft") || name.contains("wsl")
    }

    static func probe(_ inputs: Inputs) -> Finding {
        guard inputs.onWSL else { return .notOnWSL }
        let setting = interopSetting(inputs.wslConf)
        var problems: [String] = []
        if setting?.lowercased() != "false" {
            problems.append(
                "/etc/wsl.conf does not switch Windows programs off: it needs \"enabled = false\" under [interop]"
                    + (setting.map { " (it says \"\($0)\")." } ?? "."))
        }
        let mounted = windowsDrives(mounts: inputs.mounts)
        let drives = mounted + inputs.usualDrives.filter { !mounted.contains($0) }
        let programs = drives.compactMap { cmdExe(in: $0) }
        var attempts: [Attempt] = []
        if !programs.isEmpty {
            attempts = tryAll(programs, scratch: inputs.scratch, timeout: inputs.timeout)
            for attempt in attempts where attempt.started {
                problems.append("\(attempt.program) started (\(attempt.way.rawValue)): \(attempt.detail).")
            }
        }
        return Finding(onWSL: true, interopSetting: setting, windowsDrives: drives, attempts: attempts, problems: problems)
    }

    /// The value of `enabled` under `[interop]`, as `wsl.conf` writes it.
    static func interopSetting(_ wslConf: String?) -> String? {
        setting("enabled", in: "interop", of: wslConf)
    }

    /// `root` under `[automount]`: where WSL mounts the drives, `/mnt/` unless set.
    static func automountRoot(_ wslConf: String?) -> String? {
        setting("root", in: "automount", of: wslConf)
    }

    /// The single-letter folders in each of `roots`, where a drive would be mounted.
    static func usualDrives(roots: [String]) -> [String] {
        var found: [String] = []
        for root in roots {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            for name in names.sorted() where name.count == 1 && name.first?.isLetter == true {
                let path = (root as NSString).appendingPathComponent(name)
                if !found.contains(path) { found.append(path) }
            }
        }
        return found
    }

    /// The value of `key` in `[section]` of a `wsl.conf`; the last one written counts.
    static func setting(_ wanted: String, in wantedSection: String, of wslConf: String?) -> String? {
        guard let wslConf else { return nil }
        var section = ""
        var value: String?
        for raw in wslConf.split(whereSeparator: \.isNewline) {
            var line = Substring(raw)
            if let comment = line.firstIndex(where: { $0 == "#" || $0 == ";" }) { line = line[..<comment] }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                section = trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).lowercased()
                continue
            }
            guard section == wantedSection, let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == wanted.lowercased() else { continue }
            // The last one written is the one that counts.
            value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return value
    }

    /// The folders where a Windows drive is mounted, from a mount table.
    ///
    /// WSL2 mounts a drive as `drvfs`, which shows as `9p` (with
    /// `aname=drvfs`) or `virtiofs`, its source the drive itself (`C:\`).
    /// Any mount of those types counts, so none is missed.
    static func windowsDrives(mounts: String) -> [String] {
        var found: [String] = []
        for line in mounts.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 3 else { continue }
            let type = fields[2].lowercased()
            guard ["drvfs", "9p", "virtiofs"].contains(type) else { continue }
            let point = unescape(String(fields[1]))
            if !found.contains(point) { found.append(point) }
        }
        return found
    }

    /// A mount table field with its octal escapes (`\040` for a space) undone.
    static func unescape(_ field: String) -> String {
        var bytes: [UInt8] = []
        let chars = Array(field.utf8)
        var index = 0
        while index < chars.count {
            if chars[index] == UInt8(ascii: "\\"), index + 3 < chars.count,
                let value = UInt8(String(decoding: chars[(index + 1)...(index + 3)], as: UTF8.self), radix: 8)
            {
                bytes.append(value)
                index += 4
            } else {
                bytes.append(chars[index])
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `cmd.exe` on the drive mounted at `drive`, if it is there.
    static func cmdExe(in drive: String) -> String? {
        let manager = FileManager.default
        for folder in ["Windows/System32", "WINDOWS/system32", "windows/system32"] {
            let path = (drive as NSString).appendingPathComponent(folder + "/cmd.exe")
            if manager.fileExists(atPath: path) { return path }
        }
        return nil
    }

    /// Tries each program directly, through a link and as a copy.
    static func tryAll(_ programs: [String], scratch: URL, timeout: TimeInterval) -> [Attempt] {
        let manager = FileManager.default
        let folder = scratch.appendingPathComponent("windows-programs-probe-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: folder) }
        let made = (try? manager.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
        var attempts: [Attempt] = []
        var seen = Set<String>()
        for (index, program) in programs.enumerated() {
            let real = (program as NSString).resolvingSymlinksInPath
            guard seen.insert(real).inserted else { continue }
            attempts.append(attempt(program, way: .direct, run: program, timeout: timeout))
            guard made else {
                attempts.append(Attempt(program: program, way: .link, started: true, detail: "no folder of MANTRI's own to try it from"))
                continue
            }
            let link = folder.appendingPathComponent("link-\(index).exe").path
            if (try? manager.createSymbolicLink(atPath: link, withDestinationPath: program)) != nil {
                attempts.append(attempt(program, way: .link, run: link, timeout: timeout))
            } else {
                attempts.append(Attempt(program: program, way: .link, started: true, detail: "a link to it could not be made to try"))
            }
            let copy = folder.appendingPathComponent("copy-\(index).exe").path
            if (try? manager.copyItem(atPath: program, toPath: copy)) != nil,
                (try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy)) != nil
            {
                attempts.append(attempt(program, way: .copy, run: copy, timeout: timeout))
            } else {
                // Without the copy, nothing shows that interop itself is off.
                attempts.append(Attempt(program: program, way: .copy, started: true, detail: "it could not be copied to try"))
            }
        }
        return attempts
    }

    /// Runs `path /c echo <marker>`. It started if it ended well or printed
    /// the marker on a line of its own; one that ends otherwise did not run.
    /// One that does not end in time is stopped and counted as started,
    /// since nothing shows it did not; the time allowed outlasts WSL's own
    /// wait (`wslWaitForWindows`), so a program WSL refuses has ended by then.
    static func attempt(_ program: String, way: Attempt.Way, run path: String, timeout: TimeInterval) -> Attempt {
        let marker = "MANTRI-PROBE-\(UUID().uuidString)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["/c", "echo", marker]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Attempt(program: program, way: way, started: false, detail: "could not be started (\(Self.reason(error)))")
        }
        let ended = DispatchSemaphore(value: 0)
        let collected = Collected()
        let reader = Thread {
            collected.set(output.fileHandleForReading.readDataToEndOfFile())
            ended.signal()
        }
        reader.start()
        if ended.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = ended.wait(timeout: .now() + 2)
            return Attempt(program: program, way: way, started: true, detail: "it did not end within \(Int(timeout)) seconds")
        }
        process.waitUntilExit()
        let printed = String(decoding: collected.data, as: UTF8.self)
        // cmd.exe prints the marker on a line of its own. An error that only
        // quotes the command line, marker and all, is not the program running.
        let answered = printed.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == marker }
        if answered || process.terminationStatus == 0 {
            return Attempt(program: program, way: way, started: true, detail: "it ran and answered")
        }
        return Attempt(
            program: program, way: way, started: false,
            detail: "it did not run (exit \(process.terminationStatus)\(printed.isEmpty ? "" : ": " + ClaudeStreamParser.shorten(printed, to: 120)))")
    }

    private static func reason(_ error: Error) -> String {
        let nsError = error as NSError
        if let posix = nsError.userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain {
            return String(cString: strerror(Int32(posix.code)))
        }
        if nsError.domain == NSPOSIXErrorDomain { return String(cString: strerror(Int32(nsError.code))) }
        return nsError.localizedDescription
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Data()
        var data: Data { lock.withLock { value } }
        func set(_ data: Data) { lock.withLock { value = data } }
    }
}

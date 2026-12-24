import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK

/// Windows numbers processes with a `DWORD`. The court keeps a process's
/// number as an `Int32`, as the Mac and Linux do.
typealias pid_t = Int32
#else
#error("Import this platform's C library.")
#endif

/// What the system knows of running processes: who started whom, and when
/// each one started. Used to stop a session together with every command it
/// started, and to recognise a session the last launch left running.
enum ProcessTree {
    /// One process, as it was seen.
    struct Entry: Sendable, Equatable {
        var pid: pid_t
        var parent: pid_t
        var group: pid_t
        /// Tells a process apart from a later one that was given the same
        /// id. On the Mac, seconds since 1970. On Linux, a number made of the
        /// boot and the start tick, which no clock change can move. On
        /// Windows, when it was created, in seconds since 1970. Windows has
        /// no process groups: there `group` is always 0.
        var startTime: TimeInterval
    }

    /// When `pid` started, or `nil` if there is no such process.
    static func startTime(of pid: pid_t) -> TimeInterval? {
        look(at: pid)?.entry.startTime
    }

    /// The present, as a start time is told: a process already running has
    /// a start time no later than it. On Linux, within this boot only.
    static func now() -> TimeInterval {
        #if os(macOS)
        return Date().timeIntervalSince1970
        #elseif os(Linux)
        // /proc gives start times in ticks of the clock that counts from
        // the system's start, time asleep included, rounded down.
        var time = timespec()
        clock_gettime(CLOCK_BOOTTIME, &time)
        let perSecond = UInt64(max(1, sysconf(Int32(_SC_CLK_TCK))))
        let ticks = UInt64(time.tv_sec) * perSecond + UInt64(time.tv_nsec) * perSecond / 1_000_000_000
        return identity(ticks: ticks, bootID: currentBootID)
        #elseif os(Windows)
        // Windows tells when a process was created by the system's clock.
        return Date().timeIntervalSince1970
        #else
        #error("Read the present as this platform tells a process's start.")
        #endif
    }

    /// The process group `pid` is in, or 0 where there are none (Windows)
    /// or there is no such process.
    static func group(of pid: pid_t) -> pid_t {
        #if os(macOS) || os(Linux)
        return max(0, getpgid(pid))
        #elseif os(Windows)
        return 0
        #else
        #error("Read a process's group on this platform, or say there are none.")
        #endif
    }

    /// Whether `pid` is the very process that started at `startTime`, and
    /// is still running: one that has exited but not been reaped is not.
    static func isAlive(_ pid: pid_t, startedAt startTime: TimeInterval) -> Bool {
        guard let seen = look(at: pid), !seen.exited else { return false }
        return abs(seen.entry.startTime - startTime) < 0.001
    }

    /// Every process on the system, or an empty list if they cannot be read.
    static func all() -> [Entry] {
        lookAtAll().compactMap { $0.exited ? nil : $0.entry }
    }

    /// Every living process started by `root`, by its children, and so on,
    /// and every process in `root`'s process group. Not `root` itself.
    ///
    /// A command that put itself in a group of its own is still found
    /// through who started it, as long as its parent is alive to link it.
    static func descendants(of root: pid_t, in entries: [Entry] = all()) -> [Entry] {
        var children: [pid_t: [Entry]] = [:]
        for entry in entries { children[entry.parent, default: []].append(entry) }
        var found: [pid_t: Entry] = [:]
        var queue = [root]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where child.pid != root && found[child.pid] == nil {
                found[child.pid] = child
                queue.append(child.pid)
            }
        }
        for entry in entries where entry.group == root && entry.pid != root && found[entry.pid] == nil {
            found[entry.pid] = entry
        }
        return found.values.sorted { $0.pid < $1.pid }
    }

    #if os(macOS) || os(Linux)
    /// Sends `signal` to the group `group` leads and to each of `others`
    /// that is still the process it was.
    static func signal(_ signal: Int32, group: pid_t, others: [Entry]) {
        if group > 0 { killpg(group, signal) }
        for entry in others where isAlive(entry.pid, startedAt: entry.startTime) {
            kill(entry.pid, signal)
        }
    }

    /// Ends `pid`, which must have started at `startTime`, with everything
    /// it started: asks politely, then kills what is left after `grace`.
    /// Blocks until done. Returns `false` if there was no such process.
    @discardableResult
    static func terminate(_ pid: pid_t, startedAt startTime: TimeInterval, grace: TimeInterval) -> Bool {
        guard isAlive(pid, startedAt: startTime) else { return false }
        let leader = Entry(pid: pid, parent: 0, group: pid, startTime: startTime)
        // Only a group this process leads is signalled as a group.
        let group = getpgid(pid) == pid ? pid : 0
        let others = descendants(of: pid) + [leader]
        signal(SIGTERM, group: group, others: others)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, others.contains(where: { isAlive($0.pid, startedAt: $0.startTime) }) {
            usleep(50_000)
        }
        let left = others + descendants(of: pid)
        signal(SIGKILL, group: groupStillInUse(group), others: left)
        return true
    }

    /// `group` if any process is still in it, else 0, so that a group id
    /// that has been given up is not signalled.
    private static func groupStillInUse(_ group: pid_t) -> pid_t {
        guard group > 0 else { return 0 }
        return all().contains { $0.group == group } ? group : 0
    }
    #elseif os(Windows)
    /// Ends `pid`, which must have started at `startTime`, with everything
    /// it started. Windows has no way to ask any process to stop, so each
    /// is ended at once; `grace` is how long to wait for them to be gone.
    /// Blocks until done. Returns `false` if there was no such process.
    ///
    /// A session's own processes are ended through its job object instead
    /// (see `LineProcess`); this is for a git command and for a session the
    /// last launch left running.
    @discardableResult
    static func terminate(_ pid: pid_t, startedAt startTime: TimeInterval, grace: TimeInterval) -> Bool {
        guard isAlive(pid, startedAt: startTime) else { return false }
        let leader = Entry(pid: pid, parent: 0, group: 0, startTime: startTime)
        // The leader first, so that it starts nothing more.
        let first = [leader] + descendants(of: pid)
        first.forEach(end)
        // Taken again: commands started since the first look are ended too.
        let left = first + descendants(of: pid)
        left.forEach(end)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, left.contains(where: { isAlive($0.pid, startedAt: $0.startTime) }) {
            Sleep(50)
        }
        return true
    }

    /// Ends one process, if it is still the one that started at its time.
    /// The time is checked on the same handle the process is ended through,
    /// so a later process given the same number is never touched.
    private static func end(_ entry: Entry) {
        guard entry.pid > 0,
            let process = OpenProcess(
                DWORD(PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: entry.pid)),
            process != Windows.invalidHandle
        else { return }
        defer { CloseHandle(process) }
        guard let seen = describe(process, pid: entry.pid), !seen.exited,
            abs(seen.entry.startTime - entry.startTime) < 0.001
        else { return }
        TerminateProcess(process, 1)
    }
    #else
    #error("End a process and everything it started on this platform.")
    #endif

    /// A process as it was seen. One that has `exited` waits to be reaped.
    struct Seen: Equatable {
        var entry: Entry
        var exited: Bool
    }

    #if os(macOS)
    private static func look(at pid: pid_t) -> Seen? {
        info(of: pid).map(seen(from:))
    }

    private static func lookAtAll() -> [Seen] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&name, u_int(name.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Room for processes started between the two calls.
        size += size / 8
        let capacity = size / MemoryLayout<kinfo_proc>.stride
        var infos = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        guard sysctl(&name, u_int(name.count), &infos, &size, nil, 0) == 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride
        return infos.prefix(count).map(seen(from:))
    }

    private static func seen(from info: kinfo_proc) -> Seen {
        let time = info.kp_proc.p_un.__p_starttime
        return Seen(
            entry: Entry(
                pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid, group: info.kp_eproc.e_pgid,
                startTime: TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000),
            exited: info.kp_proc.p_stat == SZOMB)
    }

    private static func info(of pid: pid_t) -> kinfo_proc? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else {
            return nil
        }
        return info
    }
    #elseif os(Linux)
    // Linux: each process is a folder in /proc, and its `stat` file says
    // who started it, its group, and when it started, in clock ticks since
    // the system started.

    private static func look(at pid: pid_t) -> Seen? {
        guard pid > 0 else { return nil }
        return seen(pid: pid)
    }

    private static func lookAtAll() -> [Seen] {
        guard let directory = opendir("/proc") else { return [] }
        defer { closedir(directory) }
        var found: [Seen] = []
        while let item = readdir(directory) {
            guard let pid = pid_t(FileSystem.name(of: item)), pid > 0, let seen = seen(pid: pid) else { continue }
            found.append(seen)
        }
        return found
    }

    private static func seen(pid: pid_t) -> Seen? {
        guard let stat = FileSystem.readSmallFile("/proc/\(pid)/stat") else { return nil }
        return parse(stat: stat, of: pid)
    }

    /// Reads a line of /proc/<pid>/stat. The program's name comes second,
    /// in brackets, and may itself hold spaces and brackets, so the fields
    /// are counted from the last closing bracket.
    static func parse(stat: String, of pid: pid_t, bootID: String = currentBootID) -> Seen? {
        guard let close = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: close)...].split(separator: " ", omittingEmptySubsequences: true)
        // After the name: state (3), parent (4), group (5), ... start time (22).
        guard fields.count > 19, let parent = pid_t(fields[1]), let group = pid_t(fields[2]),
            let ticks = UInt64(fields[19])
        else { return nil }
        let state = fields[0]
        return Seen(
            entry: Entry(
                pid: pid, parent: parent, group: group,
                startTime: identity(ticks: ticks, bootID: bootID)),
            exited: state == "Z" || state == "X")
    }

    /// A process's identity from the tick it started at and the boot it
    /// belongs to. The boot's tag sits above 35 bits of ticks, so the number
    /// is exact, is the same whatever the clock is set to, differs between
    /// boots, and is never below 2^35: a record written as seconds since
    /// 1970 (under 2^35 until the year 3000) can never match it.
    static func identity(ticks: UInt64, bootID: String) -> TimeInterval {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bootID.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        let tag = hash % ((1 << 17) - 1) + 1
        return TimeInterval(tag << 35 | (ticks & ((1 << 35) - 1)))
    }

    private static let currentBootID: String =
        FileSystem.readSmallFile("/proc/sys/kernel/random/boot_id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    #elseif os(Windows)
    // Windows: a snapshot of every process says who started each, and each
    // process's own handle says when it was created and whether it has
    // ended. Windows never gives a process's children to another parent,
    // so the parent a process names may have ended and its number been
    // given to a later process; a parent created after its child is
    // therefore not taken for its parent.

    /// What `GetExitCodeProcess` says of a process still running.
    private static let stillActive: DWORD = 259

    private static func look(at pid: pid_t) -> Seen? {
        guard pid > 0,
            let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)),
            process != Windows.invalidHandle
        else { return nil }
        defer { CloseHandle(process) }
        return describe(process, pid: pid)
    }

    /// `pid` as its handle `process` shows it, with no parent.
    private static func describe(_ process: HANDLE, pid: pid_t) -> Seen? {
        var (created, exited, kernel, user) = (FILETIME(), FILETIME(), FILETIME(), FILETIME())
        guard GetProcessTimes(process, &created, &exited, &kernel, &user) else { return nil }
        var code: DWORD = 0
        let running = GetExitCodeProcess(process, &code) && code == stillActive
        return Seen(
            entry: Entry(pid: pid, parent: 0, group: 0, startTime: Windows.date(of: created).timeIntervalSince1970),
            exited: !running)
    }

    private static func lookAtAll() -> [Seen] {
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != Windows.invalidHandle
        else { return [] }
        defer { CloseHandle(snapshot) }
        var listed: [(pid: pid_t, parent: pid_t)] = []
        var process = PROCESSENTRY32W()
        process.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var more = Process32FirstW(snapshot, &process)
        while more {
            listed.append((pid_t(bitPattern: process.th32ProcessID), pid_t(bitPattern: process.th32ParentProcessID)))
            more = Process32NextW(snapshot, &process)
        }
        // A process that cannot be opened (one of the system's own, or
        // another user's) is none of the court's.
        var found: [pid_t: Seen] = [:]
        for (pid, _) in listed where pid > 0 {
            if let seen = look(at: pid) { found[pid] = seen }
        }
        return listed.compactMap { pid, parent in
            guard var seen = found[pid] else { return nil }
            if let parentSeen = found[parent], parentSeen.entry.startTime <= seen.entry.startTime {
                seen.entry.parent = parent
            }
            return seen
        }
    }
    #else
    #error("List this platform's processes, with who started each, its group and its start time.")
    #endif
}

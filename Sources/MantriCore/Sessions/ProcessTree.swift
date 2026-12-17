import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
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
        /// Seconds since 1970. Tells a process apart from a later one that
        /// was given the same id.
        var startTime: TimeInterval
    }

    /// When `pid` started, or `nil` if there is no such process.
    static func startTime(of pid: pid_t) -> TimeInterval? {
        look(at: pid)?.entry.startTime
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
    static func parse(stat: String, of pid: pid_t) -> Seen? {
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
                startTime: bootTime + TimeInterval(ticks) / clockTicksPerSecond),
            exited: state == "Z" || state == "X")
    }

    /// When the system started, in seconds since 1970, read once. Read
    /// again later it can differ, by as much as the clock is set forward or
    /// back, so it is kept: every start time this process works out must
    /// match the one it worked out for the same process before. A session
    /// a later launch finds on record is then only recognised if the clock
    /// was not set in between, so at worst it is left running, never
    /// mistaken for another process.
    private static let bootTime: TimeInterval = {
        guard let stat = FileSystem.readSmallFile("/proc/stat") else { return 0 }
        for line in stat.split(separator: "\n") where line.hasPrefix("btime ") {
            return TimeInterval(line.dropFirst("btime ".count).trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return 0
    }()

    private static let clockTicksPerSecond: TimeInterval = {
        let ticks = sysconf(Int32(_SC_CLK_TCK))
        return ticks > 0 ? TimeInterval(ticks) : 100
    }()
    #else
    #error("List this platform's processes, with who started each, its group and its start time.")
    #endif
}

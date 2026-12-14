import Darwin
import Foundation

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
        info(of: pid).map(startTime(of:))
    }

    /// Whether `pid` is the very process that started at `startTime`, and
    /// is still running: one that has exited but not been reaped is not.
    static func isAlive(_ pid: pid_t, startedAt startTime: TimeInterval) -> Bool {
        guard let info = info(of: pid), info.kp_proc.p_stat != SZOMB else { return false }
        return abs(Self.startTime(of: info) - startTime) < 0.001
    }

    /// Every process on the system, or an empty list if they cannot be read.
    static func all() -> [Entry] {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&name, u_int(name.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Room for processes started between the two calls.
        size += size / 8
        let capacity = size / MemoryLayout<kinfo_proc>.stride
        var infos = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        guard sysctl(&name, u_int(name.count), &infos, &size, nil, 0) == 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride
        return infos.prefix(count).compactMap { info in
            guard info.kp_proc.p_stat != SZOMB else { return nil }
            return Entry(
                pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid, group: info.kp_eproc.e_pgid,
                startTime: Self.startTime(of: info))
        }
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

    private static func startTime(of info: kinfo_proc) -> TimeInterval {
        let time = info.kp_proc.p_un.__p_starttime
        return TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000
    }
}

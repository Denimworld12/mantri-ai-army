import CourtContract
import Darwin
import Foundation

/// The processes that belong to one task, and how much each uses.
///
/// A task's processes are its session, every command the session started,
/// and anything those left running: what was seen under the session before
/// and is still the same process, and whatever works in the task's own copy
/// of the folder. A command that put itself out of reach of its parent (a
/// server started in the background, say) is found that way after the
/// session has ended.
enum ProcessStatus {
    /// What was found: the processes as the system knows them, and as the King reads them.
    struct Found: Sendable {
        var entries: [ProcessTree.Entry]
        var processes: [TaskProcess]
        /// Said when the figures could not be read.
        var problem: String?
    }

    /// Finds a task's processes. `session` is its session's process while
    /// it runs; `seen` what was found under it before; `folder` the task's
    /// own copy of the folder, if it has one. `app` is this app's own
    /// process: what else it started (the King's terminal, say) is not the
    /// task's, even when it works in the task's folder.
    static func find(
        session: ProcessTree.Entry?, seen: [ProcessTree.Entry], folder: String?, app: pid_t = getpid()
    ) -> Found {
        let all = ProcessTree.all()
        let alive = Dictionary(all.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        func isSame(_ entry: ProcessTree.Entry) -> Bool {
            guard let now = alive[entry.pid] else { return false }
            return abs(now.startTime - entry.startTime) < 0.001
        }
        var found: [pid_t: ProcessTree.Entry] = [:]
        var sessionPID: pid_t?
        if let session, isSame(session), let entry = alive[session.pid] {
            sessionPID = session.pid
            found[session.pid] = entry
            for child in ProcessTree.descendants(of: session.pid, in: all) { found[child.pid] = child }
        }
        for entry in seen where isSame(entry) && found[entry.pid] == nil {
            found[entry.pid] = alive[entry.pid]
        }
        if let folder = folder.map({ realPath($0) ?? $0 }) {
            let appsOwn = Set(ProcessTree.descendants(of: app, in: all).map(\.pid))
            for entry in all where found[entry.pid] == nil && entry.pid != app && !appsOwn.contains(entry.pid) {
                guard let cwd = workingFolder(of: entry.pid), cwd == folder || cwd.hasPrefix(folder + "/") else { continue }
                found[entry.pid] = entry
            }
        }
        let entries = found.values.sorted { $0.pid < $1.pid }
        guard !entries.isEmpty else { return Found(entries: [], processes: []) }
        guard let figures = figures(of: entries.map(\.pid)) else {
            let processes = entries.map { TaskProcess(pid: $0.pid, command: "", cpuPercent: 0, memoryBytes: 0, isSession: $0.pid == sessionPID) }
            return Found(entries: entries, processes: processes, problem: "How much each one uses could not be read.")
        }
        // A process that ended between the two looks is left out.
        let processes = entries.compactMap { entry -> TaskProcess? in
            guard var process = figures[entry.pid] else { return nil }
            process.isSession = entry.pid == sessionPID
            return process
        }
        .sorted { ($0.isSession ? 0 : 1, $0.pid) < ($1.isSession ? 0 : 1, $1.pid) }
        let shown = Set(processes.map(\.pid))
        return Found(entries: entries.filter { shown.contains($0.pid) }, processes: processes)
    }

    /// Ends each of `entries` that is still the process it was, with what it
    /// started. Returns how many could not be ended.
    static func end(_ entries: [ProcessTree.Entry], grace: TimeInterval) -> Int {
        for entry in entries { ProcessTree.terminate(entry.pid, startedAt: entry.startTime, grace: grace) }
        return entries.filter { ProcessTree.isAlive($0.pid, startedAt: $0.startTime) }.count
    }

    /// What each process runs, and how much of a core and of memory it
    /// uses, as `ps` tells it. `nil` when `ps` could not be run.
    static func figures(of pids: [pid_t]) -> [pid_t: TaskProcess]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-o", "pid=,pcpu=,rss=,command=", "-p", pids.map(String.init).joined(separator: ",")]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // `ps` says 1 when some of them have ended; the rest are still told.
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Reads `ps -o pid=,pcpu=,rss=,command=` lines: memory comes in kilobytes.
    static func parse(_ text: String) -> [pid_t: TaskProcess] {
        var result: [pid_t: TaskProcess] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = pid_t(parts[0]), let cpu = Double(parts[1]), let kilobytes = Int64(parts[2]) else { continue }
            let command = parts.count > 3 ? String(parts[3]) : ""
            result[pid] = TaskProcess(pid: pid, command: command, cpuPercent: cpu, memoryBytes: kilobytes * 1024)
        }
        return result
    }

    /// The folder `pid` works in, or `nil` if it cannot be read.
    static func workingFolder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// `path` with every link followed, as the system gives a process's
    /// folder: /var/folders is /private/var/folders.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

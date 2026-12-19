import CourtContract
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// The processes that belong to one task, and how much each uses.
///
/// Only what the court itself started for the task counts: its session,
/// every command the session started, what was seen under the session
/// before and is still the same process, and what is still in a process
/// group one of those led. A command that slipped out from under the
/// session (a server started in the background, say) is found that way
/// after the session has ended. Nothing is taken for the task's because of
/// where it works: the King's own shell or editor in the task's folder is
/// not the task's, and is never offered to be ended.
enum ProcessStatus {
    /// What was found: the processes as the system knows them, and as the King reads them.
    struct Found: Sendable {
        var entries: [ProcessTree.Entry]
        var processes: [TaskProcess]
        /// Said when the figures could not be read.
        var problem: String?
        /// What to remember for the next look: what was found, and the group
        /// leaders that have ended while something of their group runs on.
        var remembered: [ProcessTree.Entry] = []
        /// When each group led by one of those was last seen with something
        /// in it, by its leader's id: see `find`.
        var groupsSeen: [pid_t: TimeInterval] = [:]
    }

    /// Finds a task's processes. `session` is its session's process while
    /// it runs; `seen` what the court found under it before; `groupsSeen`
    /// when the court last saw each group one of those led with something in
    /// it, by the leader's id.
    static func find(
        session: ProcessTree.Entry?, seen: [ProcessTree.Entry], groupsSeen: [pid_t: TimeInterval] = [:]
    ) -> Found {
        let all = ProcessTree.all()
        let lookedAt = Date().timeIntervalSince1970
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
        }
        for entry in seen where isSame(entry) { found[entry.pid] = alive[entry.pid] }
        // What those started, and what is in a group they lead.
        for root in Array(found.values) {
            for child in ProcessTree.descendants(of: root.pid, in: all) { found[child.pid] = child }
        }
        // A group whose leader the court started and which has ended. Its id cannot be given to another
        // process while anything is in the group, so the group is still the leader's if something in it now
        // was already running when the court last saw the group with something in it: then it has never
        // been empty since. Otherwise the group may have emptied, and its id gone to a process of someone
        // else's that leads a group of its own: nothing of it is the task's. If a process has the leader's
        // id now, the group is someone else's.
        var leaders = seen.filter { $0.group == $0.pid }
        if let session, session.group == session.pid { leaders.append(session) }
        var groupsSeenNow: [pid_t: TimeInterval] = [:]
        var endedLeaders: [ProcessTree.Entry] = []
        for leader in leaders {
            if isSame(leader) {
                groupsSeenNow[leader.pid] = lookedAt
                continue
            }
            guard alive[leader.pid] == nil, let lastSeen = groupsSeen[leader.pid] else { continue }
            let members = all.filter { $0.group == leader.pid }
            guard members.contains(where: { $0.startTime <= lastSeen }) else { continue }
            groupsSeenNow[leader.pid] = lookedAt
            endedLeaders.append(leader)
            for member in members {
                found[member.pid] = member
                for child in ProcessTree.descendants(of: member.pid, in: all) { found[child.pid] = child }
            }
        }
        let entries = found.values.sorted { $0.pid < $1.pid }
        guard !entries.isEmpty else { return Found(entries: [], processes: [], groupsSeen: groupsSeenNow) }
        guard let figures = figures(of: entries.map(\.pid)) else {
            let processes = entries.map { TaskProcess(pid: $0.pid, command: "", cpuPercent: 0, memoryBytes: 0, isSession: $0.pid == sessionPID) }
            return Found(
                entries: entries, processes: processes, problem: "How much each one uses could not be read.", remembered: entries + endedLeaders,
                groupsSeen: groupsSeenNow)
        }
        // A process that ended between the two looks is left out.
        let processes = entries.compactMap { entry -> TaskProcess? in
            guard var process = figures[entry.pid] else { return nil }
            process.isSession = entry.pid == sessionPID
            return process
        }
        .sorted { ($0.isSession ? 0 : 1, $0.pid) < ($1.isSession ? 0 : 1, $1.pid) }
        let shown = Set(processes.map(\.pid))
        let kept = entries.filter { shown.contains($0.pid) }
        return Found(entries: kept, processes: processes, remembered: kept + endedLeaders, groupsSeen: groupsSeenNow)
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
        let out = Spawning.pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try Spawning.run(process) } catch { return nil }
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
            let command = parts.count > 3 ? redacted(String(parts[3])) : ""
            result[pid] = TaskProcess(pid: pid, command: command, cpuPercent: cpu, memoryBytes: kilobytes * 1024)
        }
        return result
    }

    // MARK: - What the King is shown of a command

    /// What is shown in place of a secret.
    static let hidden = "•••"

    /// A command as the King is shown it: the program by its name, a home
    /// folder as `~`, and what looks like a secret hidden. Hidden are a value
    /// given to a flag or a setting named for a token, key, password, secret
    /// or sign-in; what follows a header such as `Authorization:` or the
    /// word `Bearer`; a password in a link; and a word shaped like a token.
    /// `ps` gives the arguments joined by spaces, so words are taken one at
    /// a time.
    static func redacted(_ command: String) -> String {
        var words = command.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard let program = words.first, !program.isEmpty else { return command }
        if program.contains("/"), let name = program.split(separator: "/").last { words[0] = String(name) }
        var hideNext = false
        for index in words.indices.dropFirst() {
            var word = words[index]
            guard !word.isEmpty else { continue }
            let lower = word.lowercased()
            let isScheme = ["bearer", "basic", "token"].contains(lower)
            if hideNext {
                // `Authorization: Bearer <token>`: the scheme may show, what follows it may not.
                if !isScheme {
                    words[index] = hidden
                    hideNext = false
                }
                continue
            }
            word = homeHidden(word)
            if let equals = word.firstIndex(of: "="), equals != word.startIndex, isSecretName(String(word[..<equals])) {
                word = String(word[...equals]) + hidden
            } else if isScheme || ((word.hasPrefix("-") || word.hasSuffix(":")) && isSecretName(word)) {
                hideNext = true
            } else if looksLikeAToken(word) {
                word = hidden
            }
            if let login = word.range(of: #"://[^/@\s]+@"#, options: .regularExpression) {
                word.replaceSubrange(login, with: "://\(hidden)@")
            }
            words[index] = word
        }
        return words.joined(separator: " ")
    }

    /// Whether a flag, setting or header is named for a secret: `--token`,
    /// `API_KEY`, `X-Api-Key:`, `--password`, `Authorization:`.
    static func isSecretName(_ name: String) -> Bool {
        let parts = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-:\"'"))
            .split(whereSeparator: { "-_.".contains($0) }).map(String.init)
        let secret: Set = ["token", "secret", "password", "passwd", "apikey", "auth", "authorization", "credential", "credentials", "cookie"]
        return parts.contains { secret.contains($0) || $0.hasSuffix("token") || $0.hasSuffix("secret") } || parts.last == "key"
    }

    /// Whether a word is shaped like a token: a known token's start, or a
    /// long run of letters and digits with no path in it.
    static func looksLikeAToken(_ word: String) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let starts = ["sk-", "ghp_", "gho_", "ghs_", "ghu_", "github_pat_", "xoxb-", "xoxp-", "glpat-", "AKIA"]
        if bare.count >= 16, starts.contains(where: { bare.hasPrefix($0) }) { return true }
        guard bare.count >= 32, !bare.contains("/") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.+="))
        return bare.unicodeScalars.allSatisfy { allowed.contains($0) } && bare.contains(where: \.isNumber) && bare.contains(where: \.isLetter)
    }

    /// `/Users/<name>` and `/home/<name>` as `~`.
    static func homeHidden(_ word: String) -> String {
        word.replacingOccurrences(of: #"/(Users|home)/[^/\s"']+"#, with: "~", options: .regularExpression)
    }
}

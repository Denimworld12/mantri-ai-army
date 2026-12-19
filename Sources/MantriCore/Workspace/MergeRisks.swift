import CourtContract
import Foundation

/// What could go wrong once held work is merged, named in plain words for
/// its Merge card, weightiest first.
///
/// Most is read from the files the work changes, by their names alone: the
/// court reads no file to find a risk. The rest is the member's own: what it
/// said it checked and did not, and any line `Risks: …` it ended its report
/// with, each item with low, medium or high before it and why after a dash.
/// Reading by names is a guess both ways, so each risk says which files made
/// it, and the King can read them on the same card.
enum MergeRisks {
    /// More lines than this, added and removed, make a change large.
    static let largeChange = 500

    static func read(files: [ChangedFile], notes: MergeNotes, member: String) -> [MergeRisk] {
        let kept = files.filter { !$0.deleted }
        var risks: [MergeRisk] = []
        func add(_ name: String, _ level: MergeRisk.Level, _ paths: [String], _ why: (String) -> String) {
            guard !paths.isEmpty else { return }
            risks.append(MergeRisk(name: name, reason: why(Self.listed(paths)), level: level))
        }

        add("May hold a secret", .high, kept.map(\.path).filter(Self.looksSecret)) {
            "It adds or changes \($0), a kind of file that often holds passwords or keys; once merged, it stays in the history."
        }
        add("Changes stored data", .high, kept.map(\.path).filter(Self.shapesStoredData)) {
            "It changes \($0), which shapes data already kept, so what is stored may be read or written differently."
        }
        add("Changes a public interface", .medium, kept.map(\.path).filter(Self.isInterface)) {
            "It changes \($0), which other code or programs may rely on as it was."
        }
        let deleted = files.filter(\.deleted).map(\.path)
        add("Deletes files", .medium, deleted) {
            "It deletes \($0); anything that still uses \(deleted.count == 1 ? "it" : "them") breaks."
        }
        add("Changes what the project depends on", .medium, kept.map(\.path).filter(Self.namesDependencies)) {
            "It changes \($0), so the project may build with other versions of the code it uses."
        }
        if let untested = untested(kept, notes: notes, member: member) { risks.append(untested) }
        let lines = files.reduce(0) { $0 + ($1.added ?? 0) + ($1.removed ?? 0) }
        if lines > largeChange {
            risks.append(MergeRisk(
                name: "A large change", reason: "It changes \(lines) lines across \(files.count == 1 ? "1 file" : "\(files.count) files"), more than a quick read can weigh.",
                level: .medium))
        }
        // Read first, so a none-answer with a weight or a reason ("low: none", "None - docs only") is still none.
        risks += notes.risks.map { Self.named(by: member, $0) }.filter { !Self.saysNone($0.name) }
        // Weightiest first; of the same weight, in the order read.
        return risks.enumerated().sorted { ($0.element.level, $1.offset) > ($1.element.level, $0.offset) }.map(\.element)
    }

    /// Code changed with no test changed beside it, weighed by what the
    /// member said of its tests. `nil` when no code changed, or a test did.
    private static func untested(_ files: [ChangedFile], notes: MergeNotes, member: String) -> MergeRisk? {
        let code = files.map(\.path).filter { isCode($0) && !isTest($0) && !namesDependencies($0) }
        guard !code.isEmpty, !files.contains(where: { isTest($0.path) }) else { return nil }
        let changed = "It changes \(code.count == 1 ? "code" : "\(code.count) code files") (\(listed(code))) and adds or changes no test"
        if let skipped = notes.notChecked.first(where: mentionsTests) {
            return MergeRisk(name: "No test written for it", reason: "\(changed), and \(member) did not check: \(skipped).", level: .high)
        }
        if let ran = notes.checked.first(where: mentionsTests) {
            return MergeRisk(name: "No test written for it", reason: "\(changed); \(member) checked: \(ran).", level: .low)
        }
        return MergeRisk(name: "No test written for it", reason: "\(changed).", level: .medium)
    }

    /// A risk the member named: `high: what — why`, its weight and why both optional.
    static func named(by member: String, _ item: String) -> MergeRisk {
        var text = Substring(item.trimmingCharacters(in: .whitespaces))
        var level = MergeRisk.Level.medium
        for candidate in [MergeRisk.Level.high, .medium, .low] {
            let word = candidate.rawValue
            let bare = text.hasPrefix("(") ? text.dropFirst() : text
            guard bare.lowercased().hasPrefix(word) else { continue }
            let after = bare.dropFirst(word.count)
            // A dash marks a weight only with a space after it: "Medium-sized tables" names no weight.
            guard let mark = after.first, ":) ".contains(mark) || ("-–—".contains(mark) && after.dropFirst().first == " ") else { continue }
            level = candidate
            text = after.drop { ":)-–— ".contains($0) }
            break
        }
        let what: Substring
        var why: Substring?
        if let dash = [" — ", " – ", " - ", " because "].compactMap({ text.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            what = text[..<dash.lowerBound]
            why = text[dash.upperBound...]
        } else {
            what = text
        }
        let name = what.trimmingCharacters(in: .whitespaces)
        let reason = why.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        return MergeRisk(
            name: name.prefix(1).uppercased() + name.dropFirst(),
            reason: reason.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "\(member) named it, with no reason given.",
            level: level, byMember: true)
    }

    /// Up to two paths, and how many more.
    static func listed(_ paths: [String]) -> String {
        switch paths.count {
        case 1: paths[0]
        case 2: "\(paths[0]) and \(paths[1])"
        default: "\(paths[0]), \(paths[1]) and \(paths.count - 2) more"
        }
    }

    // MARK: - Reading by names

    private static func parts(_ path: String) -> (folders: [String], name: String, stem: String, ext: String) {
        let pieces = path.split(separator: "/").map(String.init)
        let name = pieces.last ?? path
        let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 }
        let stem = dot.map { String(name[..<$0]) } ?? name
        let ext = dot.map { String(name[name.index(after: $0)...]).lowercased() } ?? ""
        return (Array(pieces.dropLast()), name, stem, ext)
    }

    /// Migrations, schemas and SQL: what decides how kept data looks.
    static func shapesStoredData(_ path: String) -> Bool {
        let (folders, _, stem, ext) = parts(path)
        let lowered = folders.map { $0.lowercased() }
        return ["sql", "prisma"].contains(ext) || (stem.lowercased() == "schema" && ext == "rb")
            || lowered.contains { $0.contains("migration") || $0 == "migrate" || $0.hasSuffix(".xcdatamodeld") }
            || stem.lowercased().contains("migration")
    }

    /// Interface descriptions, and code kept under a folder named for an API
    /// or for headers others include. (`public/` is left out: on the web it
    /// holds what a site serves, not an interface.)
    static func isInterface(_ path: String) -> Bool {
        let (folders, name, stem, ext) = parts(path)
        let lowered = folders.map { $0.lowercased() }
        return ["proto", "graphql", "gql", "thrift", "avsc"].contains(ext) || name.lowercased().hasSuffix(".d.ts")
            || ["openapi", "swagger"].contains { stem.lowercased().hasPrefix($0) }
            || (isCode(path) && lowered.contains { ["api", "apis", "include"].contains($0) })
    }

    /// Files of the kinds that hold passwords and keys: `.env`, keys and
    /// certificates, SSH keys, credentials and secrets files. Examples and
    /// templates of them, and public keys, do not. Only names are read, so a
    /// secret pasted into an ordinary file is not seen.
    static func looksSecret(_ path: String) -> Bool {
        let (_, name, stem, ext) = parts(path)
        let lowered = name.lowercased()
        let sample = ["example", "sample", "template", "dist"].contains { lowered.hasSuffix(".\($0)") }
        guard !sample, ext != "pub" else { return false }
        return lowered == ".env" || lowered.hasPrefix(".env.") || [".netrc", ".pgpass", ".npmrc", ".pypirc"].contains(lowered)
            || ["pem", "key", "p12", "pfx", "keystore", "jks"].contains(ext)
            || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains { lowered.hasPrefix($0) }
            // A code file named so (Auth/credentials.swift) is code about them, not where they are kept.
            || (!isCode(path) && ["credentials", "secrets", "secret"].contains(stem.lowercased().split { !$0.isLetter }.first.map(String.init) ?? ""))
    }

    /// The files a project names what it is built with in.
    static func namesDependencies(_ path: String) -> Bool {
        let name = parts(path).name
        return [
            "Package.swift", "Package.resolved", "package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml",
            "Cargo.toml", "Cargo.lock", "go.mod", "go.sum", "Gemfile", "Gemfile.lock", "pyproject.toml", "poetry.lock",
            "Pipfile", "Pipfile.lock", "Podfile", "Podfile.lock", "build.gradle", "build.gradle.kts", "pom.xml", "composer.json",
        ].contains(name) || (name.hasPrefix("requirements") && name.hasSuffix(".txt"))
    }

    private static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "c", "cc", "cpp", "h", "hpp", "js", "jsx", "mjs", "cjs", "ts", "tsx", "py", "rb", "go", "rs",
        "java", "kt", "kts", "scala", "cs", "php", "ex", "exs", "erl", "hs", "lua", "dart", "sh", "vue", "svelte",
    ]

    static func isCode(_ path: String) -> Bool {
        codeExtensions.contains(parts(path).ext)
    }

    /// A test by its folder (`tests/`, `spec/`, `FooTests/`) or its name
    /// (`FooTests.swift`, `foo_test.go`, `foo.test.ts`, `test_foo.py`).
    static func isTest(_ path: String) -> Bool {
        let (folders, _, stem, _) = parts(path)
        let lowered = stem.lowercased()
        return folders.contains { ["test", "tests", "spec", "specs", "__tests__"].contains($0.lowercased()) || $0.hasSuffix("Tests") }
            || ["Test", "Tests", "Spec"].contains { stem.hasSuffix($0) }
            || ["_test", "-test", ".test", "_tests", "_spec", "-spec", ".spec"].contains { lowered.hasSuffix($0) }
            || lowered.hasPrefix("test_")
    }

    /// Whether it speaks of tests: a word that starts with "test", so "the latest build" does not.
    private static func mentionsTests(_ said: String) -> Bool {
        said.lowercased().split { !$0.isLetter }.contains { $0.hasPrefix("test") }
    }

    /// Whether what a member named is its answer that there is none, in the
    /// words members use for it: "None", "None identified", "None at all",
    /// "None (docs only)", "Nothing notable", "N/A", "No known risks", "Not
    /// that I know of". It is read on a risk's name, once its weight and the
    /// reason after a dash are taken off. A risk that only starts like one
    /// ("None of the old links work", "No tests cover the risky path") is
    /// still one.
    static func saysNone(_ name: String) -> Bool {
        var text = name.lowercased().trimmingCharacters(in: .whitespaces)
        // "None (docs only)": what is said aside in brackets at the end.
        if text.hasSuffix(")"), let open = text.lastIndex(of: "(") { text = String(text[..<open]) }
        let bare = text.trimmingCharacters(in: CharacterSet.letters.inverted)
        let words = bare.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet.letters.inverted) }
        guard let first = words.first else { return true }
        if ["not that i know of", "not that i can see", "not that i am aware of"].contains(words.joined(separator: " ")) { return true }
        let after: Set<String> = [
            "known", "identified", "expected", "notable", "significant", "found", "seen", "major", "obvious", "foreseen",
            "that", "to", "i", "really", "in", "beyond", "worth", "particular", "special",
        ]
        if ["none", "nothing", "n/a", "na", "nil"].contains(first) {
            return words.count == 1 || after.contains(words[1]) || [["of", "note"], ["at", "all"]].contains { words.dropFirst().starts(with: $0) }
        }
        // "No known risks", "no risk to speak of": "no" and the word "risk" or "risks" in a few words.
        return first == "no" && words.contains { $0 == "risk" || $0 == "risks" } && words.count <= 6
    }
}

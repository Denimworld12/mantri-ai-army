import CourtContract
import Foundation

/// Finds a working folder's own rules: the instruction files at its top and
/// the skills kept in it, as the tools the court runs on would find them by
/// themselves if the court let them (see `FolderRules`).
///
/// Only what is inside the folder is read. A rules file that is a link is
/// followed only to a file inside the folder; one that leads out of it, or
/// is not text, is left out.
struct FolderRulesReader {
    /// The rules files looked for, in the order a task is given them.
    static let fileNames = ["AGENTS.md", "CLAUDE.md", ".github/copilot-instructions.md"]
    /// The folders skills are kept in, each skill a folder with a `SKILL.md`.
    static let skillFolders = [".claude/skills", ".agents/skills"]
    /// How much of one file is read at most. A longer one is cut, and says so.
    static let readLimit = 256 * 1024

    /// A rules file as found, with as much of its words as a task is given.
    struct Found: Equatable {
        var file: RulesFile
        var text: String
    }

    var folder: URL

    /// Every rules file found. One whose words are the same as one found
    /// before it, such as a `CLAUDE.md` that is a link to `AGENTS.md`, or one
    /// that only points at files found already (`@AGENTS.md`), is left out.
    func files() -> [Found] {
        var found: [Found] = []
        for name in Self.fileNames {
            guard let (text, characters, isCut) = read(name) else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || found.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
                continue
            }
            let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            let onlyPointsBack = lines.allSatisfy { line in
                line.hasPrefix("@") && found.contains { $0.file.path == String(line.dropFirst()) }
            }
            if onlyPointsBack { continue }
            found.append(Found(file: RulesFile(path: name, characters: characters, isCut: isCut, text: text), text: text))
        }
        return found
    }

    /// Every skill found, by name; the first of a name wins.
    func skills() -> [FolderSkill] {
        var found: [FolderSkill] = []
        let manager = FileManager.default
        for place in Self.skillFolders {
            let top = folder.appendingPathComponent(place)
            guard let names = try? manager.contentsOfDirectory(atPath: top.path) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") {
                let path = "\(place)/\(name)/SKILL.md"
                guard let (text, _, _) = read(path, limit: 16 * 1024) else { continue }
                let about = Self.frontMatter(of: text)
                let skillName = about["name"].flatMap { $0.isEmpty ? nil : $0 } ?? name
                guard !found.contains(where: { $0.name == skillName }) else { continue }
                found.append(FolderSkill(name: skillName, summary: about["description"] ?? "", path: path))
            }
        }
        return Array(found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(FolderRulesLimits.skills))
    }

    /// The rules as the King sees them: what was found, and whether tasks are given them.
    func rules(given: Bool, isDecided: Bool, at date: Date) -> FolderRules {
        FolderRules(files: files().map(\.file), skills: skills(), given: given, isDecided: isDecided, checkedAt: date)
    }

    /// The `key: value` lines between a leading pair of `---` lines.
    static func frontMatter(of text: String) -> [String: String] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return [:] }
        var values: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            if values[key] == nil { values[key] = value }
        }
        return values
    }

    /// The words of a file inside the folder, up to `FolderRulesLimits.fileLength` characters,
    /// with how many it has (for a file longer than `limit`, reckoned from what was read) and whether they were cut. `nil` when it is not
    /// there, is not a plain file inside the folder, or is not text.
    private func read(_ relativePath: String, limit: Int = FolderRulesReader.readLimit) -> (String, Int, Bool)? {
        let url = folder.appendingPathComponent(relativePath)
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let top = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.hasPrefix(top.hasSuffix("/") ? top : top + "/") else { return nil }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
            attributes[.type] as? FileAttributeType == .typeRegular,
            let handle = FileHandle(forReadingAtPath: resolved)
        else { return nil }
        defer { try? handle.close() }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard let data = try? handle.read(upToCount: limit) else { return nil }
        // A cut may fall inside a letter: the broken end is dropped.
        var text: String?
        var decodedBytes = 0
        for drop in 0...3 where data.count >= drop {
            if let decoded = String(data: data.dropLast(drop), encoding: .utf8) {
                text = decoded
                decodedBytes = data.count - drop
                break
            }
            if size <= limit { break }
        }
        guard let text, !text.contains("\u{0}") else { return nil }
        var characters = text.count
        if size > limit, decodedBytes > 0 {
            // `size` is in bytes: a file cut short is reckoned at the letters per byte of what was read.
            let estimate = Double(text.count) * Double(size) / Double(decodedBytes)
            characters = max(text.count, Int(estimate.rounded()))
        }
        let given = String(text.prefix(FolderRulesLimits.fileLength))
        return (given, characters, characters > given.count)
    }
}

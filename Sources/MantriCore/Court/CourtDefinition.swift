import CourtContract
import Foundation

/// The court as written in `court.json` and its prompt files.
///
/// Personas are words in text files, not code: changing what a persona says
/// or may do is an edit to `Court/Resources`.
struct CourtDefinition: Sendable {
    /// What a persona may do with tools of the model runtime's own, named
    /// the same for every tool. Each backend turns these into its own tools.
    enum Ability: String, Sendable, Codable, CaseIterable {
        /// Read a file.
        case read
        /// Find files and search inside them.
        case search
        /// Change files.
        case edit
        /// Run commands.
        case shell
        /// Search and read the web.
        case web

        /// Abilities that change what is on disk.
        static let changesFiles: Set<Ability> = [.edit, .shell]
    }

    /// How capable a model a persona needs. Each backend maps it to one of its models.
    enum ModelTier: String, Sendable, Codable {
        case strong, fast
    }

    struct Persona: Sendable {
        var info: PersonaInfo
        /// How capable a model the persona runs on. `nil` for services.
        var tier: ModelTier?
        /// An exact model for one backend, in place of the tier's.
        var models: [BackendID: String] = [:]
        /// The persona's instructions. `nil` for services.
        var prompt: String?
        /// One line telling MANTRI what the persona is for.
        var summary: String?
        /// What the persona may do with the model runtime's own tools (read
        /// a file, run a command, ...). Empty for services and for MANTRI.
        var abilities: [Ability]
        /// The court's tools the persona is offered. Empty for services.
        var courtTools: [CourtTool] = []
        /// The persona changes files, so each of its tasks works in its own
        /// copy of the working folder instead of the folder itself.
        var worksInOwnCopy = false

        /// The persona can change what is on disk, by editing or by commands.
        var changesFiles: Bool { abilities.contains { Ability.changesFiles.contains($0) } }
    }

    var personas: [Persona]

    var infos: [PersonaInfo] { personas.map(\.info) }

    func persona(_ id: PersonaID) -> Persona? {
        personas.first { $0.info.id == id }
    }

    /// The orchestrator: the one persona the King talks to.
    var orchestrator: Persona {
        // `load` guarantees exactly one.
        personas.first { $0.info.kind == .orchestrator }!
    }

    /// Personas the orchestrator can delegate to.
    var agents: [Persona] {
        personas.filter { $0.info.kind == .agent }
    }

    /// The persona a delegation to `agentType` belongs to, if it is a court member.
    func agent(named agentType: String) -> PersonaID? {
        agents.first { $0.info.id.rawValue == agentType.lowercased() }?.info.id
    }
}

enum CourtDefinitionError: Error, CustomStringConvertible {
    case missingFile(String)
    case invalid(String)

    var description: String {
        switch self {
        case .missingFile(let name): "The court file \(name) is missing from the app."
        case .invalid(let why): "The court definition is not valid: \(why)"
        }
    }
}

extension CourtDefinition {
    private struct File: Decodable {
        struct Entry: Decodable {
            var id: PersonaID
            var name: String
            var title: String
            var kind: PersonaKind
            var tier: ModelTier?
            var models: [String: String]?
            var promptFile: String?
            var summary: String?
            var abilities: [Ability]?
            var courtTools: [CourtTool]?
            var worksInOwnCopy: Bool?
        }
        var version: Int
        var personas: [Entry]
    }

    /// Reads `court.json` and the prompt files it names from `directory`.
    static func load(from directory: URL) throws -> CourtDefinition {
        let courtURL = directory.appendingPathComponent("court.json")
        guard let data = try? Data(contentsOf: courtURL) else {
            throw CourtDefinitionError.missingFile("court.json")
        }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            throw CourtDefinitionError.invalid("court.json could not be read (\(error))")
        }
        guard file.version == 3 else {
            throw CourtDefinitionError.invalid("court.json is version \(file.version); this app reads version 3")
        }

        var personas: [Persona] = []
        for entry in file.personas {
            var prompt: String?
            if entry.kind != .service {
                guard let promptFile = entry.promptFile else {
                    throw CourtDefinitionError.invalid("\(entry.name) has no promptFile")
                }
                guard
                    let text = try? String(contentsOf: directory.appendingPathComponent(promptFile), encoding: .utf8)
                else {
                    throw CourtDefinitionError.missingFile(promptFile)
                }
                prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard entry.tier != nil else {
                    throw CourtDefinitionError.invalid("\(entry.name) has no model tier")
                }
                let courtTools = entry.courtTools ?? []
                guard !(entry.abilities ?? []).isEmpty || !courtTools.isEmpty else {
                    throw CourtDefinitionError.invalid("\(entry.name) has no tools")
                }
                // Without these the persona could never give out work, or never hand it back.
                if entry.kind == .orchestrator, !courtTools.contains(.delegate) {
                    throw CourtDefinitionError.invalid("\(entry.name) must be offered the delegate tool")
                }
                if entry.kind == .agent, !courtTools.contains(.report) {
                    throw CourtDefinitionError.invalid("\(entry.name) must be offered the report tool")
                }
            }
            personas.append(
                Persona(
                    info: PersonaInfo(id: entry.id, name: entry.name, title: entry.title, kind: entry.kind),
                    tier: entry.tier,
                    models: Dictionary(uniqueKeysWithValues: (entry.models ?? [:]).map { (BackendID($0.key), $0.value) }),
                    prompt: prompt,
                    summary: entry.summary,
                    abilities: entry.abilities ?? [],
                    courtTools: entry.kind == .service ? [] : entry.courtTools ?? [],
                    worksInOwnCopy: entry.worksInOwnCopy ?? false
                )
            )
        }

        let ids = personas.map(\.info.id)
        guard Set(ids).count == ids.count else {
            throw CourtDefinitionError.invalid("a persona is listed twice")
        }
        guard Set(ids) == Set(PersonaID.allCases) else {
            throw CourtDefinitionError.invalid("all five personas must be present")
        }
        guard personas.filter({ $0.info.kind == .orchestrator }).count == 1 else {
            throw CourtDefinitionError.invalid("exactly one persona must be the orchestrator")
        }
        return CourtDefinition(personas: personas)
    }

    /// The court files shipped with the app.
    ///
    /// Inside the `.app` they sit in `Contents/Resources`; under `swift build`
    /// and `swift test` they come from the package's resource bundle.
    static func bundledDirectory() -> URL {
        let bundleName = "MantriAIArmy_MantriCore.bundle"
        if let inApp = Bundle.main.resourceURL?.appendingPathComponent(bundleName),
            let bundle = Bundle(url: inApp),
            let url = courtDirectory(in: bundle)
        {
            return url
        }
        return courtDirectory(in: .module)
            ?? Bundle.module.resourceURL!.appendingPathComponent("Resources")
    }

    /// The copied `Resources` folder inside a resource bundle, if the court
    /// file is there.
    ///
    /// The bundle's shape depends on the build system. One builds
    /// `Contents/Resources`, so the copied folder sits one level below
    /// `resourceURL`. The other builds a flat bundle, where Foundation takes
    /// the copied folder itself for the bundle's resource directory.
    private static func courtDirectory(in bundle: Bundle) -> URL? {
        guard let base = bundle.resourceURL else { return nil }
        return [base.appendingPathComponent("Resources"), base].first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("court.json").path)
        }
    }
}

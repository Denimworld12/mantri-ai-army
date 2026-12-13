import CourtContract
import Foundation

/// The court as written in `court.json` and its prompt files.
///
/// Personas are words in text files, not code: changing what a persona says
/// or may do is an edit to `Court/Resources`.
struct CourtDefinition: Sendable {
    struct Persona: Sendable {
        var info: PersonaInfo
        /// Model the persona runs on. `nil` for services.
        var model: String?
        /// The persona's instructions. `nil` for services.
        var prompt: String?
        /// One line telling MANTRI what the persona is for.
        var summary: String?
        /// The model runtime's own tools the persona may use (read a file,
        /// run a command, ...). Empty for services and for MANTRI.
        var tools: [String]
        /// The court's tools the persona is offered. Empty for services.
        var courtTools: [CourtTool] = []
        /// The persona changes files, so each of its tasks works in its own
        /// copy of the working folder instead of the folder itself.
        var worksInOwnCopy = false

        /// Every tool name a session running as this persona may be offered.
        /// Anything beyond these means the session is not confined as intended.
        ///
        /// A persona with tools of the runtime's own may also be offered
        /// Context Mode's search tool, and no other tool of Context Mode's:
        /// see `ContextMode`.
        var offeredToolNames: Set<String> {
            Set(
                tools.map { String($0.prefix { $0 != "(" }) } + courtTools.map(\.sessionName)
                    + (ContextMode.applies(to: self) ? [ContextMode.searchTool] : []))
        }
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
            var model: String?
            var promptFile: String?
            var summary: String?
            var tools: [String]?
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
                guard entry.model != nil else {
                    throw CourtDefinitionError.invalid("\(entry.name) has no model")
                }
                let courtTools = entry.courtTools ?? []
                guard !(entry.tools ?? []).isEmpty || !courtTools.isEmpty else {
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
                    model: entry.model,
                    prompt: prompt,
                    summary: entry.summary,
                    tools: entry.tools ?? [],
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

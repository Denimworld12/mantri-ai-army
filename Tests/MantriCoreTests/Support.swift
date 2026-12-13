import CourtContract
import Foundation
import Testing

@testable import MantriCore

enum TestSupport {
    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mantri-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // The canonical path, as `pwd -P` and `Workspace` report it.
        let canonical = try #require(realpath(url.path, nil))
        defer { free(canonical) }
        return URL(fileURLWithPath: String(cString: canonical))
    }

    static func court() throws -> CourtDefinition {
        try CourtDefinition.load(from: CourtDefinition.bundledDirectory())
    }

    static func fixture(_ name: String) throws -> [Data] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "jsonl"))
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n").map { Data($0.utf8) }
    }
}

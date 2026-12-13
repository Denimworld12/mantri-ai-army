import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Builds stand-ins for an installed Context Mode and for `node`.
private enum ContextModeFixture {
    @discardableResult
    static func install(at folder: URL, version: String = "2.2.18", name: String = "context-mode") throws -> URL {
        let manifest = folder.appendingPathComponent(".claude-plugin")
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
        try #"{"name":"\#(name)","version":"\#(version)"}"#
            .write(to: manifest.appendingPathComponent("plugin.json"), atomically: true, encoding: .utf8)
        for file in ["hook.mjs", "server.mjs", "cli.mjs"] {
            try "".write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// A folder holding a `node` that says it is `version`.
    static func node(_ version: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let node = folder.appendingPathComponent("node")
        try "#!/bin/sh\necho \(version)\n".write(to: node, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        return node
    }

    static let wired = ContextMode(
        folder: URL(fileURLWithPath: "/opt/context mode"), node: URL(fileURLWithPath: "/opt/it's/node"), version: "2.2.18")
}

@Suite struct ContextModeLocatorTests {
    /// Where it was found, what runs it, and its version.
    private static func summary(_ found: ContextMode) -> [String] {
        [found.folder.path, found.node.path, found.version]
    }

    @Test func theSettingIsOffAFolderOrLeftToTheApp() {
        #expect(ContextModeLocator.Choice(setting: nil) == .automatic)
        #expect(ContextModeLocator.Choice(setting: "  ") == .automatic)
        #expect(ContextModeLocator.Choice(setting: "off") == .off)
        #expect(ContextModeLocator.Choice(setting: "OFF") == .off)
        #expect(ContextModeLocator.Choice(setting: "/opt/context-mode") == .folder("/opt/context-mode"))
    }

    @Test func versionsAreReadAndCompared() {
        #expect(ContextMode.numbers(of: "v24.15.0\n") == [24, 15, 0])
        #expect(ContextMode.numbers(of: "2.2.18-next.3") == [2, 2, 18])
        #expect(ContextMode.numbers(of: "latest") == nil)
        #expect(ContextMode.version([24, 15, 0], isAtLeast: [24, 15, 0]))
        #expect(ContextMode.version([26, 1], isAtLeast: [24, 15, 0]))
        #expect(!ContextMode.version([24, 14, 9], isAtLeast: [24, 15, 0]))
        #expect(!ContextMode.version([24], isAtLeast: [24, 15, 0]))
    }

    @Test func itFindsTheNewestCopyInstalledAsAClaudeCodePlugin() async throws {
        let home = try TestSupport.temporaryFolder()
        let cache = home.appendingPathComponent(".claude/plugins/cache/context-mode/context-mode")
        try ContextModeFixture.install(at: cache.appendingPathComponent("2.2.9"), version: "2.2.9")
        let newest = try ContextModeFixture.install(at: cache.appendingPathComponent("2.10.0"), version: "2.10.0")
        let node = try ContextModeFixture.node("v24.15.0", in: home.appendingPathComponent("bin"))

        let found = await ContextModeLocator(homeDirectory: home).locate(searchPath: "/nowhere:\(node.deletingLastPathComponent().path)")
        #expect(found.map(Self.summary) == [newest.path, node.path, "2.10.0"])
    }

    @Test func itFindsACopyInstalledWithNpmThroughItsCommand() async throws {
        let home = try TestSupport.temporaryFolder()
        let package = try ContextModeFixture.install(at: home.appendingPathComponent("lib/node_modules/context-mode"))
        let bin = home.appendingPathComponent("bin")
        let node = try ContextModeFixture.node("v26.8.1", in: bin)
        try FileManager.default.createSymbolicLink(
            at: bin.appendingPathComponent("context-mode"), withDestinationURL: package.appendingPathComponent("cli.mjs"))

        let found = await ContextModeLocator(homeDirectory: home).locate(searchPath: bin.path)
        // Following the link gives the package's folder, by whichever of its names the system prefers.
        #expect(found?.folder.resolvingSymlinksInPath().path == package.resolvingSymlinksInPath().path)
        #expect(found?.node.path == node.path)
        #expect(found?.version == "2.2.18")
    }

    @Test func aCopyTheWiringDoesNotFitIsNotUsed() throws {
        let home = try TestSupport.temporaryFolder()
        for (index, (version, name)) in [("1.9.0", "context-mode"), ("2.1.9", "context-mode"), ("3.0.0", "context-mode"), ("2.2.18", "other")]
            .enumerated()
        {
            let folder = try ContextModeFixture.install(
                at: home.appendingPathComponent("copy-\(index)"), version: version, name: name)
            #expect(ContextModeLocator.version(in: folder) == nil)
            #expect(ContextModeLocator(choice: .folder(folder.path), homeDirectory: home).install(pathFolders: []) == nil)
        }
        // A folder that only looks like one: the programs are missing.
        let empty = home.appendingPathComponent("empty")
        try ContextModeFixture.install(at: empty)
        try FileManager.default.removeItem(at: empty.appendingPathComponent("server.mjs"))
        #expect(ContextModeLocator.version(in: empty) == nil)
    }

    @Test func offFindsNothingAndANamedFolderIsTheOnlyPlaceLooked() async throws {
        let home = try TestSupport.temporaryFolder()
        let cache = home.appendingPathComponent(".claude/plugins/cache/context-mode/context-mode/2.2.18")
        try ContextModeFixture.install(at: cache)
        let node = try ContextModeFixture.node("v24.15.0", in: home.appendingPathComponent("bin"))
        let path = node.deletingLastPathComponent().path

        #expect(await ContextModeLocator(choice: .off, homeDirectory: home).locate(searchPath: path) == nil)
        let missing = home.appendingPathComponent("not-there").path
        #expect(await ContextModeLocator(choice: .folder(missing), homeDirectory: home).locate(searchPath: path) == nil)
        let named = try ContextModeFixture.install(at: home.appendingPathComponent("mine"), version: "2.3.0")
        let found = await ContextModeLocator(choice: .folder(named.path), homeDirectory: home).locate(searchPath: path)
        #expect(found.map(Self.summary) == [named.path, node.path, "2.3.0"])
    }

    @Test func aNodeThatIsTooOldIsPassedOverAndWithoutOneNothingIsUsed() async throws {
        let home = try TestSupport.temporaryFolder()
        let install = try ContextModeFixture.install(at: home.appendingPathComponent("mine"))
        let old = try ContextModeFixture.node("v22.11.0", in: home.appendingPathComponent("old"))
        let new = try ContextModeFixture.node("v24.15.0", in: home.appendingPathComponent("new"))
        let locator = ContextModeLocator(choice: .folder(install.path), homeDirectory: home)

        #expect(await locator.locate(searchPath: old.deletingLastPathComponent().path) == nil)
        let both = "\(old.deletingLastPathComponent().path):\(new.deletingLastPathComponent().path)"
        #expect(await locator.locate(searchPath: both)?.node.path == new.path)
    }
}

// The Mac's sandbox only: there is no sandbox-exec on Linux.
#if os(macOS)
import Darwin
import Foundation
import Testing

/// Issue #70: SENAPATI cannot run `swift build` or `swift test`.
///
/// These tests pin down why, using a stand-in for the sandbox SENAPATI's
/// commands run in. Claude Code's sandbox lets a command write only in its
/// folder and in its own temporary folder (`TMPDIR`). Everything else stays
/// as it is here, so the stand-in refuses every other write.
///
/// What they show:
///
/// - SwiftPM starts a sandbox of its own, which macOS refuses inside another.
///   `--disable-sandbox` gets past that, and no environment variable does.
/// - Even then, a sandboxed program that saves a file "atomically" first
///   writes it in the Mac's per-user temporary folder
///   (`getconf DARWIN_USER_TEMP_DIR`, under `/private/var/folders`). Setting
///   `TMPDIR` does not change that folder, and SwiftPM's build engine also
///   writes its own temporary files straight into it. So the build manifest
///   under `.build` cannot be written, and the build stops.
/// - Granting that one folder is enough. `swift build --disable-sandbox` and
///   `swift test --disable-sandbox` then pass, with the network still unused.
///
/// They build a small package three times, so they only run when asked for:
///
///     MANTRI_SWIFT_SANDBOX_CHECK=1 swift test --filter SwiftBuildInSandboxTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MANTRI_SWIFT_SANDBOX_CHECK"] == "1"), .serialized, .removesItsFolders)
struct SwiftBuildInSandboxTests {
    private let package: URL
    private let ownTemporary: URL

    init() throws {
        let root = try TestSupport.temporaryFolder()
        package = root.appendingPathComponent("package")
        ownTemporary = root.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: ownTemporary, withIntermediateDirectories: true)
        try Self.write(
            """
            // swift-tools-version:6.0
            import PackageDescription

            let package = Package(
                name: "Tiny",
                targets: [.target(name: "Tiny"), .testTarget(name: "TinyTests", dependencies: ["Tiny"])]
            )
            """, to: "Package.swift", in: package)
        try Self.write("public func double(_ x: Int) -> Int { x * 2 }\n", to: "Sources/Tiny/Tiny.swift", in: package)
        try Self.write(
            """
            import Testing
            @testable import Tiny

            @Test func doubles() { #expect(double(2) == 4) }
            """, to: "Tests/TinyTests/TinyTests.swift", in: package)
    }

    private static func write(_ text: String, to name: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The Mac's per-user temporary folder, as macOS reports it, with links resolved.
    static func perUserTemporaryFolder() throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        try #require(length > 0 && length <= buffer.count)
        let path = String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let canonical = try #require(realpath(path, nil))
        defer { free(canonical) }
        return String(cString: canonical)
    }

    /// SENAPATI's write limits: its folder, its own temporary folder, and
    /// `alsoWritable`. Everything else is left as it is here.
    private func profile(alsoWritable: [String] = []) -> String {
        let writable = [package.path, ownTemporary.path] + alsoWritable
        let paths = writable.map { #"(subpath "\#($0)")"# }.joined(separator: " ")
        return """
            (version 1)
            (allow default)
            (deny file-write*)
            (allow file-write* (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper") (subpath "/dev/fd") \(paths))
            """
    }

    /// Runs a shell command in the package, inside the stand-in sandbox.
    private func runSandboxed(_ command: String, alsoWritable: [String] = []) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", profile(alsoWritable: alsoWritable), "/bin/sh", "-c", command]
        process.currentDirectoryURL = package
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = ownTemporary.path + "/"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// The stand-in cannot be applied from inside another sandbox, such as a SENAPATI task.
    private func requireStandIn() throws {
        let probe = try runSandboxed("true")
        try #require(probe.status == 0, "sandbox-exec cannot be used here: \(probe.output)")
    }

    @Test func swiftPMsOwnSandboxIsRefusedInsideAnother() throws {
        try requireStandIn()
        let build = try runSandboxed("swift build --jobs 4")
        #expect(build.status != 0)
        #expect(build.output.contains("sandbox_apply: Operation not permitted"), "\(build.output)")
    }

    @Test func withoutItsSandboxTheBuildStillCannotWriteItsManifest() throws {
        try requireStandIn()
        let build = try runSandboxed("swift build --disable-sandbox --jobs 4")
        #expect(build.status != 0)
        #expect(build.output.contains("manifest"), "\(build.output)")
        #expect(build.output.contains("Operation not permitted"), "\(build.output)")
    }

    @Test func buildAndTestPassOnceThePerUserTemporaryFolderIsWritable() throws {
        try requireStandIn()
        let temporary = try Self.perUserTemporaryFolder()
        let build = try runSandboxed("swift build --disable-sandbox --jobs 4", alsoWritable: [temporary])
        #expect(build.status == 0, "\(build.output)")
        let test = try runSandboxed("swift test --disable-sandbox --jobs 4", alsoWritable: [temporary])
        #expect(test.status == 0, "\(test.output)")
    }
}
#endif

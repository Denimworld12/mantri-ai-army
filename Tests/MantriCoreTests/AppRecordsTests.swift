import Foundation
import Testing

@testable import MantriCore

/// A debug build, the tests and `mantri-court` among them, never opens the
/// installed app's records. Each test stands a temporary folder in for them,
/// so that not even a broken guard can reach the real ones.
@Suite(.removesItsFolders) struct AppRecordsTests {
    /// Stands in for `~/Library/Application Support/MANTRI AI Army`.
    let appRecords: URL

    init() throws {
        appRecords = try TestSupport.temporaryFolder().appendingPathComponent("Application Support/MANTRI AI Army")
    }

    private func refuses(_ url: URL, environment: [String: String] = [:], isGuarded: Bool = true) -> Bool {
        AppRecords.$folderForTests.withValue(appRecords) {
            do {
                try AppRecords.guardAgainstOpening(url, environment: environment, isGuarded: isGuarded)
                return false
            } catch {
                return error as? AppRecords.Refused == AppRecords.Refused(path: appRecords.path)
            }
        }
    }

    @Test func aDebugBuildRefusesTheAppsRecordsAndAnythingInThem() throws {
        #expect(refuses(appRecords))
        #expect(refuses(appRecords.appendingPathComponent("court.sqlite")))
        #expect(refuses(appRecords.appendingPathComponent("worktrees/t1")))
        // Written another way: through a link, in other letters, with a detour.
        try FileManager.default.createDirectory(at: appRecords, withIntermediateDirectories: true)
        let link = appRecords.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: appRecords)
        #expect(refuses(link.appendingPathComponent("court.sqlite")))
        #expect(refuses(appRecords.deletingLastPathComponent().appendingPathComponent("mantri ai army/court.sqlite")))
        #expect(refuses(URL(fileURLWithPath: appRecords.path + "/worktrees/../court.sqlite")))
    }

    @Test func otherFoldersAreOpened() {
        #expect(!refuses(appRecords.deletingLastPathComponent()))
        #expect(!refuses(appRecords.deletingLastPathComponent().appendingPathComponent("MANTRI AI Army 2/court.sqlite")))
    }

    @Test func theAppsRecordsAreOpenedWhenAskedForAndByAReleaseBuild() {
        #expect(!refuses(appRecords, environment: [AppRecords.permission: "1"]))
        #expect(refuses(appRecords, environment: [AppRecords.permission: "yes"]))
        #expect(!refuses(appRecords, isGuarded: false))
    }

    @Test func theAppsRecordsAreWhereTheAppLooksUnlessToldOtherwise() {
        AppRecords.$folderForTests.withValue(appRecords) {
            #expect(CourtCore.Configuration.standard(environment: [:]).databaseURL == appRecords.appendingPathComponent("court.sqlite"))
            #expect(
                CourtCore.Configuration.standard(environment: ["MANTRI_DATA_DIR": "/elsewhere"]).databaseURL.path
                    == "/elsewhere/court.sqlite")
        }
    }

    /// The guard as this debug build has it, through each way the records are opened.
    @Test(.enabled(if: AppRecords.isGuarded && ProcessInfo.processInfo.environment[AppRecords.permission] != "1"))
    func theCourtTheRecordsAndTheLockRefuseThemBeforeMakingAnything() throws {
        let database = appRecords.appendingPathComponent("court.sqlite")
        let refused = AppRecords.Refused(path: appRecords.path)
        try AppRecords.$folderForTests.withValue(appRecords) {
            var configuration = CourtCore.Configuration.standard(environment: [:])
            configuration.claudePath = "/no/such/claude"
            #expect(throws: refused) { try CourtCore(configuration: configuration, notifier: nil) }
            #expect(throws: refused) { try CourtStore(url: database) }
            #expect(throws: refused) { try CourtLock(beside: database) }
            #expect(!FileManager.default.fileExists(atPath: appRecords.path))

            // As `mantri-court` and the app open it with MANTRI_DATA_DIR set.
            let own = appRecords.deletingLastPathComponent().appendingPathComponent("trial")
            configuration = CourtCore.Configuration.standard(environment: ["MANTRI_DATA_DIR": own.path])
            configuration.claudePath = "/no/such/claude"
            _ = try CourtCore(configuration: configuration, notifier: nil)
            #expect(FileManager.default.fileExists(atPath: own.appendingPathComponent("court.sqlite").path))
        }
    }
}

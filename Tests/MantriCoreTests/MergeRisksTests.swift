import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The risks a Merge card names, read from fixed example changes and what
/// the member said of them.
@Suite struct MergeRisksTests {
    private func read(_ files: [ChangedFile], _ notes: MergeNotes = MergeNotes()) -> [MergeRisk] {
        MergeRisks.read(files: files, notes: notes, member: "SENAPATI")
    }

    @Test func aChangeOfManyKindsNamesEachRiskWeightiestFirstWithWhy() {
        let files = [
            ChangedFile(path: "db/migrations/0002_add_dates.sql", added: 12, removed: 0),
            ChangedFile(path: "Sources/api/Users.swift", added: 5, removed: 2),
            ChangedFile(path: "Sources/App/Main.swift", added: 3, removed: 1),
            ChangedFile(path: "Sources/Old/Legacy.swift", added: 0, removed: 40, deleted: true),
            ChangedFile(path: "Package.swift", added: 1, removed: 1),
        ]
        let notes = MergeNotes(
            checked: ["read the diff"], notChecked: ["the tests on Linux"],
            risks: ["low: the menu moves - people may look for it in the old place"])
        #expect(read(files, notes) == [
            MergeRisk(
                name: "Changes stored data",
                reason: "It changes db/migrations/0002_add_dates.sql, which shapes data already kept, so what is stored may be read or "
                    + "written differently.", level: .high),
            MergeRisk(
                name: "No test written for it",
                reason: "It changes 2 code files (Sources/api/Users.swift and Sources/App/Main.swift) and adds or changes no test, "
                    + "and SENAPATI did not check: the tests on Linux.", level: .high),
            MergeRisk(
                name: "Changes a public interface",
                reason: "It changes Sources/api/Users.swift, which other code or programs may rely on as it was.", level: .medium),
            MergeRisk(name: "Deletes files", reason: "It deletes Sources/Old/Legacy.swift; anything that still uses it breaks.", level: .medium),
            MergeRisk(
                name: "Changes what the project depends on",
                reason: "It changes Package.swift, so the project may build with other versions of the code it uses.", level: .medium),
            MergeRisk(name: "The menu moves", reason: "People may look for it in the old place", level: .low, byMember: true),
        ])
    }

    @Test func aChangeWithNothingNotableHasNoRisk() {
        #expect(read([ChangedFile(path: "README.md", added: 4, removed: 1), ChangedFile(path: "docs/guide.md", added: 9, removed: 0)]).isEmpty)
        // Code that comes with its tests.
        #expect(read([
            ChangedFile(path: "Sources/App/Main.swift", added: 3, removed: 1),
            ChangedFile(path: "Tests/AppTests/MainTests.swift", added: 10, removed: 0),
        ]).isEmpty)
        // A member that says there is none names none, however it puts it.
        for none in [
            "none", "None.", "No known risks", "None identified", "None expected", "nothing notable", "N/A", "Nothing of note",
            "no risk to speak of", "none that I know of", "None - purely additive change", "None — additive only", "none (docs only)",
            "None at all", "low: none", "Low - nothing notable", "Not that I know of",
        ] {
            #expect(read([ChangedFile(path: "notes.txt", added: 1, removed: 0)], MergeNotes(risks: [none])).isEmpty, "\(none)")
        }
        // A risk that only starts like "none" is still one.
        for risk in ["None of the old links work", "Nothing is saved until a restart - drafts are lost", "No rollback if the copy fails",
            "No tests cover the risky path", "Nothing at startup is cached"]
        {
            #expect(read([ChangedFile(path: "notes.txt", added: 1, removed: 0)], MergeNotes(risks: [risk])).count == 1, "\(risk)")
        }
        #expect(read([]).isEmpty)
    }

    @Test func untestedCodeWeighsLessWhenTheMemberRanTheTestsAndMoreWhenItDidNot() {
        let code = [ChangedFile(path: "greet.swift", added: 3, removed: 0)]
        let said = "It changes code (greet.swift) and adds or changes no test"
        #expect(read(code) == [MergeRisk(name: "No test written for it", reason: "\(said).", level: .medium)])
        #expect(read(code, MergeNotes(checked: ["read it", "ran the tests"])) == [
            MergeRisk(name: "No test written for it", reason: "\(said); SENAPATI checked: ran the tests.", level: .low)
        ])
        #expect(read(code, MergeNotes(notChecked: ["the test suite"])) == [
            MergeRisk(name: "No test written for it", reason: "\(said), and SENAPATI did not check: the test suite.", level: .high)
        ])
        // "the latest build" does not speak of tests.
        #expect(read(code, MergeNotes(notChecked: ["the latest build"])).map(\.level) == [.medium])
    }

    @Test func aFileThatMayHoldASecretIsNamedFirst() {
        let risks = read([
            ChangedFile(path: "README.md", added: 2, removed: 0), ChangedFile(path: ".env", added: 3, removed: 0),
            ChangedFile(path: "deploy/server.pem", added: 20, removed: 0),
        ])
        #expect(risks == [
            MergeRisk(
                name: "May hold a secret",
                reason: "It adds or changes .env and deploy/server.pem, a kind of file that often holds passwords or keys; once merged, "
                    + "it stays in the history.", level: .high)
        ])
        for secret in [".env.production", "config/credentials.json", "secrets.yaml", "keys/id_ed25519", "app.p12", "release.keystore"] {
            #expect(MergeRisks.looksSecret(secret), "\(secret)")
        }
        for plain in [
            ".env.example", "keys/id_ed25519.pub", "docs/secretary.md", "Sources/Keyboard.swift", "env.swift",
            "Sources/Auth/credentials.swift", "Sources/secrets_test.go",
        ] {
            #expect(!MergeRisks.looksSecret(plain), "\(plain)")
        }
    }

    @Test func aLargeChangeIsNamedByItsLines() {
        let risks = read([ChangedFile(path: "story.md", added: 400, removed: 101), ChangedFile(path: "cover.png", added: nil, removed: nil)])
        #expect(risks == [
            MergeRisk(name: "A large change", reason: "It changes 501 lines across 2 files, more than a quick read can weigh.", level: .medium)
        ])
        #expect(read([ChangedFile(path: "story.md", added: 400, removed: 100)]).isEmpty)
    }

    @Test func aMembersRisksAreReadWithOrWithoutAWeightOrAReason() {
        #expect(MergeRisks.named(by: "SENAPATI", "(high) logs out everyone — old sessions are dropped")
            == MergeRisk(name: "Logs out everyone", reason: "Old sessions are dropped", level: .high, byMember: true))
        #expect(MergeRisks.named(by: "SENAPATI", "Medium - slower start because the cache is rebuilt")
            == MergeRisk(name: "Slower start", reason: "The cache is rebuilt", level: .medium, byMember: true))
        #expect(MergeRisks.named(by: "SENAPATI", "the colours change")
            == MergeRisk(name: "The colours change", reason: "SENAPATI named it, with no reason given.", level: .medium, byMember: true))
        // A word that only starts like a weight is not one.
        #expect(MergeRisks.named(by: "SENAPATI", "lowercase names break").level == .medium)
        #expect(MergeRisks.named(by: "SENAPATI", "Medium-sized tables load slowly")
            == MergeRisk(name: "Medium-sized tables load slowly", reason: "SENAPATI named it, with no reason given.", level: .medium, byMember: true))
        #expect(MergeRisks.named(by: "SENAPATI", "low-level calls change - old plugins break").name == "Low-level calls change")
        #expect(MergeRisks.named(by: "SENAPATI", "High - slower start").level == .high)
    }

    @Test func aFileKeptBeforeDeletionsWereToldReadsAsNotDeleted() throws {
        let kept = try JSONDecoder().decode([ChangedFile].self, from: Data(#"[{"path":"a.txt","added":1,"removed":0},{"path":"b.png"}]"#.utf8))
        #expect(kept == [ChangedFile(path: "a.txt", added: 1, removed: 0), ChangedFile(path: "b.png", added: nil, removed: nil)])
        let deleted = ChangedFile(path: "old.txt", added: 0, removed: 2, deleted: true)
        #expect(try JSONDecoder().decode(ChangedFile.self, from: JSONEncoder().encode(deleted)) == deleted)
    }

    @Test func filesAreToldByTheirNames() {
        for test in ["Tests/AppTests/MainTests.swift", "pkg/foo_test.go", "src/foo.test.ts", "test_foo.py", "spec/models/user_spec.rb"] {
            #expect(MergeRisks.isTest(test), "\(test)")
        }
        for notTest in ["Sources/latest.swift", "contest.py", "testimony.md"] {
            #expect(!MergeRisks.isTest(notTest), "\(notTest)")
        }
        #expect(MergeRisks.shapesStoredData("prisma/schema.prisma") && MergeRisks.shapesStoredData("app/Model.xcdatamodeld/contents"))
        #expect(!MergeRisks.shapesStoredData("Sources/App/Main.swift"))
        #expect(MergeRisks.isInterface("proto/users.proto") && MergeRisks.isInterface("types/index.d.ts"))
        #expect(MergeRisks.isInterface("openapi.yaml") && MergeRisks.isInterface("include/court.h"))
        #expect(!MergeRisks.isInterface("docs/api/intro.md"))
        // A schema for settings, or one served to clients, is not stored data; `public/` on the web is what a site serves.
        #expect(!MergeRisks.shapesStoredData("schema.graphql") && !MergeRisks.shapesStoredData("config/schema.json"))
        #expect(MergeRisks.shapesStoredData("db/schema.rb") && MergeRisks.shapesStoredData("db/structure.sql"))
        #expect(!MergeRisks.isInterface("public/app.js"))
        #expect(MergeRisks.namesDependencies("web/package.json") && MergeRisks.namesDependencies("requirements-dev.txt"))
        #expect(MergeRisks.listed(["a", "b", "c", "d"]) == "a, b and 2 more")
    }
}

import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// The first order in a folder that is not a git repository: what the
/// court's first commit takes in, what the King is told of it, and stopping it.
@Suite(.removesItsFolders) struct FirstCommitTests {
    private let fixture: CourtFixture
    private let gate: GitGate
    private var backend: FakeBackend { fixture.backend }
    private var workspace: URL { fixture.workspace }

    init() throws {
        fixture = try CourtFixture()
        gate = try GitGate()
    }

    private func committedFiles() throws -> [String] {
        try Git().run(["ls-tree", "-r", "--name-only", "HEAD"], in: workspace).split(separator: "\n").map(String.init)
    }

    private func saidBySarathi(_ log: EventLog) async -> [String] {
        await log.activity.filter { $0.persona == .sarathi }.map(\.text)
    }

    private func scriptOneTask() {
        backend.script(.mantri, fixture.turn(fixture.delegates("c1", to: "senapati", "Build it"), saying: "My King, building."))
        backend.script(.senapati, fixture.work(.senapati, session: "s-1", reporting: "Built it."))
        backend.script(.mantri, fixture.turn(saying: "My King, it is built."))
    }

    @Test func secretsAndGeneratedFoldersStayOutOfTheFirstCommitAndTheActivitySaysSo() async throws {
        let (core, log) = try await fixture.readyCore()
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("node_modules/p"), withIntermediateDirectories: true)
        for name in [".env", "node_modules/p/i.js", "m.txt", ".env.example"] { try fixture.write("x", to: name, in: workspace) }
        scriptOneTask()
        await core.send(.issueOrder(text: "Build it"))
        _ = try await log.order(.reported)

        #expect(try committedFiles() == [".env.example", "m.txt"])
        // The files themselves are where they were, and nothing was added beside them.
        #expect(fixture.read(".env", in: workspace) == "x")
        #expect(fixture.read("node_modules/p/i.js", in: workspace) == "x")
        #expect(fixture.read(".gitignore", in: workspace) == nil)
        let said = await saidBySarathi(log)
        let began = try #require(said.firstIndex { $0.contains("is not a git repository") && $0.contains("can take a while") })
        let made = try #require(said.firstIndex { $0.contains("is now a git repository") })
        let copying = try #require(said.firstIndex { $0.contains("own copy of the working folder is being made") })
        #expect(began < made)
        #expect(made < copying)
        #expect(said[made].contains(".env, node_modules"))
        #expect(!said[made].contains(".env.example"))
    }

    @Test func stoppingDuringTheFirstCommitEndsGitAndTheOrderAndTheNextOrderStarts() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        try fixture.write("notes", to: "m.txt", in: workspace)
        backend.script(.mantri, [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "Build it"))
        gate.shut(on: " add -A ")
        await core.send(.issueOrder(text: "Build it"))
        try await gate.holdsACommand()
        let order = try await log.order(.running)

        await core.send(.stopOrder(orderID: order.id))
        // Well before the gate would open by itself.
        _ = try await log.order(.stopped, within: 10)
        #expect(gate.isHoldingACommand)
        // The King could see what the wait was for.
        #expect(await saidBySarathi(log).contains { $0.contains("can take a while") })
        #expect(backend.sessions(of: .mantri).first?.answer(to: "c1")?.isError == true)
        #expect(await log.tasksGivenOut.isEmpty)
        // A stop is not told as a failure to make the folder.
        #expect(!(await log.activity.contains { $0.text.contains("could not be given a folder") }))

        gate.open()
        scriptOneTask()
        await core.send(.issueOrder(text: "Build it after all"))
        _ = try await log.order(.reported)
        #expect(try committedFiles() == ["m.txt"])
    }

    @Test func aSecondTaskWaitingWhenTheOrderIsStoppedTellsOfNoCommitBeingMade() async throws {
        let (core, log) = try await fixture.readyCore(git: gate.git)
        try fixture.write("notes", to: "m.txt", in: workspace)
        backend.script(
            .mantri,
            [fixture.mantriStarts] + fixture.delegates("c1", to: "senapati", "One") + fixture.delegates("c2", to: "senapati", "Two"))
        gate.shut(on: " add -A ")
        await core.send(.issueOrder(text: "Build two things"))
        try await gate.holdsACommand()
        let order = try await log.order(.running)
        await core.send(.stopOrder(orderID: order.id))
        _ = try await log.order(.stopped, within: 10)

        let said = await saidBySarathi(log)
        #expect(said.filter { $0.contains("is not a git repository") || $0.contains("has no commit yet") }.count == 1)
        #expect(!said.contains { $0.contains("own copy of the working folder") })
        gate.open()
        await core.shutdown()
    }
}

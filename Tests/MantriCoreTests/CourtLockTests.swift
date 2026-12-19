import CourtContract
import Foundation
import Testing

@testable import MantriCore

/// Only one process at a time may have a court at work on the same records.
@Suite(.removesItsFolders) struct CourtLockTests {
    private let folder: URL
    private var databaseURL: URL { folder.appendingPathComponent("court.sqlite") }

    init() throws {
        folder = try TestSupport.temporaryFolder()
    }

    /// Opens a court as the app and `mantri-court` do.
    private func open(takesUpWork: Bool) throws -> CourtCore {
        var configuration = CourtCore.Configuration(databaseURL: databaseURL)
        configuration.takesUpWork = takesUpWork
        configuration.contextMode = "off"
        return try CourtCore(configuration: configuration, notifier: nil)
    }

    @Test func aSecondProcessCannotTakeUpWorkWhileTheFirstHoldsTheCourt() throws {
        let other = try LockHolder(path: databaseURL.path + ".lock")
        #expect(throws: CourtLockError.held(records: folder.path)) { try open(takesUpWork: true) }
        let message = "\(CourtLockError.held(records: folder.path))"
        #expect(message.contains("Another MANTRI court is already at work"))

        // Once the other process has ended, the court opens.
        other.end()
        _ = try open(takesUpWork: true)
    }

    @Test func whileACourtIsAtWorkNoOtherProcessCanTakeTheLock() async throws {
        let core = try open(takesUpWork: true)
        #expect(try LockHolder.tryLock(path: databaseURL.path + ".lock") == false)
        await core.shutdown()
        _ = core
    }

    @Test func aSecondCourtInTheSameProcessIsRefusedToo() throws {
        let first = try open(takesUpWork: true)
        #expect(throws: CourtLockError.held(records: folder.path)) { try open(takesUpWork: true) }
        _ = first
    }

    @Test func aCourtThatHasClosedLetsTheNextOneOpen() async throws {
        do {
            let first = try open(takesUpWork: true)
            await first.shutdown()
        }
        let second = try open(takesUpWork: true)
        await second.shutdown()
        _ = second
    }

    /// A program being started has a copy of the lock's descriptor for a
    /// moment. The lock must be free as soon as its holder lets go, all the same.
    @Test func theLockIsFreeAtOnceWhileOtherProgramsAreBeingStarted() throws {
        let starters = (0..<4).map { _ in
            Thread {
                while !Thread.current.isCancelled {
                    let program = Process()
                    program.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                    guard (try? program.run()) != nil else { continue }
                    program.waitUntilExit()
                }
            }
        }
        starters.forEach { $0.start() }
        defer { starters.forEach { $0.cancel() } }
        for _ in 0..<2000 {
            let lock = try CourtLock(beside: databaseURL)
            withExtendedLifetime(lock) {}
        }
    }

    @Test func lookingAtTheRecordsNeedsNoLock() async throws {
        let other = try LockHolder(path: databaseURL.path + ".lock")
        defer { other.end() }

        // As `mantri-court show` opens the court.
        let looking = try open(takesUpWork: false)
        let events = await looking.events()
        await looking.send(.refresh)
        var shown = false
        for await event in events {
            if case .snapshot(let snapshot) = event {
                #expect(snapshot.orders.isEmpty)
                shown = true
                break
            }
        }
        #expect(shown)
        // And it leaves the lock to whoever holds it.
        #expect(try LockHolder.tryLock(path: databaseURL.path + ".lock") == false)
    }
}

/// Another process holding, or trying for, the lock on a court's records.
private final class LockHolder {
    private let process = Process()
    private let input = Spawning.pipe()

    /// Starts a process that takes the lock at `path` and keeps it until `end`.
    init(path: String) throws {
        let output = Spawning.pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [
            "-MFcntl=:flock", "-e",
            #"open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die; $| = 1; print "held\n"; <STDIN>;"#,
            path,
        ]
        process.standardInput = input
        process.standardOutput = output
        try Spawning.run(process)
        let line = String(decoding: output.fileHandleForReading.readData(ofLength: 5), as: UTF8.self)
        guard line == "held\n" else { throw CourtLockError.unusable(path: path, reason: "holder said \(line)") }
    }

    /// Ends the process, which lets go of the lock.
    func end() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// Whether another process could take the lock at `path` just now.
    static func tryLock(path: String) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [
            "-MFcntl=:flock", "-e",
            #"open(my $f, ">>", $ARGV[0]) or die; exit(flock($f, LOCK_EX | LOCK_NB) ? 0 : 3);"#,
            path,
        ]
        try Spawning.run(process)
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

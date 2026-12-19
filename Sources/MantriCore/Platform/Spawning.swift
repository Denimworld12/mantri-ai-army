import Foundation

/// Starting programs with Foundation's `Process` from several threads at
/// once, without one program being handed another's pipe.
///
/// On Linux, Foundation's `Process.run` lists the files this process has
/// open and then closes them in the new program; a pipe another thread
/// makes between the two is left open in it, and in whatever it leaves
/// running. Whoever reads that pipe then waits until they all end, which
/// for a command left running in the background can be minutes. So on
/// Linux a pipe is made only while no program is being started, and
/// programs are started one at a time. On the Mac the system starts a
/// program with only what it is given, and both are plain.
///
/// `LineProcess` starts its programs itself with every other file closed,
/// so they need no turn; its pipes are made here all the same, since
/// another program could be handed them.
enum Spawning {
    private static let turn = NSLock()

    /// A new pipe, which no program started at the same moment is handed.
    static func pipe() -> Pipe {
        #if os(Linux)
        turn.withLock { Pipe() }
        #else
        Pipe()
        #endif
    }

    /// Starts `process`, handing it only what it was given.
    static func run(_ process: Process) throws {
        #if os(Linux)
        try turn.withLock { try process.run() }
        #else
        try process.run()
        #endif
    }
}

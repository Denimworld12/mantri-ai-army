import CourtContract

/// What this computer lets each tool do, beyond what the tool says of itself.
///
/// On native Windows Claude Code has no sandbox for its commands, so it
/// cannot keep a command inside the working folder. There MANTRI and
/// ACHARYA, who run no commands and change no files, may still use it;
/// SENAPATI, who does both, works on Codex, whose Windows sandbox confines
/// it, and is refused if Codex cannot take the task. Claude Code never runs
/// a command unconfined.
///
/// Kept apart from `Host` so that the tests can give a court Windows' rules
/// on any computer.
struct HostRules: Sendable, Equatable {
    /// Tools that cannot confine their commands on this computer.
    var toolsWithoutCommandSandbox: Set<BackendID>

    /// The rules of the computer this runs on.
    static var current: HostRules {
        Host.isNativeWindows ? .nativeWindows : .unrestricted
    }

    /// Every tool may do what it says it can: macOS and Linux.
    static let unrestricted = HostRules(toolsWithoutCommandSandbox: [])
    /// Native Windows.
    static let nativeWindows = HostRules(toolsWithoutCommandSandbox: [.claude])

    /// Whether `backend` cannot confine its commands here.
    func cannotConfineCommands(of backend: BackendID) -> Bool {
        toolsWithoutCommandSandbox.contains(backend)
    }

    /// Why `persona` may not run on `backend` on this computer, if it may
    /// not, in the words the King sees.
    func refusal(for persona: CourtDefinition.Persona, on backend: BackendID, named tool: String) -> String? {
        guard persona.changesFiles, cannotConfineCommands(of: backend) else { return nil }
        return "MANTRI will not let \(tool) do \(persona.info.name)'s building work on this PC, because \(tool) cannot "
            + "keep its commands inside your folder on Windows. \(persona.info.name) can work on Codex once Codex's "
            + "Windows sandbox is set up (run `mantri-court codex-sandbox setup` and approve the Windows prompt), or "
            + "you can use MANTRI's Linux route (WSL2), where \(tool)'s sandbox works."
    }
}

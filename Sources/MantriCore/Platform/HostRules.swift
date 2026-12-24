import CourtContract

/// What this computer lets each tool do, beyond what the tool says of itself.
///
/// On native Windows two tools cannot be relied on to keep a command inside
/// the working folder: Claude Code's Windows sandbox is new and not proven
/// (see `claudeOnWindows`), and GitHub Copilot's sandbox is not proven to
/// hold there (see `copilotOnWindows`). MANTRI and ACHARYA, who run no commands and change
/// no files, may still use either; SENAPATI, who does both, works on Codex,
/// whose Windows sandbox confines it, and is refused if Codex cannot take
/// the task. Neither tool ever runs a command unconfined.
///
/// The rules name tools by their `BackendID`, and are applied wherever
/// tools are chosen. Copilot cannot work on native Windows yet at all (see
/// `CourtRelay`); its rule holds for when it can.
///
/// Kept apart from `Host` so that the tests can give a court Windows' rules
/// on any computer.
struct HostRules: Sendable, Equatable {
    /// Tools that cannot be relied on to confine their commands on this
    /// computer, each with why, in the King's words: a clause that reads
    /// after the tool's name.
    var toolsWithoutCommandSandbox: [BackendID: String]
    /// What else the King should know of a tool's protection on this
    /// computer, as a sentence for Tools and Accounts.
    var notes: [BackendID: String] = [:]

    /// The rules of the computer this runs on.
    static var current: HostRules {
        Host.isNativeWindows ? .nativeWindows : .unrestricted
    }

    /// Every tool may do what it says it can: macOS and Linux.
    static let unrestricted = HostRules(toolsWithoutCommandSandbox: [:])
    /// Native Windows.
    static let nativeWindows = HostRules(toolsWithoutCommandSandbox: [
        .claude: claudeOnWindows,
        .copilot: copilotOnWindows,
    ], notes: [
        .codex: "On this PC that is Codex's elevated Windows sandbox, set up once for each account with "
            + "`mantri-court codex-sandbox setup`; until then Codex is not ready.",
    ])

    /// Why Claude Code's own sandbox is not relied on on native Windows.
    ///
    /// Claude Code 2.1.351 has one there, set up once with
    /// `claude sandbox install` and an administrator's approval, but it is
    /// new, and MANTRI has not seen it hold on a real PC. Until it has,
    /// Claude Code is kept to work that runs no commands, and is still
    /// started with `failIfUnavailable` (see `ClaudeCLIBackend`).
    static let claudeOnWindows =
        "has a Windows sandbox, but it is new and not proven on this PC, so MANTRI does not rely on it"

    /// Why Copilot's own sandbox is not relied on on native Windows.
    ///
    /// It exists there (Microsoft Execution Containers' ProcessContainer),
    /// but only on Windows 11 25H2 with KB5124010, or 26H1 with KB5124006,
    /// or later. Copilot's own check passes on a PC whose Windows has the
    /// feature turned off, so the sandbox's state Copilot reports does not
    /// prove it holds, and when the PC cannot run it Copilot's command line
    /// turns it off and runs commands without it. On Windows its network
    /// rules hold only for programs that honour the proxy settings. MANTRI
    /// has not seen it hold on a real PC, so it is not relied on until then.
    static let copilotOnWindows =
        "is not proven to keep its commands inside your folder on Windows: its sandbox needs a recent Windows 11 "
        + "update, can be off even when Copilot reports it on, and on Windows does not hold back every program's "
        + "network use"

    /// Whether `backend` cannot be relied on to confine its commands here.
    func cannotConfineCommands(of backend: BackendID) -> Bool {
        toolsWithoutCommandSandbox[backend] != nil
    }

    /// What the court relies on `backend` to do here, from what it `says`:
    /// a tool that cannot be relied on to confine its commands is shown
    /// with none, so Tools and Accounts never shows a sandbox the court
    /// does not count on.
    func abilities(of backend: BackendID, saying says: BackendAbilities) -> BackendAbilities {
        guard cannotConfineCommands(of: backend) else { return says }
        var relied = says
        relied.commandConfinement = .none
        return relied
    }

    /// Why `persona` may not run on `backend` on this computer, if it may
    /// not, in the words the King sees.
    func refusal(for persona: CourtDefinition.Persona, on backend: BackendID, named tool: String) -> String? {
        guard persona.changesFiles, let why = toolsWithoutCommandSandbox[backend] else { return nil }
        return "MANTRI will not let \(tool) do \(persona.info.name)'s building work on this PC, because \(tool) \(why). "
            + "\(persona.info.name) can work on Codex once Codex's Windows sandbox is set up (run "
            + "`mantri-court codex-sandbox setup` and approve the Windows prompt), or you can use MANTRI's Linux route "
            + "(WSL2), where \(tool)'s sandbox works."
    }

    /// How well `tool` keeps the court's work inside the working folder on
    /// this computer, and so which members may use it, in plain words for
    /// Tools and Accounts. Honest: what the system enforces is told apart
    /// from what only the tool itself checks.
    func protection(of backend: BackendID, named tool: String, abilities: BackendAbilities) -> String {
        if let why = toolsWithoutCommandSandbox[backend] {
            return "\(tool) \(why). On this PC it only plans and researches: MANTRI and ACHARYA may use it, "
                + "since they run no commands and change no files. SENAPATI's building work never runs on it."
        }
        var said: String
        switch abilities.commandConfinement {
        case .proven:
            said = "\(tool) runs commands in a sandbox the system enforces, and MANTRI checks it is on when each "
                + "session starts."
        case .declared:
            said = "\(tool) is asked to run commands in a sandbox, but does not confirm it is on."
        case .none:
            return "\(tool) has no sandbox for its commands, so members who change files cannot run on it."
        }
        switch abilities.editConfinement {
        case .proven: said += " Its file edits are held to your folder by the same sandbox rules."
        case .declared: said += " Its file edits are held to your folder only by \(tool)'s own check, not by the system."
        case .none: said += " Its file edits are not held to your folder by anything but the court's own review."
        }
        if let note = notes[backend] { said += " " + note }
        return said + " Every member may use it."
    }
}

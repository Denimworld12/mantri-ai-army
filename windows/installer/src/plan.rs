//! The steps of the WSL route, each checked before it is done, and the run
//! that does what is missing.
//!
//! A fresh PC sees one administrator approval (WSL's Windows features) and
//! one restart; everything else is per user, with no prompt. After every
//! step everything is checked again, so a step that seemed to work but did
//! not is caught, and a step already done is skipped.
//!
//! `wsl --install` says it succeeded even when the PC must restart first,
//! and `wsl --status` says all is well without the Virtual Machine Platform,
//! so neither is trusted: the next step is tried, and what WSL says then
//! decides. An error that means "the features are not working" during the
//! boot in which they were switched on means "restart".

use std::path::PathBuf;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::detect::{self, ConfState, DistroState, Facts, WslError, WslErrorKind, WslPresence};
use crate::protection::{parse_windows_programs, Protection};
use crate::resume;
use crate::runner::{Command, Output, Runner};
use crate::state::SavedState;

/// The script run inside MANTRI's Linux system for every step there.
pub const PROVISION_SCRIPT: &str = include_str!("../distro/provision.sh");

/// The steps, in order.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StepId {
    Windows,
    Virtualisation,
    WslFeature,
    WslUpdate,
    Distro,
    LinuxUser,
    Packages,
    WslConf,
    Engine,
    Claude,
    Codex,
    Copilot,
    Node,
    Python,
    Protection,
    ClaudeSignIn,
    CodexSignIn,
    CopilotSignIn,
}

impl StepId {
    pub const ALL: [StepId; 18] = [
        StepId::Windows,
        StepId::Virtualisation,
        StepId::WslFeature,
        StepId::WslUpdate,
        StepId::Distro,
        StepId::LinuxUser,
        StepId::Packages,
        StepId::WslConf,
        StepId::Engine,
        StepId::Claude,
        StepId::Codex,
        StepId::Copilot,
        StepId::Node,
        StepId::Python,
        StepId::Protection,
        StepId::ClaudeSignIn,
        StepId::CodexSignIn,
        StepId::CopilotSignIn,
    ];

    fn is_sign_in(self) -> bool {
        matches!(self, StepId::ClaudeSignIn | StepId::CodexSignIn | StepId::CopilotSignIn)
    }
}

/// A step's state, as the setup screen shows it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Ready,
    /// Missing; MANTRI installs it with no prompt.
    Missing,
    /// Needs the one administrator approval.
    NeedsApproval,
    /// Needs the PC to restart; MANTRI opens again by itself after.
    NeedsRestart,
    /// Needs the user to do something, such as sign in.
    NeedsYou,
    /// Cannot be fixed by MANTRI.
    CantFix,
    /// Waits for an earlier step.
    Waiting,
}

/// One line of the setup screen: what, why, and what to do.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Card {
    pub step: StepId,
    pub title: String,
    pub status: Status,
    /// One sentence on why it is needed.
    pub why: String,
    /// What will happen, or what to do.
    pub message: String,
    /// The one button, if there is one.
    pub button: Option<String>,
}

/// How a run ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Outcome {
    /// Everything is ready and at least one tool is signed in.
    Ready,
    /// Everything is installed; the user still has to sign in to a tool.
    NeedsSignIn,
    /// The next step needs the administrator approval, which was not given to this run.
    NeedsApproval,
    /// The PC must restart; MANTRI is set to open again after.
    NeedsRestart,
    /// Something MANTRI cannot fix, such as virtualisation switched off in firmware.
    CantFix,
    /// A step failed; its card says what happened.
    Failed,
}

/// What a run did and where it stopped.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Report {
    pub outcome: Outcome,
    pub cards: Vec<Card>,
    /// The steps run, in order.
    pub ran: Vec<StepId>,
    /// What went wrong, when it did, in plain words.
    pub problem: Option<String>,
    pub protection: Option<Protection>,
}

/// The engine shipped with MANTRI for Windows, for this PC's Linux: a
/// `.tar.gz` of `mantri-court` and its resource bundle
/// (`Scripts/package-linux-engine.sh`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EngineBundle {
    pub path: PathBuf,
    pub sha256: String,
}

impl EngineBundle {
    /// Reads the archive at `path` and works out its SHA-256.
    pub fn from_file(path: PathBuf) -> std::io::Result<EngineBundle> {
        let bytes = std::fs::read(&path)?;
        Ok(EngineBundle { path, sha256: sha256_hex(&bytes) })
    }
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// Where and how MANTRI's Linux system is set up.
#[derive(Clone, Debug)]
pub struct Config {
    /// The Linux system's name in WSL. MANTRI's own, never the user's Ubuntu.
    pub distro: String,
    /// The release it is made from, pinned to what the engine is built and
    /// tested for. Plain "Ubuntu" now means 26.04.
    pub release: String,
    /// The Linux user MANTRI runs as.
    pub linux_user: String,
    /// Where its disk goes: `%LOCALAPPDATA%\MANTRI\wsl`.
    pub location: String,
    /// The Windows drive mounted read-only, with nothing started from it
    /// (`%SystemDrive%`, as `C:`).
    pub system_drive: String,
    pub engine: Option<EngineBundle>,
    /// `x64` or `arm64`, from `PROCESSOR_ARCHITEW6432`/`PROCESSOR_ARCHITECTURE`.
    pub arch: String,
    /// MANTRI for Windows' own program, opened again after the restart.
    pub resume_exe: Option<String>,
    /// What it is opened with then: `--resume-setup` for MANTRI for
    /// Windows; the command line's own arguments for `mantri-installer`
    /// (`cli::Invocation::resume_args`).
    pub resume_args: Vec<String>,
    /// Where the saved state is kept: `%LOCALAPPDATA%\MANTRI\installer\state.json`.
    pub state_path: PathBuf,
    /// This run was started after the restart.
    pub resumed: bool,
    /// The project toolchains offered: Git always comes with the Linux
    /// programs; Node.js and Python are installed when missing, unless the
    /// user leaves them out. Projects are ordinary code projects (web,
    /// Python, Node), and SENAPATI has no internet, so a project's own
    /// dependencies must already be in its folder.
    pub toolchains: Toolchains,
}

/// Which of the common project toolchains to set up.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Toolchains {
    pub node: bool,
    pub python: bool,
}

impl Default for Toolchains {
    fn default() -> Self {
        Toolchains { node: true, python: true }
    }
}

/// The oldest GitHub Copilot MANTRI's court can use: it must take
/// instructions mid-task (MantriCore's Copilot adapter, `CopilotACPBackend.minimumVersion`).
pub const COPILOT_MIN_VERSION: &str = "1.0.125";

impl Config {
    /// The configuration for this PC, from its environment.
    pub fn from_environment(resumed: bool) -> Config {
        let env = |key: &str| std::env::var(key).ok().filter(|v| !v.is_empty());
        let local = env("LOCALAPPDATA").unwrap_or_else(|| ".".into());
        let mantri = PathBuf::from(&local).join("MANTRI");
        Config {
            distro: "MANTRI".into(),
            release: "Ubuntu-24.04".into(),
            linux_user: "mantri".into(),
            location: mantri.join("wsl").to_string_lossy().into_owned(),
            system_drive: env("SystemDrive").unwrap_or_else(|| "C:".into()),
            engine: None,
            arch: env("PROCESSOR_ARCHITEW6432").or_else(|| env("PROCESSOR_ARCHITECTURE")).unwrap_or_default(),
            resume_exe: std::env::current_exe().ok().map(|p| p.to_string_lossy().into_owned()),
            resume_args: vec![resume::RESUME_FLAG.into()],
            state_path: mantri.join("installer").join("state.json"),
            resumed,
            toolchains: Toolchains::default(),
        }
    }
}

/// The guided installer for the WSL route.
pub struct Installer<'r> {
    runner: &'r dyn Runner,
    pub config: Config,
    pub state: SavedState,
    /// Every command run, for "Details".
    pub details: Vec<String>,
    /// What WSL said the last time MANTRI's Linux system would not start.
    pub start_error: Option<String>,
    /// What the last command that ran past its time limit gave, if the
    /// last command run did.
    last_timeout: Option<String>,
}

/// How a step that was run went.
enum StepResult {
    Done,
    /// It needs something this run cannot give; the cards say what.
    Stopped,
    Failed(String),
}

impl<'r> Installer<'r> {
    pub fn new(runner: &'r dyn Runner, config: Config) -> Installer<'r> {
        let state = SavedState::load(&config.state_path);
        Installer { runner, config, state, details: vec![], start_error: None, last_timeout: None }
    }

    fn run(&mut self, command: &Command) -> Option<Output> {
        self.details.push(command.line());
        self.last_timeout = None;
        match self.runner.run(command) {
            Ok(output) => Some(output),
            Err(error) => {
                if error.kind() == std::io::ErrorKind::TimedOut {
                    self.last_timeout = Some(error.to_string());
                }
                None
            }
        }
    }

    /// Why the last command gave no output, for a step that fails on it:
    /// that it ran past its time limit, or `otherwise`.
    fn no_output(&self, otherwise: &str) -> String {
        match &self.last_timeout {
            Some(why) => format!("{why} Check your internet connection and try again."),
            None => otherwise.to_string(),
        }
    }

    fn save(&self) {
        // Losing the state costs a check, never safety, so a failure to save is not fatal.
        let _ = self.state.save(&self.config.state_path);
    }

    // MARK: Commands inside MANTRI's Linux system

    /// `provision.sh <step> <args>` as root inside MANTRI's Linux system,
    /// the script given on standard input, with the time limit of a long step.
    pub fn provision(&self, step: &str, args: &[&str]) -> Command {
        let mut command = Command::new("wsl.exe", &["-d", &self.config.distro, "-u", "root", "--exec", "/bin/sh", "-s", "--", step]);
        for arg in args {
            command = command.arg(*arg);
        }
        command.stdin(PROVISION_SCRIPT.as_bytes().to_vec()).long()
    }

    fn check_command(&self) -> Command {
        self.provision("check", &[&self.config.linux_user, &self.config.system_drive]).timeout(crate::runner::SLOW)
    }

    /// `mantri-court probe --json` as MANTRI's Linux user, in its home.
    pub fn engine_probe_command(&self) -> Command {
        Command::new(
            "wsl.exe",
            &["-d", &self.config.distro, "-u", &self.config.linux_user, "--cd", "~", "--exec", "/usr/local/bin/mantri-court", "probe", "--json"],
        )
        .long()
    }

    /// The command the frame runs, in a window the user can see, to sign
    /// in to `tool` ("claude" or "codex") inside MANTRI's Linux system.
    /// Codex signs in with a code shown in the window and entered in any
    /// browser, since MANTRI's Linux system cannot open one.
    pub fn sign_in_command(&self, tool: &str) -> Command {
        let home = format!("/home/{}", self.config.linux_user);
        let mut command = Command::new("wsl.exe", &["-d", &self.config.distro, "-u", &self.config.linux_user, "--cd", "~", "--exec"]);
        match tool {
            "codex" => command = command.arg(format!("{home}/.local/bin/codex")).arg("login").arg("--device-auth"),
            "copilot" => command = command.arg(format!("{home}/.local/bin/copilot")).arg("login"),
            _ => command = command.arg(format!("{home}/.local/bin/claude")).arg("auth").arg("login"),
        }
        command
    }

    // MARK: Detecting

    /// Detects everything, forgets what only held until a restart, and
    /// notes what WSL said if MANTRI's Linux system would not start.
    pub fn detect(&mut self) -> Facts {
        let check = self.check_command();
        let (facts, check_output) = detect::detect(self.runner, &self.config.arch, &self.config.distro, &check);
        self.details.push("detect: reg.exe query, powershell.exe (virtualisation), wsl.exe --version, wsl.exe --list --verbose".into());
        self.details.push(check.line());
        self.state.note_boot(facts.virtualisation.last_boot.as_deref(), self.config.resumed);
        // Why MANTRI's Linux system would not start, if it would not.
        self.start_error = None;
        if let Some(output) = check_output.filter(|o| !o.ok()) {
            let said = output.text();
            if let Some(error) = WslError::find(&said) {
                self.note_vm_error(error, &facts);
            }
            self.start_error = Some(said.trim().to_string());
        }
        facts
    }

    fn note_vm_error(&mut self, error: WslError, facts: &Facts) {
        if matches!(error.kind(), WslErrorKind::FeatureMissing | WslErrorKind::RestartNeeded | WslErrorKind::VirtualisationOff) {
            self.state.vm_error = Some(error);
            self.state.vm_error_boot = facts.virtualisation.last_boot.clone();
        }
    }

    fn distro_state<'f>(&self, facts: &'f Facts) -> Option<&'f DistroState> {
        facts.distro.as_ref().filter(|d| d.reachable)
    }

    fn same_boot(&self, then: &Option<String>, facts: &Facts) -> bool {
        match (then.as_deref(), facts.virtualisation.last_boot.as_deref()) {
            (Some(then), Some(now)) => then == now,
            (Some(_), None) => !self.config.resumed,
            (None, _) => false,
        }
    }

    // MARK: Assessing

    /// Every step's card, from what was detected.
    pub fn assess(&self, facts: &Facts) -> Vec<Card> {
        StepId::ALL.iter().map(|step| self.card(*step, facts)).collect()
    }

    fn card(&self, step: StepId, facts: &Facts) -> Card {
        let inside = self.distro_state(facts);
        let vm_error = self.state.vm_error.as_ref().map(WslError::kind);
        // WSL could not start its virtual machine with a code that means
        // either "virtualisation off" or "features not working yet". It is
        // virtualisation only once the features were switched on and the PC
        // has restarted since, or when Windows itself says it is off.
        let restarted_since_features = self.state.features_switched_on && !self.same_boot(&self.state.feature_requested_boot, facts);
        let vm_unstartable = vm_error == Some(WslErrorKind::VirtualisationOff);
        let virtualisation_off = inside.is_none()
            && (facts.virtualisation.available() == Some(false) || (vm_unstartable && restarted_since_features));
        let features_missing = matches!(facts.wsl, WslPresence::Missing | WslPresence::NotInstalled)
            || matches!(vm_error, Some(WslErrorKind::FeatureMissing | WslErrorKind::RestartNeeded))
            || (vm_unstartable && !virtualisation_off);
        let card = |title: &str, status: Status, why: &str, message: String, button: Option<&str>| Card {
            step,
            title: title.into(),
            status,
            why: why.into(),
            message,
            button: button.map(str::to_string),
        };
        let waiting = |title: &str, why: &str| {
            card(title, Status::Waiting, why, "This comes after the steps above.".into(), None)
        };
        match step {
            StepId::Windows => {
                let why = "MANTRI's Linux system needs Windows 10 version 2004 or later, or Windows 11.";
                match &facts.windows {
                    Some(w) if w.build < detect::WSL2_MIN_BUILD => card(
                        "Windows version",
                        Status::CantFix,
                        why,
                        format!("This PC has {}. Update Windows first; until then MANTRI can work without Linux, with Codex doing the building work.", w.describe()),
                        None,
                    ),
                    Some(w) => card("Windows version", Status::Ready, why, format!("{}.", w.describe()), None),
                    None => card("Windows version", Status::Ready, why, "Windows did not say its version; MANTRI carries on and will say if anything is missing.".into(), None),
                }
            }
            StepId::Virtualisation => {
                let why = "MANTRI's Linux system runs as a small virtual machine, which needs the PC's hardware virtualisation.";
                if virtualisation_off {
                    card(
                        "Hardware virtualisation",
                        Status::CantFix,
                        why,
                        "This PC has its hardware virtualisation switched off, so MANTRI's Linux system cannot run. It can be switched on in the PC's start-up settings (look up your PC maker's steps for \"enable virtualization\"). Until then, MANTRI can work without Linux: Codex does the building work.".into(),
                        Some("Check again"),
                    )
                } else {
                    card("Hardware virtualisation", Status::Ready, why, "Available.".into(), None)
                }
            }
            StepId::WslFeature => {
                let why = "WSL is the part of Windows that runs Linux; it must be switched on once.";
                if !features_missing || inside.is_some() {
                    card("Windows Subsystem for Linux", Status::Ready, why, "Switched on.".into(), None)
                } else if self.same_boot(&self.state.feature_requested_boot, facts) {
                    card(
                        "Windows Subsystem for Linux",
                        Status::NeedsRestart,
                        why,
                        "WSL is switched on, but works only after your PC restarts. Save your work and restart; MANTRI will open again by itself and carry on.".into(),
                        Some("Restart now"),
                    )
                } else {
                    let declined = if self.state.approval_declined {
                        "Last time, Windows' question was answered No, so nothing was changed. "
                    } else {
                        ""
                    };
                    card(
                        "Windows Subsystem for Linux",
                        Status::NeedsApproval,
                        why,
                        format!("{declined}MANTRI needs to switch on a Windows feature for its Linux system. Windows will ask \"Do you want to allow this app to make changes to your device?\" Choose Yes. After that, your PC may need one restart; MANTRI will open again by itself and carry on."),
                        Some("Continue"),
                    )
                }
            }
            StepId::WslUpdate => {
                let why = "MANTRI needs WSL 2.4.4 or later to keep its Linux system apart from any of yours.";
                match &facts.wsl {
                    WslPresence::InboxOnly => card("WSL update", Status::Missing, why, "WSL will be updated from Microsoft. No approval is needed.".into(), None),
                    WslPresence::Installed(v) if *v < detect::wsl_min_version() => card(
                        "WSL update",
                        Status::Missing,
                        why,
                        format!("WSL {v} is installed; it will be updated from Microsoft. No approval is needed."),
                        None,
                    ),
                    WslPresence::Installed(v) => card("WSL update", Status::Ready, why, format!("WSL {v}."), None),
                    _ => waiting("WSL update", why),
                }
            }
            StepId::Distro => {
                let why = "MANTRI keeps its own small Linux system, apart from any of yours, so its settings change nothing of yours.";
                let exists = facts.distros.iter().any(|d| d.name.eq_ignore_ascii_case(&self.config.distro));
                match (exists, &facts.wsl) {
                    (true, _) if inside.is_some() => card("MANTRI's Linux system", Status::Ready, why, "Set up.".into(), None),
                    (true, _) => card(
                        "MANTRI's Linux system",
                        Status::Waiting,
                        why,
                        "Set up, but it did not start. The steps above say why.".into(),
                        None,
                    ),
                    (false, WslPresence::Installed(v)) if *v >= detect::wsl_min_version() => card(
                        "MANTRI's Linux system",
                        Status::Missing,
                        why,
                        format!("{} will be downloaded from Microsoft (about 350 MB) and set up as MANTRI's own.", self.config.release.replace('-', " ")),
                        None,
                    ),
                    _ => waiting("MANTRI's Linux system", why),
                }
            }
            StepId::LinuxUser => {
                let why = "MANTRI works as an ordinary Linux user, never as the system's administrator.";
                match inside {
                    Some(d) if d.user => card("MANTRI's Linux user", Status::Ready, why, format!("\"{}\".", self.config.linux_user), None),
                    Some(_) => card("MANTRI's Linux user", Status::Missing, why, "It will be made now.".into(), None),
                    None => waiting("MANTRI's Linux user", why),
                }
            }
            StepId::Packages => {
                let why = "The sandbox that keeps commands in your project folder needs a few Linux programs.";
                match inside {
                    Some(d) if d.packages_missing.is_empty() => card("Linux programs", Status::Ready, why, "Installed.".into(), None),
                    Some(d) => card("Linux programs", Status::Missing, why, format!("Will install: {}.", d.packages_missing.join(", ")), None),
                    None => waiting("Linux programs", why),
                }
            }
            StepId::WslConf => {
                let why = "MANTRI's Linux system must not be able to start Windows programs, which would run outside the protection.";
                match inside {
                    Some(d) if d.wsl_conf == ConfState::Ok && d.wsl_conf_applied && d.drive_mounted == Some(false) => {
                        let drive = &self.config.system_drive;
                        card(
                            "Windows programs switched off",
                            Status::Missing,
                            why,
                            format!(
                                "Switched off, but the Windows drive {drive} is not mounted at /mnt/{}, so MANTRI has no Windows program to try to prove it. MANTRI's Linux system will be restarted to mount it.",
                                drive.trim_end_matches(':').to_lowercase()
                            ),
                            None,
                        )
                    }
                    Some(d) if d.wsl_conf == ConfState::Ok && d.wsl_conf_applied => card(
                        "Windows programs switched off",
                        Status::Ready,
                        why,
                        "Switched off on purpose.".into(),
                        None,
                    ),
                    Some(d) if d.wsl_conf == ConfState::Ok => card(
                        "Windows programs switched off",
                        Status::Missing,
                        why,
                        "Set; MANTRI's Linux system will be restarted so it takes effect.".into(),
                        None,
                    ),
                    Some(_) => card("Windows programs switched off", Status::Missing, why, "Will be switched off now.".into(), None),
                    None => waiting("Windows programs switched off", why),
                }
            }
            StepId::Engine => {
                let why = "MANTRI's engine is what runs your orders inside its Linux system.";
                match (inside, &self.config.engine) {
                    (Some(d), Some(bundle)) if d.engine_sha256.as_deref() == Some(bundle.sha256.as_str()) => {
                        card("MANTRI's engine", Status::Ready, why, "Installed, this version.".into(), None)
                    }
                    (Some(d), Some(_)) => card(
                        "MANTRI's engine",
                        Status::Missing,
                        why,
                        if d.engine_sha256.is_some() { "Will be updated to this version." } else { "Will be installed." }.into(),
                        None,
                    ),
                    (Some(d), None) if d.engine_sha256.is_some() => card("MANTRI's engine", Status::Ready, why, "Installed.".into(), None),
                    (Some(_), None) => card(
                        "MANTRI's engine",
                        Status::CantFix,
                        why,
                        "This copy of MANTRI has no engine for Linux in it. Download MANTRI for Windows again.".into(),
                        None,
                    ),
                    (None, _) => waiting("MANTRI's engine", why),
                }
            }
            StepId::Claude | StepId::Codex => {
                let (title, why, version) = if step == StepId::Claude {
                    ("Claude Code", "Claude Code is one of the two tools MANTRI's court can work with.", inside.and_then(|d| d.claude.clone()))
                } else {
                    ("Codex", "Codex is one of the two tools MANTRI's court can work with.", inside.and_then(|d| d.codex.clone()))
                };
                match (inside, version) {
                    (Some(_), Some(v)) => card(title, Status::Ready, why, format!("Installed ({v})."), None),
                    (Some(_), None) => card(title, Status::Missing, why, format!("{title} will be installed inside MANTRI's Linux system, from its maker."), None),
                    (None, _) => waiting(title, why),
                }
            }
            StepId::Copilot => {
                let title = "GitHub Copilot";
                let why = "GitHub Copilot is the third tool MANTRI's court can work with.";
                let min = detect::Version::parse(COPILOT_MIN_VERSION).expect("a version");
                match inside.map(|d| d.copilot.as_deref().map(detect::Version::find)) {
                    None => waiting(title, why),
                    Some(None) => card(title, Status::Missing, why, "GitHub Copilot will be installed inside MANTRI's Linux system, from GitHub.".into(), None),
                    Some(Some(Some(v))) if v >= min => card(title, Status::Ready, why, format!("Installed ({v})."), None),
                    Some(Some(Some(v))) => card(
                        title,
                        Status::Missing,
                        why,
                        format!("Copilot {v} is older than {COPILOT_MIN_VERSION}, the first that takes instructions in the middle of a task; it will be updated."),
                        None,
                    ),
                    Some(Some(None)) => card(title, Status::Ready, why, "Installed; its version could not be read, so MANTRI checks it at each session.".into(), None),
                }
            }
            StepId::Node | StepId::Python => {
                let (title, wanted, have, what) = if step == StepId::Node {
                    ("Node.js", self.config.toolchains.node, inside.map(|d| d.node.clone()), "Node.js (the long-term support line) will be installed from nodejs.org.")
                } else {
                    ("Python", self.config.toolchains.python, inside.map(|d| d.python.clone()), "Python 3, with venv and pip, will be installed.")
                };
                let why = "For web, Node and Python projects. Your project's own packages must already be in its folder: building work has no internet.";
                match (inside, have.flatten()) {
                    (None, _) => waiting(title, why),
                    (Some(_), Some(v)) => card(title, Status::Ready, why, format!("Installed ({v})."), None),
                    (Some(_), None) if !wanted => card(title, Status::Ready, why, "Left out, as chosen.".into(), None),
                    (Some(_), None) => card(title, Status::Missing, why, what.into(), None),
                }
            }
            StepId::Protection => {
                let why = "This proves the protection holds on this PC: commands stay in your project folder and cannot start Windows programs.";
                let Some(inside) = inside else { return waiting("Protection check", why) };
                let current = self.state.probed_claude == inside.claude
                    && self.state.probed_codex == inside.codex
                    && self.state.probed_copilot == inside.copilot;
                match &self.state.last_probe {
                    Some(p) if current && p.senapati_allowed => card("Protection check", Status::Ready, why, p.statements.join(" "), None),
                    Some(p) if current => card("Protection check", Status::CantFix, why, p.statements.join(" "), Some("Check again")),
                    _ => card("Protection check", Status::Missing, why, "Will be checked now.".into(), None),
                }
            }
            StepId::ClaudeSignIn | StepId::CodexSignIn | StepId::CopilotSignIn => {
                let (title, signed_in, installed, how) = if step == StepId::CopilotSignIn {
                    (
                        "Sign in to GitHub Copilot",
                        inside.and_then(|d| d.copilot_signed_in),
                        inside.is_some_and(|d| d.copilot.is_some()),
                        "Copilot needs you to sign in to GitHub once. A window opens with a link and a code; open the link in your browser, sign in and enter the code.",
                    )
                } else if step == StepId::ClaudeSignIn {
                    (
                        "Sign in to Claude",
                        inside.and_then(|d| d.claude_signed_in),
                        inside.is_some_and(|d| d.claude.is_some()),
                        "Claude needs you to sign in once. A window opens with a link; open it, sign in, and paste the code it gives back into the window.",
                    )
                } else {
                    (
                        "Sign in to Codex",
                        inside.and_then(|d| d.codex_signed_in),
                        inside.is_some_and(|d| d.codex.is_some()),
                        "Codex needs you to sign in once. A window opens with a link and a code; open the link in your browser, sign in and enter the code.",
                    )
                };
                let why = "Each tool works with your own account. Signing in to one of them is enough to start.";
                match (installed, signed_in) {
                    (true, Some(true)) => card(title, Status::Ready, why, "Signed in.".into(), None),
                    (true, _) => card(title, Status::NeedsYou, why, how.into(), Some("Sign in")),
                    (false, _) => waiting(title, why),
                }
            }
        }
    }

    // MARK: Running

    /// Does what is missing, in order, checking everything again after each
    /// step, until all is ready or something needs the user. `approved`:
    /// the user pressed Continue on the approval card, so the one
    /// administrator prompt may be shown.
    pub fn run_setup(&mut self, approved: bool) -> Report {
        let mut ran: Vec<StepId> = vec![];
        let mut problem: Option<String> = None;
        let mut approval_shown = false;
        // Optional tools that could not be installed while another tool could.
        let mut left_out: Vec<StepId> = vec![];
        let outcome = loop {
            let facts = self.detect();
            let cards = self.assess(&facts);
            // A failed protection check does not hold up the rest: MANTRI and
            // ACHARYA still work, and the engine refuses SENAPATI by itself.
            let Some(next) = cards.iter().find(|c| {
                c.status != Status::Ready
                    && !c.step.is_sign_in()
                    && !left_out.contains(&c.step)
                    && !(c.step == StepId::Protection && c.status == Status::CantFix)
            }) else {
                if self.state.last_probe.as_ref().is_some_and(|p| !p.senapati_allowed) {
                    problem = Some(crate::protection::SENAPATI_REFUSED.into());
                }
                let installed = |tool: StepId| cards.iter().any(|c| c.step == tool && c.status == Status::Ready);
                if !left_out.is_empty() && ![StepId::Claude, StepId::Codex, StepId::Copilot].into_iter().any(installed) {
                    break Outcome::Failed;
                }
                break self.sign_in_outcome(&cards);
            };
            // A step tried in this run that is still not done would only be tried again.
            if next.status == Status::Missing && ran.contains(&next.step) {
                problem.get_or_insert_with(|| format!("{} did not finish. {}", next.title, next.message));
                break Outcome::Failed;
            }
            if ran.len() > 2 * StepId::ALL.len() {
                break Outcome::Failed;
            }
            match next.status {
                Status::Missing => {}
                Status::NeedsApproval if approved && !approval_shown => approval_shown = true,
                Status::NeedsApproval => break Outcome::NeedsApproval,
                Status::NeedsRestart => {
                    if let Err(why) = self.ask_to_resume() {
                        problem = Some(why);
                    }
                    break Outcome::NeedsRestart;
                }
                Status::CantFix => break Outcome::CantFix,
                Status::Waiting | Status::NeedsYou | Status::Ready => {
                    let said = self.start_error.as_ref().map(|s| format!(" WSL said: {s}")).unwrap_or_default();
                    problem = Some(format!("{}: {}{said}", next.title, next.message));
                    break Outcome::Failed;
                }
            }
            let step = next.step;
            ran.push(step);
            match self.run_step(step, &facts) {
                StepResult::Done | StepResult::Stopped => {}
                StepResult::Failed(why) => {
                    // One tool failing to install must not stop the others: a
                    // person only needs one of them to start.
                    if matches!(step, StepId::Claude | StepId::Codex | StepId::Copilot) {
                        left_out.push(step);
                        problem.get_or_insert(why);
                    } else {
                        problem = Some(why);
                        break Outcome::Failed;
                    }
                }
            }
            self.save();
        };
        if outcome != Outcome::NeedsRestart && self.state.restart_requested {
            // Carried on without the restart after all.
            self.run(&resume::unregister());
            self.state.restart_requested = false;
        }
        self.save();
        let facts = self.detect();
        Report { outcome, cards: self.assess(&facts), ran, problem, protection: self.state.last_probe.clone() }
    }

    fn sign_in_outcome(&self, cards: &[Card]) -> Outcome {
        let signed_in = cards.iter().any(|c| c.step.is_sign_in() && c.status == Status::Ready);
        if signed_in {
            Outcome::Ready
        } else {
            Outcome::NeedsSignIn
        }
    }

    fn ask_to_resume(&mut self) -> Result<(), String> {
        self.state.restart_requested = true;
        self.save();
        let Some(exe) = self.config.resume_exe.clone() else { return Ok(()) };
        let command = resume::register(&exe, &self.config.resume_args)?;
        match self.run(&command) {
            Some(output) if output.ok() => Ok(()),
            _ => Err("MANTRI could not set itself to open again after the restart. Open MANTRI yourself once your PC has restarted.".into()),
        }
    }

    fn run_step(&mut self, step: StepId, facts: &Facts) -> StepResult {
        match step {
            StepId::WslFeature => self.enable_wsl(facts),
            StepId::WslUpdate => self.update_wsl(),
            StepId::Distro => self.create_distro(facts),
            StepId::LinuxUser => self.provision_step("user", &[]),
            StepId::Packages => self.provision_step("packages", &[]),
            StepId::WslConf => {
                let result = self.provision_step("wslconf", &[]);
                if !matches!(result, StepResult::Done) {
                    return result;
                }
                // wsl.conf is read when the Linux system starts, and the
                // interop binfmt handler lives in the shared WSL2 kernel, so a
                // full shutdown is needed for the "no Windows programs" setting
                // to take effect cleanly.
                let shutdown = Command::new("wsl.exe", &["--shutdown"]).timeout(crate::runner::SLOW);
                match self.run(&shutdown) {
                    Some(output) if output.ok() => StepResult::Done,
                    Some(output) => StepResult::Failed(format!("MANTRI's Linux system could not be restarted: {}", output.text().trim())),
                    None => StepResult::Failed(self.no_output("wsl.exe could not be started.")),
                }
            }
            StepId::Engine => self.install_engine(),
            StepId::Claude => self.provision_step("claude", &[]),
            StepId::Codex => self.provision_step("codex", &[]),
            StepId::Copilot => self.provision_step("copilot", &[]),
            StepId::Node => self.provision_step("node", &[]),
            StepId::Python => self.provision_step("python", &[]),
            StepId::Protection => {
                self.probe();
                StepResult::Done
            }
            _ => StepResult::Stopped,
        }
    }

    fn enable_wsl(&mut self, facts: &Facts) -> StepResult {
        // Raises its own administrator prompt, the one approval.
        let command = Command::new("wsl.exe", &["--install", "--no-distribution"]).long();
        let Some(output) = self.run(&command) else {
            return StepResult::Failed(self.no_output("wsl.exe could not be started, so WSL cannot be switched on from here."));
        };
        let error = WslError::find(&output.text());
        let kind = error.as_ref().map(WslError::kind);
        if kind == Some(WslErrorKind::ApprovalDeclined) {
            self.state.approval_declined = true;
            return StepResult::Stopped;
        }
        if !output.ok() && !matches!(kind, Some(WslErrorKind::RestartNeeded | WslErrorKind::VirtualisationOff)) {
            return StepResult::Failed(format!("Windows could not switch WSL on: {}", output.text().trim()));
        }
        // It says it worked even when a restart is still needed; the next step finds out.
        self.state.approval_declined = false;
        self.state.features_switched_on = true;
        self.state.feature_requested_boot = Some(facts.virtualisation.last_boot.clone().unwrap_or_else(|| "unknown".into()));
        self.state.vm_error = error.filter(|e| matches!(e.kind(), WslErrorKind::RestartNeeded | WslErrorKind::VirtualisationOff));
        self.state.vm_error_boot = facts.virtualisation.last_boot.clone();
        StepResult::Done
    }

    fn update_wsl(&mut self) -> StepResult {
        let mut last = String::new();
        for args in [&["--update"][..], &["--update", "--web-download"][..]] {
            match self.run(&Command::new("wsl.exe", args).long()) {
                Some(output) if output.ok() => return StepResult::Done,
                Some(output) => last = output.text().trim().to_string(),
                None => return StepResult::Failed(self.no_output("wsl.exe could not be started.")),
            }
        }
        StepResult::Failed(format!("WSL could not be updated: {last}"))
    }

    fn create_distro(&mut self, facts: &Facts) -> StepResult {
        let mut last = String::new();
        for web in [false, true] {
            let mut command = Command::new(
                "wsl.exe",
                &["--install", &self.config.release, "--name", &self.config.distro, "--location", &self.config.location, "--no-launch"],
            )
            .long();
            if web {
                command = command.arg("--web-download");
            }
            let Some(output) = self.run(&command) else {
                return StepResult::Failed(self.no_output("wsl.exe could not be started."));
            };
            if output.ok() {
                return StepResult::Done;
            }
            last = output.text().trim().to_string();
            match WslError::find(&last) {
                Some(error) => match error.kind() {
                    WslErrorKind::AlreadyExists => return StepResult::Done,
                    WslErrorKind::FeatureMissing | WslErrorKind::RestartNeeded | WslErrorKind::VirtualisationOff => {
                        self.note_vm_error(error, facts);
                        return StepResult::Stopped;
                    }
                    WslErrorKind::Network if !web => continue,
                    _ => break,
                },
                None if !web => continue,
                None => break,
            }
        }
        StepResult::Failed(format!("MANTRI's Linux system could not be set up: {last}"))
    }

    fn provision_step(&mut self, step: &str, extra: &[&str]) -> StepResult {
        let user = self.config.linux_user.clone();
        let drive = self.config.system_drive.clone();
        let mut args = vec![user.as_str(), drive.as_str()];
        args.extend_from_slice(extra);
        let command = self.provision(step, &args);
        match self.run(&command) {
            Some(output) if output.ok() => StepResult::Done,
            Some(output) => {
                let said = output.text();
                let last = said.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("").trim().to_string();
                StepResult::Failed(format!("Setting up \"{step}\" inside MANTRI's Linux system failed: {last}"))
            }
            None => StepResult::Failed(self.no_output("wsl.exe could not be started.")),
        }
    }

    fn install_engine(&mut self) -> StepResult {
        let Some(bundle) = self.config.engine.clone() else {
            return StepResult::Failed("This copy of MANTRI has no engine for Linux in it.".into());
        };
        let bytes = match std::fs::read(&bundle.path) {
            Ok(bytes) => bytes,
            Err(error) => return StepResult::Failed(format!("MANTRI's engine could not be read: {error}")),
        };
        if sha256_hex(&bytes) != bundle.sha256 {
            return StepResult::Failed("MANTRI's engine in this copy is damaged. Download MANTRI for Windows again.".into());
        }
        // Sent on standard input, so no Windows drive need be mounted, and
        // checked against its SHA-256 before it replaces the old one.
        // `engine.sha256` is written last, so a half-done install is not
        // taken for a whole one; `engine.files` is what `check` verifies.
        let script = format!(
            "set -e; mkdir -p /opt/mantri/bin; cd /opt/mantri/bin; rm -rf .engine.new; mkdir .engine.new; \
             cat > .engine.new/engine.tar.gz; \
             echo '{sha}  .engine.new/engine.tar.gz' | sha256sum -c - >/dev/null; \
             tar -xzf .engine.new/engine.tar.gz -C .engine.new --no-same-owner; \
             test -f .engine.new/mantri-court; test -f .engine.new/MantriAIArmy_MantriCore.bundle/Resources/court.json; \
             rm -rf engine.sha256 MantriAIArmy_MantriCore.bundle; \
             mv .engine.new/MantriAIArmy_MantriCore.bundle .; chmod -R u=rwX,go=rX MantriAIArmy_MantriCore.bundle; \
             chmod 755 .engine.new/mantri-court; mv -f .engine.new/mantri-court mantri-court; rm -rf .engine.new; \
             find mantri-court MantriAIArmy_MantriCore.bundle -type f -exec sha256sum {{}} + > engine.files; \
             echo '{sha}' > engine.sha256; \
             ln -sf /opt/mantri/bin/mantri-court /usr/local/bin/mantri-court",
            sha = bundle.sha256
        );
        let command = Command::new("wsl.exe", &["-d", &self.config.distro, "-u", "root", "--exec", "/bin/sh", "-c", &script]).stdin(bytes).long();
        match self.run(&command) {
            Some(output) if output.ok() => StepResult::Done,
            Some(output) => StepResult::Failed(format!("MANTRI's engine could not be installed: {}", output.text().trim())),
            None => StepResult::Failed(self.no_output("wsl.exe could not be started.")),
        }
    }

    /// Runs the full protection probe and remembers what it found, with the
    /// tool versions it was run against. For setup, after a tool is
    /// updated, after a session was stopped for safety, and Check again.
    pub fn probe(&mut self) -> Protection {
        let check = self.check_command();
        let inside = self.run(&check).map(|o| detect::parse_distro_state(&o)).filter(|d| d.reachable);
        self.probe_against(inside.as_ref())
    }

    fn probe_against(&mut self, inside: Option<&DistroState>) -> Protection {
        let engine = self.engine_probe_command();
        let sandboxes = self.provision("probe", &[&self.config.linux_user.clone(), &self.config.system_drive.clone()]);
        let engine_output = self.run(&engine);
        let sandbox_output = self.run(&sandboxes);
        let protection = Protection::from_outputs(engine_output.as_ref(), sandbox_output.as_ref());
        self.state.probed_claude = inside.and_then(|d| d.claude.clone());
        self.state.probed_codex = inside.and_then(|d| d.codex.clone());
        self.state.probed_copilot = inside.and_then(|d| d.copilot.clone());
        self.state.last_probe = Some(protection.clone());
        self.save();
        protection
    }

    /// The cheap proof a launch makes: only the engine's Windows-programs
    /// proof is run again, and the sandbox checks of the last full probe are kept.
    fn probe_windows_programs(&mut self, last: &Protection) -> Protection {
        let engine = self.engine_probe_command();
        let output = self.run(&engine);
        let protection = Protection::from_parts(output.as_ref().and_then(parse_windows_programs), last.sandboxes.clone());
        self.state.last_probe = Some(protection.clone());
        self.save();
        protection
    }

    fn probed_tools_are_current(&self, inside: &DistroState) -> bool {
        self.state.probed_claude == inside.claude && self.state.probed_codex == inside.codex && self.state.probed_copilot == inside.copilot
    }
}

/// What the frame checks each time MANTRI opens on the WSL route: that
/// MANTRI's Linux system starts, and that Windows programs are still shut
/// out. The tools' sandbox probe is repeated only when a tool's version
/// changed since it last ran (or it never ran); see [`launch_check_after_stop`].
/// The engine makes the same Windows-programs proof itself when it opens
/// and refuses SENAPATI on its own; this tells the frame what to show.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LaunchCheck {
    /// MANTRI's Linux system started.
    pub distro_starts: bool,
    pub protection: Option<Protection>,
    pub senapati_allowed: bool,
    /// Plain words for the court panel.
    pub message: String,
}

pub fn launch_check(installer: &mut Installer) -> LaunchCheck {
    launch(installer, false)
}

/// The launch check after a session was stopped for safety: the full
/// protection probe is run again whatever the tool versions are.
pub fn launch_check_after_stop(installer: &mut Installer) -> LaunchCheck {
    launch(installer, true)
}

fn launch(installer: &mut Installer, full: bool) -> LaunchCheck {
    let facts = installer.detect();
    let Some(inside) = installer.distro_state(&facts).cloned() else {
        return LaunchCheck {
            distro_starts: false,
            protection: None,
            senapati_allowed: false,
            message: "MANTRI's Linux system did not start. Open setup to check it again.".into(),
        };
    };
    let last = installer.state.last_probe.clone().filter(|_| !full && installer.probed_tools_are_current(&inside));
    let protection = match last {
        Some(last) => installer.probe_windows_programs(&last),
        None => installer.probe_against(Some(&inside)),
    };
    let message = protection.statements.join(" ");
    LaunchCheck { distro_starts: true, senapati_allowed: protection.senapati_allowed, protection: Some(protection), message }
}

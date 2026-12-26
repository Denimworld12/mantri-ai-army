//! The WSL route end to end, against a made-up PC that answers with
//! outputs recorded in WSL's own formats (UTF-16 included, see
//! `tests/fixtures/README.md`) and changes as the installer works on it:
//! one approval, the restart and resuming after it, the Linux system and
//! everything in it, the protection probe, and what is skipped when it is
//! already there.

use std::cell::RefCell;
use std::io;
use std::path::PathBuf;

use mantri_installer::plan::{sha256_hex, PROVISION_SCRIPT};
use mantri_installer::protection::SENAPATI_REFUSED;
use mantri_installer::{launch_check, launch_check_after_stop, Command, Config, EngineBundle, Installer, Outcome, Output, Runner, Status, StepId};

fn fixture(name: &str) -> Vec<u8> {
    std::fs::read(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures").join(name)).unwrap()
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Wsl {
    NotInstalled,
    Inbox,
    Old,
    Current,
}

/// A PC, as far as the installer can see it.
struct Pc {
    windows: &'static str,
    virtualisation_on: bool,
    boot: u32,
    wsl: Wsl,
    /// WSL's Windows features are switched on and working.
    features_working: bool,
    /// Switched on during this boot: they work after the restart.
    features_pending: bool,
    declines_approval: bool,
    network: bool,
    distro: bool,
    user: bool,
    packages: bool,
    conf_written: bool,
    conf_applied: bool,
    engine_sha: Option<String>,
    claude: bool,
    codex: bool,
    claude_signed_in: bool,
    /// Copilot's version, if installed.
    copilot: Option<&'static str>,
    node: bool,
    python: bool,
    /// Windows programs can be started even with wsl.conf applied (a WSL fault).
    interop_leaks: bool,
    /// The system drive's line in /etc/fstab does not mount it.
    drive_mount_fails: bool,
    /// PowerShell cannot answer, so Windows says nothing about virtualisation.
    powershell_fails: bool,
    /// Before the restart, WSL gives the code it also gives for
    /// virtualisation switched off.
    hyperv_code_before_restart: bool,
    run_once: Option<String>,
    /// A command whose line contains this never finishes.
    hangs: Option<&'static str>,
    ran: Vec<Command>,
}

impl Pc {
    fn fresh() -> Pc {
        Pc {
            windows: "reg-currentversion-win11-23h2.txt",
            virtualisation_on: true,
            boot: 1,
            wsl: Wsl::NotInstalled,
            features_working: false,
            features_pending: false,
            declines_approval: false,
            network: true,
            distro: false,
            user: false,
            packages: false,
            conf_written: false,
            conf_applied: false,
            engine_sha: None,
            claude: false,
            codex: false,
            claude_signed_in: false,
            copilot: None,
            node: false,
            python: false,
            interop_leaks: false,
            drive_mount_fails: false,
            powershell_fails: false,
            hyperv_code_before_restart: false,
            run_once: None,
            hangs: None,
            ran: vec![],
        }
    }

    /// A PC MANTRI has set up already, Claude signed in.
    fn set_up(engine: &str) -> Pc {
        Pc {
            wsl: Wsl::Current,
            features_working: true,
            distro: true,
            user: true,
            packages: true,
            conf_written: true,
            conf_applied: true,
            engine_sha: Some(engine.to_string()),
            claude: true,
            codex: true,
            claude_signed_in: true,
            copilot: Some("1.0.128"),
            node: true,
            python: true,
            ..Pc::fresh()
        }
    }

    fn restart(&mut self) {
        self.boot += 1;
        if self.features_pending {
            self.features_pending = false;
            self.features_working = true;
        }
        // A restart of Windows restarts the Linux system too.
        self.conf_applied = self.conf_written;
    }

    fn vm_starts(&self) -> bool {
        self.virtualisation_on && self.features_working && self.wsl != Wsl::NotInstalled
    }

    fn answer(&mut self, command: &Command) -> io::Result<Output> {
        let ok = |stdout: Vec<u8>| Ok(Output { code: Some(0), stdout, stderr: vec![] });
        let fails = |code: i32, stdout: Vec<u8>| Ok(Output { code: Some(code), stdout, stderr: vec![] });
        let line = command.line();
        let args: Vec<&str> = command.args.iter().map(String::as_str).collect();
        if line.starts_with("reg.exe query") {
            return ok(fixture(self.windows));
        }
        if line.starts_with("reg.exe add") {
            self.run_once = Some(args[args.len() - 2].to_string());
            return ok(b"The operation completed successfully.\r\n".to_vec());
        }
        if line.starts_with("reg.exe delete") {
            self.run_once = None;
            return ok(vec![]);
        }
        if line.starts_with("powershell.exe") {
            if self.powershell_fails {
                return fails(1, b"Get-CimInstance : Access denied\r\n".to_vec());
            }
            let firmware = if self.virtualisation_on { "True" } else { "False" };
            let hypervisor = if self.vm_starts() { "True" } else { "False" };
            return ok(format!(
                "HypervisorPresent={hypervisor}\r\nVirtualizationFirmwareEnabled={firmware}\r\nLastBootUpTime=2026-12-17T0{}:00:00Z\r\n",
                self.boot
            )
            .into_bytes());
        }
        if command.program != "wsl.exe" {
            return Err(io::Error::new(io::ErrorKind::NotFound, line));
        }
        match args.as_slice() {
            ["--version"] => match self.wsl {
                Wsl::NotInstalled => fails(1, fixture("wsl-version-not-installed.utf16")),
                Wsl::Inbox => fails(-1, fixture("wsl-version-inbox.utf16")),
                Wsl::Old => ok(fixture("wsl-version-2.3.26.utf16")),
                Wsl::Current => ok(fixture("wsl-version-de-2.6.1.utf16")),
            },
            ["--list", "--verbose"] => {
                if self.distro {
                    ok(fixture("wsl-list-ubuntu-and-mantri.utf16"))
                } else {
                    fails(-1, fixture("wsl-list-none.utf16"))
                }
            }
            ["--install", "--no-distribution"] => {
                if self.declines_approval {
                    return fails(1, fixture("wsl-install-no-distribution-cancelled.utf16"));
                }
                if !self.features_working {
                    self.features_pending = true;
                }
                self.wsl = Wsl::Current;
                // Says it worked, though nothing works until the restart.
                ok(fixture("wsl-install-no-distribution-ok.utf16"))
            }
            ["--update"] | ["--update", "--web-download"] => {
                if !self.network && args.len() == 1 {
                    return fails(1, fixture("wsl-update-network.utf16"));
                }
                self.wsl = Wsl::Current;
                ok(b"The most recent version of Windows Subsystem for Linux is already installed.\r\n".to_vec())
            }
            ["--install", "Ubuntu-24.04", "--name", "MANTRI", "--location", _, "--no-launch", ..] => {
                if !self.virtualisation_on {
                    return fails(1, fixture("wsl-install-distro-virtualisation-off.utf16"));
                }
                if !self.vm_starts() {
                    if self.hyperv_code_before_restart {
                        return fails(1, fixture("wsl-install-distro-virtualisation-off.utf16"));
                    }
                    return fails(1, fixture("wsl-install-distro-feature-missing.utf16"));
                }
                self.distro = true;
                ok(fixture("wsl-install-distro-ok.utf16"))
            }
            ["--shutdown"] => {
                self.conf_applied = self.conf_written;
                ok(vec![])
            }
            ["-d", "MANTRI", "-u", "root", "--exec", "/bin/sh", "-s", "--", step, "mantri", "C:"] => {
                assert_eq!(command.stdin.as_deref(), Some(PROVISION_SCRIPT.as_bytes()), "the script goes on standard input");
                if !self.vm_starts() {
                    return fails(1, fixture("wsl-install-distro-feature-missing.utf16"));
                }
                match *step {
                    "check" => ok(self.check().into_bytes()),
                    "user" => {
                        self.user = true;
                        ok(vec![])
                    }
                    "packages" => {
                        self.packages = true;
                        ok(vec![])
                    }
                    "wslconf" => {
                        self.conf_written = true;
                        ok(vec![])
                    }
                    "claude" => {
                        self.claude = true;
                        ok(vec![])
                    }
                    "codex" => {
                        self.codex = true;
                        ok(vec![])
                    }
                    "copilot" => {
                        self.copilot = Some("1.0.130");
                        ok(vec![])
                    }
                    "node" => {
                        self.node = true;
                        ok(vec![])
                    }
                    "python" => {
                        self.python = true;
                        ok(vec![])
                    }
                    "probe" => ok(format!(
                        "mantri-probe=1\nuserns=yes\nclaude_sandbox={}\ncodex_sandbox={}\ncodex_windows_programs={}\ncopilot_sandbox={}\n",
                        if self.claude { "yes" } else { "absent" },
                        if self.codex { "yes" } else { "absent" },
                        if self.open() { "escaped" } else { "blocked" },
                        if self.copilot.is_some() { "per-session" } else { "absent" },
                    )
                    .into_bytes()),
                    other => panic!("unknown step {other}"),
                }
            }
            ["-d", "MANTRI", "-u", "root", "--exec", "/bin/sh", "-c", script] => {
                let bytes = command.stdin.clone().expect("the engine goes on standard input");
                let sha = sha256_hex(&bytes);
                assert!(script.contains(&sha), "the engine is checked against its SHA-256 before it is used");
                self.engine_sha = Some(sha);
                ok(vec![])
            }
            ["-d", "MANTRI", "-u", "mantri", "--cd", "~", "--exec", "/usr/local/bin/mantri-court", "probe", "--json"] => {
                if self.open() {
                    fails(1, br#"{"attempts":[{"detail":"it ran and answered","program":"/mnt/c/Windows/System32/cmd.exe","started":true,"way":"copy"}],"onWSL":true,"problems":["/mnt/c/Windows/System32/cmd.exe started (copy): it ran and answered."],"shut":false,"windowsDrives":["/mnt/c"]}"#.to_vec())
                } else {
                    ok(br#"{"attempts":[{"detail":"could not be started (Exec format error)","program":"/mnt/c/Windows/System32/cmd.exe","started":false,"way":"copy"}],"interopSetting":"false","onWSL":true,"problems":[],"shut":true,"windowsDrives":["/mnt/c"]}"#.to_vec())
                }
            }
            _ => panic!("unexpected command: {line}"),
        }
    }

    /// Windows programs can be started from the Linux system.
    fn open(&self) -> bool {
        !self.conf_applied || self.interop_leaks
    }

    fn check(&self) -> String {
        let yes = |b: bool| if b { "yes" } else { "no" };
        format!(
            "mantri-check=1\nmachine=x86_64\nuser={}\ndefault_user={}\npackages_missing={}\nwslconf={}\nwslconf_applied={}\ndrive_mounted={}\nengine_sha256={}\nclaude={}\ncodex={}\nclaude_signed_in={}\ncodex_signed_in={}\ncopilot={}\ncopilot_signed_in={}\ncopilot_min=1.0.125\nnode={}\npython={}\n",
            yes(self.user),
            if self.conf_written { "mantri" } else { "none" },
            if self.packages { "" } else { "bubblewrap socat libsqlite3-0" },
            if self.conf_written { "ok" } else { "missing" },
            yes(self.conf_applied),
            yes(!self.drive_mount_fails),
            self.engine_sha.clone().unwrap_or("none".into()),
            if self.claude { "2.1.351" } else { "none" },
            if self.codex { "0.166.0" } else { "none" },
            if self.claude { yes(self.claude_signed_in) } else { "unknown" },
            if self.codex { "no" } else { "unknown" },
            self.copilot.unwrap_or("none"),
            if self.copilot.is_some() { "no" } else { "unknown" },
            if self.node { "24.12.0" } else { "none" },
            if self.python { "3.12.3" } else { "none" },
        )
    }

    /// What the installer changed, leaving out what it only looked at.
    fn changes(&self) -> Vec<String> {
        self.ran
            .iter()
            .map(Command::line)
            .filter(|l| {
                !(l.starts_with("reg.exe query")
                    || l.starts_with("powershell.exe")
                    || l == "wsl.exe --version"
                    || l == "wsl.exe --list --verbose"
                    || l.contains("-- check ")
                    || l.contains("-- probe ")
                    || l.contains("mantri-court probe"))
            })
            .collect()
    }
}

struct FakePc(RefCell<Pc>);

impl Runner for FakePc {
    fn run(&self, command: &Command) -> io::Result<Output> {
        let mut pc = self.0.borrow_mut();
        pc.ran.push(command.clone());
        if pc.hangs.is_some_and(|h| command.line().contains(h)) {
            return Err(mantri_installer::runner::timed_out(command));
        }
        pc.answer(command)
    }
}

struct Setup {
    folder: PathBuf,
    engine: EngineBundle,
}

impl Setup {
    fn new(name: &str) -> Setup {
        let folder = std::env::temp_dir().join(format!("mantri-installer-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        std::fs::create_dir_all(&folder).unwrap();
        let path = folder.join("mantri-court");
        std::fs::write(&path, b"\x7fELF a stand-in for the Linux engine").unwrap();
        Setup { engine: EngineBundle::from_file(path).unwrap(), folder }
    }

    fn config(&self, resumed: bool) -> Config {
        Config {
            distro: "MANTRI".into(),
            release: "Ubuntu-24.04".into(),
            linux_user: "mantri".into(),
            location: r"C:\Users\Asha\AppData\Local\MANTRI\wsl".into(),
            system_drive: "C:".into(),
            engine: Some(self.engine.clone()),
            arch: "AMD64".into(),
            resume_exe: Some(r"C:\Users\Asha\AppData\Local\Programs\MANTRI\MANTRI.exe".into()),
            resume_args: vec!["--resume-setup".into()],
            state_path: self.folder.join("state.json"),
            resumed,
            toolchains: Default::default(),
        }
    }
}

impl Drop for Setup {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

fn status(cards: &[mantri_installer::Card], step: StepId) -> Status {
    cards.iter().find(|c| c.step == step).unwrap().status
}

#[test]
fn a_fresh_pc_needs_one_approval_and_one_restart_then_carries_on_by_itself() {
    let setup = Setup::new("fresh");
    let pc = FakePc(RefCell::new(Pc::fresh()));

    // Opening setup changes nothing: it shows what is needed.
    let mut installer = Installer::new(&pc, setup.config(false));
    let facts = installer.detect();
    let cards = installer.assess(&facts);
    assert_eq!(status(&cards, StepId::Windows), Status::Ready);
    assert_eq!(status(&cards, StepId::Virtualisation), Status::Ready);
    assert_eq!(status(&cards, StepId::WslFeature), Status::NeedsApproval);
    assert_eq!(status(&cards, StepId::Distro), Status::Waiting);
    let report = installer.run_setup(false);
    assert_eq!(report.outcome, Outcome::NeedsApproval);
    assert!(pc.0.borrow().changes().is_empty(), "{:?}", pc.0.borrow().changes());

    // Continue: the one approval; WSL says it worked; making the Linux
    // system shows it needs the restart; MANTRI sets itself to open again.
    let report = installer.run_setup(true);
    assert_eq!(report.outcome, Outcome::NeedsRestart, "{report:#?}");
    assert_eq!(status(&report.cards, StepId::WslFeature), Status::NeedsRestart);
    assert_eq!(
        pc.0.borrow().changes(),
        vec![
            "wsl.exe --install --no-distribution".to_string(),
            r"wsl.exe --install Ubuntu-24.04 --name MANTRI --location C:\Users\Asha\AppData\Local\MANTRI\wsl --no-launch".to_string(),
            r#"reg.exe add HKCU\Software\Microsoft\Windows\CurrentVersion\RunOnce /v "MANTRI setup" /t REG_SZ /d "!\"C:\Users\Asha\AppData\Local\Programs\MANTRI\MANTRI.exe\" --resume-setup" /f"#.to_string(),
        ]
    );
    assert!(installer.state.restart_requested);
    // Asking again before the restart asks for nothing new.
    let again = installer.run_setup(true);
    assert_eq!(again.outcome, Outcome::NeedsRestart);
    assert_eq!(pc.0.borrow().changes().iter().filter(|c| c.contains("--no-distribution")).count(), 1);

    // The restart. Windows opens MANTRI with --resume-setup; the saved state
    // is read back from disk by a new installer.
    pc.0.borrow_mut().restart();
    pc.0.borrow_mut().ran.clear();
    let mut installer = Installer::new(&pc, setup.config(true));
    let report = installer.run_setup(false);
    assert_eq!(report.outcome, Outcome::NeedsSignIn, "{report:#?}");
    assert_eq!(
        report.ran,
        vec![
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
            StepId::Protection
        ]
    );
    let changes = pc.0.borrow().changes();
    assert!(!changes.iter().any(|c| c.contains("--no-distribution")), "no second approval: {changes:?}");
    assert!(changes.contains(&"wsl.exe --shutdown".to_string()), "wsl.conf is applied by restarting WSL, because interop lives in the shared WSL2 kernel");
    assert!(!changes.iter().any(|c| c.contains("--terminate MANTRI")), "use a full shutdown, not a terminate");
    let protection = report.protection.unwrap();
    assert!(protection.senapati_allowed);
    assert_eq!(report.problem, None);
    for step in StepId::ALL {
        let expected = match step {
            StepId::ClaudeSignIn | StepId::CodexSignIn | StepId::CopilotSignIn => Status::NeedsYou,
            _ => Status::Ready,
        };
        assert_eq!(status(&report.cards, step), expected, "{step:?}");
    }
    assert!(!installer.state.restart_requested);

    // Signed in to Claude: ready, and nothing more is run.
    pc.0.borrow_mut().claude_signed_in = true;
    pc.0.borrow_mut().ran.clear();
    let report = Installer::new(&pc, setup.config(false)).run_setup(false);
    assert_eq!(report.outcome, Outcome::Ready);
    assert!(report.ran.is_empty());
    assert!(pc.0.borrow().changes().is_empty(), "{:?}", pc.0.borrow().changes());
}

#[test]
fn a_pc_that_already_has_everything_is_only_checked() {
    let setup = Setup::new("present");
    let pc = FakePc(RefCell::new(Pc::set_up(&setup.engine.sha256)));
    let report = Installer::new(&pc, setup.config(false)).run_setup(true);
    assert_eq!(report.outcome, Outcome::Ready, "{report:#?}");
    // Only the protection check runs, as it has never run here.
    assert_eq!(report.ran, vec![StepId::Protection]);
    assert!(pc.0.borrow().changes().is_empty(), "{:?}", pc.0.borrow().changes());
}

#[test]
fn a_new_engine_or_tool_version_is_installed_or_probed_again() {
    let setup = Setup::new("update");
    let pc = FakePc(RefCell::new(Pc::set_up("an older engine")));
    let report = Installer::new(&pc, setup.config(false)).run_setup(false);
    assert_eq!(report.outcome, Outcome::Ready);
    assert_eq!(report.ran, vec![StepId::Engine, StepId::Protection]);
    // Claude updated itself since: the probe runs again, and only it.
    pc.0.borrow_mut().ran.clear();
    let mut installer = Installer::new(&pc, setup.config(false));
    installer.state.probed_claude = Some("2.1.300".into());
    let report = installer.run_setup(false);
    assert_eq!(report.ran, vec![StepId::Protection]);
}

fn count_runs(pc: &FakePc, needle: &str) -> usize {
    pc.0.borrow().ran.iter().filter(|c| c.line().contains(needle)).count()
}

#[test]
fn a_launch_runs_only_the_cheap_checks_unless_a_tool_changed_or_a_session_was_stopped() {
    let setup = Setup::new("launch-cost");
    let pc = FakePc(RefCell::new(Pc::set_up(&setup.engine.sha256)));
    let mut installer = Installer::new(&pc, setup.config(false));
    installer.run_setup(false);

    // Versions unchanged: the engine's proof runs, the tools' sandbox probe does not,
    // and the check runs once (detect's), not again.
    pc.0.borrow_mut().ran.clear();
    let check = launch_check(&mut installer);
    assert!(check.distro_starts && check.senapati_allowed);
    assert_eq!(count_runs(&pc, "mantri-court probe"), 1);
    assert_eq!(count_runs(&pc, "-- probe "), 0);
    assert_eq!(count_runs(&pc, "-- check "), 1);
    // The sandbox statements of the last full probe are still told.
    assert!(check.message.contains("Codex works inside"), "{}", check.message);

    // A tool updated since the last probe: the full probe runs.
    installer.state.probed_codex = Some("0.0.1".into());
    pc.0.borrow_mut().ran.clear();
    launch_check(&mut installer);
    assert_eq!(count_runs(&pc, "-- probe "), 1);
    assert_eq!(count_runs(&pc, "-- check "), 1);

    // A session was stopped for safety: the full probe runs again, versions unchanged.
    pc.0.borrow_mut().ran.clear();
    launch_check_after_stop(&mut installer);
    assert_eq!(count_runs(&pc, "-- probe "), 1);
    assert_eq!(count_runs(&pc, "mantri-court probe"), 1);

    // The cheap launch still refuses SENAPATI when Windows programs can start.
    pc.0.borrow_mut().interop_leaks = true;
    pc.0.borrow_mut().ran.clear();
    let check = launch_check(&mut installer);
    assert_eq!(count_runs(&pc, "-- probe "), 0);
    assert!(!check.senapati_allowed);
    assert!(check.message.starts_with(SENAPATI_REFUSED));
}

#[test]
fn declining_the_approval_changes_nothing_and_says_so() {
    let setup = Setup::new("declined");
    let mut fresh = Pc::fresh();
    fresh.declines_approval = true;
    let pc = FakePc(RefCell::new(fresh));
    let mut installer = Installer::new(&pc, setup.config(false));
    let report = installer.run_setup(true);
    assert_eq!(report.outcome, Outcome::NeedsApproval, "{report:#?}");
    let card = report.cards.iter().find(|c| c.step == StepId::WslFeature).unwrap();
    assert!(card.message.starts_with("Last time, Windows' question was answered No"), "{}", card.message);
    assert_eq!(pc.0.borrow().changes(), vec!["wsl.exe --install --no-distribution".to_string()]);
    assert!(pc.0.borrow().run_once.is_none());
}

#[test]
fn virtualisation_switched_off_cannot_be_fixed_here_and_nothing_is_changed() {
    let setup = Setup::new("virt-off");
    let mut pc = Pc::fresh();
    pc.virtualisation_on = false;
    let pc = FakePc(RefCell::new(pc));
    let report = Installer::new(&pc, setup.config(false)).run_setup(true);
    assert_eq!(report.outcome, Outcome::CantFix);
    let card = report.cards.iter().find(|c| c.step == StepId::Virtualisation).unwrap();
    assert_eq!(card.status, Status::CantFix);
    assert!(card.message.contains("Codex does the building work"));
    assert!(pc.0.borrow().changes().is_empty());
}

#[test]
fn virtualisation_found_off_only_by_trying_is_still_reported() {
    // Windows said nothing useful about virtualisation, but WSL did when tried.
    let setup = Setup::new("virt-tried");
    let mut pc = Pc::fresh();
    pc.wsl = Wsl::Current;
    pc.features_working = true;
    pc.virtualisation_on = false;
    pc.powershell_fails = true;
    let pc = FakePc(RefCell::new(pc));
    let mut installer = Installer::new(&pc, setup.config(false));
    let facts = installer.detect();
    assert_eq!(installer.assess(&facts)[1].status, Status::Ready, "nothing known yet");
    // WSL's code means virtualisation off or the features not working: the
    // features are switched on, the PC restarted, and only then is it known.
    let report = installer.run_setup(false);
    assert_eq!(report.ran, vec![StepId::Distro]);
    assert_eq!(report.outcome, Outcome::NeedsApproval, "{report:#?}");
    let report = installer.run_setup(true);
    assert_eq!(report.outcome, Outcome::NeedsRestart, "{report:#?}");
    pc.0.borrow_mut().restart();
    let mut installer = Installer::new(&pc, setup.config(true));
    let report = installer.run_setup(true);
    assert_eq!(report.outcome, Outcome::CantFix, "{report:#?}");
    assert_eq!(status(&report.cards, StepId::Virtualisation), Status::CantFix);
    assert_eq!(status(&report.cards, StepId::WslFeature), Status::Ready);
    assert_eq!(pc.0.borrow().changes().iter().filter(|c| c.contains("--no-distribution")).count(), 1, "still one approval");
}

#[test]
fn an_old_windows_cannot_be_fixed_here() {
    let setup = Setup::new("old-windows");
    let mut pc = Pc::fresh();
    pc.windows = "reg-currentversion-win10-1909.txt";
    let pc = FakePc(RefCell::new(pc));
    let report = Installer::new(&pc, setup.config(false)).run_setup(true);
    assert_eq!(report.outcome, Outcome::CantFix);
    let card = &report.cards[0];
    assert_eq!(card.status, Status::CantFix);
    assert!(card.message.contains("Windows 10 1909 (build 18363.1958)") || card.message.contains("build 18363"), "{}", card.message);
}

#[test]
fn an_old_or_inbox_wsl_is_updated_with_no_prompt_falling_back_to_a_direct_download() {
    for (wsl, network) in [(Wsl::Inbox, true), (Wsl::Old, false)] {
        let setup = Setup::new("update-wsl");
        let mut pc = Pc::set_up(&setup.engine.sha256);
        pc.wsl = wsl;
        pc.distro = false;
        pc.network = network;
        let pc = FakePc(RefCell::new(pc));
        let report = Installer::new(&pc, setup.config(false)).run_setup(false);
        assert_eq!(report.ran[0], StepId::WslUpdate, "{report:#?}");
        let changes = pc.0.borrow().changes();
        assert_eq!(changes[0], "wsl.exe --update");
        if !network {
            assert_eq!(changes[1], "wsl.exe --update --web-download");
        }
        assert!(!changes.iter().any(|c| c.contains("--no-distribution")));
    }
}

#[test]
fn when_windows_programs_can_still_start_senapati_is_refused_but_the_rest_goes_on() {
    let setup = Setup::new("leak");
    let mut pc = Pc::set_up(&setup.engine.sha256);
    pc.interop_leaks = true;
    let pc = FakePc(RefCell::new(pc));
    let mut installer = Installer::new(&pc, setup.config(false));
    let report = installer.run_setup(false);
    assert_eq!(report.outcome, Outcome::Ready, "sign-ins and the rest still work: {report:#?}");
    assert_eq!(report.problem.as_deref(), Some(SENAPATI_REFUSED));
    let protection = report.protection.unwrap();
    assert!(!protection.senapati_allowed);
    let card = report.cards.iter().find(|c| c.step == StepId::Protection).unwrap();
    assert_eq!(card.status, Status::CantFix);
    assert_eq!(card.button.as_deref(), Some("Check again"));

    // Each launch checks again.
    let check = launch_check(&mut installer);
    assert!(check.distro_starts);
    assert!(!check.senapati_allowed);
    assert!(check.message.starts_with(SENAPATI_REFUSED));

    // Fixed: Check again runs the full probe, and the launch after it allows SENAPATI.
    pc.0.borrow_mut().interop_leaks = false;
    assert!(installer.probe().senapati_allowed);
    let check = launch_check(&mut installer);
    assert!(check.senapati_allowed);
}

#[test]
fn wsl_conf_written_but_not_yet_in_force_is_applied_by_restarting_only_mantris_linux_system() {
    let setup = Setup::new("conf-pending");
    let mut pc = Pc::set_up(&setup.engine.sha256);
    pc.conf_applied = false;
    let pc = FakePc(RefCell::new(pc));
    let report = Installer::new(&pc, setup.config(false)).run_setup(false);
    assert_eq!(report.ran, vec![StepId::WslConf, StepId::Protection]);
    assert!(report.protection.unwrap().senapati_allowed);
    assert!(pc.0.borrow().changes().contains(&"wsl.exe --shutdown".to_string()));
    let pc = pc.0.borrow();
    let shutdown = pc.ran.iter().find(|c| c.line() == "wsl.exe --shutdown").unwrap();
    assert_eq!(shutdown.timeout, mantri_installer::runner::SLOW);
}

#[test]
fn a_windows_drive_that_does_not_mount_shows_on_the_card_and_is_tried_once_more() {
    let setup = Setup::new("no-drive");
    let mut pc = Pc::set_up(&setup.engine.sha256);
    pc.drive_mount_fails = true;
    let pc = FakePc(RefCell::new(pc));
    let mut installer = Installer::new(&pc, setup.config(false));
    let facts = installer.detect();
    let card = installer.assess(&facts).into_iter().find(|c| c.step == StepId::WslConf).unwrap();
    assert_eq!(card.status, Status::Missing);
    assert!(card.message.contains("C: is not mounted at /mnt/c"), "{}", card.message);

    // One restart of MANTRI's Linux system to mount it; then setup stops and says why.
    let report = installer.run_setup(false);
    assert_eq!(report.outcome, Outcome::Failed, "{report:#?}");
    assert_eq!(report.ran, vec![StepId::WslConf]);
    assert!(report.problem.as_deref().unwrap_or_default().contains("is not mounted"), "{:?}", report.problem);
    assert_eq!(pc.0.borrow().changes(), vec!["wsl.exe -d MANTRI -u root --exec /bin/sh -s -- wslconf mantri C:".to_string(), "wsl.exe --shutdown".to_string()]);

    // Mounted: the card is ready and setup carries on.
    pc.0.borrow_mut().drive_mount_fails = false;
    let report = installer.run_setup(false);
    assert_eq!(report.outcome, Outcome::Ready, "{report:#?}");
    assert_eq!(status(&report.cards, StepId::WslConf), Status::Ready);
}

#[test]
fn a_step_that_never_finishes_ends_at_its_time_limit_and_says_so() {
    let setup = Setup::new("hangs");
    let mut pc = Pc::set_up(&setup.engine.sha256);
    pc.packages = false;
    pc.hangs = Some("-- packages ");
    let pc = FakePc(RefCell::new(pc));
    let mut installer = Installer::new(&pc, setup.config(false));
    let report = installer.run_setup(false);
    assert_eq!(report.outcome, Outcome::Failed, "{report:#?}");
    assert_eq!(report.ran, vec![StepId::Packages]);
    assert_eq!(
        report.problem.as_deref(),
        Some("wsl.exe did not finish within 30 minutes. Check your internet connection and try again.")
    );

    // Long steps get the long limit; the checks around them stay quick.
    let ran = &pc.0.borrow().ran;
    let limit = |part: &str| ran.iter().find(|c| c.line().contains(part)).unwrap().timeout;
    assert_eq!(limit("-- packages "), mantri_installer::runner::LONG);
    assert_eq!(limit("-- check "), mantri_installer::runner::SLOW);
    assert_eq!(limit("wsl.exe --version"), mantri_installer::runner::QUICK);
}

#[test]
fn launch_check_when_the_linux_system_does_not_start() {
    let setup = Setup::new("no-start");
    let mut pc = Pc::set_up(&setup.engine.sha256);
    pc.features_working = false;
    let pc = FakePc(RefCell::new(pc));
    let mut installer = Installer::new(&pc, setup.config(false));
    let check = launch_check(&mut installer);
    assert!(!check.distro_starts && !check.senapati_allowed);
    // What WSL said is kept, so setup shows the right card.
    assert!(installer.state.vm_error.is_some());
}

#[test]
fn sign_in_opens_each_tool_inside_mantris_linux_system() {
    let setup = Setup::new("sign-in");
    let pc = FakePc(RefCell::new(Pc::fresh()));
    let installer = Installer::new(&pc, setup.config(false));
    assert_eq!(
        installer.sign_in_command("codex").line(),
        "wsl.exe -d MANTRI -u mantri --cd ~ --exec /home/mantri/.local/bin/codex login --device-auth"
    );
    assert_eq!(
        installer.sign_in_command("claude").line(),
        "wsl.exe -d MANTRI -u mantri --cd ~ --exec /home/mantri/.local/bin/claude auth login"
    );
}

#[test]
fn the_code_wsl_also_gives_for_virtualisation_off_means_restart_right_after_the_approval() {
    let setup = Setup::new("hyperv-code");
    let mut fresh = Pc::fresh();
    fresh.hyperv_code_before_restart = true;
    let pc = FakePc(RefCell::new(fresh));
    let report = Installer::new(&pc, setup.config(false)).run_setup(true);
    assert_eq!(report.outcome, Outcome::NeedsRestart, "{report:#?}");
    assert_eq!(status(&report.cards, StepId::Virtualisation), Status::Ready);
    pc.0.borrow_mut().restart();
    let report = Installer::new(&pc, setup.config(true)).run_setup(false);
    assert_eq!(report.outcome, Outcome::NeedsSignIn, "{report:#?}");
}

#[test]
fn a_copilot_too_old_for_the_court_is_updated_and_left_out_toolchains_stay_out() {
    let setup = Setup::new("copilot-old");
    let mut pc = Pc::set_up(&setup.engine.sha256);
    pc.copilot = Some("1.0.120");
    pc.node = false;
    let pc = FakePc(RefCell::new(pc));
    let mut installer = Installer::new(&pc, setup.config(false));
    installer.config.toolchains.node = false;
    let facts = installer.detect();
    let cards = installer.assess(&facts);
    let copilot = cards.iter().find(|c| c.step == StepId::Copilot).unwrap();
    assert_eq!(copilot.status, Status::Missing);
    assert!(copilot.message.contains("older than 1.0.125"), "{}", copilot.message);
    assert_eq!(status(&cards, StepId::Node), Status::Ready, "left out, as chosen");
    let report = installer.run_setup(false);
    assert_eq!(report.ran, vec![StepId::Copilot, StepId::Protection]);
    assert_eq!(pc.0.borrow().copilot, Some("1.0.130"));
    assert!(!pc.0.borrow().node);
    assert!(report.protection.unwrap().statements.iter().any(|s| s.contains("Copilot's own check")));
}

#[test]
fn copilot_signs_in_inside_mantris_linux_system() {
    let setup = Setup::new("copilot-sign-in");
    let pc = FakePc(RefCell::new(Pc::fresh()));
    let installer = Installer::new(&pc, setup.config(false));
    assert_eq!(
        installer.sign_in_command("copilot").line(),
        "wsl.exe -d MANTRI -u mantri --cd ~ --exec /home/mantri/.local/bin/copilot login"
    );
}

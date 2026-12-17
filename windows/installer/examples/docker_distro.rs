//! The installer's Linux side, run for real against a Linux container that
//! stands in for MANTRI's WSL distribution: the proof `tests/docker/run.sh`
//! runs on a computer with Docker and no Windows.
//!
//!   cargo run --example docker_distro -- <container> <engine> [--expect-refused]
//!
//! Every `wsl.exe -d MANTRI -u <user> [--cd ~] --exec ...` the installer
//! runs becomes `docker exec -i -u <user> [-w <home>] <container> ...`, with
//! the same standard input; `wsl.exe --terminate MANTRI` restarts the
//! container, which is what makes WSL read `wsl.conf` again. The Windows
//! side (the Windows version, virtualisation, WSL itself and its list of
//! Linux systems) is answered as a PC where WSL works and MANTRI's Linux
//! system exists, since only a Windows PC can answer it for real.
//!
//! Prints the installer's report as JSON. Exits 0 when the run ended as
//! expected: everything installed and the protection probe passed (or,
//! with `--expect-refused`, the probe refused SENAPATI).

use std::io;
use std::path::PathBuf;
use std::process::ExitCode;

use mantri_installer::runner::SystemRunner;
use mantri_installer::{Command, Config, EngineBundle, Installer, Outcome, Output, Runner};

struct DockerRunner {
    container: String,
    ran: std::cell::RefCell<Vec<String>>,
}

impl DockerRunner {
    fn windows_answer(&self, command: &Command) -> Option<Output> {
        let ok = |text: &str| Output { code: Some(0), stdout: text.as_bytes().to_vec(), stderr: vec![] };
        let line = command.line();
        if line.starts_with("reg.exe query") {
            return Some(ok("HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\r\n    CurrentBuild    REG_SZ    26100\r\n    DisplayVersion    REG_SZ    24H2\r\n    UBR    REG_DWORD    0xa6c\r\n"));
        }
        if line.starts_with("powershell.exe") {
            return Some(ok("HypervisorPresent=True\r\nVirtualizationFirmwareEnabled=False\r\nLastBootUpTime=2026-12-17T08:00:00Z\r\n"));
        }
        if line == "wsl.exe --version" {
            return Some(ok("WSL version: 2.6.1.0\r\nKernel version: 6.6.87.2-1\r\n"));
        }
        if line == "wsl.exe --list --verbose" {
            return Some(ok("  NAME      STATE           VERSION\r\n* MANTRI    Running         2\r\n"));
        }
        None
    }
}

impl Runner for DockerRunner {
    fn run(&self, command: &Command) -> io::Result<Output> {
        self.ran.borrow_mut().push(command.line());
        if let Some(output) = self.windows_answer(command) {
            return Ok(output);
        }
        let args: Vec<&str> = command.args.iter().map(String::as_str).collect();
        let docker = match args.as_slice() {
            ["--terminate", "MANTRI"] => Command::new("docker", &["restart", "-t", "1", &self.container]),
            ["-d", "MANTRI", "-u", user, rest @ ..] => {
                let mut docker = Command::new("docker", &["exec", "-i", "-u", user]);
                let rest = match rest {
                    ["--cd", "~", rest @ ..] => {
                        let home = if *user == "root" { "/root".to_string() } else { format!("/home/{user}") };
                        docker = docker.arg("-w").arg(home);
                        rest
                    }
                    rest => rest,
                };
                let ["--exec", program @ ..] = rest else {
                    return Err(io::Error::other(format!("not a command MANTRI's installer runs: {}", command.line())));
                };
                docker = docker.arg(self.container.clone());
                for arg in program {
                    docker = docker.arg(*arg);
                }
                docker
            }
            _ => return Err(io::Error::other(format!("not answered here: {}", command.line()))),
        };
        let docker = Command { stdin: command.stdin.clone(), ..docker };
        let output = SystemRunner.run(&docker)?;
        if args.first() == Some(&"--terminate") {
            // Wait for the restarted container to take commands again.
            for _ in 0..50 {
                let probe = Command::new("docker", &["exec", &self.container, "true"]);
                if SystemRunner.run(&probe).map(|o| o.ok()).unwrap_or(false) {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(200));
            }
        }
        Ok(output)
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (Some(container), Some(engine)) = (args.first(), args.get(1)) else {
        eprintln!("usage: docker_distro <container> <engine> [--expect-refused]");
        return ExitCode::from(64);
    };
    let expect_refused = args.iter().any(|a| a == "--expect-refused");
    let folder = std::env::temp_dir().join(format!("mantri-installer-docker-{}", std::process::id()));
    let config = Config {
        distro: "MANTRI".into(),
        release: "Ubuntu-24.04".into(),
        linux_user: "mantri".into(),
        location: r"C:\Users\Proof\AppData\Local\MANTRI\wsl".into(),
        system_drive: "C:".into(),
        engine: Some(EngineBundle::from_file(PathBuf::from(engine)).expect("the engine can be read")),
        arch: "AMD64".into(),
        resume_exe: None,
        resume_args: vec![],
        state_path: folder.join("state.json"),
        resumed: false,
        toolchains: Default::default(),
    };
    let runner = DockerRunner { container: container.clone(), ran: Default::default() };
    let mut installer = Installer::new(&runner, config);
    let first = installer.run_setup(true);
    // A second run must find everything in place and change nothing.
    let before = runner.ran.borrow().len();
    let second = installer.run_setup(true);
    let changed_again: Vec<String> = runner.ran.borrow()[before..]
        .iter()
        .filter(|l| !(l.contains("-- check ") || l.contains("-- probe ") || l.contains("mantri-court probe") || l.starts_with("reg.exe") || l.starts_with("powershell.exe") || l.starts_with("wsl.exe --")))
        .cloned()
        .collect();
    let _ = std::fs::remove_dir_all(&folder);
    println!("{}", serde_json::to_string_pretty(&serde_json::json!({ "first": first, "second": second, "changed_on_second_run": changed_again, "commands": *runner.ran.borrow() })).unwrap());

    let installed = matches!(first.outcome, Outcome::Ready | Outcome::NeedsSignIn);
    let allowed = first.protection.as_ref().is_some_and(|p| p.senapati_allowed);
    let ok = installed && second.ran.is_empty() && changed_again.is_empty() && allowed != expect_refused;
    if !ok {
        eprintln!(
            "not as expected: outcome {:?}, SENAPATI allowed {allowed} (expected {}), second run ran {:?}, changed {:?}, problem {:?}",
            first.outcome, !expect_refused, second.ran, changed_again, first.problem
        );
        return ExitCode::from(1);
    }
    ExitCode::SUCCESS
}

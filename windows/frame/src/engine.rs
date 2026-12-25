//! The engine: `mantri-court serve --stdio`, held by the frame for as long as
//! the window is open.
//!
//! On Windows it runs in MANTRI's own Linux system:
//! `wsl.exe -d MANTRI --exec /opt/mantri/bin/mantri-court serve --stdio`.
//! Holding that child also keeps the Linux system running, so WSL's own
//! settings never need changing. For development, and to prove the frame on
//! a Mac or on Linux, it can start a local `mantri-court` instead.
//!
//! Developer settings, all optional, read from the environment:
//!
//! - `MANTRI_FRAME_ENGINE`: `wsl` or `local`. `wsl` on Windows, `local` elsewhere.
//! - `MANTRI_FRAME_ENGINE_PATH`: the engine program. On the WSL route, its
//!   path inside the Linux system (`/opt/mantri/bin/mantri-court`); on the
//!   local route, a path or a name looked up on `PATH` (`mantri-court`).
//! - `MANTRI_FRAME_DISTRO`: the Linux system's name on the WSL route (`MANTRI`).
//!
//! The local route passes the frame's own environment on, so `MANTRI_DATA_DIR`
//! and the engine's other settings reach it.

use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use crate::paths::Route;
use crate::protocol::{Greeting, CONTRACT_VERSION};

/// Where the installer puts the engine inside MANTRI's Linux system.
pub const DEFAULT_LINUX_ENGINE: &str = "/opt/mantri/bin/mantri-court";
/// The name of MANTRI's own Linux system.
pub const DEFAULT_DISTRO: &str = "MANTRI";

/// How long the engine is given to end its sessions once its input closes,
/// before the frame ends the process itself. The engine gives each session a
/// few seconds and its output two more.
pub const SHUTDOWN_GRACE: Duration = Duration::from_secs(20);

/// How to start the engine.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EngineSpec {
    pub program: String,
    pub args: Vec<String>,
    /// Added to the environment the frame passes on.
    pub env: Vec<(String, String)>,
    pub route: Route,
}

impl EngineSpec {
    /// The engine the settings ask for, given a way to read them.
    pub fn from_settings(setting: impl Fn(&str) -> Option<String>) -> Result<EngineSpec, String> {
        let setting = |name: &str| setting(name).filter(|value| !value.trim().is_empty());
        let route =
            setting("MANTRI_FRAME_ENGINE").unwrap_or_else(|| if cfg!(windows) { "wsl" } else { "local" }.into());
        let serve = ["serve", "--stdio"].map(String::from);
        match route.as_str() {
            "local" => Ok(EngineSpec {
                program: setting("MANTRI_FRAME_ENGINE_PATH").unwrap_or_else(|| "mantri-court".into()),
                args: serve.to_vec(),
                env: vec![],
                route: Route::Local,
            }),
            "wsl" => {
                let distro = setting("MANTRI_FRAME_DISTRO").unwrap_or_else(|| DEFAULT_DISTRO.into());
                let engine = setting("MANTRI_FRAME_ENGINE_PATH").unwrap_or_else(|| DEFAULT_LINUX_ENGINE.into());
                let mut args = vec!["-d".to_string(), distro.clone(), "--exec".into(), engine];
                args.extend(serve);
                Ok(EngineSpec {
                    program: "wsl.exe".into(),
                    args,
                    // wsl.exe's own messages in UTF-8 rather than UTF-16.
                    env: vec![("WSL_UTF8".into(), "1".into())],
                    route: Route::Wsl { distro },
                })
            }
            other => Err(format!("MANTRI_FRAME_ENGINE is \"{other}\"; it can be \"wsl\" or \"local\".")),
        }
    }
}

/// What is missing before the engine can start on the WSL route.
#[derive(Debug, PartialEq, Eq)]
pub enum Missing {
    Wsl(String),
    Distro(String),
}

impl Missing {
    pub fn message(&self) -> String {
        match self {
            Missing::Wsl(detail) => format!(
                "MANTRI's Linux system cannot start on this PC: Windows Subsystem for Linux is not installed or not working ({detail}). Run MANTRI's setup to install it."
            ),
            Missing::Distro(distro) => format!(
                "MANTRI's own Linux system ({distro}) is not on this PC yet. Run MANTRI's setup to create it, then open MANTRI again."
            ),
        }
    }
}

/// Checks that WSL works and has the distribution, before the engine is started in it.
pub fn check_wsl(distro: &str) -> Result<(), Missing> {
    let mut command = Command::new("wsl.exe");
    command.args(["--list", "--quiet"]).env("WSL_UTF8", "1");
    hide_console(&mut command);
    let output = command.output().map_err(|error| Missing::Wsl(error.to_string()))?;
    missing(output.status.success(), &output.stdout, &output.stderr, distro)
}

/// WSL error codes (the end of its "Error code: Wsl/…" line, or a bare
/// `0x8…`) that mean WSL itself is not installed or not working.
const WSL_MISSING_CODES: [&str; 5] = [
    "WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED",
    "ERROR_LINUX_SUBSYSTEM_NOT_PRESENT",
    "0X8007019E",
    "WSL_E_VM_MODE_NOT_SUPPORTED",
    "WSL_E_WSL2_NEEDS_KERNEL_UPDATE",
];

/// WSL error codes that mean WSL works but has no such distribution.
const NO_DISTRO_CODES: [&str; 3] = ["WSL_E_DEFAULT_DISTRO_NOT_FOUND", "WSL_E_DISTRO_NOT_FOUND", "0X8007017E"];

/// What `wsl.exe --list --quiet` says is missing, from whether it succeeded
/// and what it printed. WSL's words are in the PC's language, so its error
/// codes are read first and its English words only as a fallback:
///
/// - the distribution is listed: nothing is missing, whatever the exit;
/// - it succeeded, or failed and printed nothing on standard output: WSL
///   works and the distribution is missing (with none at all, wsl.exe fails);
/// - it failed saying WSL is not installed: WSL is missing;
/// - it failed saying there is no distribution: the distribution is missing;
/// - it failed saying anything else: WSL is not working, and what it said is
///   passed on.
pub fn missing(success: bool, stdout: &[u8], stderr: &[u8], distro: &str) -> Result<(), Missing> {
    if distributions(stdout).iter().any(|name| name.eq_ignore_ascii_case(distro)) {
        return Ok(());
    }
    let out = decode(stdout).trim().trim_start_matches('\u{feff}').trim().to_string();
    if success {
        return Err(Missing::Distro(distro.to_string()));
    }
    let err = decode(stderr).trim().trim_start_matches('\u{feff}').trim().to_string();
    let said = [err.as_str(), out.as_str()].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join("\n");
    let upper = said.to_ascii_uppercase();
    let lower = said.to_lowercase();
    let has_code = |codes: &[&str]| codes.iter().any(|code| upper.contains(code));
    if has_code(&WSL_MISSING_CODES) || (!has_code(&NO_DISTRO_CODES) && lower.contains("is not installed")) {
        return Err(Missing::Wsl(said));
    }
    if out.is_empty() || has_code(&NO_DISTRO_CODES) || lower.contains("no installed distributions") {
        return Err(Missing::Distro(distro.to_string()));
    }
    Err(Missing::Wsl(said))
}

/// The names `wsl.exe --list --quiet` prints, in UTF-8 or, from a WSL that
/// ignores `WSL_UTF8`, UTF-16.
pub fn distributions(output: &[u8]) -> Vec<String> {
    decode(output)
        .lines()
        .map(|line| line.trim().trim_start_matches('\u{feff}').to_string())
        .filter(|l| !l.is_empty())
        .collect()
}

fn decode(bytes: &[u8]) -> String {
    let looks_utf16 = bytes.len() >= 2
        && (bytes.starts_with(&[0xff, 0xfe]) || bytes.iter().skip(1).step_by(2).take(8).all(|&b| b == 0));
    if looks_utf16 {
        let units: Vec<u16> = bytes.as_chunks::<2>().0.iter().map(|&pair| u16::from_le_bytes(pair)).collect();
        String::from_utf16_lossy(&units)
    } else {
        String::from_utf8_lossy(bytes).into_owned()
    }
}

/// What the engine says, as the frame hears it.
#[derive(Debug)]
pub enum FromEngine {
    /// The handshake is done; commands may be sent.
    Ready,
    /// One `CourtEvent`, as the JSON line it came in.
    Event(String),
    /// The engine would not open, and why. It ends next.
    Refused(String),
    /// The engine has ended: its exit status, and the last of what it wrote to standard error.
    Ended { status: Option<ExitStatus>, errors: String },
}

/// The engine, running.
pub struct Engine {
    child: Arc<Mutex<Child>>,
    input: Arc<Mutex<Option<ChildStdin>>>,
    errors: Arc<Mutex<VecDeque<String>>>,
    pid: u32,
}

/// The most lines of the engine's standard error kept to say why it ended.
const ERROR_LINES: usize = 40;

impl Engine {
    /// Starts the engine and listens to it. Everything it says arrives on
    /// `heard`, `Ended` last; an engine that does not greet as the court
    /// does is refused and told to end.
    pub fn start(spec: &EngineSpec, heard: Sender<FromEngine>) -> std::io::Result<Engine> {
        let mut command = Command::new(&spec.program);
        command
            .args(&spec.args)
            .envs(spec.env.iter().cloned())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        hide_console(&mut command);
        let mut child = command.spawn()?;
        let pid = child.id();
        let output = child.stdout.take().expect("piped");
        let error_output = child.stderr.take().expect("piped");
        let engine = Engine {
            input: Arc::new(Mutex::new(child.stdin.take())),
            child: Arc::new(Mutex::new(child)),
            errors: Arc::new(Mutex::new(VecDeque::new())),
            pid,
        };

        let errors = engine.errors.clone();
        let error_reader = thread::Builder::new().name("engine-errors".into()).spawn(move || {
            for line in BufReader::new(error_output).lines() {
                let Ok(line) = line else { break };
                eprintln!("engine: {line}");
                let mut errors = errors.lock().unwrap();
                if errors.len() == ERROR_LINES {
                    errors.pop_front();
                }
                errors.push_back(line);
            }
        })?;

        let (input, child, errors) = (engine.input.clone(), engine.child.clone(), engine.errors.clone());
        thread::Builder::new().name("engine-output".into()).spawn(move || {
            listen(output, &input, &heard);
            // The engine has closed its output: wait for it to end, and for
            // the last of its errors, then say so.
            let status = wait(&child, None);
            let _ = error_reader.join();
            let errors = errors.lock().unwrap().iter().cloned().collect::<Vec<_>>().join("\n");
            let _ = heard.send(FromEngine::Ended { status, errors });
        })?;
        Ok(engine)
    }

    /// Sends one `CourtCommand`, as a line of JSON. `false` once the engine
    /// no longer takes input.
    pub fn send(&self, command: &str) -> bool {
        let mut input = self.input.lock().unwrap();
        let Some(stdin) = input.as_mut() else { return false };
        let written =
            stdin.write_all(command.as_bytes()).and_then(|_| stdin.write_all(b"\n")).and_then(|_| stdin.flush());
        if written.is_err() {
            *input = None;
        }
        written.is_ok()
    }

    /// The engine's process id.
    pub fn pid(&self) -> u32 {
        self.pid
    }

    /// Ends the engine as the window closes: its input closes, which tells it
    /// to end every session it started and then itself. One that has not
    /// ended after `grace` is ended by force. Returns how it ended.
    pub fn shut_down(&self, grace: Duration) -> Option<ExitStatus> {
        self.input.lock().unwrap().take();
        if let Some(status) = wait(&self.child, Some(grace)) {
            return Some(status);
        }
        eprintln!("The engine (process {}) did not end within {grace:?} of its input closing; ending it.", self.pid);
        let _ = self.child.lock().unwrap().kill();
        wait(&self.child, Some(Duration::from_secs(5)))
    }
}

/// Reads the engine's lines: the greeting first, then one event each.
fn listen(output: impl Read, input: &Mutex<Option<ChildStdin>>, heard: &Sender<FromEngine>) {
    let mut lines = BufReader::new(output).lines();
    let Some(Ok(first)) = lines.next() else { return };
    let refusal = match Greeting::parse(first.trim_end_matches('\r')) {
        Some(Greeting::Hello { contract_version }) if contract_version == CONTRACT_VERSION => None,
        Some(Greeting::Hello { contract_version }) => Some(format!(
            "MANTRI's engine speaks contract {contract_version}, and this window speaks {CONTRACT_VERSION}. Update MANTRI so that both are the same version."
        )),
        Some(Greeting::Refused { reason }) => Some(reason),
        None => Some(format!("MANTRI's engine did not greet the window. It said: {first}")),
    };
    if let Some(reason) = refusal {
        input.lock().unwrap().take();
        let _ = heard.send(FromEngine::Refused(reason));
        // Whatever else it says is not the court's.
        for _ in lines {}
        return;
    }
    {
        let mut input = input.lock().unwrap();
        let said = input.as_mut().map(|stdin| {
            stdin
                .write_all(Greeting::ours().as_bytes())
                .and_then(|_| stdin.write_all(b"\n"))
                .and_then(|_| stdin.flush())
        });
        if !matches!(said, Some(Ok(()))) {
            *input = None;
        }
    }
    let _ = heard.send(FromEngine::Ready);
    for line in lines {
        let Ok(line) = line else { break };
        let line = line.trim_end_matches('\r');
        if line.starts_with('{') {
            let _ = heard.send(FromEngine::Event(line.to_string()));
        } else if !line.trim().is_empty() {
            eprintln!("engine (not an event): {line}");
        }
    }
}

/// Waits for the child to end, for at most `limit` when one is given.
fn wait(child: &Mutex<Child>, limit: Option<Duration>) -> Option<ExitStatus> {
    let started = Instant::now();
    loop {
        match child.lock().unwrap().try_wait() {
            Ok(Some(status)) => return Some(status),
            Ok(None) => {}
            Err(_) => return None,
        }
        if limit.is_some_and(|limit| started.elapsed() >= limit) {
            return None;
        }
        thread::sleep(Duration::from_millis(50));
    }
}

/// A Windows program started from the window gets no console window of its own.
fn hide_console(command: &mut Command) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    #[cfg(not(windows))]
    let _ = command;
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn spec(settings: &[(&str, &str)]) -> Result<EngineSpec, String> {
        let settings: HashMap<String, String> = settings.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        EngineSpec::from_settings(|name| settings.get(name).cloned())
    }

    #[test]
    fn the_wsl_route_starts_the_engine_in_mantris_linux_system() {
        let spec = spec(&[("MANTRI_FRAME_ENGINE", "wsl")]).unwrap();
        assert_eq!(spec.program, "wsl.exe");
        assert_eq!(spec.args, ["-d", "MANTRI", "--exec", "/opt/mantri/bin/mantri-court", "serve", "--stdio"]);
        assert_eq!(spec.env, [("WSL_UTF8".to_string(), "1".to_string())]);
        assert_eq!(spec.route, Route::Wsl { distro: "MANTRI".into() });
    }

    #[test]
    fn the_wsl_route_takes_another_distro_and_engine() {
        let spec = spec(&[
            ("MANTRI_FRAME_ENGINE", "wsl"),
            ("MANTRI_FRAME_DISTRO", "Test"),
            ("MANTRI_FRAME_ENGINE_PATH", "/x/court"),
        ])
        .unwrap();
        assert_eq!(spec.args, ["-d", "Test", "--exec", "/x/court", "serve", "--stdio"]);
        assert_eq!(spec.route, Route::Wsl { distro: "Test".into() });
    }

    #[test]
    fn the_local_route_starts_a_local_engine() {
        let spec =
            spec(&[("MANTRI_FRAME_ENGINE", "local"), ("MANTRI_FRAME_ENGINE_PATH", "/build/mantri-court")]).unwrap();
        assert_eq!(
            (spec.program.as_str(), spec.args.as_slice()),
            ("/build/mantri-court", ["serve", "--stdio"].map(String::from).as_slice())
        );
        assert_eq!(spec.route, Route::Local);
        let named = self::spec(&[("MANTRI_FRAME_ENGINE", "local")]).unwrap();
        assert_eq!(named.program, "mantri-court");
    }

    #[test]
    fn the_route_follows_the_system_unless_set() {
        let spec = spec(&[("MANTRI_FRAME_ENGINE", " ")]).unwrap();
        assert_eq!(spec.route == Route::Local, !cfg!(windows));
        assert!(self::spec(&[("MANTRI_FRAME_ENGINE", "docker")]).unwrap_err().contains("\"docker\""));
    }

    #[test]
    fn distributions_are_read_in_utf8_and_utf16() {
        assert_eq!(distributions(b"Ubuntu\r\nMANTRI\r\n"), ["Ubuntu", "MANTRI"]);
        let utf16: Vec<u8> = "\u{feff}Ubuntu-24.04\r\nMANTRI\r\n".encode_utf16().flat_map(u16::to_le_bytes).collect();
        assert_eq!(distributions(&utf16), ["Ubuntu-24.04", "MANTRI"]);
        let no_bom: Vec<u8> = "MANTRI\r\n".encode_utf16().flat_map(u16::to_le_bytes).collect();
        assert_eq!(distributions(&no_bom), ["MANTRI"]);
        assert!(distributions(b"").is_empty());
    }

    fn utf16(text: &str) -> Vec<u8> {
        text.encode_utf16().flat_map(u16::to_le_bytes).collect()
    }

    /// `wsl --list --quiet` on a PC with WSL and no distribution at all (exit 1).
    const NO_DISTROS: &str = "Windows Subsystem for Linux has no installed distributions.\r\nYou can resolve this by installing a distribution with the instructions below:\r\n\r\nUse 'wsl.exe --list --online' to list available distributions\r\nand 'wsl.exe --install <Distro>' to install.\r\n\r\nError code: Wsl/WSL_E_DEFAULT_DISTRO_NOT_FOUND\r\n";
    /// The same in German, without the code line, as an older WSL prints it.
    const NO_DISTROS_GERMAN: &str = "Das Windows-Subsystem für Linux verfügt über keine installierten Distributionen.\r\n";
    /// The `wsl.exe` stub Windows ships before WSL is installed (exit 1).
    const STUB: &str = "Windows Subsystem for Linux is not installed. You can install by running 'wsl.exe --install'.\r\nFor more information please visit https://aka.ms/wslinstall\r\n";
    /// WSL with its Windows feature switched off, in German, with the code line.
    const FEATURE_OFF_GERMAN: &str = "Die optionale Komponente des Windows-Subsystems für Linux ist nicht aktiviert.\r\nFehlercode: Wsl/WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED\r\n";

    #[test]
    fn wsl_without_any_distribution_is_a_missing_distro_in_any_language() {
        let distro = || Err(Missing::Distro("MANTRI".into()));
        assert_eq!(missing(false, &utf16(NO_DISTROS), b"", "MANTRI"), distro());
        assert_eq!(missing(false, NO_DISTROS.as_bytes(), b"", "MANTRI"), distro());
        assert_eq!(missing(false, b"", &utf16(NO_DISTROS), "MANTRI"), distro());
        // Nothing on standard output: no names, whatever the language on standard error.
        assert_eq!(missing(false, b"", &utf16(NO_DISTROS_GERMAN), "MANTRI"), distro());
        assert_eq!(missing(false, b"", b"", "MANTRI"), distro());
        assert_eq!(missing(true, b"", b"", "MANTRI"), distro());
    }

    #[test]
    fn wsl_not_installed_is_missing_wsl_with_what_it_said() {
        let Err(Missing::Wsl(said)) = missing(false, &utf16(STUB), b"", "MANTRI") else { panic!("not missing WSL") };
        assert!(said.starts_with("Windows Subsystem for Linux is not installed."), "{said}");
        let Err(Missing::Wsl(said)) = missing(false, b"", &utf16(FEATURE_OFF_GERMAN), "MANTRI") else {
            panic!("not missing WSL")
        };
        assert!(said.contains("WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED"), "{said}");
        let Err(Missing::Wsl(said)) = missing(false, b"Catastrophic failure\r\n", b"", "MANTRI") else {
            panic!("not missing WSL")
        };
        assert_eq!(said, "Catastrophic failure");
    }

    #[test]
    fn a_listed_distro_is_there_whatever_the_exit() {
        assert_eq!(missing(true, &utf16("\u{feff}Ubuntu\r\nMANTRI\r\n"), b"", "MANTRI"), Ok(()));
        assert_eq!(missing(false, &utf16("MANTRI\r\n"), b"", "MANTRI"), Ok(()));
        assert_eq!(missing(true, b"mantri\n", b"", "MANTRI"), Ok(()));
    }

    #[test]
    fn other_distros_without_mantri_are_a_missing_distro() {
        assert_eq!(missing(true, &utf16("Ubuntu-24.04\r\nDebian\r\n"), b"", "MANTRI"), Err(Missing::Distro("MANTRI".into())));
        assert_eq!(missing(true, b"MANTRI-old\n", b"", "MANTRI"), Err(Missing::Distro("MANTRI".into())));
    }

    #[test]
    fn what_is_missing_is_said_plainly() {
        assert!(Missing::Distro("MANTRI".into()).message().contains("Run MANTRI's setup to create it"));
        assert!(Missing::Wsl("not found".into()).message().contains("Windows Subsystem for Linux is not installed"));
    }
}

//! What is already on the PC, read from real command output.
//!
//! Every reader here takes the bytes a command printed and its exit code,
//! so each can be tested with outputs recorded from Windows. Nothing is
//! guessed from a version number when it can be found out by asking.

use serde::{Deserialize, Serialize};

use crate::runner::{Command, Output, Runner};
use crate::text;

// MARK: - Windows

/// The Windows version, from the registry.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WindowsVersion {
    /// As the registry says, which on Windows 11 still reads "Windows 10 ...".
    pub product: String,
    /// "23H2" and the like; empty on old builds.
    pub display_version: String,
    pub build: u32,
    /// The update revision: the number after the build.
    pub revision: u32,
    /// `x64`, `arm64` or `x86`.
    pub arch: String,
}

/// WSL 2 needs Windows 10 version 2004 (build 19041) or later, any edition.
pub const WSL2_MIN_BUILD: u32 = 19041;

impl WindowsVersion {
    pub fn is_windows_11(&self) -> bool {
        self.build >= 22000
    }

    /// "Windows 11 23H2 (build 22631.4602)", with the right name for the build.
    pub fn describe(&self) -> String {
        let name = if self.is_windows_11() { "Windows 11" } else { "Windows 10" };
        let version = if self.display_version.is_empty() { String::new() } else { format!(" {}", self.display_version) };
        format!("{name}{version} (build {}.{})", self.build, self.revision)
    }
}

/// The command that reads the Windows version.
pub fn windows_version_command() -> Command {
    Command::new("reg.exe", &["query", r"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion"])
}

/// Reads `reg query ...\CurrentVersion`. `arch` is from
/// `PROCESSOR_ARCHITEW6432`, else `PROCESSOR_ARCHITECTURE`.
pub fn parse_windows_version(output: &Output, arch: &str) -> Option<WindowsVersion> {
    if !output.ok() {
        return None;
    }
    let text = output.stdout_text();
    let value = |name: &str| -> Option<String> {
        text::lines(&text).find_map(|line| {
            let mut parts = line.split_whitespace();
            if parts.next()? != name {
                return None;
            }
            let kind = parts.next()?;
            if !kind.starts_with("REG_") {
                return None;
            }
            Some(parts.collect::<Vec<_>>().join(" "))
        })
    };
    let number = |raw: String| -> Option<u32> {
        match raw.strip_prefix("0x") {
            Some(hex) => u32::from_str_radix(hex, 16).ok(),
            None => raw.parse().ok(),
        }
    };
    Some(WindowsVersion {
        product: value("ProductName").unwrap_or_default(),
        display_version: value("DisplayVersion").unwrap_or_default(),
        build: value("CurrentBuild").or_else(|| value("CurrentBuildNumber")).and_then(number)?,
        revision: value("UBR").and_then(number).unwrap_or(0),
        arch: match arch.to_ascii_uppercase().as_str() {
            "AMD64" | "X64" => "x64",
            "ARM64" => "arm64",
            "X86" => "x86",
            _ => "unknown",
        }
        .to_string(),
    })
}

// MARK: - Virtualisation and the boot

/// Whether the PC can run virtual machines, and when it last started.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Virtualisation {
    /// A hypervisor is running already (Hyper-V, or WSL 2 itself).
    pub hypervisor_present: Option<bool>,
    /// The firmware has virtualisation on. Reads false once a hypervisor
    /// runs, so `hypervisor_present` is looked at first.
    pub firmware_enabled: Option<bool>,
    /// When Windows last started, as Windows writes it. A change means the
    /// PC was restarted.
    pub last_boot: Option<String>,
}

impl Virtualisation {
    /// `Some(false)` only when Windows says plainly that it is off.
    pub fn available(&self) -> Option<bool> {
        match (self.hypervisor_present, self.firmware_enabled) {
            (Some(true), _) | (_, Some(true)) => Some(true),
            (Some(false), Some(false)) => Some(false),
            _ => None,
        }
    }
}

/// One PowerShell run that reads virtualisation and the last boot.
pub fn virtualisation_command() -> Command {
    let script = "$ErrorActionPreference='SilentlyContinue';\
        $c=Get-CimInstance Win32_ComputerSystem;\
        $p=Get-CimInstance Win32_Processor | Select-Object -First 1;\
        $o=Get-CimInstance Win32_OperatingSystem;\
        'HypervisorPresent=' + $c.HypervisorPresent;\
        'VirtualizationFirmwareEnabled=' + $p.VirtualizationFirmwareEnabled;\
        'LastBootUpTime=' + $o.LastBootUpTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')";
    Command::new("powershell.exe", &["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script]).timeout(crate::runner::SLOW)
}

pub fn parse_virtualisation(output: &Output) -> Virtualisation {
    let text = output.stdout_text();
    let mut found = Virtualisation::default();
    for line in text::lines(&text) {
        let Some((key, value)) = line.split_once('=') else { continue };
        let flag = match value.trim().to_ascii_lowercase().as_str() {
            "true" => Some(true),
            "false" => Some(false),
            _ => None,
        };
        match key.trim() {
            "HypervisorPresent" => found.hypervisor_present = flag,
            "VirtualizationFirmwareEnabled" => found.firmware_enabled = flag,
            "LastBootUpTime" if value.trim().len() > 1 => found.last_boot = Some(value.trim().to_string()),
            _ => {}
        }
    }
    found
}

// MARK: - WSL

/// A version such as WSL's `2.4.4.0`, compared part by part.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct Version(pub Vec<u32>);

impl Version {
    pub fn parse(raw: &str) -> Option<Version> {
        let parts: Option<Vec<u32>> = raw.trim().split('.').map(|part| part.parse().ok()).collect();
        let parts = parts?;
        (parts.len() >= 2).then_some(Version(parts))
    }

    /// The first dotted version in `line`.
    pub fn find(line: &str) -> Option<Version> {
        line.split(|c: char| !(c.is_ascii_digit() || c == '.')).find_map(|token| Version::parse(token.trim_matches('.')))
    }
}

impl std::fmt::Display for Version {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let parts: Vec<String> = self.0.iter().map(u32::to_string).collect();
        f.write_str(&parts.join("."))
    }
}

/// WSL 2.4.4 is the first that can name a Linux system and say where it goes
/// (`--name`, `--location`).
pub fn wsl_min_version() -> Version {
    Version(vec![2, 4, 4])
}

/// What WSL is on the PC.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", content = "version", rename_all = "snake_case")]
pub enum WslPresence {
    /// `wsl.exe` cannot be found at all.
    Missing,
    /// `wsl.exe` is only the stub that offers to install WSL.
    NotInstalled,
    /// The WSL that came with Windows, which has no `--version` and must be
    /// updated to the Store WSL.
    InboxOnly,
    /// The Store WSL, at this version.
    Installed(Version),
}

pub fn wsl_version_command() -> Command {
    Command::new("wsl.exe", &["--version"])
}

/// Reads `wsl.exe --version`. `output` is `None` when `wsl.exe` could not
/// be started.
pub fn parse_wsl_version(output: Option<&Output>) -> WslPresence {
    let Some(output) = output else { return WslPresence::Missing };
    let text = output.text();
    if output.ok() {
        // The first line is the WSL version, in any language: "WSL version: 2.4.4.0", "WSL-Version: 2.4.4.0".
        if let Some(version) = text::lines(&text).next().and_then(Version::find) {
            return WslPresence::Installed(version);
        }
    }
    let lower = text.to_lowercase();
    if lower.contains("aka.ms/wslinstall") || (lower.contains("wsl.exe --install") && lower.contains("not installed")) {
        return WslPresence::NotInstalled;
    }
    // The inbox wsl.exe does not know --version: it prints its usage and fails.
    if lower.contains("--version") || lower.contains("usage: wsl") || lower.contains("--exec") {
        return WslPresence::InboxOnly;
    }
    if let Some(error) = WslError::find(&text) {
        if error.means_wsl_is_missing() {
            return WslPresence::NotInstalled;
        }
    }
    WslPresence::InboxOnly
}

/// An error WSL reported, by the code at the end of its "Error code:" line
/// (`Wsl/Service/CreateInstance/CreateVm/HCS/HCS_E_HYPERV_NOT_INSTALLED`),
/// or a bare `0x8...` code. The words around it are in the user's language,
/// so only the code is read.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WslError {
    pub code: String,
}

/// What a WSL error means for the installer.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WslErrorKind {
    /// WSL could not start its virtual machine: hardware virtualisation is
    /// off, or the Virtual Machine Platform is not working yet. WSL gives
    /// the same code for both, so only trying again after the features are
    /// switched on and the PC restarted tells them apart.
    VirtualisationOff,
    /// The Windows features WSL needs are not switched on yet, or not
    /// working until the PC restarts. Which, only trying after a restart tells.
    FeatureMissing,
    /// Windows says a restart is needed.
    RestartNeeded,
    /// The user chose No at the administrator prompt.
    ApprovalDeclined,
    /// The Linux system named does not exist.
    NoSuchDistro,
    /// A Linux system by that name exists already.
    AlreadyExists,
    /// The download failed: no internet, or the Store is blocked.
    Network,
    Other,
}

impl WslError {
    /// The first WSL error code in `text`.
    pub fn find(text: &str) -> Option<WslError> {
        for line in text::lines(text) {
            if let Some(start) = line.find("Wsl/") {
                let path = line[start..].split_whitespace().next().unwrap_or("");
                let code = path.rsplit('/').next().unwrap_or(path).trim_end_matches(['.', ',', ')']);
                if !code.is_empty() {
                    return Some(WslError { code: code.to_string() });
                }
            }
        }
        text.split(|c: char| !c.is_ascii_alphanumeric())
            .find(|token| token.len() == 10 && token.to_ascii_lowercase().starts_with("0x8"))
            .map(|code| WslError { code: code.to_string() })
    }

    pub fn kind(&self) -> WslErrorKind {
        let code = self.code.to_ascii_uppercase();
        match code.as_str() {
            "0X80370102" | "HCS_E_HYPERV_NOT_INSTALLED" | "0X80370106" | "WSL_E_VIRTUALIZATION_NOT_ENABLED" => {
                WslErrorKind::VirtualisationOff
            }
            "0X8007019E" | "ERROR_LINUX_SUBSYSTEM_NOT_PRESENT" | "WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED" | "0X80370114"
            | "HCS_E_SERVICE_NOT_AVAILABLE" | "0X80370118" | "WSL_E_VM_MODE_NOT_SUPPORTED" | "0X800701BC"
            | "WSL_E_WSL2_NEEDS_KERNEL_UPDATE" => WslErrorKind::FeatureMissing,
            "0X80070BC2" | "0X80070BC3" | "ERROR_SUCCESS_REBOOT_REQUIRED" | "ERROR_SUCCESS_RESTART_REQUIRED"
            | "WSL_E_INSTALL_REBOOT_REQUIRED" => WslErrorKind::RestartNeeded,
            "0X800704C7" | "ERROR_CANCELLED" | "E_ABORT" | "0X80004004" => WslErrorKind::ApprovalDeclined,
            "WSL_E_DISTRO_NOT_FOUND" | "WSL_E_DEFAULT_DISTRO_NOT_FOUND" | "0X8007017E" => WslErrorKind::NoSuchDistro,
            "ERROR_ALREADY_EXISTS" | "0X800700B7" | "WSL_E_DISTRO_NAME_ALREADY_EXISTS" | "ERROR_FILE_EXISTS" | "0X80070050" => {
                WslErrorKind::AlreadyExists
            }
            "0X80072EE7" | "0X80072EFD" | "0X80072EE2" | "0X80072F8F" | "WININET_E_NAME_NOT_RESOLVED"
            | "WININET_E_CANNOT_CONNECT" | "WININET_E_TIMEOUT" | "0X80240438" | "0X803F8001" => WslErrorKind::Network,
            _ => WslErrorKind::Other,
        }
    }

    fn means_wsl_is_missing(&self) -> bool {
        matches!(self.kind(), WslErrorKind::FeatureMissing)
    }
}

/// One Linux system WSL knows.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Distro {
    pub name: String,
    pub default: bool,
    /// WSL 1 or 2; `None` when not shown.
    pub wsl_version: Option<u8>,
}

pub fn list_command() -> Command {
    Command::new("wsl.exe", &["--list", "--verbose"])
}

/// Reads `wsl.exe --list --verbose`. With no Linux system at all WSL prints
/// a message and fails; that is an empty list, not an error.
pub fn parse_list(output: &Output) -> Vec<Distro> {
    if !output.ok() {
        return vec![];
    }
    let text = output.stdout_text();
    let mut distros = vec![];
    // The first line is the heading, in the user's language.
    for line in text::lines(&text).skip(1) {
        let (default, rest) = match line.strip_prefix('*') {
            Some(rest) => (true, rest.trim()),
            None => (false, line),
        };
        let fields: Vec<&str> = rest.split_whitespace().collect();
        if fields.is_empty() {
            continue;
        }
        let wsl_version = if fields.len() >= 3 { fields.last().and_then(|v| v.parse().ok()) } else { None };
        distros.push(Distro { name: fields[0].to_string(), default, wsl_version });
    }
    distros
}

// MARK: - Inside MANTRI's Linux system

/// What `provision.sh check` found inside MANTRI's Linux system.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DistroState {
    /// The Linux system answered at all.
    pub reachable: bool,
    /// The Linux user MANTRI runs as exists.
    pub user: bool,
    /// `[user] default` in `wsl.conf`.
    pub default_user: Option<String>,
    /// Packages not yet installed.
    pub packages_missing: Vec<String>,
    /// `/etc/wsl.conf` is MANTRI's own.
    pub wsl_conf: ConfState,
    /// The settings in force are the ones in `wsl.conf`: the system was
    /// restarted since `wsl.conf` last changed.
    pub wsl_conf_applied: bool,
    /// The Windows system drive is mounted at `/mnt/<letter>`. With
    /// automount off, only MANTRI's line in `/etc/fstab` mounts it, and the
    /// engine's proof that Windows programs stay shut tries the programs on
    /// it; with no drive the proof has nothing to try.
    pub drive_mounted: Option<bool>,
    /// The SHA-256 of the installed engine, if one is installed.
    pub engine_sha256: Option<String>,
    pub claude: Option<String>,
    pub codex: Option<String>,
    pub claude_signed_in: Option<bool>,
    pub codex_signed_in: Option<bool>,
    /// GitHub Copilot's CLI, and the oldest version MANTRI's court can use.
    pub copilot: Option<String>,
    pub copilot_signed_in: Option<bool>,
    pub copilot_min: Option<String>,
    /// Node.js and Python (with venv and pip), for the projects themselves.
    pub node: Option<String>,
    pub python: Option<String>,
    pub machine: Option<String>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConfState {
    #[default]
    Missing,
    Differs,
    Ok,
}

/// Reads the `key=value` lines `provision.sh check` prints.
pub fn parse_distro_state(output: &Output) -> DistroState {
    let text = output.stdout_text();
    let mut state = DistroState { reachable: output.ok() && text.contains("mantri-check=1"), ..Default::default() };
    if !state.reachable {
        return state;
    }
    let some = |value: &str| (!value.is_empty() && value != "none").then(|| value.to_string());
    let flag = |value: &str| match value {
        "yes" => Some(true),
        "no" => Some(false),
        _ => None,
    };
    for line in text::lines(&text) {
        let Some((key, value)) = line.split_once('=') else { continue };
        let value = value.trim();
        match key.trim() {
            "user" => state.user = value == "yes",
            "default_user" => state.default_user = some(value),
            "packages_missing" => state.packages_missing = value.split_whitespace().map(str::to_string).collect(),
            "wslconf" => {
                state.wsl_conf = match value {
                    "ok" => ConfState::Ok,
                    "differs" => ConfState::Differs,
                    _ => ConfState::Missing,
                }
            }
            "wslconf_applied" => state.wsl_conf_applied = value == "yes",
            "drive_mounted" => state.drive_mounted = flag(value),
            "engine_sha256" => state.engine_sha256 = some(value),
            "claude" => state.claude = some(value),
            "codex" => state.codex = some(value),
            "claude_signed_in" => state.claude_signed_in = flag(value),
            "codex_signed_in" => state.codex_signed_in = flag(value),
            "copilot" => state.copilot = some(value),
            "copilot_signed_in" => state.copilot_signed_in = flag(value),
            "copilot_min" => state.copilot_min = some(value),
            "node" => state.node = some(value),
            "python" => state.python = some(value),
            "machine" => state.machine = some(value),
            _ => {}
        }
    }
    state
}

/// Everything detected, in one place.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Facts {
    pub windows: Option<WindowsVersion>,
    pub virtualisation: Virtualisation,
    pub wsl: WslPresence,
    pub distros: Vec<Distro>,
    /// Inside MANTRI's Linux system, when it exists.
    pub distro: Option<DistroState>,
}

/// Detects everything up to MANTRI's Linux system, and inside it when it
/// exists, with `check` (`provision.sh check`) run there. Also returns what
/// `check` printed, which says why the Linux system did not start if it did not.
pub fn detect(runner: &dyn Runner, arch: &str, distro_name: &str, check: &Command) -> (Facts, Option<Output>) {
    let windows = runner.run(&windows_version_command()).ok().and_then(|out| parse_windows_version(&out, arch));
    let virtualisation = runner.run(&virtualisation_command()).map(|out| parse_virtualisation(&out)).unwrap_or_default();
    let version = runner.run(&wsl_version_command()).ok();
    let wsl = parse_wsl_version(version.as_ref());
    let distros = match wsl {
        WslPresence::Missing | WslPresence::NotInstalled => vec![],
        _ => runner.run(&list_command()).map(|out| parse_list(&out)).unwrap_or_default(),
    };
    let mut check_output = None;
    let mut distro = None;
    if distros.iter().any(|d| d.name.eq_ignore_ascii_case(distro_name)) {
        check_output = runner.run(check).ok();
        distro = Some(check_output.as_ref().map(parse_distro_state).unwrap_or_default());
    }
    (Facts { windows, virtualisation, wsl, distros, distro }, check_output)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn virtualisation_query_gets_the_slow_limit() {
        assert_eq!(virtualisation_command().timeout, crate::runner::SLOW);
        assert_eq!(Command::new("wsl.exe", &["--version"]).timeout, crate::runner::QUICK);
    }

    fn out(code: i32, stdout: &[u8]) -> Output {
        Output { code: Some(code), stdout: stdout.to_vec(), stderr: vec![] }
    }

    #[test]
    fn versions_compare_part_by_part() {
        assert!(Version::parse("2.4.10.0").unwrap() > Version::parse("2.4.4").unwrap());
        assert!(Version::parse("2.3.26.0").unwrap() < wsl_min_version());
        assert_eq!(Version::find("WSL-Version: 2.4.4.0"), Version::parse("2.4.4.0"));
        assert_eq!(Version::find("no version here"), None);
        assert_eq!(Version::parse("2"), None);
    }

    #[test]
    fn virtualisation_off_only_when_both_say_so() {
        let v = |h, f| Virtualisation { hypervisor_present: h, firmware_enabled: f, last_boot: None };
        assert_eq!(v(Some(true), Some(false)).available(), Some(true));
        assert_eq!(v(Some(false), Some(true)).available(), Some(true));
        assert_eq!(v(Some(false), Some(false)).available(), Some(false));
        assert_eq!(v(None, Some(false)).available(), None);
    }

    #[test]
    fn wsl_errors_are_read_by_code_in_any_language() {
        let german = "Fehlercode: Wsl/Service/CreateInstance/CreateVm/HCS/HCS_E_HYPERV_NOT_INSTALLED\n";
        assert_eq!(WslError::find(german).unwrap().kind(), WslErrorKind::VirtualisationOff);
        assert_eq!(WslError::find("Error: 0x8007019e").unwrap().kind(), WslErrorKind::FeatureMissing);
        assert_eq!(WslError::find("Error code: Wsl/InstallDistro/0x800704c7").unwrap().kind(), WslErrorKind::ApprovalDeclined);
        assert_eq!(WslError::find("nothing").map(|e| e.kind()), None);
    }

    #[test]
    fn distro_state_needs_the_check_marker() {
        let state = parse_distro_state(&out(0, b"user=yes\n"));
        assert!(!state.reachable);
        let state = parse_distro_state(&out(0, b"mantri-check=1\nuser=yes\npackages_missing=socat bubblewrap\nwslconf=differs\nengine_sha256=none\nclaude=2.1.351\nclaude_signed_in=no\ncodex_signed_in=maybe\n"));
        assert!(state.reachable && state.user);
        assert_eq!(state.packages_missing, vec!["socat", "bubblewrap"]);
        assert_eq!(state.wsl_conf, ConfState::Differs);
        assert_eq!(state.engine_sha256, None);
        assert_eq!(state.claude.as_deref(), Some("2.1.351"));
        assert_eq!(state.claude_signed_in, Some(false));
        assert_eq!(state.codex_signed_in, None);
    }
}

//! The protection probe: does MANTRI's promise hold on this PC?
//!
//! Both parts run at setup, after Claude, Codex or Copilot is updated, and
//! after a session was stopped for safety. Each launch runs only the first
//! part, the Windows-programs proof, and keeps the second part's last
//! findings. Two parts, both inside MANTRI's Linux system:
//!
//! - `mantri-court probe --json`: the engine's own proof that no command
//!   can start a Windows program (`cmd.exe` by its path, through a link, or
//!   as a copy), and that `wsl.conf` switches Windows programs off. The
//!   engine runs the same proof each time it opens and refuses SENAPATI
//!   itself when it fails, so the refusal holds even without this crate.
//! - `provision.sh probe`: whether each tool's sandbox starts and holds:
//!   Linux user namespaces work (bubblewrap's need); Claude Code's first
//!   event, with a placeholder key and a throwaway settings folder, says
//!   its sandbox is on; Codex's sandbox lets a write inside the folder and
//!   stops one outside it, and cannot start `cmd.exe` either. Copilot's
//!   sandbox shows itself only once a command runs, which needs a model:
//!   here it is checked to be new enough and Linux able to make a sandbox,
//!   and MantriCore's Copilot adapter reads the sandbox each session runs
//!   under and stops one whose commands are not confined.
//!
//! SENAPATI, who runs commands and changes files, is allowed on this route
//! only when the engine proved Windows programs shut out.

use serde::{Deserialize, Serialize};

use crate::runner::Output;
use crate::text;

/// One try at starting a Windows program, as the engine reports it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Attempt {
    pub program: String,
    pub way: String,
    pub started: bool,
    pub detail: String,
}

/// The engine's finding (`WindowsPrograms.Finding` in MantriCore).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowsPrograms {
    #[serde(rename = "onWSL")]
    pub on_wsl: bool,
    pub shut: bool,
    #[serde(default)]
    pub interop_setting: Option<String>,
    #[serde(default)]
    pub windows_drives: Vec<String>,
    #[serde(default)]
    pub attempts: Vec<Attempt>,
    #[serde(default)]
    pub problems: Vec<String>,
}

/// Reads `mantri-court probe --json`: exit 0 when shut, 1 when not, and
/// anything else (or no JSON) when the probe itself could not run.
pub fn parse_windows_programs(output: &Output) -> Option<WindowsPrograms> {
    if !matches!(output.code, Some(0) | Some(1)) {
        return None;
    }
    let text = output.stdout_text();
    let line = text::lines(&text).find(|line| line.starts_with('{'))?;
    let finding: WindowsPrograms = serde_json::from_str(line).ok()?;
    // The exit code and the finding must agree, or neither is trusted.
    (finding.shut == (output.code == Some(0))).then_some(finding)
}

/// What one sandbox check found.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Check {
    /// It held.
    Yes,
    /// It did not.
    No,
    /// The tool is not installed, or there was nothing to try.
    Absent,
    /// The check could not tell.
    Unknown,
    /// Can only be proven in each session, which the engine does.
    PerSession,
}

impl Check {
    fn read(value: &str) -> Check {
        match value {
            "yes" | "blocked" => Check::Yes,
            "no" | "escaped" => Check::No,
            "absent" | "no-drive" => Check::Absent,
            "per-session" => Check::PerSession,
            _ => Check::Unknown,
        }
    }
}

/// The sandbox checks `provision.sh probe` makes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Sandboxes {
    /// Unprivileged user namespaces work, which bubblewrap needs.
    pub user_namespaces: Check,
    /// Claude Code reports its sandbox on.
    pub claude: Check,
    /// Codex's sandbox allows a write in the folder and stops one outside.
    pub codex: Check,
    /// Codex's sandbox cannot start `cmd.exe` from a Windows drive.
    pub codex_windows_programs: Check,
    /// Copilot is new enough and Linux can make its sandbox; each session
    /// is checked by the engine.
    #[serde(default = "unknown")]
    pub copilot: Check,
}

fn unknown() -> Check {
    Check::Unknown
}

pub fn parse_sandboxes(output: &Output) -> Option<Sandboxes> {
    let text = output.stdout_text();
    if !text.contains("mantri-probe=1") {
        return None;
    }
    let value = |key: &str| {
        text::lines(&text)
            .find_map(|line| line.strip_prefix(key).and_then(|rest| rest.strip_prefix('=')))
            .map(Check::read)
            .unwrap_or(Check::Unknown)
    };
    Some(Sandboxes {
        user_namespaces: value("userns"),
        claude: value("claude_sandbox"),
        codex: value("codex_sandbox"),
        codex_windows_programs: value("codex_windows_programs"),
        copilot: value("copilot_sandbox"),
    })
}

/// Everything the probe found, and what it allows.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Protection {
    pub windows_programs: Option<WindowsPrograms>,
    pub sandboxes: Option<Sandboxes>,
    /// SENAPATI may do building work on this route.
    pub senapati_allowed: bool,
    /// What to tell the user, in plain words, one sentence each.
    pub statements: Vec<String>,
}

/// Plain statements for the setup screen and the court panel.
pub const WINDOWS_PROGRAMS_OFF: &str =
    "MANTRI's Linux system cannot start Windows programs. This is switched off on purpose, and checked each time MANTRI opens.";
pub const CLAUDE_CONFINED: &str = "Claude works inside MANTRI's own Linux system on this PC. Linux locks its commands to your project folder, with no internet. Its file edits are kept to the folder by Claude's own rules.";
pub const CODEX_CONFINED: &str =
    "Codex works inside MANTRI's own Linux system on this PC. Linux locks its commands and edits to your project folder, with no internet.";
pub const COPILOT_CONFINED: &str = "Copilot works inside MANTRI's own Linux system on this PC. Its own sandbox, which Linux enforces, locks its commands to your project folder with no internet, and MANTRI checks that sandbox at the start of every Copilot session. Its file edits are held back only by Copilot's own check, not by Linux, which is weaker than Claude and Codex.";
pub const SENAPATI_REFUSED: &str = "Building work (SENAPATI) is switched off on this PC for now: MANTRI's Linux system could still start Windows programs, which would run outside the protection. MANTRI and ACHARYA can still plan and research. Choose Check again; if this stays, set MANTRI's Linux system up again.";

impl Protection {
    pub fn from_outputs(windows: Option<&Output>, sandboxes: Option<&Output>) -> Protection {
        Protection::from_parts(windows.and_then(parse_windows_programs), sandboxes.and_then(parse_sandboxes))
    }

    /// The same, from findings already read: a launch pairs a fresh engine
    /// proof with the sandbox checks made when the tools last changed.
    pub fn from_parts(windows_programs: Option<WindowsPrograms>, sandboxes: Option<Sandboxes>) -> Protection {
        let senapati_allowed = windows_programs.as_ref().is_some_and(|w| w.shut);
        let mut statements = vec![];
        match &windows_programs {
            Some(w) if w.shut => statements.push(WINDOWS_PROGRAMS_OFF.to_string()),
            Some(w) => {
                statements.push(SENAPATI_REFUSED.to_string());
                statements.extend(w.problems.iter().cloned());
            }
            None => {
                statements.push(SENAPATI_REFUSED.to_string());
                statements.push("The check that Windows programs are shut out could not run.".to_string());
            }
        }
        if let Some(s) = &sandboxes {
            if s.user_namespaces == Check::No {
                statements.push("Linux could not start a sandbox here (user namespaces are blocked), so MANTRI stops every Claude and Codex session that would run commands.".into());
            }
            match s.claude {
                Check::Yes => statements.push(CLAUDE_CONFINED.into()),
                Check::No => statements.push("Claude's sandbox did not start here, so MANTRI will stop Claude's sessions for safety.".into()),
                _ => {}
            }
            match s.codex {
                Check::Yes => statements.push(CODEX_CONFINED.into()),
                Check::No => statements.push("Codex's sandbox did not hold here, so MANTRI will not use Codex for building work.".into()),
                _ => {}
            }
            match s.copilot {
                Check::PerSession | Check::Yes => statements.push(COPILOT_CONFINED.into()),
                Check::No => statements.push("Copilot is too old here, or Linux could not make its sandbox, so MANTRI will not run Copilot's sessions.".into()),
                _ => {}
            }
            if s.codex_windows_programs == Check::No {
                statements.push("A command in Codex's sandbox could start a Windows program.".into());
            }
        }
        // Codex's own sandbox letting a Windows program start is a failure of the same promise.
        let codex_escaped = sandboxes.as_ref().is_some_and(|s| s.codex_windows_programs == Check::No);
        Protection { windows_programs, sandboxes, senapati_allowed: senapati_allowed && !codex_escaped, statements }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn out(code: i32, stdout: &str) -> Output {
        Output { code: Some(code), stdout: stdout.as_bytes().to_vec(), stderr: vec![] }
    }

    const SHUT: &str = r#"{"attempts":[{"detail":"could not be started (Exec format error)","program":"/mnt/c/Windows/System32/cmd.exe","started":false,"way":"direct"}],"interopSetting":"false","onWSL":true,"problems":[],"shut":true,"windowsDrives":["/mnt/c"]}"#;
    const OPEN: &str = r#"{"attempts":[{"detail":"it ran and answered","program":"/mnt/c/Windows/System32/cmd.exe","started":true,"way":"direct"}],"onWSL":true,"problems":["/etc/wsl.conf does not switch Windows programs off: it needs \"enabled = false\" under [interop].","/mnt/c/Windows/System32/cmd.exe started (direct): it ran and answered."],"shut":false,"windowsDrives":["/mnt/c"]}"#;

    #[test]
    fn reads_the_engines_finding_and_checks_it_against_the_exit_code() {
        let shut = parse_windows_programs(&out(0, SHUT)).unwrap();
        assert!(shut.shut && shut.on_wsl);
        assert_eq!(shut.interop_setting.as_deref(), Some("false"));
        assert!(!parse_windows_programs(&out(1, OPEN)).unwrap().shut);
        // Disagreeing, or the probe not running at all, proves nothing.
        assert_eq!(parse_windows_programs(&out(0, OPEN)), None);
        assert_eq!(parse_windows_programs(&out(2, "usage: mantri-court ...")), None);
        assert_eq!(parse_windows_programs(&out(0, "not json")), None);
    }

    #[test]
    fn senapati_is_allowed_only_when_windows_programs_are_proven_shut() {
        let sandboxes = "mantri-probe=1\nuserns=yes\nclaude_sandbox=yes\ncodex_sandbox=yes\ncodex_windows_programs=blocked\ncopilot_sandbox=per-session\n";
        let ok = Protection::from_outputs(Some(&out(0, SHUT)), Some(&out(0, sandboxes)));
        assert!(ok.senapati_allowed);
        assert_eq!(ok.statements, vec![WINDOWS_PROGRAMS_OFF, CLAUDE_CONFINED, CODEX_CONFINED, COPILOT_CONFINED]);
        assert_eq!(ok.sandboxes.unwrap().copilot, Check::PerSession);

        let open = Protection::from_outputs(Some(&out(1, OPEN)), Some(&out(0, sandboxes)));
        assert!(!open.senapati_allowed);
        assert_eq!(open.statements[0], SENAPATI_REFUSED);

        let unknown = Protection::from_outputs(None, None);
        assert!(!unknown.senapati_allowed);

        let codex_escaped = "mantri-probe=1\nuserns=yes\nclaude_sandbox=absent\ncodex_sandbox=yes\ncodex_windows_programs=escaped\n";
        let escaped = Protection::from_outputs(Some(&out(0, SHUT)), Some(&out(0, codex_escaped)));
        assert!(!escaped.senapati_allowed);
    }

    #[test]
    fn reads_the_sandbox_checks() {
        let s = parse_sandboxes(&out(0, "mantri-probe=1\nuserns=no\nclaude_sandbox=absent\ncodex_sandbox=no\ncodex_windows_programs=no-drive\n")).unwrap();
        assert_eq!(s.user_namespaces, Check::No);
        assert_eq!(s.claude, Check::Absent);
        assert_eq!(s.codex, Check::No);
        assert_eq!(s.codex_windows_programs, Check::Absent);
        assert_eq!(parse_sandboxes(&out(0, "userns=yes")), None);
    }
}

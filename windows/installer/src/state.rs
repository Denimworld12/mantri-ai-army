//! What the installer remembers between runs, so it carries on after the
//! PC restarts. Kept as JSON in a file of MANTRI's own, written whole and
//! then moved into place, so a power cut never leaves half a file.

use std::fs;
use std::io;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::detect::WslError;
use crate::protection::Protection;

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct SavedState {
    /// The file's own version, for later changes to it.
    pub version: u32,
    /// The boot during which WSL's Windows features were switched on. While
    /// the PC has not restarted since, a feature error means "restart".
    pub feature_requested_boot: Option<String>,
    /// WSL's Windows features have been switched on by MANTRI at some
    /// point, so a failure to start after a restart is not about them.
    pub features_switched_on: bool,
    /// The user chose No at the administrator prompt.
    pub approval_declined: bool,
    /// The last error WSL gave when MANTRI tried to start or create its
    /// Linux system, and the boot it was given in. Forgotten after a restart,
    /// so the next run tries again rather than trusting it.
    pub vm_error: Option<WslError>,
    pub vm_error_boot: Option<String>,
    /// MANTRI asked for a restart and set itself to open again after it.
    pub restart_requested: bool,
    /// The last protection probe, and the tool versions it was run with.
    pub last_probe: Option<Protection>,
    pub probed_claude: Option<String>,
    pub probed_codex: Option<String>,
    pub probed_copilot: Option<String>,
}

pub const STATE_VERSION: u32 = 1;

impl SavedState {
    /// Reads the state, or a fresh one when there is none or it cannot be read.
    pub fn load(path: &Path) -> SavedState {
        fs::read(path)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<SavedState>(&bytes).ok())
            .unwrap_or(SavedState { version: STATE_VERSION, ..Default::default() })
    }

    pub fn save(&self, path: &Path) -> io::Result<()> {
        if let Some(folder) = path.parent() {
            fs::create_dir_all(folder)?;
        }
        let temporary = path.with_extension("json.new");
        let bytes = serde_json::to_vec_pretty(self).map_err(io::Error::other)?;
        fs::write(&temporary, bytes)?;
        fs::rename(&temporary, path)
    }

    /// Forgets what only held until the PC restarted. `boot` is the current
    /// boot; when it cannot be read, a run started after the restart
    /// (`resumed`) counts as a new boot.
    pub fn note_boot(&mut self, boot: Option<&str>, resumed: bool) {
        let restarted = |since: &Option<String>| match (since.as_deref(), boot) {
            (Some(then), Some(now)) => then != now,
            (Some(_), None) => resumed,
            (None, _) => false,
        };
        if restarted(&self.vm_error_boot) {
            self.vm_error = None;
            self.vm_error_boot = None;
        }
        if restarted(&self.feature_requested_boot) {
            self.feature_requested_boot = None;
            self.restart_requested = false;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn survives_a_round_trip_and_a_missing_or_broken_file() {
        let folder = std::env::temp_dir().join(format!("mantri-installer-state-{}", std::process::id()));
        let path = folder.join("state.json");
        assert_eq!(SavedState::load(&path).version, STATE_VERSION);
        let state = SavedState {
            version: STATE_VERSION,
            feature_requested_boot: Some("2026-12-17T08:12:44Z".into()),
            restart_requested: true,
            ..Default::default()
        };
        state.save(&path).unwrap();
        assert_eq!(SavedState::load(&path), state);
        fs::write(&path, b"{not json").unwrap();
        assert_eq!(SavedState::load(&path).feature_requested_boot, None);
        fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn a_restart_clears_what_held_until_it() {
        let mut state = SavedState {
            feature_requested_boot: Some("boot-1".into()),
            vm_error: Some(WslError { code: "0x8007019e".into() }),
            vm_error_boot: Some("boot-1".into()),
            restart_requested: true,
            ..Default::default()
        };
        let before = state.clone();
        state.note_boot(Some("boot-1"), true);
        assert_eq!(state, before, "same boot: nothing forgotten");
        state.note_boot(None, false);
        assert_eq!(state, before, "boot unknown and not resumed: nothing forgotten");
        state.note_boot(Some("boot-2"), false);
        assert_eq!(state.vm_error, None);
        assert_eq!(state.feature_requested_boot, None);
        assert!(!state.restart_requested);
    }
}

//! MANTRI for Windows: the guided installer for the WSL2 route ("Full
//! protection").
//!
//! It checks what the PC already has, shows a short plain list of steps,
//! and installs only what is missing: WSL's Windows features (the one
//! administrator approval, then perhaps one restart, after which MANTRI
//! opens again by itself), MANTRI's own Linux system (`MANTRI`, apart from
//! any of the user's), the Linux programs its sandbox needs, a `wsl.conf`
//! that switches Windows programs off, MANTRI's engine, Claude Code, Codex
//! and GitHub Copilot, the common project toolchains (Git, Node.js,
//! Python), and the sign-ins. Then it proves the protection holds.
//!
//! # For the frame (`windows/frame`)
//!
//! The frame links this crate and drives it with:
//!
//! - [`Installer::new`] with [`Config::from_environment`] (and
//!   [`Config::engine`] set from the engine shipped beside it, see
//!   [`EngineBundle::from_file`]);
//! - [`Installer::detect`] then [`Installer::assess`] for the "Getting
//!   ready" screen: one [`Card`] per step, each with a state, one sentence
//!   on why, what will happen, and its one button;
//! - [`Installer::run_setup`] when the user presses Continue, with
//!   `approved = true` when the card asking for approval was on screen. It
//!   returns a [`Report`]: done, needs a restart (MANTRI is set to open
//!   again with `--resume-setup`, see [`resume`]), needs sign-in, or what
//!   cannot be fixed here;
//! - [`Installer::sign_in_command`] to open a visible window for a sign-in;
//! - [`launch_check`] each time MANTRI opens: MANTRI's Linux system starts,
//!   and the engine's proof that Windows programs are shut out still
//!   passes. The tools' sandbox probe is repeated only when a tool's
//!   version changed since it last ran; after a session was stopped for
//!   safety the frame calls [`launch_check_after_stop`], which repeats it
//!   always. When it fails, SENAPATI is refused with a plain message. The engine makes the same proof itself
//!   when it opens and refuses SENAPATI on its own.
//!
//! Every program runs through a [`Runner`], so all of it is tested with
//! outputs recorded from Windows ([`RecordedRunner`]); [`SystemRunner`]
//! runs them for real.

pub mod cli;
pub mod detect;
pub mod plan;
pub mod protection;
pub mod resume;
pub mod runner;
pub mod state;
pub mod text;

pub use detect::Facts;
pub use plan::{launch_check, launch_check_after_stop, Card, Config, EngineBundle, Installer, LaunchCheck, Outcome, Report, Status, StepId};
pub use protection::Protection;
pub use runner::{Command, Output, RecordedRunner, Runner, SystemRunner};

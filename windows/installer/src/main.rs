//! `mantri-installer`: the installer's steps from a command line, for
//! checking a PC and for CI. MANTRI for Windows drives the same library
//! from its window.
//!
//!   mantri-installer detect            what the PC has, as JSON
//!   mantri-installer plan              the setup screen's cards, as JSON
//!   mantri-installer run [--approve] [--engine <file>] [--resume-setup]
//!                                      does what is missing; --approve lets
//!                                      it show the one administrator prompt;
//!                                      after a restart Windows starts it
//!                                      again with `run --resume-setup` and
//!                                      the same engine (see `cli`)
//!   mantri-installer probe             the protection probe, as JSON
//!   mantri-installer launch-check      what MANTRI checks each time it opens
//!   mantri-installer provision-script  prints the script run inside Linux
//!
//! Exit codes: 0 ready, 1 needs something (approval, restart, sign-in),
//! 2 cannot be fixed or failed, 64 bad usage.

use std::process::ExitCode;

use mantri_installer::cli::{self, Verb, USAGE};
use mantri_installer::plan::PROVISION_SCRIPT;
use mantri_installer::{launch_check, launch_check_after_stop, Installer, Outcome, SystemRunner};

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(invocation) = cli::parse(&args) else {
        eprintln!("{USAGE}");
        return ExitCode::from(64);
    };
    if invocation.verb == Verb::ProvisionScript {
        print!("{PROVISION_SCRIPT}");
        return ExitCode::SUCCESS;
    }
    let config = match invocation.config() {
        Ok(config) => config,
        Err(why) => {
            eprintln!("{why}");
            return ExitCode::from(2);
        }
    };
    let runner = SystemRunner;
    let mut installer = Installer::new(&runner, config);
    let json = |value: &dyn erased::Json| println!("{}", value.json());
    match invocation.verb {
        Verb::Detect => {
            let facts = installer.detect();
            json(&facts);
            ExitCode::SUCCESS
        }
        Verb::Plan => {
            let facts = installer.detect();
            json(&installer.assess(&facts));
            ExitCode::SUCCESS
        }
        Verb::Run => {
            let report = installer.run_setup(invocation.approve);
            json(&report);
            ExitCode::from(match report.outcome {
                Outcome::Ready => 0,
                Outcome::NeedsSignIn | Outcome::NeedsApproval | Outcome::NeedsRestart => 1,
                Outcome::CantFix | Outcome::Failed => 2,
            })
        }
        Verb::Probe => {
            let protection = installer.probe();
            json(&protection);
            ExitCode::from(if protection.senapati_allowed { 0 } else { 1 })
        }
        Verb::LaunchCheck => {
            let check = if invocation.after_stop { launch_check_after_stop(&mut installer) } else { launch_check(&mut installer) };
            json(&check);
            ExitCode::from(if check.senapati_allowed { 0 } else { 1 })
        }
        Verb::ProvisionScript => unreachable!("printed above"),
    }
}

/// Printing any of the installer's results as pretty JSON.
mod erased {
    pub trait Json {
        fn json(&self) -> String;
    }
    impl<T: serde::Serialize> Json for T {
        fn json(&self) -> String {
            serde_json::to_string_pretty(self).unwrap_or_else(|e| format!("{{\"error\": \"{e}\"}}"))
        }
    }
}

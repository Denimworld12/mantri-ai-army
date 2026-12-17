//! `mantri-installer`: the installer's steps from a command line, for
//! checking a PC and for CI. MANTRI for Windows drives the same library
//! from its window.
//!
//!   mantri-installer detect            what the PC has, as JSON
//!   mantri-installer plan              the setup screen's cards, as JSON
//!   mantri-installer run [--approve] [--engine <file>] [--resume-setup]
//!                                      does what is missing; --approve lets
//!                                      it show the one administrator prompt
//!   mantri-installer probe             the protection probe, as JSON
//!   mantri-installer launch-check      what MANTRI checks each time it opens
//!   mantri-installer provision-script  prints the script run inside Linux
//!
//! Exit codes: 0 ready, 1 needs something (approval, restart, sign-in),
//! 2 cannot be fixed or failed, 64 bad usage.

use std::path::PathBuf;
use std::process::ExitCode;

use mantri_installer::plan::PROVISION_SCRIPT;
use mantri_installer::{launch_check, launch_check_after_stop, Config, EngineBundle, Installer, Outcome, SystemRunner};

const USAGE: &str = "usage: mantri-installer <detect|plan|run [--approve] [--engine <file>] [--resume-setup]|probe|launch-check [--after-stop]|provision-script>";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(verb) = args.first().map(String::as_str) else {
        eprintln!("{USAGE}");
        return ExitCode::from(64);
    };
    let mut approve = false;
    let mut resumed = false;
    let mut after_stop = false;
    let mut engine: Option<PathBuf> = None;
    let mut rest = args[1..].iter();
    while let Some(arg) = rest.next() {
        match arg.as_str() {
            "--approve" => approve = true,
            "--resume-setup" => resumed = true,
            "--after-stop" => after_stop = true,
            "--engine" => match rest.next() {
                Some(path) => engine = Some(PathBuf::from(path)),
                None => {
                    eprintln!("{USAGE}");
                    return ExitCode::from(64);
                }
            },
            _ => {
                eprintln!("{USAGE}");
                return ExitCode::from(64);
            }
        }
    }
    if verb == "provision-script" {
        print!("{PROVISION_SCRIPT}");
        return ExitCode::SUCCESS;
    }
    let mut config = Config::from_environment(resumed);
    if let Some(path) = engine {
        match EngineBundle::from_file(path.clone()) {
            Ok(bundle) => config.engine = Some(bundle),
            Err(error) => {
                eprintln!("The engine at {} could not be read: {error}", path.display());
                return ExitCode::from(2);
            }
        }
    }
    let runner = SystemRunner;
    let mut installer = Installer::new(&runner, config);
    let json = |value: &dyn erased::Json| println!("{}", value.json());
    match verb {
        "detect" => {
            let facts = installer.detect();
            json(&facts);
            ExitCode::SUCCESS
        }
        "plan" => {
            let facts = installer.detect();
            json(&installer.assess(&facts));
            ExitCode::SUCCESS
        }
        "run" => {
            let report = installer.run_setup(approve);
            json(&report);
            ExitCode::from(match report.outcome {
                Outcome::Ready => 0,
                Outcome::NeedsSignIn | Outcome::NeedsApproval | Outcome::NeedsRestart => 1,
                Outcome::CantFix | Outcome::Failed => 2,
            })
        }
        "probe" => {
            let protection = installer.probe();
            json(&protection);
            ExitCode::from(if protection.senapati_allowed { 0 } else { 1 })
        }
        "launch-check" => {
            let check = if after_stop { launch_check_after_stop(&mut installer) } else { launch_check(&mut installer) };
            json(&check);
            ExitCode::from(if check.senapati_allowed { 0 } else { 1 })
        }
        _ => {
            eprintln!("{USAGE}");
            ExitCode::from(64)
        }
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

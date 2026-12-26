//! The arguments `mantri-installer` takes. They are read here, not in
//! `main`, so the command Windows is given for after the restart is tested
//! against the same reading.

use std::path::PathBuf;

use crate::plan::{Config, EngineBundle};
use crate::resume::RESUME_FLAG;

pub const USAGE: &str = "usage: mantri-installer <detect|plan|run [--approve] [--engine <file>] [--resume-setup]|probe|launch-check [--after-stop]|provision-script>";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Verb {
    Detect,
    Plan,
    Run,
    Probe,
    LaunchCheck,
    ProvisionScript,
}

/// One command line, read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Invocation {
    pub verb: Verb,
    pub approve: bool,
    pub resumed: bool,
    pub after_stop: bool,
    pub engine: Option<PathBuf>,
}

/// Reads the arguments after the program's name; `None` is bad usage.
pub fn parse(args: &[String]) -> Option<Invocation> {
    let (verb, rest) = args.split_first()?;
    let verb = match verb.as_str() {
        "detect" => Verb::Detect,
        "plan" => Verb::Plan,
        "run" => Verb::Run,
        "probe" => Verb::Probe,
        "launch-check" => Verb::LaunchCheck,
        "provision-script" => Verb::ProvisionScript,
        _ => return None,
    };
    let mut invocation = Invocation { verb, approve: false, resumed: false, after_stop: false, engine: None };
    let mut rest = rest.iter();
    while let Some(arg) = rest.next() {
        match arg.as_str() {
            "--approve" => invocation.approve = true,
            a if a == RESUME_FLAG => invocation.resumed = true,
            "--after-stop" => invocation.after_stop = true,
            "--engine" => invocation.engine = Some(PathBuf::from(rest.next()?)),
            _ => return None,
        }
    }
    let run_only = invocation.approve || invocation.resumed;
    if (run_only && verb != Verb::Run) || (invocation.after_stop && verb != Verb::LaunchCheck) {
        return None;
    }
    Some(invocation)
}

impl Invocation {
    /// What Windows starts the command line with after the restart:
    /// `run --resume-setup`, with the same engine, by its full path. Not
    /// `--approve`: the one approval was used before the restart, and a
    /// sign-in should not bring up an administrator prompt by itself.
    pub fn resume_args(&self) -> Vec<String> {
        let mut args = vec!["run".to_string(), RESUME_FLAG.to_string()];
        if let Some(engine) = &self.engine {
            let full = std::path::absolute(engine).unwrap_or_else(|_| engine.clone());
            args.extend(["--engine".to_string(), full.to_string_lossy().into_owned()]);
        }
        args
    }

    /// The installer's configuration for this PC and these arguments.
    pub fn config(&self) -> Result<Config, String> {
        let mut config = Config::from_environment(self.resumed);
        config.resume_args = self.resume_args();
        if let Some(path) = &self.engine {
            let bundle = EngineBundle::from_file(path.clone()).map_err(|error| format!("The engine at {} could not be read: {error}", path.display()))?;
            config.engine = Some(bundle);
        }
        Ok(config)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::resume;

    fn strings(args: &[&str]) -> Vec<String> {
        args.iter().map(|a| a.to_string()).collect()
    }

    /// Splits a command line as Windows hands it to a program: spaces
    /// separate arguments except inside quotes. (A quote inside an
    /// argument, the one case with harder rules, is refused when the value
    /// is written.)
    fn split(line: &str) -> Vec<String> {
        let mut args = vec![];
        let mut arg: Option<String> = None;
        let mut quoted = false;
        for c in line.chars() {
            match c {
                '"' => {
                    quoted = !quoted;
                    arg.get_or_insert_with(String::new);
                }
                ' ' | '\t' if !quoted => args.extend(arg.take()),
                c => arg.get_or_insert_with(String::new).push(c),
            }
        }
        args.extend(arg);
        args
    }

    #[test]
    fn the_command_registered_for_after_the_restart_is_one_the_command_line_takes() {
        let folder = std::env::temp_dir().join(format!("mantri installer cli {}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let engine = folder.join("mantri-court");
        std::fs::write(&engine, b"\x7fELF a stand-in for the Linux engine").unwrap();

        let given = parse(&strings(&["run", "--approve", "--engine", engine.to_str().unwrap()])).unwrap();
        let config = given.config().unwrap();
        // What the installer writes to RunOnce when a restart is needed (a
        // short program path: this test's own may pass Windows' limit).
        let exe = r"C:\Tools\mantri-installer.exe";
        let command = resume::register(exe, &config.resume_args).unwrap();
        let value = &command.args[command.args.len() - 2];
        let argv = split(value.strip_prefix('!').unwrap());
        assert_eq!(argv[0], exe);

        let resumed = parse(&argv[1..]).unwrap_or_else(|| panic!("{USAGE}\nwas given: {value}"));
        assert_eq!(resumed, Invocation { verb: Verb::Run, approve: false, resumed: true, after_stop: false, engine: Some(engine.clone()) });
        assert!(resumed.config().unwrap().resumed);
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn bad_usage_is_refused() {
        for args in [&[][..], &["--resume-setup"], &["run", "--engine"], &["run", "--fast"], &["install"]] {
            assert_eq!(parse(&strings(args)), None, "{args:?}");
        }
        for args in [
            &["detect", "--approve"][..],
            &["plan", "--resume-setup"],
            &["probe", "--approve"],
            &["launch-check", "--approve"],
            &["provision-script", "--resume-setup"],
            &["run", "--after-stop"],
            &["detect", "--after-stop"],
        ] {
            assert_eq!(parse(&strings(args)), None, "{args:?}");
        }
        assert!(parse(&strings(&["launch-check", "--after-stop"])).unwrap().after_stop);
        assert!(parse(&strings(&["run", "--approve", "--resume-setup"])).unwrap().approve);
        let run = parse(&strings(&["run", "--resume-setup"])).unwrap();
        assert_eq!(run.resume_args(), strings(&["run", "--resume-setup"]));
    }
}

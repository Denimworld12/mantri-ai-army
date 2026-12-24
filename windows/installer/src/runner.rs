//! Running programs: the real way on Windows, and a recorded way for tests.
//!
//! Everything the installer learns or changes goes through a `Runner`, so
//! the whole plan can be tested on any computer with outputs recorded from
//! Windows, and the frame can show what ran under "Details".

use std::collections::VecDeque;
use std::io;
use std::sync::Mutex;

use crate::text;

/// One program to run, with its arguments, extra environment and input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Command {
    pub program: String,
    pub args: Vec<String>,
    pub env: Vec<(String, String)>,
    /// Written to the program's standard input, which is then closed.
    pub stdin: Option<Vec<u8>>,
}

impl Command {
    pub fn new(program: &str, args: &[&str]) -> Self {
        Command { program: program.to_string(), args: args.iter().map(|a| a.to_string()).collect(), env: vec![], stdin: None }
    }

    pub fn arg(mut self, arg: impl Into<String>) -> Self {
        self.args.push(arg.into());
        self
    }

    pub fn env(mut self, key: &str, value: &str) -> Self {
        self.env.push((key.to_string(), value.to_string()));
        self
    }

    pub fn stdin(mut self, bytes: Vec<u8>) -> Self {
        self.stdin = Some(bytes);
        self
    }

    /// The command as one line, for "Details" and for matching recordings.
    pub fn line(&self) -> String {
        let mut parts = vec![self.program.clone()];
        for arg in &self.args {
            if arg.is_empty() || arg.contains(' ') || arg.contains('"') {
                parts.push(format!("\"{}\"", arg.replace('"', "\\\"")));
            } else {
                parts.push(arg.clone());
            }
        }
        parts.join(" ")
    }
}

/// What a program did.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Output {
    /// The exit code; `None` when it was ended by something else.
    pub code: Option<i32>,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

impl Output {
    pub fn ok(&self) -> bool {
        self.code == Some(0)
    }

    /// Standard output and error, decoded and joined.
    pub fn text(&self) -> String {
        let (out, err) = (text::decode(&self.stdout), text::decode(&self.stderr));
        match (out.trim().is_empty(), err.trim().is_empty()) {
            (_, true) => out,
            (true, false) => err,
            (false, false) => format!("{out}\n{err}"),
        }
    }

    pub fn stdout_text(&self) -> String {
        text::decode(&self.stdout)
    }
}

/// Runs programs. `Err` means the program could not be started at all.
pub trait Runner {
    fn run(&self, command: &Command) -> io::Result<Output>;
}

/// Runs programs for real. On Windows they get no console window of their
/// own; `wsl.exe` is asked for UTF-8 (`WSL_UTF8=1`), though its output is
/// decoded whatever it is.
pub struct SystemRunner;

impl Runner for SystemRunner {
    fn run(&self, command: &Command) -> io::Result<Output> {
        use std::io::Write;
        use std::process::Stdio;

        let mut child = std::process::Command::new(&command.program);
        child.args(&command.args);
        child.env("WSL_UTF8", "1");
        for (key, value) in &command.env {
            child.env(key, value);
        }
        child.stdin(if command.stdin.is_some() { Stdio::piped() } else { Stdio::null() });
        child.stdout(Stdio::piped()).stderr(Stdio::piped());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            child.creation_flags(CREATE_NO_WINDOW);
        }
        let mut child = child.spawn()?;
        if let Some(bytes) = &command.stdin {
            let mut input = child.stdin.take().expect("stdin was piped");
            // A program that ends early closes its input; what it said matters more.
            let bytes = bytes.clone();
            std::thread::spawn(move || {
                let _ = input.write_all(&bytes);
            });
        }
        let output = child.wait_with_output()?;
        Ok(Output { code: output.status.code(), stdout: output.stdout, stderr: output.stderr })
    }
}

/// Answers from recordings, in order, and keeps every command it was given.
///
/// Each recording names the start of the command line it answers. A
/// command no recording matches cannot be started, as a missing program.
#[derive(Default)]
pub struct RecordedRunner {
    recordings: Mutex<VecDeque<(String, io::Result<Output>)>>,
    sticky: Mutex<Vec<(String, Output)>>,
    ran: Mutex<Vec<Command>>,
}

impl RecordedRunner {
    pub fn new() -> Self {
        Self::default()
    }

    /// Answers the next command that starts with `prefix`, once.
    pub fn answer(&self, prefix: &str, code: i32, stdout: impl Into<Vec<u8>>) -> &Self {
        let output = Output { code: Some(code), stdout: stdout.into(), stderr: vec![] };
        self.recordings.lock().unwrap().push_back((prefix.to_string(), Ok(output)));
        self
    }

    /// Answers the next command that starts with `prefix`, once, on standard error.
    pub fn answer_err(&self, prefix: &str, code: i32, stderr: impl Into<Vec<u8>>) -> &Self {
        let output = Output { code: Some(code), stdout: vec![], stderr: stderr.into() };
        self.recordings.lock().unwrap().push_back((prefix.to_string(), Ok(output)));
        self
    }

    /// Answers every command that starts with `prefix`, after the one-time answers.
    pub fn always(&self, prefix: &str, code: i32, stdout: impl Into<Vec<u8>>) -> &Self {
        let output = Output { code: Some(code), stdout: stdout.into(), stderr: vec![] };
        self.sticky.lock().unwrap().push((prefix.to_string(), output));
        self
    }

    /// The command lines run so far.
    pub fn ran(&self) -> Vec<String> {
        self.ran.lock().unwrap().iter().map(Command::line).collect()
    }

    /// The commands run so far, in full.
    pub fn commands(&self) -> Vec<Command> {
        self.ran.lock().unwrap().clone()
    }
}

impl Runner for RecordedRunner {
    fn run(&self, command: &Command) -> io::Result<Output> {
        self.ran.lock().unwrap().push(command.clone());
        let line = command.line();
        let mut recordings = self.recordings.lock().unwrap();
        if let Some(index) = recordings.iter().position(|(prefix, _)| line.starts_with(prefix.as_str())) {
            return recordings.remove(index).unwrap().1;
        }
        drop(recordings);
        if let Some((_, output)) = self.sticky.lock().unwrap().iter().find(|(prefix, _)| line.starts_with(prefix.as_str())) {
            return Ok(output.clone());
        }
        Err(io::Error::new(io::ErrorKind::NotFound, format!("no recording for: {line}")))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_command_line_quotes_what_needs_it() {
        let command = Command::new("wsl.exe", &["--install", "Ubuntu-24.04", "--location", "C:\\Users\\A B\\MANTRI"]);
        assert_eq!(command.line(), "wsl.exe --install Ubuntu-24.04 --location \"C:\\Users\\A B\\MANTRI\"");
    }

    #[test]
    fn recordings_answer_in_order_then_sticky_ones() {
        let runner = RecordedRunner::new();
        runner.answer("wsl.exe --version", 1, "first").always("wsl.exe", 0, "always");
        let version = Command::new("wsl.exe", &["--version"]);
        assert_eq!(runner.run(&version).unwrap().stdout, b"first");
        assert_eq!(runner.run(&version).unwrap().stdout, b"always");
        assert!(runner.run(&Command::new("reg.exe", &[])).is_err());
        assert_eq!(runner.ran().len(), 3);
    }

    #[test]
    fn output_text_joins_out_and_err() {
        let output = Output { code: Some(1), stdout: b"a\r\n".to_vec(), stderr: b"b".to_vec() };
        assert_eq!(output.text(), "a\n\nb");
    }
}

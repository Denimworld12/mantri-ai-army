//! Opening MANTRI again after the PC restarts.
//!
//! Windows runs each value under `HKCU\...\RunOnce` once, at the next sign
//! in, and needs no administrator for it. A value that starts with `!` is
//! deleted only after its program has run, so a sign-in that is cut short
//! still gets it next time. Windows ignores a command longer than 260
//! characters there.

use crate::runner::Command;

pub const RUN_ONCE_KEY: &str = r"HKCU\Software\Microsoft\Windows\CurrentVersion\RunOnce";
pub const VALUE_NAME: &str = "MANTRI setup";
/// What MANTRI for Windows is started with to carry on with its setup.
pub const RESUME_FLAG: &str = "--resume-setup";
const MAX_COMMAND: usize = 260;

/// The value written: `!"<exe>" <args>`, an argument with a space in it
/// quoted. MANTRI for Windows is given `--resume-setup`.
pub fn run_once_value(exe: &str, args: &[String]) -> Result<String, String> {
    if exe.contains('"') || args.iter().any(|a| a.contains('"')) {
        return Err("The program's path has a quote in it.".into());
    }
    let mut value = format!("!\"{exe}\"");
    for arg in args {
        if arg.is_empty() || arg.contains([' ', '\t']) {
            value.push_str(&format!(" \"{arg}\""));
        } else {
            value.push_str(&format!(" {arg}"));
        }
    }
    if value.len() >= MAX_COMMAND {
        return Err(format!(
            "The path to MANTRI is too long ({} characters) for Windows to open it again after the restart.",
            value.len()
        ));
    }
    Ok(value)
}

/// Sets MANTRI to open once at the next sign-in.
pub fn register(exe: &str, args: &[String]) -> Result<Command, String> {
    let value = run_once_value(exe, args)?;
    Ok(Command::new("reg.exe", &["add", RUN_ONCE_KEY, "/v", VALUE_NAME, "/t", "REG_SZ", "/d"]).arg(value).arg("/f"))
}

/// Takes that back, once setup has carried on without a restart.
pub fn unregister() -> Command {
    Command::new("reg.exe", &["delete", RUN_ONCE_KEY, "/v", VALUE_NAME, "/f"])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_value_is_kept_until_run_and_short_enough() {
        let exe = r"C:\Users\Asha\AppData\Local\Programs\MANTRI\MANTRI.exe";
        let flag = vec![RESUME_FLAG.to_string()];
        assert_eq!(run_once_value(exe, &flag).unwrap(), format!("!\"{exe}\" --resume-setup"));
        let command = register(exe, &flag).unwrap();
        assert_eq!(command.args[0..3], ["add".to_string(), RUN_ONCE_KEY.to_string(), "/v".to_string()]);
        assert_eq!(command.args.last().unwrap(), "/f");
        assert!(run_once_value(&format!("C:\\{}\\MANTRI.exe", "a".repeat(250)), &flag).is_err());
        assert!(run_once_value("C:\\a\"b.exe", &flag).is_err());
        let args = ["run", "--resume-setup", "--engine", r"C:\Users\Asha Rao\mantri-court"].map(String::from);
        assert_eq!(
            run_once_value(r"C:\mantri-installer.exe", &args).unwrap(),
            r#"!"C:\mantri-installer.exe" run --resume-setup --engine "C:\Users\Asha Rao\mantri-court""#
        );
        assert!(run_once_value(exe, &["a\"b".to_string()]).is_err());
    }
}

//! Opening MANTRI again after the PC restarts.
//!
//! Windows runs each value under `HKCU\...\RunOnce` once, at the next sign
//! in, and needs no administrator for it. A value that starts with `!` is
//! deleted only after its program has run, so a sign-in that is cut short
//! still gets it next time. Windows ignores a command longer than 260
//! characters there, counted as UTF-16 units: a letter such as `ë` is one,
//! though it is two bytes in a Rust string.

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
    let length = value.encode_utf16().count();
    if length >= MAX_COMMAND {
        return Err(format!("The path to MANTRI is too long ({length} characters) for Windows to open it again after the restart."));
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

    #[test]
    fn the_length_is_counted_as_windows_counts_it() {
        let flag = vec![RESUME_FLAG.to_string()];
        // `!"C:\Users\` and `\MANTRI.exe" --resume-setup`: 38 units around the folder name.
        let exe = |folder: &str| format!(r"C:\Users\{folder}\MANTRI.exe");
        // 221 letters of two bytes each: 259 units, 480 bytes. Windows takes it.
        assert_eq!(run_once_value(&exe(&"ë".repeat(221)), &flag).unwrap().encode_utf16().count(), 259);
        assert!(run_once_value(&exe(&"张".repeat(221)), &flag).is_ok());
        // One more is 260 units, and the message gives that number.
        assert_eq!(
            run_once_value(&exe(&"ë".repeat(222)), &flag).unwrap_err(),
            "The path to MANTRI is too long (260 characters) for Windows to open it again after the restart."
        );
        // A letter outside the basic plane is two UTF-16 units: 111 of them make 260.
        assert!(run_once_value(&exe(&"𝄞".repeat(111)), &flag).is_err());
    }
}

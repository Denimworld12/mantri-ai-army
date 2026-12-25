//! Folders as Windows names them and as the engine names them.
//!
//! On the WSL route the engine runs in MANTRI's own Linux system (a WSL
//! distribution), so the two sides name the same folder differently:
//!
//! | Windows                               | the engine                  |
//! |---------------------------------------|-----------------------------|
//! | `\\wsl.localhost\MANTRI\home\me\work` | `/home/me/work`             |
//! | `C:\Users\me\work` (shown only)       | `/mnt/c/Users/me/work`      |
//!
//! MANTRI's setup mounts the system drive read-only and no other drive, so a
//! Windows-drive folder is refused as a working folder: the engine could read
//! it but never change it. Such a name is still shown in Explorer.
//!
//! Plain text in and out, so the rules are the same, and tested the same, on
//! every system the frame is built on.

/// Where the engine runs, which decides how folders are named to it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Route {
    /// In a WSL distribution of this name, started with `wsl.exe -d <distro>`.
    Wsl { distro: String },
    /// On this machine, as the frame does: the same names on both sides.
    Local,
}

/// Where Windows' drives appear inside the distribution (WSL's default
/// `[automount] root`).
const DRIVES_ROOT: &str = "/mnt/";

impl Route {
    /// The engine's name for a folder the King chose in Windows' dialog, or
    /// why the engine cannot reach it.
    pub fn to_engine(&self, chosen: &str) -> Result<String, String> {
        let Route::Wsl { distro } = self else {
            return Ok(chosen.to_string());
        };
        let path = chosen.replace('/', "\\");
        // `\\?\C:\…` and `\\?\UNC\…` are long forms of the same names.
        let path = match path.strip_prefix(r"\\?\") {
            Some(rest) => match strip_prefix_ignoring_case(rest, r"UNC\") {
                Some(unc) => format!(r"\\{unc}"),
                None => rest.to_string(),
            },
            None => path,
        };
        if let Some(rest) = path.strip_prefix(r"\\") {
            let mut parts = rest.splitn(3, '\\');
            let server = parts.next().unwrap_or_default();
            let share = parts.next().unwrap_or_default();
            let inside = parts.next().unwrap_or_default();
            let is_linux = server.eq_ignore_ascii_case("wsl.localhost") || server.eq_ignore_ascii_case("wsl$");
            if !is_linux {
                return Err(format!(
                    "{chosen} is on a network share, which MANTRI's Linux system cannot reach. Choose or make a folder in \\\\wsl.localhost\\{distro}\\home instead."
                ));
            }
            if !share.eq_ignore_ascii_case(distro) {
                return Err(format!(
                    "{chosen} is in another Linux system ({share}), which MANTRI's own cannot reach. Choose or make a folder in \\\\wsl.localhost\\{distro}\\home instead."
                ));
            }
            let engine_path = resolve_dots(&inside.replace('\\', "/"));
            if let Some(drive) = drive_of(&engine_path) {
                return Err(on_a_drive(chosen, drive, distro));
            }
            return Ok(engine_path);
        }
        let bytes = path.as_bytes();
        if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
            return Err(on_a_drive(chosen, (bytes[0] as char).to_ascii_uppercase(), distro));
        }
        Err(format!("{chosen} is not a folder MANTRI can work in."))
    }

    /// Windows' name for a folder the engine names, so that Explorer can show it.
    pub fn to_host(&self, engine_path: &str) -> String {
        let Route::Wsl { distro } = self else {
            return engine_path.to_string();
        };
        if let Some(rest) = engine_path.strip_prefix(DRIVES_ROOT) {
            let (drive, inside) = rest.split_once('/').unwrap_or((rest, ""));
            if drive.len() == 1 && drive.as_bytes()[0].is_ascii_alphabetic() {
                let drive = drive.to_ascii_uppercase();
                return format!(r"{drive}:\{}", inside.trim_end_matches('/').replace('/', "\\"));
            }
        }
        let inside = engine_path.trim_matches('/').replace('/', "\\");
        if inside.is_empty() {
            format!(r"\\wsl.localhost\{distro}")
        } else {
            format!(r"\\wsl.localhost\{distro}\{inside}")
        }
    }

    /// Where the folder dialog opens: the Linux system's homes on the WSL
    /// route, where projects belong, or wherever the system likes otherwise.
    pub fn first_folder(&self) -> Option<String> {
        match self {
            Route::Wsl { distro } => Some(format!(r"\\wsl.localhost\{distro}\home")),
            Route::Local => None,
        }
    }
}

/// `inside` as an absolute Linux path with its `.` and `..` segments
/// resolved, so a folder cannot reach a Windows drive by climbing to it.
fn resolve_dots(inside: &str) -> String {
    let mut kept: Vec<&str> = vec![];
    for segment in inside.split('/') {
        match segment {
            "" | "." => {}
            ".." => {
                kept.pop();
            }
            name => kept.push(name),
        }
    }
    format!("/{}", kept.join("/"))
}

/// The drive letter of an engine path where Windows' drives appear
/// (`/mnt/c`, `/mnt/c/…`), if it is one.
fn drive_of(engine_path: &str) -> Option<char> {
    let rest = engine_path.strip_prefix(DRIVES_ROOT)?;
    let drive = rest.split('/').next().unwrap_or_default();
    (drive.len() == 1 && drive.as_bytes()[0].is_ascii_alphabetic()).then(|| drive.as_bytes()[0].to_ascii_uppercase() as char)
}

/// Why a folder on a Windows drive cannot be the working folder, and what to do instead.
fn on_a_drive(chosen: &str, drive: char, distro: &str) -> String {
    format!(
        "{chosen} is on {drive}:. MANTRI's Linux system can at most read Windows' drives, never change them, so MANTRI cannot work there. Choose or make a folder in \\\\wsl.localhost\\{distro}\\home instead."
    )
}

fn strip_prefix_ignoring_case<'a>(text: &'a str, prefix: &str) -> Option<&'a str> {
    let head = text.get(..prefix.len())?;
    head.eq_ignore_ascii_case(prefix).then(|| &text[prefix.len()..])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wsl() -> Route {
        Route::Wsl { distro: "MANTRI".into() }
    }

    #[test]
    fn drive_folders_are_refused_with_where_to_work_instead() {
        for (chosen, drive) in [
            (r"C:\Users\me\work", "C:"),
            (r"d:\Projects\", "D:"),
            (r"E:\", "E:"),
            ("C:/Users/me", "C:"),
            (r"\\?\C:\Users\me\a very long name", "C:"),
            (r"\\wsl.localhost\MANTRI\mnt\c\Users\me", "C:"),
            (r"\\wsl$\MANTRI\mnt\d", "D:"),
            (r"\\wsl.localhost\MANTRI\home\me\..\..\mnt\c\Users", "C:"),
        ] {
            let why = wsl().to_engine(chosen).unwrap_err();
            assert!(why.starts_with(chosen), "{why}");
            assert!(why.contains(&format!("on {drive}. MANTRI's Linux system can at most read Windows' drives, never change them")), "{why}");
            assert!(why.contains(r"Choose or make a folder in \\wsl.localhost\MANTRI\home"), "{why}");
        }
        // A Linux folder that only looks like a drive is not one.
        assert_eq!(wsl().to_engine(r"\\wsl.localhost\MANTRI\mnt\wsl\x").unwrap(), "/mnt/wsl/x");
    }

    #[test]
    fn folders_in_mantris_own_linux_system_keep_their_linux_names() {
        assert_eq!(wsl().to_engine(r"\\wsl.localhost\MANTRI\home\me\work").unwrap(), "/home/me/work");
        assert_eq!(wsl().to_engine(r"\\wsl$\mantri\home\me\").unwrap(), "/home/me");
        assert_eq!(wsl().to_engine(r"\\?\UNC\wsl.localhost\MANTRI\opt").unwrap(), "/opt");
        assert_eq!(wsl().to_engine(r"\\wsl.localhost\MANTRI").unwrap(), "/");
        assert_eq!(wsl().to_engine(r"\\wsl.localhost\MANTRI\home\me\.\work\..\play").unwrap(), "/home/me/play");
        assert_eq!(wsl().to_engine(r"\\wsl.localhost\MANTRI\..\..\opt").unwrap(), "/opt");
    }

    #[test]
    fn folders_the_engine_cannot_reach_are_refused_with_why() {
        let other = wsl().to_engine(r"\\wsl.localhost\Ubuntu\home\me").unwrap_err();
        assert!(other.contains("another Linux system (Ubuntu)"), "{other}");
        let share = wsl().to_engine(r"\\fileserver\team\work").unwrap_err();
        assert!(share.contains("network share"), "{share}");
        assert!(wsl().to_engine("work").is_err());
    }

    #[test]
    fn engine_folders_are_shown_where_windows_finds_them() {
        assert_eq!(wsl().to_host("/home/me/work"), r"\\wsl.localhost\MANTRI\home\me\work");
        assert_eq!(wsl().to_host("/mnt/c/Users/me/work"), r"C:\Users\me\work");
        assert_eq!(wsl().to_host("/mnt/d"), r"D:\");
        assert_eq!(wsl().to_host("/mnt/wsl/x"), r"\\wsl.localhost\MANTRI\mnt\wsl\x");
        assert_eq!(wsl().to_host("/"), r"\\wsl.localhost\MANTRI");
    }

    #[test]
    fn a_name_goes_there_and_back_unchanged() {
        for path in ["/home/me/work", "/mnt/wsl/x", "/opt/mantri"] {
            assert_eq!(wsl().to_engine(&wsl().to_host(path)).unwrap(), path);
        }
    }

    #[test]
    fn the_local_route_keeps_every_name() {
        assert_eq!(Route::Local.to_engine("/Users/me/work").unwrap(), "/Users/me/work");
        assert_eq!(Route::Local.to_host(r"C:\work"), r"C:\work");
        assert_eq!(Route::Local.first_folder(), None);
        assert_eq!(wsl().first_folder().as_deref(), Some(r"\\wsl.localhost\MANTRI\home"));
    }
}

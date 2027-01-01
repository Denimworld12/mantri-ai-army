//! Runs the real `codex` step of provision.sh with stand-ins for curl and the
//! user-switching commands, so the download check is tested without a network
//! or root.
#![cfg(unix)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use mantri_installer::plan::{sha256_hex, PROVISION_SCRIPT};

const NAME: &str = "codex-x86_64-unknown-linux-musl.tar.gz";

struct Scratch(PathBuf);

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn write_program(path: &Path, body: &str) {
    fs::write(path, format!("#!/bin/sh\n{body}\n")).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
}

fn scratch(label: &str) -> Scratch {
    let root = std::env::temp_dir().join(format!("mantri-codex-{label}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    for folder in ["bin", "home", "archive"] {
        fs::create_dir_all(root.join(folder)).unwrap();
    }
    let bin = root.join("bin");
    let home = root.join("home");
    write_program(&bin.join("uname"), "echo x86_64");
    write_program(&bin.join("getent"), &format!("echo \"mantri:x:1000:1000::{}:/bin/sh\"", home.display()));
    write_program(&bin.join("runuser"), "shift 3; exec \"$@\"");
    write_program(
        &bin.join("install"),
        "for a in \"$@\"; do shift; if [ -n \"$skip\" ]; then skip=; continue; fi\n\
         case \"$a\" in -o|-g) skip=1; continue;; esac; set -- \"$@\" \"$a\"; done\n\
         exec /usr/bin/install \"$@\"",
    );
    write_program(
        &bin.join("curl"),
        &format!(
            "prev=; for a in \"$@\"; do [ \"$prev\" = -o ] && out=$a; case \"$a\" in http*) echo \"$a\" >> {log};; esac; prev=$a; done\n\
             cp {archive} \"$out\"",
            log = root.join("urls").display(),
            archive = root.join(NAME).display(),
        ),
    );
    // The archive the stand-in curl hands back: a program that is not Codex.
    write_program(&root.join("archive/codex-x86_64-unknown-linux-musl"), "echo 'codex-cli 9.9.9'");
    let status = Command::new("tar")
        .args(["-czf", NAME, "-C", "archive", "codex-x86_64-unknown-linux-musl"])
        .current_dir(&root)
        .status()
        .unwrap();
    assert!(status.success());
    Scratch(root)
}

fn run_codex_step(root: &Path, script: &str) -> std::process::Output {
    fs::write(root.join("provision.sh"), script).unwrap();
    let path = format!("{}:{}", root.join("bin").display(), std::env::var("PATH").unwrap_or_default());
    Command::new("sh")
        .arg(root.join("provision.sh"))
        .args(["codex", "mantri", "C:"])
        .env("PATH", path)
        .output()
        .unwrap()
}

#[test]
fn a_codex_download_that_does_not_match_its_pinned_sha256_installs_nothing() {
    let scratch = scratch("tampered");
    let root = &scratch.0;

    let output = run_codex_step(root, PROVISION_SCRIPT);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(!output.status.success(), "{stderr}");
    assert!(stderr.contains("the Codex download did not match its SHA-256."), "{stderr}");
    assert!(!root.join("home/.local/bin/codex").exists(), "nothing is installed");

    let urls = fs::read_to_string(root.join("urls")).unwrap();
    assert!(!urls.contains("/latest/"), "{urls}");
    assert!(urls.trim().starts_with("https://github.com/openai/codex/releases/download/rust-v"), "{urls}");
    assert!(urls.trim().ends_with(&format!("/{NAME}")), "{urls}");
}

#[test]
fn a_codex_download_that_matches_its_pinned_sha256_is_installed() {
    let scratch = scratch("matching");
    let root = &scratch.0;
    let digest = sha256_hex(&fs::read(root.join(NAME)).unwrap());
    let pinned = PROVISION_SCRIPT
        .lines()
        .find_map(|line| line.strip_prefix("CODEX_SHA256_X86_64="))
        .expect("provision.sh pins the x86_64 Codex SHA-256");
    let script = PROVISION_SCRIPT.replace(pinned, &digest);

    let output = run_codex_step(root, &script);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    assert!(root.join("home/.local/bin/codex").exists());
}

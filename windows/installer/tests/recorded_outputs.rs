//! The readers against outputs recorded in Windows' own formats: wsl.exe in
//! UTF-16 (with and without a byte-order mark, in English and German), its
//! error codes, reg.exe and PowerShell. See `tests/fixtures/README.md`.

use std::path::PathBuf;

use mantri_installer::detect::*;
use mantri_installer::Output;

fn recorded(name: &str, code: i32) -> Output {
    let bytes = std::fs::read(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures").join(name)).unwrap();
    Output { code: Some(code), stdout: bytes, stderr: vec![] }
}

#[test]
fn windows_11_is_named_by_its_build_whatever_the_product_name_says() {
    let w = parse_windows_version(&recorded("reg-currentversion-win11-23h2.txt", 0), "AMD64").unwrap();
    assert_eq!((w.build, w.revision, w.arch.as_str()), (22631, 4602, "x64"));
    assert_eq!(w.product, "Windows 10 Pro");
    assert!(w.is_windows_11());
    assert_eq!(w.describe(), "Windows 11 23H2 (build 22631.4602)");
    let old = parse_windows_version(&recorded("reg-currentversion-win10-1909.txt", 0), "ARM64").unwrap();
    assert_eq!((old.build, old.revision, old.arch.as_str()), (18363, 1958, "arm64"));
    assert!(old.build < WSL2_MIN_BUILD);
    assert_eq!(parse_windows_version(&recorded("reg-currentversion-win10-1909.txt", 1), "AMD64"), None);
}

#[test]
fn virtualisation_and_the_boot() {
    let on = parse_virtualisation(&recorded("powershell-virtualisation-firmware-on.txt", 0));
    assert_eq!(on.available(), Some(true));
    assert_eq!(on.last_boot.as_deref(), Some("2026-12-17T08:12:44Z"));
    // The firmware flag reads false once a hypervisor runs: still available.
    let running = parse_virtualisation(&recorded("powershell-virtualisation-hypervisor-running.txt", 0));
    assert_eq!((running.hypervisor_present, running.firmware_enabled, running.available()), (Some(true), Some(false), Some(true)));
    assert_eq!(parse_virtualisation(&recorded("powershell-virtualisation-off.txt", 0)).available(), Some(false));
}

#[test]
fn wsl_version_in_utf16_in_any_language() {
    let current = parse_wsl_version(Some(&recorded("wsl-version-2.4.4.utf16", 0)));
    assert_eq!(current, WslPresence::Installed(Version(vec![2, 4, 4, 0])));
    let german = parse_wsl_version(Some(&recorded("wsl-version-de-2.6.1.utf16", 0)));
    assert_eq!(german, WslPresence::Installed(Version(vec![2, 6, 1, 0])));
    let WslPresence::Installed(old) = parse_wsl_version(Some(&recorded("wsl-version-2.3.26.utf16", 0))) else { panic!() };
    assert!(old < wsl_min_version());
    assert_eq!(parse_wsl_version(Some(&recorded("wsl-version-inbox.utf16", -1))), WslPresence::InboxOnly);
    assert_eq!(parse_wsl_version(Some(&recorded("wsl-version-not-installed.utf16", 1))), WslPresence::NotInstalled);
    assert_eq!(parse_wsl_version(None), WslPresence::Missing);
}

#[test]
fn the_list_of_linux_systems() {
    let list = parse_list(&recorded("wsl-list-ubuntu-and-mantri.utf16", 0));
    assert_eq!(
        list,
        vec![
            Distro { name: "Ubuntu".into(), default: true, wsl_version: Some(2) },
            Distro { name: "MANTRI".into(), default: false, wsl_version: Some(2) },
        ]
    );
    // None at all is a message and a failure, not an error.
    assert!(parse_list(&recorded("wsl-list-none.utf16", -1)).is_empty());
}

#[test]
fn wsl_errors_by_their_codes() {
    let kind = |name: &str| WslError::find(&recorded(name, 1).text()).map(|e| e.kind());
    assert_eq!(kind("wsl-install-no-distribution-cancelled.utf16"), Some(WslErrorKind::ApprovalDeclined));
    assert_eq!(kind("wsl-install-distro-feature-missing.utf16"), Some(WslErrorKind::FeatureMissing));
    assert_eq!(kind("wsl-install-distro-virtualisation-off.utf16"), Some(WslErrorKind::VirtualisationOff));
    assert_eq!(kind("wsl-update-network.utf16"), Some(WslErrorKind::Network));
    assert_eq!(kind("wsl-list-none.utf16"), Some(WslErrorKind::NoSuchDistro));
    // Success says nothing about a restart: the installer must find out by trying.
    assert_eq!(kind("wsl-install-no-distribution-ok.utf16"), None);
}

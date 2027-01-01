# Recorded outputs

What Windows programs print, byte for byte in their own encodings, for the
readers in `src/detect.rs` and the made-up PC in `tests/wsl_route.rs`.

- `*.utf16`: `wsl.exe` output in UTF-16LE with Windows line ends, as
  wsl.exe writes it without `WSL_UTF8=1`. `wsl-version-de-2.6.1.utf16`
  has a byte-order mark; the others have none, as wsl.exe usually writes.
- `reg-*.txt`: `reg.exe query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion"`.
- `powershell-*.txt`: the one PowerShell command in
  `detect::virtualisation_command`.

**Where they come from.** These were written on a Mac, not captured on a
Windows PC: the wording, layout and error codes follow WSL's messages
(`localization/strings/*/Resources.resw` in microsoft/WSL), WSL's error
codes, and reg.exe's layout. The readers depend only on what does not
change with the language: the first version number on the first line, the
code at the end of an `Error code:` line, the list's columns. The Windows
CI job (`.github/workflows/ci.yml`, `windows-installer`) prints the real
outputs of a hosted Windows runner; replace these with real recordings
from it, and from the PC, when they differ.

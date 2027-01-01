# MANTRI for Windows: the guided installer (WSL route)

This sets MANTRI up on a Windows PC for the **Full protection** route: MANTRI's engine runs inside a small Linux system of its own, in WSL2, where Claude Code, Codex and GitHub Copilot all keep their commands in your project folder. It checks what the PC already has, shows a short plain list of steps, and installs only what is missing.

This is a Rust crate of its own. It is not part of a Cargo workspace: the Windows window (`windows/frame`) is another crate and links this one as a library later.

## What it does

| Step | Needs | How |
|---|---|---|
| Windows version | - | `reg.exe query ...\CurrentVersion`: build 19041 (Windows 10 2004) or later |
| Hardware virtualisation | - | PowerShell: `Win32_ComputerSystem.HypervisorPresent`, then the firmware flag (which reads false once a hypervisor runs) |
| WSL's Windows features | **one administrator approval**, perhaps **one restart** | `wsl.exe --install --no-distribution`, which asks Windows itself |
| WSL update | - | `wsl.exe --update`, then `--web-download` if the Store is blocked. 2.4.4 or later is needed for `--name` and `--location` |
| MANTRI's Linux system | - | `wsl.exe --install Ubuntu-24.04 --name MANTRI --location %LOCALAPPDATA%\MANTRI\wsl --no-launch`. Pinned to 24.04, which the engine is built and tested on; plain `Ubuntu` now means 26.04 |
| Linux user | - | `mantri`, an ordinary user with no administrator rights and a locked password |
| Linux programs | - | `bubblewrap socat git ca-certificates curl tar gzip libsqlite3-0 libstdc++6 ...` |
| Windows programs switched off | - | `/etc/wsl.conf`: `[interop] enabled = false`, `appendWindowsPath = false`, no drive mounted by itself; `/etc/fstab` mounts only the system drive, read-only and with nothing started from it. Applied with `wsl.exe --shutdown`, which restarts WSL so the shared kernel drops Windows-program interop |
| MANTRI's engine | - | A `.tar.gz` of `mantri-court` and its resource bundle (`Scripts/package-linux-engine.sh`), sent on standard input (no Windows drive needed) and checked against its SHA-256 before it replaces the old one |
| Claude Code, Codex, GitHub Copilot | - | Each from its maker, for the `mantri` user: Claude's installer, Codex's release for Linux (a pinned version, checked against its pinned SHA-256), GitHub's Copilot installer. Copilot must be 1.0.125 or later (the first that takes instructions mid-task); an older one is updated. Copilot's download is tried up to three times. If one of the three cannot be installed but another can, setup goes on without it (the card shows why, and the next run tries it again); it fails only when none installs |
| Project toolchains | - | Git comes with the Linux programs. Node.js (the long-term support line, from nodejs.org, checked against its published SHA-256) and Python 3 with venv and pip, each only when missing; the frame can leave either out (`Config::toolchains`). Building work has no internet, so a project's own packages must already be in its folder |
| Protection check | - | See below; its Windows-programs part again each time MANTRI opens; the whole of it again after Claude, Codex or Copilot is updated and after a session was stopped for safety |
| Sign-ins | you | A window with the tool's own sign-in; Codex and Copilot with a code, since MANTRI's Linux system cannot open a browser. One signed-in tool is enough to start |

Each step is checked first and skipped when it is already done; after each step everything is checked again. A fresh PC sees one approval and one restart.

**Restart and resume.** `wsl --install` says it worked even when the PC must restart first, and `wsl --status` says all is well without the Virtual Machine Platform, so neither is trusted. The installer tries the next step and decides by what WSL says then. When the features need a restart, it saves its state (`%LOCALAPPDATA%\MANTRI\installer\state.json`, written whole and then moved into place) and sets MANTRI to open again once, at the next sign-in, through `HKCU\...\RunOnce` with a value starting `!` (kept until it has run; no administrator needed). The state remembers which boot the features were switched on in, so after the restart it carries on instead of asking again. WSL gives the same code for "virtualisation off" and "features not working yet", so that one is "restart" until the features are on and the PC has restarted, and "can't be fixed here" only after.

## The protection check, and Windows programs

In WSL2 a Linux program can start a Windows program, such as `/mnt/c/Windows/System32/cmd.exe`, by its path. The Windows program runs as you, outside Linux and outside any sandbox. MANTRI's Linux system switches this off, and two checks prove it:

- **The engine's own proof** (`mantri-court probe`, in `Sources/MantriCore/Platform/WindowsPrograms.swift`). It runs each time the engine opens, and at setup. As the same user the sessions run as, with nothing taken away, it tries every `cmd.exe` on a Windows drive three ways: by its path, through a link, and as a copy on Linux's own disk (which only interop being off stops). The drives come from the mount table, wherever `[automount] root` puts them and whatever links point into them, and from the single-letter folders in `/mnt` and the automount root. `wsl.conf` must also say `enabled = false` under `[interop]`. A sandboxed command can do no more than this probe can, so if the probe cannot start a Windows program, neither can a command in a session. **If the proof fails, the engine refuses SENAPATI** with a plain message; MANTRI and ACHARYA, who run no commands, still work.
- **The sandboxes** (`provision.sh probe`): Linux user namespaces work (bubblewrap's need); Claude Code's first event, with a placeholder key and a throwaway settings folder (no account, no cost), says its sandbox is on; Codex's sandbox lets a write in the folder and stops one outside it, and cannot start `cmd.exe` either. Copilot's sandbox shows itself only once a command runs, which needs a model and the account's allowance, so here Copilot is checked to be new enough and Linux able to make a sandbox; MantriCore's Copilot adapter reads the sandbox each Copilot session runs under from Copilot's own records and stops a session whose commands are not confined.

What protects each tool, as the setup screen says it:

| Tool | Commands | File edits |
|---|---|---|
| Claude Code | Linux (bubblewrap) locks them to the project folder, no internet | Claude's own rules |
| Codex | Linux locks them to the project folder, no internet | Linux, as commands |
| GitHub Copilot | Copilot's own sandbox, which Linux enforces: project folder, no internet; checked by MANTRI at the start of every session | Only Copilot's own check, not Linux: weaker than the other two |
| All three | Cannot start Windows programs: switched off, and proven each time MANTRI opens | |

**Copilot in the engine.** Running Copilot sessions needs MantriCore's Copilot adapter, which is in [pull request 87](https://github.com/Denimworld12/mantri-ai-army/pull/87) and not yet on this branch. The installer side here stands on its own: it installs, updates, signs in and checks Copilot inside MANTRI's Linux system, and its minimum version (1.0.125) matches the adapter's.

## For the frame

```rust
use mantri_installer::{Config, EngineBundle, Installer, SystemRunner, launch_check};

let mut config = Config::from_environment(resumed /* started with --resume-setup */);
config.engine = Some(EngineBundle::from_file(engine_path)?);
let runner = SystemRunner;
let mut installer = Installer::new(&runner, config);

let facts = installer.detect();
let cards = installer.assess(&facts);      // the "Getting ready" screen
let report = installer.run_setup(approved); // when the user presses Continue
let window = installer.sign_in_command("codex"); // run it in a visible window
let check = launch_check(&mut installer);   // each time MANTRI opens: the cheap checks
// launch_check_after_stop(&mut installer) after a session was stopped for safety: the full probe
```

Each `Card` has a step, a title, a state (`ready`, `missing`, `needs_approval`, `needs_restart`, `needs_you`, `cant_fix`, `waiting`), one sentence on why it is needed, what will happen or what to do, and its one button. A `Report` says how the run ended (`ready`, `needs_sign_in`, `needs_approval`, `needs_restart`, `cant_fix`, `failed`), what ran, and the protection found. Every program runs through a `Runner`; every command run is kept in `installer.details` for a "Details" view.

## Command line

```text
mantri-installer detect             what the PC has, as JSON
mantri-installer plan               the setup screen's cards, as JSON
mantri-installer run [--approve] [--engine <engine .tar.gz>] [--resume-setup]
mantri-installer probe              the protection check, as JSON
mantri-installer launch-check       what MANTRI checks each time it opens (--after-stop: with the full probe)
mantri-installer provision-script   the script run inside Linux
```

Exit codes: 0 ready, 1 needs something (approval, restart, sign-in), 2 cannot be fixed or failed, 64 bad usage.

When `run` needs the restart, Windows is set to start it again at the next sign-in as `mantri-installer run --resume-setup --engine <the same engine, by its full path>`. Not with `--approve`: the one approval was used before the restart. MANTRI for Windows is started with `--resume-setup` alone (`Config::resume_args`).

## How it is proven

- **Unit tests, on any computer** (`cargo test`): the readers against outputs in Windows' own formats (UTF-16 with and without a byte-order mark, English and German, WSL's error codes; see `tests/fixtures/README.md` for where they come from), and the whole route against a made-up PC that changes as the installer works on it (`tests/wsl_route.rs`): one approval then the restart and resuming after it, a declined approval, virtualisation off (known at once, or found only by trying), old Windows, an inbox or old WSL, a PC that has everything (nothing changed), a new engine or tool version, `wsl.conf` written but not yet in force, the Windows drive not mounted, a protection check that fails (SENAPATI refused, everything else goes on), and the launch check. `src/cli.rs` reads the command written for after the restart back through the command line's own argument reading.
- **In Docker, on a Mac** (`tests/docker/run.sh <output folder> [--engine-tests]`): the engine built for Linux as it will ship, then the real installer against a fresh Ubuntu 24.04 container standing in for MANTRI's distribution (`examples/docker_distro.rs` turns each `wsl.exe -d MANTRI ...` into `docker exec`): user, packages, `wsl.conf` and a restart, the engine, Claude Code and Codex from their makers, and the protection check; a second run changes nothing. Then a stand-in for WSL interop, made the way WSL makes it (a binfmt_misc rule for Windows programs, kept private to one user namespace), must be caught by the engine's probe, which refuses SENAPATI. **Not yet run:** the Mac it was written on ran out of disk space for the Swift Linux image, so this proof is still to come. Until it runs, the Linux side (the engine's tests and the Windows-programs probe on Linux, and the engine built for Linux) is proven by CI's `linux-engine` and `linux-engine-binary` jobs, which wait on GitHub Actions billing; this change does not merge before they pass.
- **On a Windows runner** (`.github/workflows/ci.yml`, `windows-installer`; admin, WSL2): unit tests on Windows; this runner's real outputs, kept to check against the recorded ones; the WSL route with the engine built by CI; a second run that changes nothing; and the interop escape: from MANTRI's Linux system `cmd.exe` cannot be started by its path or as a copy. That step fails unless the drive is mounted (`ls` of `cmd.exe` works), the launch check's proof made attempts including a copy on Linux's disk, and the control, a stock Ubuntu with interop on, does start `cmd.exe`. Waits on GitHub Actions billing.

## What only a real PC proves

- The administrator prompt as a **standard user**, and choosing No at it.
- The **restart** and MANTRI opening again by itself (RunOnce), and the saved state carrying on after it.
- **Firmware** virtualisation switched off, and its message.
- **SmartScreen** on an unsigned MANTRI for Windows (packaging and signing are a later stage).
- **Real sign-ins** to Claude and Codex from inside MANTRI's Linux system, with no browser there.
- That WSL honours `[interop] enabled = false` and the read-only, non-executable `drvfs` line in `/etc/fstab` on that PC's WSL version, and that the copy of `cmd.exe` cannot be started. The probe checks this by trying, every time, so a WSL that ignores the setting is caught and SENAPATI refused; but only a PC shows whether it happens.

## Risks

- **The recorded outputs were written, not captured.** Their formats follow WSL's own messages and error codes; the Windows CI job saves a runner's real ones to compare. The readers rely only on what does not change with the language.
- **`HCS_E_HYPERV_NOT_INSTALLED`** means either virtualisation off or the features not working yet; the installer asks for the restart first and says "can't be fixed here" only after one.
- **`drvfs` in `/etc/fstab` with interop off.** If WSL cannot mount the drive that way, nothing is mounted, and the engine's probe has no `cmd.exe` to try and relies on `wsl.conf`, which it still requires. `provision.sh check` reports the mount (`drive_mounted`), so the "Windows programs switched off" card says so; MANTRI's Linux system is restarted once to mount it, and setup stops with that message if it is still not there. MANTRI's work needs no Windows drive; the proof does. MANTRI's mark in `/etc/fstab` is a comment line of its own above the mount line, as fstab(5) defines comments only as whole lines.
- **Windows' own sign-ins are not shared.** Git in MANTRI's Linux system cannot use the Windows Git credential helper; pushing needs its own sign-in.
- **Claude's sign-in shows a link to open**, since MANTRI's Linux system cannot open a browser; the frame should offer to open it.
- **WSL shuts an idle Linux system down after 15 seconds.** The frame keeps MANTRI's running by holding its `wsl.exe` child; known WSL 3.0.3 bug: it stops taking new commands (microsoft/WSL#42029).
- **Codex's sandbox command** (`codex sandbox -P :workspace`) is read as Codex 0.180.0, the pinned version, names it. An installed Codex that rejects those arguments makes the check say "unknown"; any other failure says "did not hold". "Windows programs blocked" is reported only when a command did run in that sandbox.
- **Copilot on Linux is unproven here.** Its installer (`gh.io/copilot-install`), its sign-in and its sandbox inside WSL have not been run: the Docker proof has not run (the Mac's disk was full), and Copilot's sandbox can only be seen in a real session. Whether a Copilot session is confined is checked by the engine each time, once pull request 87 lands. Copilot's sign-in state is read the way the engine reads it (an ACP session that lists the account's models; nothing goes to a model).

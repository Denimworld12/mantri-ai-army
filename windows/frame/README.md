# MANTRI for Windows: the window

The window MANTRI shows on a Windows PC. It shows the court as the Mac's new window does, from the same page (`Sources/MantriAppUI/Web`, used unchanged), and holds the engine, `mantri-court serve --stdio`, for as long as it is open. A Tauri 2 app in Rust.

- **The engine runs in MANTRI's own Linux system** (the WSL route): the window starts `wsl.exe -d MANTRI --exec /opt/mantri/bin/mantri-court serve --stdio` and speaks the court's JSON lines with it over standard input and output. No network port is opened. Holding that process also keeps the Linux system running, so WSL's own settings are never changed.
- **If WSL or the MANTRI system is missing**, the window says so plainly and points to MANTRI's setup, which creates it (a separate piece of work, `windows/installer`).
- **What only Windows can do, the window does**: copying, opening a link in the browser (web and mail links only), Show in Explorer, the folder dialog, and notifications for a report or a failed order. The page asks for each with the same messages it sends the Mac app (`transport.js`, `WebCourt.swift`).
- **Folders have two names.** A folder chosen in the Windows dialog reaches the engine by its Linux name, and a folder the engine names is shown in Explorer by its Windows one:

  | Windows | The engine | As the working folder |
  |---|---|---|
  | `\\wsl.localhost\MANTRI\home\me\work` | `/home/me/work` | yes |
  | `C:\Users\me\work` | `/mnt/c/Users/me/work` | no: refused, but still shown in Explorer |

  The dialog opens in `\\wsl.localhost\MANTRI\home`, where projects belong. A folder on a Windows drive (`C:`, `D:`, ...) is refused with the reason and where to work instead: MANTRI's setup lets its Linux system read the system drive but never change it, and does not mount other drives at all. Network shares and other Linux systems are refused the same way.
- **Closing the window closes the engine's input**: the engine ends every session it started, then itself. One that has not ended after 20 seconds is ended by force.

## Developer settings

All optional, read from the environment:

| Setting | Meaning | Default |
|---|---|---|
| `MANTRI_FRAME_ENGINE` | `wsl`, or `local` for a `mantri-court` on this machine | `wsl` on Windows, `local` elsewhere |
| `MANTRI_FRAME_ENGINE_PATH` | The engine: its path inside the Linux system on the WSL route; a path or a name on `PATH` on the local route | `/opt/mantri/bin/mantri-court`, or `mantri-court` |
| `MANTRI_FRAME_DISTRO` | The Linux system's name on the WSL route | `MANTRI` |
| `MANTRI_FRAME_SMOKE` | Run a smoke test choosing this folder (below) | off |
| `MANTRI_FRAME_SMOKE_RESULT` | A file for the smoke test's outcome, as JSON | none |
| `MANTRI_FRAME_SMOKE_SECONDS` | How long a smoke test may take | 120 |

On the local route the window passes its own environment on, so the engine's own settings (`MANTRI_DATA_DIR`, `MANTRI_CLAUDE_PATH` and the rest; see the main README) reach it.

## Build, run and test

Rust (stable) is all that is needed; the page is built into the binary, so there is no web build step and no development server.

```sh
cd windows/frame
cargo build
cargo test
```

`cargo test` runs the unit tests and the engine tests, which hold `tests/fake-engine.py`, a stand-in for the engine written in Python 3, over real pipes.

To run the window on a Mac or on Linux against a real engine:

```sh
swift build                      # in the repository's root
MANTRI_FRAME_ENGINE=local \
MANTRI_FRAME_ENGINE_PATH="$PWD/.build/debug/mantri-court" \
MANTRI_DATA_DIR=~/mantri-trial \
windows/frame/target/debug/mantri-frame
```

On a Mac, Show in Explorer shows the folder in the Finder.

### Smoke test

With `MANTRI_FRAME_SMOKE` set to a folder, the window tests itself with nobody at it: once the page has its first snapshot it chooses that folder as the folder dialog would, types an order into the page's order box and presses Give Order, waits for the report, opens the order's card, and reads the page. It then closes, which ends the engine, and exits 0 only if the page showed the order and its report and the engine ended by itself once its input closed. The outcome, with each step and the notifications posted, is printed and written to `MANTRI_FRAME_SMOKE_RESULT`.

CI (`.github/workflows/windows-frame.yml`, on `windows-2025`) builds, runs the tests, and runs the smoke test twice: against the stand-in engine started on Windows, and on the WSL route, with the stand-in installed at `/opt/mantri/bin/mantri-court` in an Ubuntu 24.04 WSL system and started through `wsl.exe`.

## What only a real PC proves

How WebView2 feels (scrolling, fonts, keys), Windows' notifications for an app that is not installed, Explorer showing `\\wsl.localhost` folders, the folder dialog in the Linux system, and what happens across sleep and resume. The page's key hints still show the Mac's keys (⌘, ⌥).

# MANTRI AI Army

A native multi-agent AI orchestration app, built our own way (studying [infinitary-apps](https://github.com/infinitary-labs/infinitary-apps) for ideas, not forking it). Royal-court themed agent personas lead by MANTRI (मंत्री), the chief advisor, commanding a crew of specialized agents.

Starting platform: macOS. iOS, Android, and Windows follow later.

## What works today (M1: "The Minister hears the King")

One window. You type an order to MANTRI. MANTRI answers, or hands the work to the court and reports back.

| Persona | Role | What it is |
|---|---|---|
| MANTRI | Chief minister | The one model session you talk to. It can delegate and nothing else: no file access, no commands. |
| ACHARYA | Teacher and strategist | A model sub-agent. Reads and searches; cannot change anything. |
| SENAPATI | Commander | A model sub-agent. Edits files and runs commands, only inside the working folder you chose. |
| SARATHI | Charioteer | App code. Shows what is running and flags an order that has gone quiet; you can stop it. |
| DOOT | Messenger | App code. Posts a macOS notification when MANTRI's report arrives. |

Every order, delegation, line of activity and report is saved to SQLite as it happens and is there after a relaunch. The conversation with MANTRI continues across relaunches, one conversation per working folder.

Not in M1: parallel workers, git worktrees, other model providers, an API-key backend, phone apps, voice, schedules, outside integrations, model routing, auto-update, App Store distribution.

## Requirements

- macOS 15 or later, Xcode 16 or later (Swift 6).
- [Claude Code](https://code.claude.com/docs) installed and signed in. The app drives your own `claude` program and never sees or stores your sign-in. On first run it checks for this and tells you what to do if it is missing.

## Build and run

```sh
Scripts/build-app.sh          # builds build/MANTRI AI Army.app (release, signed ad hoc)
open "build/MANTRI AI Army.app"
```

Choose a working folder, type an order, press Return.

## Test

```sh
swift test
```

This runs the unit tests and skips the live acceptance test. To run the live acceptance tests for real, against your own Claude Code (it uses real model allowance and takes several minutes):

```sh
MANTRI_LIVE_ACCEPTANCE=1 swift test --filter LiveAcceptanceTests
```

It gives the order "Have Acharya plan a small command-line to-do app, then have Senapati build it" in a fresh folder through the app's own window and view model, checks the plan is ACHARYA's, the files are SENAPATI's and the report is MANTRI's, then reopens the court on the same records and checks a follow-up order continues the same conversation. Two more live tests cover SARATHI flagging a quiet order that is then stopped, and quitting in the middle of an order (nothing is left running). Set `MANTRI_ACCEPTANCE_DIR` to keep the working folder, records, window pictures and transcript somewhere you choose.

`mantri-court` is the same core with no window, useful for a quick check from a terminal:

```sh
swift run mantri-court check
swift run mantri-court order --workspace /path/to/folder "Have Acharya explain what is in this folder"
swift run mantri-court show
```

## How it is put together

```
MantriApp      SwiftUI shell: builds the core, hands it to the window, nothing else
MantriAppUI    the window. Depends only on CourtContract
   |  commands in / events out
CourtContract  the Codable shapes that cross the seam (versioned)
   |
MantriCore     Foundation + SQLite only, no UI imports
   |- Court        the personas, as text files (Court/Resources)
   |- Sessions     one protocol; the claude CLI backend
   |- Supervisor   what is running, stall detection (SARATHI)
   |- Dispatch     reports to notifications (DOOT)
   |- Store        SQLite: orders, delegations, activity, reports, conversations
   `- Workspace    the working folder
   |
claude CLI (your own install and sign-in)
```

The window cannot reach a model, a session or the database: the `MantriAppUI` target does not depend on `MantriCore`, so the compiler enforces it. A phone or Windows client later is another client of the same seam.

Personas are words, not code. To change what a persona is told or which tools it has, edit `Sources/MantriCore/Court/Resources/court.json` and the prompt file beside it.

### How each persona is kept inside its limits

MANTRI's turn is one headless `claude` process per order (`ClaudeCLIBackend.arguments` has the full command line and the reason for each flag):

- The session runs as the `mantri` agent, whose only tool is `Agent(acharya, senapati)`. MANTRI is offered no file or command tool, and cannot delegate to anyone outside the court.
- ACHARYA's tool list has no write, edit or command tool.
- File edits are accepted only inside the working folder; anything that would need a person's approval is refused, because a headless session has nobody to ask.
- Commands run in Claude Code's sandbox, with the way out of it switched off. A command that writes outside the working folder fails.
- When a session starts, the core checks what it was actually given. If MANTRI was offered anything beyond delegation, or the sandbox is off, the session is stopped and the order fails.
- Your own Claude Code settings, MCP servers and skills are not loaded into the court.

Known limits of that confinement in M1: commands can still write to the system's temporary folder, and they can read most of the disk (credential folders such as `~/.ssh` are blocked). The sandbox also refuses writes to `.git`, so SENAPATI cannot run `git init` or commit.

Claude Code creates `.claude/.cc-writes`, an empty folder, in the working folder during each session. The app removes it when the session ends, along with `.claude` itself if the session created that too. It only ever removes empty folders the session added: a `.claude` folder you already had, or anything with content, is left alone.

### Developer settings

Environment variables read at launch, all optional: `MANTRI_DATA_DIR` (where the records are kept; default `~/Library/Application Support/MANTRI AI Army`), `MANTRI_STALL_SECONDS` (how long an order may be silent before SARATHI flags it; default 120), `MANTRI_CLAUDE_PATH` (use this exact `claude`), `MANTRI_MODEL` (run every persona on one model).

## Not decided yet

The persona prompts, the wording in the window, the plain system look, the bundle identifier and ad hoc signing are working placeholders. Voice and wording, the royal-court visual design, licensing and distribution are open decisions and are not settled by this code.

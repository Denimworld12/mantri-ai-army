# MANTRI AI Army

[![CI](https://github.com/Denimworld12/mantri-ai-army/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Denimworld12/mantri-ai-army/actions/workflows/ci.yml)
![Platform: macOS 15+](https://img.shields.io/badge/platform-macOS%2015%2B-lightgrey)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)

<p align="center">
  <img width="620" alt="शिवकवी कविराज भूषण" src="https://github.com/user-attachments/assets/4f485c9b-cc6f-4889-b4b0-6254ec29eaa5" />
</p>

A native multi-agent AI orchestration app, built our own way (studying [infinitary-apps](https://github.com/infinitary-labs/infinitary-apps) for ideas, not forking it). Royal-court themed agent personas led by MANTRI (मंत्री), the chief advisor, commanding a crew of specialized agents.

Starting platform: macOS. iOS, Android, and Windows follow later.

## Contents

- [What works today](#what-works-today)
- [Requirements](#requirements)
- [Build and run](#build-and-run)
- [Test](#test)
- [How it is put together](#how-it-is-put-together)
- [Not decided yet](#not-decided-yet)
- [License](#license)

## What works today

**M2: "The court works in parallel."**

One window. You type an order to MANTRI. MANTRI answers, or gives the work to the court and reports back. You can give another order while the first is still being worked on.

### The court

| Persona | Role | What it is |
|---|---|---|
| MANTRI | Chief minister | The model session you talk to. It can give out work, ask what is running, and send a running task a new instruction. Nothing else: no file access, no commands. |
| ACHARYA | Teacher and strategist | Its own model session for each task. Reads and searches; cannot change anything. |
| SENAPATI | Commander | Its own model session for each task. Edits files and runs commands, only inside a copy of your working folder made for that task. |
| SARATHI | Charioteer | App code. Watches every running session and flags each one that goes quiet; you can stop the order. |
| DOOT | Messenger | App code. Posts a macOS notification when MANTRI's report arrives. |

### What M2 added to M1

- **The court's own tools.** MANTRI delegates with tools the app owns and answers itself (`delegate`, `court_status`, `steer`), not with the runtime's built-in sub-agents. Court members hand their work back with `report`.
- **Parallel work.** Each task is a separate supervised session, so several run at once, including several of SENAPATI's.
- **Steering.** Tell MANTRI to change what a running task is doing. The instruction goes into the session that is already running; nothing is stopped or restarted.
- **A durable inbox.** A finished task's result waits in the records until MANTRI has heard it. If you quit while a task is at work, nothing is left running; on the next launch the task is taken up again in the same conversation, and its result still reaches MANTRI and you.
- **A git worktree per task.** SENAPATI works in a worktree the app makes, on a branch named `mantri/task-<id>`. When the task is handed back, the app commits the work and merges it into your working folder. If your folder is not a git repository yet, the app makes it one, with a first commit of what was there.

Every order, task, line of activity and report is saved to SQLite as it happens and is there after a relaunch. The conversation with MANTRI continues across relaunches, one conversation per working folder.

### Known limits in M2

- A task starts from your folder's last commit. Changes you have not committed are not seen by SENAPATI, and MANTRI is told to say so.
- If a task's work clashes with what is in your folder by the time it is handed back, it is not merged. It stays on its branch and in its worktree, and the report says where.
- Only what git would commit is brought in. Files your `.gitignore` leaves out (build output, say) stay in the task's worktree and go when it is removed; the report names them.
- If your working folder sits inside a larger repository that ignores it, the folder becomes a repository of its own.
- The worktree of a stopped, failed or unmerged task is kept (under the app's data folder, in `worktrees/`) and is not cleaned up for you.
- Taking work up again after a quit covers a normal quit. If the app is killed or crashes, sessions it had started may be left running.
- MANTRI hears one thing at a time. A second order waits for MANTRI's current turn to end, though the tasks already given out keep working meanwhile.

### Not in M2

Other model providers, an API-key backend, phone apps, voice, schedules, outside integrations, model routing, auto-update, App Store distribution.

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

### Unit tests

```sh
swift test
```

This runs the unit tests and skips the live acceptance tests.

### Live acceptance tests

To run the live acceptance tests for real, against your own Claude Code (it uses real model allowance and takes several minutes):

```sh
MANTRI_LIVE_ACCEPTANCE=1 swift test --filter LiveAcceptanceTests
```

There are five, all through the app's own window and view model:

- The order "Have Acharya plan a small command-line to-do app, then have Senapati build it" in a fresh folder. It checks the plan is ACHARYA's, the files are SENAPATI's and were committed and merged by the app, and the report is MANTRI's. It then reopens the court on the same records and checks a follow-up order continues the same conversation.
- Two tasks given to SENAPATI at once: both sessions are alive together, each in its own worktree, and both results land in the folder.
- Steering: a second order changes what a running task should do, and the running task follows it without being restarted.
- Quitting while a task is at work: nothing is left running, and after reopening the same task finishes and is reported.
- SARATHI flagging a quiet task, which is then stopped.

Set `MANTRI_ACCEPTANCE_DIR` to keep the working folders, records, window pictures and transcripts somewhere you choose.

### From a terminal

`mantri-court` is the same core with no window, useful for a quick check from a terminal. Only `order` carries work out, and it also takes up anything the app left unfinished. If that unfinished work belongs to a different working folder, the folder cannot change and the new order is refused. `check`, `show` and `folder` only look: they start no session and leave every order as it is.

```sh
swift run mantri-court check
swift run mantri-court order --workspace /path/to/folder "Have Acharya explain what is in this folder"
swift run mantri-court show
```

## How it is put together

```text
MantriApp      SwiftUI shell: builds the core, hands it to the window, nothing else
MantriAppUI    the window. Depends only on CourtContract
   |  commands in / events out
CourtContract  the Codable shapes that cross the seam (versioned)
   |
MantriCore     Foundation + SQLite only, no UI imports
   |- Court        the personas, as text files (Court/Resources), and the court's tools
   |- Sessions     one protocol; the claude CLI backend; the bridge that carries the court's tools
   |- Supervisor   every running session, stall detection (SARATHI)
   |- Dispatch     reports to notifications (DOOT)
   |- Store        SQLite: orders, tasks, activity, reports, conversations, the inbox
   `- Workspace    the working folder, and the git worktree of each task
   |
claude CLI (your own install and sign-in)
```

The window cannot reach a model, a session or the database: the `MantriAppUI` target does not depend on `MantriCore`, so the compiler enforces it. A phone or Windows client later is another client of the same seam.

Personas are words, not code. To change what a persona is told or which tools it has, edit `Sources/MantriCore/Court/Resources/court.json` and the prompt file beside it.

### How an order runs

1. Your order is saved, and put in the inbox for MANTRI.
2. MANTRI hears what is in the inbox in one turn: one headless `claude` process, continuing the folder's conversation. In that turn it can call `delegate`, which starts a task in a session of its own and returns at once with the task's id.
3. The turn ends. The tasks work on, side by side. Each one's activity is shown and saved as it happens.
4. When a task calls `report`, its result is saved to the inbox. For SENAPATI, the app first commits the work and merges it into your folder. A task whose session ends without calling `report` has failed: MANTRI is told so, and nothing it wrote is committed or merged. SENAPATI's files stay in the task's worktree, on its branch.
5. MANTRI hears the result in a new turn, and may give out more work.
6. When a turn of MANTRI's ends with no task at work for the order and nothing left in the inbox for it, what MANTRI said in that turn is the report.

The court's tools are not a separate server program. They travel on the same input and output the app already has with each `claude` process (`CourtToolBridge`), so a tool call is answered by the core's own code and can never reach anything the core does not hand it.

### How each persona is kept inside its limits

Every session is one headless `claude` process (`ClaudeCLIBackend.arguments` has the full command line and the reason for each flag):

- MANTRI's session has none of the runtime's tools at all, only the court's `delegate`, `court_status` and `steer`. It cannot give work to anyone outside the court.
- ACHARYA's tool list has no write, edit or command tool. It runs in your working folder.
- SENAPATI runs in its task's worktree, not in your folder. File edits are accepted only inside it; anything that would need a person's approval is refused, because a headless session has nobody to ask.
- Commands run in Claude Code's sandbox, with the way out of it switched off. A command that writes outside the session's folder fails.
- The sandbox refuses writes to `.git`, and the court leaves that as it is. All git work (making the worktree, committing, merging) is done by the app's own code, outside any model session, with repository hooks and commit signing switched off for those commands.
- When a session starts, the core checks what it was actually given. If a persona was offered any tool beyond its own list, or the sandbox is off, the session is stopped. The same happens if a persona uses a tool it was not given.
- Your own Claude Code settings, MCP servers and skills are not loaded into the court.

Known limits of that confinement: commands can still write to the system's temporary folder, and they can read most of the disk (credential folders such as `~/.ssh` are blocked).

Claude Code creates `.claude/.cc-writes`, an empty folder, in the folder a session runs in. The app removes it when the last session in that folder ends, along with `.claude` itself if the sessions created that too. It only ever removes empty folders the sessions added: a `.claude` folder you already had, or anything with content, is left alone.

### Developer settings

Environment variables read at launch, all optional:

| Variable | What it does | Default |
|---|---|---|
| `MANTRI_DATA_DIR` | Where the records and the task worktrees are kept. | `~/Library/Application Support/MANTRI AI Army` |
| `MANTRI_STALL_SECONDS` | How long a session may be silent before SARATHI flags it. | 120 |
| `MANTRI_CLAUDE_PATH` | Use this exact `claude`. | |
| `MANTRI_MODEL` | Run every persona on one model. | |

## Not decided yet

The persona prompts, the wording in the window, the plain system look, the bundle identifier and ad hoc signing are working placeholders. Voice and wording, the royal-court visual design, licensing and distribution are open decisions and are not settled by this code.

Two things M2 does in the simplest way, which are also open:

- SENAPATI's parallel tasks have no names of their own. Each is shown as SENAPATI with its task's summary and id.
- A finished task's work is merged into your working folder straight away, as in M1 where SENAPATI wrote there directly. Holding it on its branch for you to review first would be a different choice.

## License

No license has been chosen yet; licensing is one of the open decisions listed above.

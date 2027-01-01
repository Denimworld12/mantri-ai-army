# MANTRI AI Army

[![CI](https://github.com/Denimworld12/mantri-ai-army/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Denimworld12/mantri-ai-army/actions/workflows/ci.yml)
![Platform: macOS today, Windows in progress](https://img.shields.io/badge/platform-macOS%20today%2C%20Windows%20in%20progress-lightgrey)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

<p align="center">
  <img width="620" alt="A king gives an order to his chief minister, who passes it to the court" src="https://github.com/user-attachments/assets/09c1c0f5-aa8a-41f9-8d7b-2bc0b828afa1" />
</p>

MANTRI AI Army is a native macOS app today (macOS 15 or later, Apple silicon), with Windows support in progress. In it, a royal court of AI agents plans and carries out your coding orders. You give an order to MANTRI (मंत्री), the chief minister. MANTRI answers it, or hands the work to the court: ACHARYA reads and plans, SENAPATI edits files and runs commands, SARATHI watches every session at work, and DOOT brings you the news. The agents run on your own Claude Code, Codex and GitHub Copilot installs and sign-ins; the app never sees or stores your sign-in.

## Status

- **Early.** The app works, but it is young: its wording and look are still changing.
- **macOS today.** macOS 15 or later on Apple silicon; Intel Macs are not built or tested.
- **Windows in progress.** Two routes are in this repository: running the court inside WSL2 (a guided installer and a window, in `windows/`), and a native Windows engine. Neither has been run on a real Windows PC yet, and there is no Windows download. Linux has the command-line engine only, and it is not available as a download yet. iOS and Android come later.
- **Download.** The macOS `.dmg` on the [Releases page](https://github.com/Denimworld12/mantri-ai-army/releases) (Apple silicon, macOS 15 or later). It is signed ad hoc and not notarized, so macOS warns the first time; see the next line. Windows will ship later as its own release.
- **Opening an ad-hoc signed app the first time.** Open the app once, then choose **Open Anyway** in System Settings > Privacy & Security and confirm.
- **`main` lags the preview branches.** Newer work is tried on preview branches before it reaches `main`. This README describes `main` only.

## Contents

- [What works today](#what-works-today)
- [Requirements](#requirements)
- [Build and run](#build-and-run)
- [Test](#test)
- [Linux and WSL2 (engine only, preview)](#linux-and-wsl2-engine-only-preview)
- [Native Windows (engine only, unproven)](#native-windows-engine-only-unproven)
- [Windows: the guided installer (WSL route)](#windows-the-guided-installer-wsl-route)
- [How it is put together](#how-it-is-put-together)
- [Not decided yet](#not-decided-yet)
- [Contributing and security](#contributing-and-security)
- [Where it comes from](#where-it-comes-from)
- [License](#license)

## What works today

One window. You type an order to MANTRI. MANTRI answers, or gives the work to the court and reports back. You can give another order while the first is still being worked on.

### The court

| Persona | Role | What it is |
|---|---|---|
| MANTRI | Chief minister | The model session you talk to. It can give out work, ask what is running, and send a running task a new instruction. Nothing else: no file access, no commands. |
| ACHARYA | Teacher and strategist | Its own model session for each task. Reads and searches; cannot change anything. |
| SENAPATI | Commander | Its own model session for each task. Edits files and runs commands, only inside a copy of your working folder made for that task. |
| SARATHI | Charioteer | App code. Watches every running session and flags each one that goes quiet; you can stop that one task, or the whole order. A task waiting on your answer to its question is not flagged. |
| DOOT | Messenger | App code. Posts a macOS notification when MANTRI's report arrives, when an order fails, with the order and the reason, when a court member asks you something, or when a task's work waits for you to merge it. Each title says what its card asks of you and for which folder (**Report to read · almanac**, **MANTRI asks you**, **Order failed**, **Decision needed**, **Plan to approve**, **Ready to merge**); the body says what about. A report that ends on a question is posted as that question, so the notification says what is asked. The report text reads as plain sentences: headings, list dashes, tables and link marks are dropped, and a link shows as its words. Clicking one brings the window forward with that order open. An order you stopped posts none, and none are posted while **Notifications** is off in Settings, General. |

### What the court does

- **The court's own tools.** MANTRI delegates with tools the app owns and answers itself (`delegate`, `court_status`, `steer`), not with the runtime's built-in sub-agents. Court members hand their work back with `report`, and put a question (`ask`) or a plan (`propose`) to you directly; see below.
- **Parallel work.** Each task is a separate supervised session, so several run at once, including several of SENAPATI's.
- **Steering.** Tell MANTRI to change what a running task is doing. The instruction goes into the session that is already running; nothing is stopped or restarted.
- **An order to one member.** Start an order with `@` and a member's name, as in `@ACHARYA look over the new page`, and it is that member's alone. It still goes to MANTRI, who writes the brief and reports back, but the court refuses any of its work given out to another member, whether as a new task or as an instruction to a task already at work. Only the members who take tasks can be named, and only at the very start of the order.
- **A smarter order box.** The box grows a line at a time up to six lines and keeps the line you are on in sight. Undo and Redo go back and forth a word at a time. Typing `/` at the start lists the commands the box can run (`/feedback`, `/stop`, `/list`, `/card`, `/chronicle`, `/find`, `/terminal`, `/folder`, `/tools`); a command runs only when the box holds it alone, or `/feedback` with your words, so a path such as `/Users/me/notes` is given as an order. Typing `@` lists the members, and `?` in the empty box lists its keys. While the box is empty, its hint goes through these keys in turn.
- **Talking to a task from its card.** An order's card has its proceedings beside it: your order, the work MANTRI gave out, what you told each task, what came back, and a live row with each task's current step. **Open its work** opens the task's own record, with a short key such as `MAN-12`, and eight tabs: **Info** (who, status, what it waits on, its order, tool and model, times, branch, files, the brief), **Activity** (its steps as a short tree, with its report), **Timeline** (where its time went, one lane each for time at work, testing, under ACHARYA's review, awaiting your word, in line and being brought in, all on one clock with a total for each lane; resting the pointer on a stretch says when it began and ended, and why), **History** (everything said and done on it in order, each with who did it: you or a member of the court), **Cards** (each question, plan, GitHub step and Merge card it put before you, with its answer; each opens in place to be read, and one still waiting goes to the card where you answer it), **Files** (each file its work changes, with lines added and removed, and the change itself line by line for any file: while it works, what it has written in its own folder so far, read again each time you show the tab; once its work is held, merged or kept, what its commits change), **Session** (what it is doing now, its newest words and steps and what it is writing, while it works; its report in full once it ends) and **Processes** (what it has running, below), and a box for your command to it. The record and the task's chip also offer **Stop task**, **Finish it now…** (ends it now and brings in what it has written), and **Try again** or **Start again** for a task that failed or was stopped; once its order has ended, that asks MANTRI for a follow-up instead. Resting the pointer on a row in the Orders panel, or focusing it, shows a summary of the order or task: status, what it waits on, model, PR and checks. What you write there goes straight into that task's session, without waiting for MANTRI, and no other task hears it; MANTRI is told what you said with the task's result. On a card whose order has ended, the box (**Add to this order**) gives MANTRI a follow-up order in the same conversation, and the answer comes into the same proceedings. Your last two such messages sit as chips above the order box, and each opens the card it was written on; a follow-up already shown there as one of your last orders is not shown twice.
- **Finishing touches on the proceedings.** The arrow at their head, or Option-Cmd-3, folds them into one line across the foot of the card: the newest entry and how many there are. Pressed again, or as soon as anything new is said in them, they open. Scroll up to read, and the proceedings keep your place; a mark at their foot counts the new entries below and goes to the first of them. An order that failed or was stopped has **Give it again** in its proceedings, and a failed order has **Give again** on its line above the order box. It goes to MANTRI as a follow-up in the same thread, with the same words. When SARATHI flags that MANTRI has said nothing on an order for a while, the proceedings say MANTRI may have lost hold of it, with **Stop order** beside.
- **The chronicle, and three ways to see the court.** A switch in the window's bar shows the court as the **List** (no card open: the talk and what awaits your word), the **Card** (one order in front, with its proceedings beside it) or its **Chronicle** (there once the court has finished three tasks; see [the first time](#the-first-time)); Control-Cmd-1, 2 and 3 do the same, and the command search finds all three. The chronicle reads an order's whole exchange in place of its card: your order and each follow-up, the work given out, what you told each task, what came back, every decision you were asked for and your answer, and MANTRI's reports, each in full and under the day it was said. **Only your decisions** narrows it to what you were asked to decide. A decision still waiting says so at the top, with a button to answer it on the card; a task's work opened from the chronicle shows on the card, and going back from it returns to the chronicle. With no card open, the card and the chronicle open the first card awaiting your word, or else the newest order's thread. Escape, or the list, puts the card away, and the next card opens as a card.
- **Taking an order back.** For ten seconds after you give an order from the order box, while no court member has been given work for it, **Take back** under it withdraws it as if it had never been given, and **Change** does the same and puts its words and files back in the box to change and give again. MANTRI's turn on it is stopped, nothing of it is left in the records, and if MANTRI had begun to hear it, its next turn in that folder is told to let that giving go, and that an order given after it, even in the same words, stands. Afterwards the way is gone, and for a few seconds the line says why (the ten seconds have passed, or MANTRI has given out work for it): **Stop order** is the way then.
- **The last exchange above the order box.** Your last two orders read as a short talk: each on the right in a bubble that opens its card, and MANTRI's word on it on the left, beside its mark. That word is what MANTRI is doing now, shown only on the order the court says its turn is on. Another order whose tasks are at work names the members who have them. Once an order has ended, the word is the first line of its report or why it ended; press it to read the whole report, or the whole reason, under it; a question it ends on comes after that. An answer to talk is already there in full, so it has nothing to press. Orders at work come first, with **Stop order**. Those that have ended rest dim until you point at them or move the focus there, the older one dimmer still. Under a card's title a grey bubble gives the time of your order, or, for a follow-up, the card it follows up, with a link to it.
- **Questions and plans on cards.** A court member can ask you something in the middle of its task: a few numbered questions, each with options, one marked Recommended (shown first) and one Default, and sometimes a folded table of what each option gains and costs; or a plan of steps to approve before it starts. Its session waits for your answer, as it would wait for any tool, while every other task and MANTRI go on. The question comes up as a **Decision** card at the top of its order's card: choose a tile for each question (the member's default is chosen to begin with, and a counter says how many are chosen, how many as the member set them and how many you changed), or **Your own answer…** to answer in your own words, then **Send answer**. A plan has **Approve and carry out**, **Send back** (with what should change, written in the box below the proceedings), **Let it go** and **Set aside for later**. The box below the proceedings answers the question too, in your own words. The answer goes straight back into that one task's session, MANTRI is told what was asked and answered with the task's result, and no one has to ask MANTRI again. An open question is in the records: if you quit while one waits, the task is taken up again when you answer it, in the same conversation. A task that ends before you answer withdraws its question: a card you had seen stays where it was, dimmed and marked **Ended**, with whose it was and why it ended, until you **Dismiss** it (if the member asks again, the new card takes its place). Closing a card where you chose but did not send asks first: **Send and close**, **Drop and close**, or **Stay on the card**. A button on a card that cannot be used now still takes the focus, and says why above it when you point at it or move the focus there. On a long card, a question about one part of the member's words is drawn at the end of that part, with its table, and the rest come after the words; the member names the part by its heading, and a heading the words do not have is refused, with the reason, so it can ask again. A question about changing some words (a line of the README, a rule) shows them as they would read: what would go struck through, what would come underlined, and a screen reader is told which is which.
- **Awaits your word.** Everything waiting on you is one stack: decisions, what needs attention (a task gone quiet, an order that failed) and notes (a report not yet read). With no card open it is a list above the order box, each row with a mark that says it is new or that the rest of its order is still at work, its kind, who, what and when. With a card open, the card shows where it is in the stack (**1 / 3**, with arrows either side), with edges of the cards behind it, and a **2 unseen** pill for what came since you last looked; the list of the rest shows in front of the card. **Set aside for later** takes a card out of the stack until it changes (a task that asks again comes back by itself); **N set aside for later** lists them, each with **Bring back**. **Put to sleep** (the moon in a card's head) sends a card away until a time you choose: for an hour, until this evening, until the next morning, or a day and time you pick. It leaves the stack and comes back at that time, or sooner if what it asks changes, marked **Back**, with a chime and a notification. What sleeps is kept across a restart, and a card whose time passed while the app was closed comes back when it opens again; **N asleep** lists each with when it wakes and **Wake it now**. Every card of an order that has ended has **Got it**, which goes on to the next. A card that comes to the front with something new on it says **New** in its head while it stays there, so each new card is marked once. While the app is in the background or its window is in the Dock, nothing counts as seen, not even the card in front, and a report that comes meanwhile waits in the stack instead of opening; coming back, the window says how many came while you were away. A member that awaits your word breathes in the court, a slow violet ring, and its row in the list breathes with it. Words on a card too long to lay out (over 200,000 characters), or that fail to be, are shown as plain text with a short note saying so, so nothing on a card goes unread.
- **Low disk and memory.** Each task works in its own copy of your folder, and copies fill disks. When the disk that holds the task copies, or your working folder, has under 10 GB free, the window says so above everything, with how much is left and, if there are any, a way to Kept folders; under 2 GB it turns red, since a new task may fail for want of room. When macOS says memory is short, the window says that too. Dismissed, a warning comes back only if it grows worse.
- **MANTRI's own questions.** When MANTRI's report ends on a question ("Please confirm this is the right repo", "tell me to go ahead"), the card shows that question first, marked **MANTRI asks**, with **Type a reply**, which takes you to the box for your own words; what you write there ("Go ahead", "Not this repo") goes to MANTRI as a follow-up on that same order. The app never guesses a Go ahead or a No from MANTRI's words: a question read from a report has only **Type a reply**. Buttons that answer for you come only from a court member's own question, asked with its options (for example **Go ahead**, **Not this repo**), and each option is a button you can press. The court is told to ask that way when it needs your go-ahead or a choice. A report that only signs off ("Let me know if you have any questions.", "Would you like me to do anything else?"), or asks and answers itself, asks nothing; a sign-off after a real question, in the same paragraph or its own, does not hide it. **Answer later** leaves the question waiting above the order box, with Type a reply, until it is answered or a newer order has ended; its card keeps it. MANTRI's answer to a reply you gave in the talk stays in the talk too, while it gives out no work. Something that asks you and cannot show its buttons says so, with a way on, and is never shown empty. A GitHub action that is running has a way to its order or its task's work.
- **Talk stays in the talk.** What you ask MANTRI in the order box ("is that done", "where are we") that MANTRI answers without giving out work is answered above the order box, in full, and no card rises for it. Only while a card or a page covers the talk is the answer also said to be ready over it.
- **Stuck and Sign-in cards.** A task SARATHI flags as gone quiet gets a **Stuck** card on its order: what it waits on (the command it is running, or its last word) and what has been tried, with **Prompt it** (your words from the reply box, or a short ask where it stands), **Give it more time** (SARATHI counts its silence again), **Hand back to MANTRI** and **Discard**, on Cmd-1 to Cmd-4. A task whose tool has nobody signed in no longer fails (unless MANTRI cannot run either, when the order ends as before): it waits, its work kept, under a **Sign-in** card that signs in, checks again, or moves the task to another tool that is signed in, where it starts afresh with a summary of the work so far. Words written to a task with no session are saved (they survive a quit) and told to it first when it carries on; the line under the proceedings says what they wait on and who reads them next.
- **Held cards.** A task the court has stopped trying is held, its work kept, under a **Held** card that names the tool, what it said last and how many tries it had: its tool answered every try with an error, cut its reply off at its length limit (named as that, here and in the task's activity, not as an error in general), or the member's sessions on that tool ended abruptly, without the tool's answer, three times within three minutes, counting all its tasks there, in which case the task is held at once rather than started again (the card says how many crashes, and how many tries this task had). The card offers **Wait and try again** (on the same tool after five minutes, with as many tries as at first), **Move to** another tool that is signed in (afresh there, with a summary of the work so far) and **Stop the task**, on Cmd-1 to Cmd-3; DOOT posts a notification too. A hold lasts as long as the app: at the next launch the task is taken up again like any other. `mantri-court` cannot wait for a choice, so it stops a held task and MANTRI is told why.
- **A task's processes.** A task's record has a **Processes** tab: its session and every command it started, each with its process id, its share of a processor core and its memory, read again every few seconds while the task is at work. A command is shown by its program's name, with a home folder as `~` and anything that looks like a secret (a token, a key, a password, what follows `Authorization:` or `Bearer`, a password in a link) hidden. Once the task has stopped, the tab lists whatever it started that is still running, such as a server it left in the background, with **End them**. Only what the court itself started for the task counts: its session, what was seen under it, and what is still in a process group one of those led. A process is never taken for the task's because it works in the task's folder, so your own terminal or editor open there is neither listed nor ended. A command that slipped out from under its session before the court looked, into a group of its own, is not found.
- **Reading a card.** A follow-up revises the card in place: the card shows MANTRI's newest report, with a bar and a **New** tag beside each part that was not in the version before, a line such as **Revised 11:41 · 3 parts new**, and **Show what changed**, which brings each new part into view in turn. **⌘F** finds words in the card, with a count (**2 of 7**); Return and ⇧Return, or ⌘G and ⇧⌘G, go from one to the next, and a folded part with a match in it opens. The card's head shows the keys of its tasks (such as **ALM-12**, with the order in a few words on hover and on focus) and the model MANTRI ran on, with buttons to find, to go to the past cards, to put the card to sleep and to set it aside for later. **Past cards** at the foot of the card lists each earlier version of the report and each question already answered there; **Read it** shows one again as it was, read-only, with your choice marked, and Escape goes back to the card as it is now. Every block of code in a report, a result, the proceedings or the chronicle has a **Copy** button. In a report, the key of one of the folder's tasks (**ALM-12**) opens that task's work, and says whose it is, what it is and how it stands on hover and on focus; keys belong to their folder, and a report is read in the folder of the order it is on, so neither a card nor MANTRI's word above the order box opens another folder's task with the same key. A pull request named in full (`acme/finder#12`) opens on GitHub. A web address longer than 80 letters, shown as itself, stays words: it wraps, and a drag selects it rather than opening it. A fact shown on hover waits until the pointer rests, then sits under the pointer and follows it while it stays on what the fact is about; the keyboard's focus shows it at once, under what has the focus.
- **A durable inbox.** A finished task's result waits in the records until MANTRI has heard it. If you quit while a task is at work, nothing is left running; on the next launch the task is taken up again in the same conversation, and its result still reaches MANTRI and you. What a task hands back is written to the records as it arrives, so if the app is killed while that work is being brought in, the next launch finishes bringing it in, with the task's report, and does not run the task again.
- **A git worktree per task.** SENAPATI works in a worktree the app makes, on a branch named `mantri/task-<id>`. When the task is handed back, the app commits the work and merges it into your working folder, or, in a folder that [asks before merging](#asking-before-merging), holds it on its branch for you. If your folder is not a git repository yet, the app makes it one, with a first commit of what was there, [secrets and generated folders left out](#the-first-commit-in-a-plain-folder). [Known limits](#known-limits-in-m2) says when work is kept aside instead, and which folders are refused.

Every order, task, line of activity and report is saved to SQLite as it happens and is there after a relaunch. A command a persona ran is kept in full, up to 20,000 characters; a longer one is cut there and says so. The window closes a long command to two lines, with **Show all** to open it; its words are left for selecting. A running order's page follows new activity only while you are at the bottom. **Copy** beside MANTRI's report, and beside a task's result, copies it as written, markdown and all. The conversation with MANTRI continues across relaunches, one conversation per working folder.

### The first commit in a plain folder

A worktree needs a commit to start from. So the first time SENAPATI is given work in a folder that is not a git repository, or is one with no commit yet, the app makes the first commit itself.

- **What is left out.** Files that are commonly secret (`.env` and `.env.*`, but not samples such as `.env.example`; `*.pem`, `*.p8`, `*.p12`, `*.pfx`; `id_rsa` and the like; `.key` files, unless they are Keynote presentations) and generated folders (`node_modules`, `.venv`, `venv`, `__pycache__`, `.build`, `DerivedData`). It goes by name, so a secret in a file with another name is committed; only a `.key` file is looked into, to tell a Keynote presentation from a key.
- **How.** The rules go into the repository's own `.git/info/exclude`, with each `.key` file that is left out listed by its own path. Nothing is moved, deleted or added among your files, and a `.gitignore` of yours has the last word. A repository that already has commits is left as it is.
- **What it means for tasks.** Files left out stay in your folder but are not in a task's worktree, so a task cannot read your `.env` there. Installed dependencies are the exception: a task gets [a copy of them](#installed-dependencies-in-a-task). The rules stay in force for later commits, though a `.key` file added later is not covered; edit `.git/info/exclude` to change them.
- **What you see.** The order's activity says that the commit is being made, which can take a minute or more in a large folder, then that the folder is a repository and what was left out, and then that the task's copy is being made.
- **Stop** ends it within a second or two. The folder may then be a repository without a commit; the next order carries on from there.

### Installed dependencies in a task

A worktree has only what is committed, so the app adds copies of the dependencies you have installed. A project whose tests pass in your folder with `npm test` can then be tested in a task as well.

- **What is copied.** Folders git ignores that are named `node_modules`, `bower_components`, `.venv`, `venv`, `Pods` or `vendor/bundle`, anywhere in the repository. Nothing else git ignores is copied: no build output, no `.env`, and no other `vendor` folder (Composer's, say), because some people keep repositories of their own there.
- **What is left out of them.** Files that are commonly secret: those [left out of a first commit](#the-first-commit-in-a-plain-folder), here with every `.key` file, and `.envrc`, `.npmrc`, `.yarnrc`, `.netrc`, `.pypirc`, `pip.conf`, `.git-credentials`, key stores and the like; also `.git` folders. A `.pem` file that holds only public certificates or keys is copied, since Python needs one. It goes by name, so a secret in a file with another name is copied.
- **How.** The copies are clones: they share the disk space of the originals until one is changed, and a change to either never reaches the other. 42,000 files take one to two seconds. On a disk that cannot clone, or when your folder is on another disk than the app's data, they are left out instead. So is a `node_modules` that is itself a link.
- **What you see.** The task's activity names the folders made available, the secrets left out and what could not be copied.
- **Afterwards.** They are never committed or merged, and go when the task's worktree does. A package SENAPATI changed there is not changed in yours.
- **Python environments** hold the full path of the place they were made in, so only a part of one works in a copy. `.venv/bin/python` uses the copy's packages. `.venv/bin/pytest` and `activate` lead back to the environment in your folder, and a project installed with `pip install -e` is imported from your folder, not from the task's worktree. SENAPATI is told to use `python -m pytest` and to put its own source first with `PYTHONPATH`.
- **Bundler** keeps its settings in `.bundle`, which is not copied. SENAPATI is told how to point it at `vendor/bundle` again.

### Swift packages in a task

SENAPATI cannot run `swift build` or `swift test`, so Swift work comes back unbuilt and untested. Build and test it yourself in your own folder after it is brought in, or from the task's worktree under **Kept Folders** when it is kept aside.

- **Why.** SwiftPM starts a sandbox of its own, and macOS refuses one sandbox inside another. `--disable-sandbox` gets past that, but the build still stops, because SwiftPM must also write in folders outside the task's worktree. Under Claude Code, it cannot save its build manifest under `.build`: a program in a sandbox saves such a file through the Mac's per-user temporary folder (under `/private/var/folders`) before putting it in place, and `swift test` writes its own temporary files there too. `TMPDIR` does not change that folder, and no SwiftPM option moves it into the task's worktree. Under Codex the per-user temporary folder is writable, but the build stops on the compiler's module cache under your home folder instead.
- **Why it stays that way.** Letting SENAPATI's commands write in those folders would let them change files every other program you run relies on. The limits stay as they are: no network, and no writing outside the task's worktree and the tool's own temporary folders.
- **What SENAPATI does.** It is told not to look for a way around this, to check what it can without building, and to say in its report that the Swift build and tests were not run.
- **Packages with dependencies** would also need the network to fetch them, which a task never has.

### Asking before merging

Each working folder has its own **Hold for my seal** setting, under **Settings > Working folder**. It is on for a folder the court has had no order in yet, and off for a folder already in use when this came in, so the work there goes on merging by itself as it did. Changing it leaves work already waiting as it is.

- **While it is on**, SENAPATI's finished work is committed on its own branch and is not merged. SENAPATI is told so, and asked to end its answer with a `Checked:` line and a `Not checked:` line. MANTRI is told the work has not been merged.
- **A Merge card** for the work shows why it is as it is (SENAPATI's own words), what changed (each file, with the lines added and removed), and what SENAPATI says it checked and did not. Its **Risks** name in plain words what could go wrong once it is merged, weightiest first, each with why in one line and a weight of high, medium or low: files of the kinds that hold passwords or keys (`.env`, keys and certificates, credentials and secrets files; a secret pasted into an ordinary file is not seen), changes to stored data (migrations, schemas, SQL), to a public interface, to what the project depends on, files it deletes, code with no test added or changed beside it, a large change, and any risk SENAPATI names at the end of its report (`Risks: high: what - why`). The court reads these from the files' names and SENAPATI's words, not by reading the files, so each says which files make it; work with none says so in one line. A line above the order box says it is ready, and the task's row in its order leads to it too. Several can wait at once.
- **Seal and merge** brings the work in by the same rules as work that does not wait (see [Known limits](#known-limits-in-m2)), so it merges after your folder has moved on, as long as the branch the task started from is still checked out and still holds its start. If it cannot go through, your folder is left exactly as it was, and the card says why and offers to try again.
- **Discard** does not merge it. The work stays on its branch, in its folder, under **Kept Folders**, until you remove it there, or put it back on its Merge card there with **Merge…**.
- **Later tasks of the same order build on it.** While an order's work waits, the next task MANTRI gives SENAPATI for that order starts from the newest waiting work of the order, not from your folder, so it sees that work. So does a task of a follow-up you add on the order's card: it starts from the newest waiting work of the follow-up itself, or else of the order it follows up, and so on back. Its branch then holds both, and its card says what it was built on: merging it brings in the earlier work too, and the card counts the files of both. Merging the earlier work alone is still possible; the later card then counts only its own. Discarding the earlier work asks first, and discards the work built on it as well, since that holds it. Tasks given out at the same time start from the same place, and tasks of other orders start from your folder and do not see the waiting work. If your folder gains commits while that work waits, the later task's copy does not have them, and MANTRI is told how many: they come together when you merge. If what is checked out in your folder is no longer what the waiting work started from, the later task starts from your folder instead, without that work, and MANTRI is told so.
- Work waiting on a Merge card is in the records, so it is still waiting after a relaunch. An order cannot be deleted while its work waits: merge or discard it first.
- From a terminal, `mantri-court show` lists the work waiting, and `mantri-court merge <task id>` and `mantri-court discard <task id>` answer it.

### Directions, the folder's rules and saved orders

What you would otherwise say with every order is said once.

- **Directions.** **Settings > Directions** holds the working folder's standing directions, such as "Use pnpm, never npm". MANTRI is given every one in force with each order you give in that folder (not with what the court hands back to it), and every task with its brief, so a member hears them even when MANTRI's brief leaves them out. An order that says otherwise wins. Each folder has its own, up to 40 of up to 2,000 characters each. **Change** and **Remove** act in place; the history below them keeps the last 200 changes, what each was before, and when, and **Put back** brings back one removed. A task's activity says what it was given besides its brief.
- **The folder's own rules.** Claude Code, Codex and GitHub Copilot are kept from reading a folder's rules files and skills by themselves (`--setting-sources ''`, `project_doc_max_bytes = 0`, `--no-custom-instructions`), so every member runs on the court's instructions alone. A folder's rules are words from outside the court, and a folder cloned from elsewhere can use them to steer the members (prompt injection), so they are given only in a folder you trust. The first time a working folder is found to keep rules (`AGENTS.md`, `CLAUDE.md` or `.github/copilot-instructions.md` at its top, or skills under `.claude/skills` or `.agents/skills`), the window shows what they say above the order box and asks once: **Trust this folder** or **Don't give them**. The answer is kept for that folder; until it is given, tasks are given nothing. In a trusted folder the court gives each task, with its brief and the same on every tool, those rules marked as the folder's words rather than the court's or yours, up to 20,000 characters of each. A file whose words are the same as one already given, or that only points at one (`@AGENTS.md`), is given once, and skills are named with what each is for, for the task to read when its work calls for one. Only files inside the folder are read; a link that leads out of it is left out. Rules are only words in the brief: they never change a task's tools, its sandbox or the folder it may write in, and the runtime still reads none of the folder's own settings files. **Settings > Working folder** shows what was found, word for word, and when, with **Check again** and the switch to trust the folder or stop trusting it. SENAPATI reads them from its own copy, so it gets the rules as last committed.
- **Saved orders.** **Settings > Saved orders** keeps orders you give again, by name, for every folder. **Use** puts one in the order box, after anything already there, for you to look over and give; nothing is given by itself. They are also offered beside the greeting's starters and found with Cmd-K. An order's card has **Use again**, which puts that order's words in the box, and a mark to save it under a name.
- From a terminal, `mantri-court show` lists the folder's directions and what was found of its rules.

### GitHub, through the app

A court member's commands cannot reach GitHub: they have no network, and the sandbox cannot read the keychain where `gh` keeps its sign-in. So a member whose work needs GitHub asks for it with the court's `github` tool, and the app does it for you:

- **What can be asked for.** Only these: list an account's or organisation's repositories (`list_repos`), show one with its README (`view_repo`), copy one into your working folder (`clone_repo`), and make a new, empty repository (`create_repo`, private unless the member asks for public). Anything else (push, merge, delete, settings) is refused with a plain message. ACHARYA, who changes nothing, may only list and show. MANTRI cannot ask at all; it gives the work to a member.
- **You see it first.** The request appears as a card above the order box and at the top of the order's card: who asks and why, and the exact `gh` command, such as `gh repo clone Denimworld12/finder ~/work/finder`. **Nothing is run before your click**, unless the folder runs safe steps by themselves (below). Choose **Run it** (**Make it on GitHub** for a new repository) or **Don't run**.
- **Auto for safe steps.** **Settings > Working folder** has a switch for each folder: **Ask every time** (the default) or **Auto for safe steps**, which can be chosen only in a folder you trust (see the folder's own rules above), and runs nothing by itself if the trust is taken back. There a step runs at once, without a card, when it only reads (`list_repos`, `view_repo`) or copies a repository you named in the order (written exactly as `owner/name` or its github.com address, in your words, never the member's) into a new or empty folder directly inside the working folder, with links and `..` resolved. Each one is written in the task's activity with the exact command, and shown under its task marked as run by itself. Making a repository, a repository you did not name, and anything outside the folder still wait for your click, and the card says why; what cannot be asked for at all stays refused. The app still runs it, as you; no model gets a token. The members' own commands, installs and tests included, stay in their sandbox with no network either way.
- **A switch for each step, and a click that reaches further.** Under it, **Settings > Working folder** has a switch for each kind of step: **Asks** (the default), **Off**, which refuses it in that folder whatever the mode, and, for a step that only reads (listing or showing repositories), **Runs without asking**, which works only in a folder you trust. On the card of a step that only reads, **Run for this task** runs it and lets the same kind run without a click until that task ends, and, in a trusted folder, **Make it standing** runs it and sets the folder's switch to Runs without asking. Each is written in the task's activity, and each step that then runs by itself is written with what let it. The switch takes a standing word back. Copying or making a repository has only the one click: a wider click there runs that step once and says so.
- **How the court's questions are answered.** **Settings > Working folder** also chooses, per folder, what happens when a member asks you something: **Bring them to me** (the default), **Take what the member recommends**, which answers at once with the option marked Recommended (or else Default) for each part, shown in the proceedings as the court's answer, not yours, or **Leave it to the member**, which tells the member to choose and to say in its report what it chose. A question with a part that has neither option still waits for you, and a plan to approve waits for you in every mode.
- **How it runs.** The app runs that command once, as you, with your own `gh` sign-in, outside every sandbox, and hands what `gh` said back to the member, whose work then goes on. No token is ever read by the app or given to any model. If you choose **Don't run**, the member is told and carries on without it.
- **Copies go into your working folder**, under the repository's name or the folder the member named, never over a folder that has anything in it. A folder that is empty, or holds only Finder's `.DS_Store` files, counts as empty: those are cleared just before the copy goes in. Such a copy is a repository of its own, so it is not in a task's copy of your folder; choose it as the working folder to work on it.
- **While a member waits** for your click, SARATHI does not flag it as quiet. If its task ends, is stopped, or the app quits first, the card is withdrawn with nothing run. What happened stays in the order's activity, and under the task once it has ended.
- `mantri-court` cannot show a card, so it runs no GitHub action that waits for a click: it prints the command and tells the member it was not run. A step the folder's Auto for safe steps runs by itself runs there too, and is printed.

### Signing in from the window

**Settings > Integrations** shows whether each tool (Claude Code, Codex, GitHub Copilot) has a signed-in account, and who is signed in to GitHub's own program, `gh`, with a **Sign in** button for each. **Accounts** has the same button beside every account.

- **Codex** signs in from the app: its own `app-server` gives its sign-in page, which opens in your browser, and when Codex says you are done the court checks again by itself. The sign-in is written where `codex login` would write it.
- **Claude Code, GitHub Copilot and `gh`** open a Terminal window with their own sign-in command (`claude auth login`, `copilot login`, `gh auth login`, with the account's configuration folder for an added account). Finish there, then choose **Check again**. The command is the court's own; the window never sends one.
- The app never sees a sign-in: each tool keeps its own where it always does.

### Records, and what goes out from this Mac

**Settings > Records** holds what the court keeps, and says what leaves this Mac.

- **Keep ended orders** for 30 days, 90 days, a year, or until you delete them (the default). Each time the app opens, an ended order older than that goes from the records with its report, tasks, activity and the files sent with it. An order whose work still waits for your seal, or is kept in a task folder, stays until you deal with that work; running and set-aside orders have not ended, so they stay too.
- **Delete all…** removes every order, with everything kept for it and the task folders kept aside with their branches, and the conversations Codex and Copilot kept in the app's own folders for them. **Reset…** does that too, then forgets every setting, the accounts you added, the directions, the saved orders, the working folder you chose and the window's keys, page size and unsent words, so the app is as it was when first opened. Each asks first, and neither works while an order is running or set aside or work waits for your seal. Your sign-ins stay with each tool, and so do the conversations Claude Code keeps in its own folder.
- **Which account the court uses.** On **Accounts**, a tool with more than one account has two menus: the account MANTRI's own sessions go to first, and the one the members' work goes to first. The chosen account is used while it is signed in and has room; otherwise the one with most room is. A task already at work stays on its account.

#### What goes out from this Mac

The app works on this Mac. These are the only things that leave it, and only at these times. The same list is on the Records page.

| What | To | When |
|---|---|---|
| Your orders, the files sent with them, and what the members read in the working folder | The service of the tool each one runs on: Anthropic for Claude Code, OpenAI for Codex, GitHub for GitHub Copilot | While MANTRI or a member works on an order, through your own install of that tool and its sign-in |
| Web searches, and the web pages a member reads | The search service of the member's tool, and each site it opens | When a member that may read the web, such as ACHARYA, looks something up for an order |
| Checks of each account: whether it is signed in, how much of its allowance is left, and the models it offers | The same tool's service | As MANTRI opens, when you add an account or finish signing in, and when you choose Check again |
| A GitHub step a member asked for: listing, showing, copying or making a repository | GitHub, through your own gh and its sign-in | Only when you choose to run it on its card, or when the folder runs safe steps by itself |
| Who is signed in to gh | GitHub | As MANTRI opens, and when you check GitHub again |
| A sign-in | The tool's own sign-in page, in your browser or the Terminal | Only when you choose Sign in |
| A link in a report | Its address, in your browser | Only when you open it |

The app itself sends no usage figures, crash reports or other diagnostics, opens no port and runs no server. The commands a member runs have no network: a member reaches the web only through its tool's own search and page reading, as above. Each tool may still reach its own service for its own reasons, such as updating itself.

### Files sent with an order

Pictures, text files and other files can go with an order: press the clip in the order box, drop files anywhere on the window, or paste a picture or a long text (over 2,000 characters) into the box. Each waits above the words as a chip with its name and size, and **×** takes it out. Point at a picture's chip to see it larger; click a picture or a text, or press Return on it, to look at all of it before it goes, with **Remove from the order** and Escape to close. Other files, such as a PDF, do not open from the box. A folder dropped on the window is not sent: the window offers to make it the working folder, with **Use this folder** (or, while an order is at work, says it can be once the orders at work have ended), and files dropped with it are not added.

- **What may go.** Up to 20 pictures (PNG, JPEG, GIF or WebP), each up to 5 MB and 25 MB together; up to four text files, each up to 5 MB; and other files, a bigger text among them, up to 25 MB together. What does not fit is not added, and a line under the chips says why. The court checks the same limits again.
- **Where they are kept.** With the order, in `attachments/<order>` beside the records, for as long as the order is kept. Deleting the order deletes them.
- **What MANTRI is given.** The first four pictures, shown to it; the first 2,000 characters of each text; and the name of every file. A note above the order says what came with it.
- **What a task is given.** Every task MANTRI gives out for the order is handed all of them with its brief: every picture, each text whole up to 100,000 characters, and the rest named with the place it is kept. On Claude Code a PDF of up to 10 MB and 100 pages is shown whole too. A task taken up again in the same conversation is not handed them twice.
- **How each tool is handed them.** Claude Code gets pictures and PDFs as content blocks of its first message. Codex reads each picture from its file (`localImage`). GitHub Copilot gets pictures as image blocks; it says it takes them (`promptCapabilities.image`). Codex and Copilot are shown no PDF; they are told where it is kept. What a tool cannot take in one message (on Claude Code a picture over 3.75 MB, which is 5 MB once encoded, or more than 18 MB of pictures and PDFs together), and on every tool any picture past the 20th, is named with the place it is kept instead.
- **After the order goes.** Under your words, above the box and on the order's card, each picture shows small and each text or other file as a row with its name and size (a long paste reads "Pasted text"). Above the box the first four show, with **+N more** to open the card for the rest. Click one, or press Return on it, to open it in the viewer:
  - a picture fits the window (never larger than it is), with **Actual size**, larger and smaller (**+** and **−**, or a pinch), **0** for its own size and **9** to fit;
  - a PDF shows page by page, its pages drawn by the app, fitted to the width, with **Page Up** and **Page Down** and the page number;
  - a text shows whole, with **Copy text**; a recording (MP4, MOV or WebM) plays;
  - any file can be saved with **Save to Downloads**, under its own name or with a number added when that is taken, and a picture copied with **Copy picture**.

  **←** and **→** go through the order's files, and Escape closes the viewer. The window asks the court for a file only when it shows it, and keeps the latest ones, up to 48 MB.
- **If the order is refused**, its words and its files go back into the box.

### Known limits in M2

- A task starts from your folder's last commit. Changes you have not committed are not seen by SENAPATI, and MANTRI is told to say so.
- SENAPATI cannot build or test every project, so changes can be brought into your folder untested. Its commands have no network, so `npm install` and `pip install` fail: it has the [dependencies you have installed](#installed-dependencies-in-a-task) and can add none. `swift build` and `swift test` fail, even with `--disable-sandbox` ([why](#swift-packages-in-a-task)). A build or test that reads `.env` does not find it. SENAPATI is told this, and told to say in its result what was not built or tested, and why. Build and test such a project yourself in your own folder.
- If a task's work clashes with what is in your folder by the time it is handed back, it is not merged. It stays on its branch and in its worktree, and the report says where.
- A task's work is merged by itself only when three things hold as it is handed back: you are not in the middle of a merge, rebase, cherry-pick, revert or bisect; the branch the task started from is checked out; and that branch still holds the commit the task started from, so it has not been rewritten by a rebase or an amend. Otherwise, and whenever the task started in the middle of a rebase or bisect, your folder is left exactly as it is and the work is kept aside in the same way. The report then says what to do: finish what is in progress, check out the branch, and `git cherry-pick` the task's own commit.
- Work that needs a merge commit is also kept aside while you have changes staged, even to other files: git makes no merge beside staged changes. Commit or unstage them, then `git merge` the task's branch.
- A repository inside your working folder (a submodule, or one you cloned there) is empty in a task's copy, so SENAPATI cannot see or change it; you and SENAPATI are told which (one your `.gitignore` leaves out is not named). If a task writes files there anyway, they cannot be merged: the copy is kept under **Kept Folders** and the report says so, even when the rest of the work was merged. To work on one, choose it as the working folder.
- A folder that only holds repositories, with no repository or no commit of its own, is refused as a working folder. Choose one of the repositories inside.
- Only what git would commit is brought in. Files your ignore rules leave out (build output, say), or [the app's own](#the-first-commit-in-a-plain-folder), stay in the task's worktree and go when it is removed; the report names them.
- If your working folder sits inside a larger repository that ignores it, the folder becomes a repository of its own.
- The worktree of a task that was stopped, failed, was not merged, was discarded from its Merge card, or wrote inside another repository is kept (under the app's data folder, in `worktrees/`) until you remove it. **Kept Folders** in the window lists them, shows each in Finder, and removes one with its branch. Deleting an order that has ended removes its kept folders too. The work of a task that finished, but could not be merged by itself or was discarded, can still be brought in: **Merge…** beside it puts it back on its Merge card, in a folder that merges by itself too, where **Seal and merge** brings it in with the same checks as any held work, and **Discard** keeps it again.
- If the app is killed or crashes, the sessions it had started keep running, with the commands they started, until the app is opened again. At the next launch it ends them before taking their work up again.
- MANTRI hears one thing at a time. A second order waits for MANTRI's current turn to end, though the tasks already given out keep working meanwhile. What you write on a running task's card does not wait: it goes to the task directly.

### Not built yet

Tools other than Claude Code, Codex and GitHub Copilot (local models come later, and only for limited work), an API-key backend, phone apps, voice, schedules, outside integrations other than the [GitHub actions the app runs on your click](#github-through-the-app), GitHub access from inside a task's sandbox, model routing, auto-update, App Store distribution.

## Requirements

- macOS 15 or later, Xcode 16 or later (Swift 6); only Apple silicon is built and tested.
- [Claude Code](https://code.claude.com/docs) installed and signed in. The app drives your own `claude` program and never sees or stores your sign-in. On first run it checks for this and tells you what to do if it is missing. A later **Check Again** leaves the court on show, and takes no order until it is done; the setup screen comes back only if the tool MANTRI runs on can no longer be used.
- Optional: [Codex](https://developers.openai.com/codex) 0.166 or later, installed and signed in, to run some or all personas on Codex instead. See [Choosing a tool per persona](#choosing-a-tool-per-persona).
- Optional: [GitHub Copilot CLI](https://docs.github.com/copilot/how-tos/copilot-cli) 1.0.125 or later (`brew install --cask copilot-cli`, then `copilot login`), as a third tool. Older versions cannot take an instruction in the middle of a task and are refused. See [GitHub Copilot](#github-copilot).
- Optional: [GitHub CLI](https://cli.github.com) (`gh`), signed in, for the [GitHub actions](#github-through-the-app) a court member may ask you to run.
- Optional: [Context Mode](https://github.com/mksglu/context-mode) 2.2 or later, with Node 24.15 or later. If it is installed, ACHARYA's and SENAPATI's sessions use it to spend less of their context on long tool output. See [Context Mode](#context-mode).

## Build and run

To use the macOS download instead, see the [Releases page](https://github.com/Denimworld12/mantri-ai-army/releases). To build the app from source:

```sh
git clone https://github.com/Denimworld12/mantri-ai-army.git
cd mantri-ai-army
Scripts/build-app.sh          # builds build/MANTRI AI Army.app (release, signed ad hoc)
open "build/MANTRI AI Army.app"
```

`Scripts/build-app.sh debug` makes a debug build instead. The app is signed ad hoc, which is enough to run it on the Mac that built it; it is not signed with a Developer ID or notarized, so copying it to another Mac is not supported.

Choose a working folder, type an order, press Return.

### The first time

- **A tour of the court.** The first time the court is on show (after the setup screen), a short tour goes round it in seven steps: the figures, the order box, the Orders panel, Activity, the view switch, the command search and Settings. Each step lights the part it is about. **Skip the tour** or Escape puts it by for good; **Help > Court Tour** takes it again.
- **A note when a member first takes work.** The first time a member of the court is at work on a task, a note says who has taken up what, and that you can keep giving orders meanwhile, with **Open its work** and **Got it**. It comes once.
- **Features when you are ready.** **Find past work** and **the chronicle** are not there at first: not in the bar, the menu bar, the command search, the order box's slash commands, Settings > Keyboard or on their keys. Once the court has finished three tasks they come out, and a note introduces them, once.
- **What changed.** After an update, a note lists what is new in this version, once. **Help > What Changed** shows it again. A copy built from source has no version, so it shows the note only when asked.
- The notes sit at the top right of the court, as a part of the window F6 reaches, and each is read aloud as it comes.

### Keyboard shortcuts

The main actions are in the menu bar too. A command can be used whenever its button in the window can; New Order, Go to Order Box and Choose Folder can also be used while the window is not up, and bring it up. The window is up at every launch, and **Window > MANTRI AI Army** always brings it back. These are the keys each command comes with; **Settings > Keyboard** changes them (see below).

| Action | Shortcut | Menu |
|---|---|---|
| New Order: go to the order box | Cmd-N | File |
| Go to Order Box, from anywhere in the window | Cmd-L | File |
| Stop Order: stop the order on show, while it runs | Cmd-Period | File |
| Choose Folder… | Cmd-O | File |
| Kept Folders… | Shift-Cmd-K | File |
| Terminal: show or hide [your own terminal](#your-own-terminal) under the court | Control-\` | View |
| Find Past Work…: look through past orders, reports and tasks (once the court has finished three tasks) | Shift-Cmd-F | Edit |
| Tools and Accounts… | Cmd-Comma | MANTRI AI Army |
| MANTRI AI Army: bring the window up | | Window |
| Court Tour: [the tour of the court](#the-first-time), again | | Help |
| What Changed: what is new in this version | | Help |
| Actual Size, Zoom In, Zoom Out: show the window from 80% to 150% | Cmd-0, Cmd-Plus (or Cmd-Equals), Cmd-Minus | View |
| Draw the court larger, draw it smaller, the whole court in view again | Control-Cmd-Equals, Control-Cmd-Minus, Control-Cmd-0 | |
| Bring back your last order into the empty order box | Up Arrow | |
| In the order box: undo or redo a word at a time | Cmd-Z, Shift-Cmd-Z | Edit |
| In the order box: to the start or end of the line; back or on one letter | Control-A, Control-E; Control-B, Control-F | |
| In the order box: cut to the end of the line; put back what was cut | Control-K; Control-Y | |
| In the order box: list its commands; list the members to give the order to alone; list its keys | `/` or `@` at the start; `?` in the empty box | |
| Find a Command…: search every command with its keys, every Settings page, every saved order and every order | Cmd-K | View |
| Give the order typed in the box (with **Command-Return** chosen in **Settings > Keyboard**, only Cmd-Return gives it, and Return makes a new line) | Return or Cmd-Return | |
| Close Tools and Accounts or Kept Folders | Return or Escape | |
| On a decision card: choose option 1 to 4 of the question marked › (the Recommended option is listed first, so it is Cmd-1) | Cmd-1 to Cmd-4 | |
| On a plan: Approve, Send back, Let it go, Set aside for later | Cmd-1, Cmd-2, Cmd-3, Cmd-4 | |
| On a card of an order that has ended: Got it (Answer later, when MANTRI asks something) | Cmd-1 | |
| With no card open: open the first four things waiting on you | Cmd-1 to Cmd-4 | |
| Send a decision card's answer | Cmd-Return | |
| Move the › on to the decision card's following question | Cmd-J | |
| Previous or next card in the stack | Shift-Cmd-[ or Shift-Cmd-] | |
| Keep the card in front for later | Shift-Cmd-M | |
| Show the List, the Card or the Chronicle (the Chronicle once the court has finished three tasks) | Control-Cmd-1, Control-Cmd-2, Control-Cmd-3 | |
| Next or previous part of the window | F6 or Shift-F6 | |
| Up and down a list of orders; to a row's own buttons and back | Up and Down Arrow, Home, End; Right and Left Arrow | |
| Scroll the card while you write in its reply box | Page Up, Page Down | |
| Find words in the open card; next and previous match | Cmd-F; Cmd-G and Shift-Cmd-G | |
| Find Past Work: empty the search, then close it | Escape, then Escape again | |

### The window

This is the app's window. It is one web page, made to be the same window, with the same look and motion, on every system: on the Mac now, and later in a browser on Windows and Linux and on a phone.

The window's look and motion closely follow another product, so it must have a lawyer's review before any public release, demo or marketing picture.

- MANTRI stands in the middle and the court moves around it: one figure for each task at work, and one for each member at rest. A spark passes between two figures when something really does. MANTRI glows orange while it thinks, and rings run out from it when an order's first work is handed out; a member at work glows orange too. When an order fails MANTRI flushes red for a moment, and when one is stopped it dims and the court slows. A few words over MANTRI say what the court has just done ("Gave SENAPATI: Add the flag", "SENAPATI handed back its work", "Report ready", "Merged") and fade after a moment. Under each figure's name is what it is doing; **Under each figure** in Settings, General, shows its model, its task key, its task's title or nothing instead. Point at a figure, or press Return on it, to see what it is doing and to open or stop its work. A crowded court takes a second, wider path round the first, and when both are full it sits still in close rows round MANTRI, each figure with only its name under it (what it is doing stays in its colour, its ring and what VoiceOver reads). The court is drawn as large as fits the room; drag its empty part or move two fingers on the trackpad to move it, pinch or use Control and the scroll wheel to draw it larger or smaller, and Control-Cmd-0 puts the whole court back in view. A figure reached with Tab while it is out of sight is brought into view.
- A report opens as a card over the court, with each task's result under it. A card rises as it opens, slides in from the side when you page through the stack, grows or shrinks to the next card's height once that card is drawn, and drops away as it closes. If you are busy with something else, such as typing, a line above the order box says that it is ready. If another order's card or Settings is open, that line shows in front of it, and the card makes room for it, so you never have to close anything to see a report has come. **Read** opens the report. What you were typing and where the focus was stay as they were. A card that is open on the order that reports fills in with the report where it is.
- Work held for your word opens as a Merge card in the same place, from the line above the order box that says it is ready to merge.
- Activity and Orders are small panels in the bottom corners. The window can be made as small as 760 by 520. When it is too narrow for both panels open beside the court, the one opened longer ago folds to its heading, and it opens again by itself when the window is wide enough; pressing a folded heading opens that panel and folds the other. In a narrow or short window the Kept folders join the Orders heading as a small button with their count, and a narrow order box gives shorter hints. Orders lists the last week's orders in groups, each with a count and each row marked by a shape as well as a colour: Needs you, At work, Waiting, Done, and Stopped or failed. A waiting order says what holds it and since when: a place in MANTRI's line, a tool's allowance, a sign-in, or a member trying again. Groups can be folded. A task waiting on your answer to its question or plan, and work held for you to merge, put their order under Needs you. Under an order at work, each task at work has a small button that opens its own work, where you can tell it what to do next or answer it; under an order whose work is held, **Review** opens its Merge card. Tools, accounts, integrations (sign-ins and GitHub), kept folders, the working folder and every past order are pages under Settings, listed down its left side. **General** there opens the app at login, turns DOOT's notifications on and off, shows the version, turns the window's **Sounds** on and off, and chooses what shows under each figure. With Sounds on, a soft chime plays when something comes to wait on you (a question, a plan, a report, work to merge, a GitHub action, a session gone quiet) and another when work you said to merge is in; both are made by the app from plain tones. While the window is in front, a notification for the same event leaves out the system sound so only the chime is heard; with Sounds off, the system sound plays. Cmd-K finds Turn sounds off as well. **Find a setting**, at the top of the list, goes straight to a setting by its name or a word for it. A setting the court refuses, or one macOS does not allow, says why beside it.
- A GitHub action a member asks for waits as a card above the order box, with the exact command, until you run it or not. See [GitHub, through the app](#github-through-the-app).
- [Your own terminal](#your-own-terminal) opens in a pane under the court.
- When nothing is under way, MANTRI greets you above the order box with four starters (Add a feature, Fix a bug, Explain the code, Write tests). A starter puts the start of an order in the box to finish; it gives nothing. The greeting goes once you start to write.
- The window opens at once and fills in when the court answers. After a moment it says it is opening the court, and if the court has not answered after ten seconds, it says so, with **Reconnect**. If the window's page stops unexpectedly, the app loads it again by itself and the window says so, with **Reload**; what was typed in the order box and the cards' reply boxes is kept, and the court goes on with its work. A page that stops three times within a minute is not loaded again by itself: the screen shown has **Try Again**.
- **Allowance**, a panel at the top right, has one line for each signed-in account, under its tool, with a bar for its session (five hours on Claude Code and Codex) and one for its week. The court's figures keep clear of it: when the window is too narrow for the court beside it, the panel folds to its heading and the court sits below it, and it opens again by itself when the window is wide enough; pressing its heading opens it anyway, with the court below. A bar is cyan while its window will last until it starts over, orange when, at the pace it has gone since it started, it will run out first ("lasts 15m"), and red when it is spent ("out until 3:00 PM"). Point at a line for the words. The Accounts page under Settings shows both windows of each account in full: how much is used, when it starts over, and when it runs out at this pace. Each is as the tool last reported it: Codex reports both when the court checks, Claude Code reports a window as a session uses it, and a window whose time to start over has passed shows as started over. GitHub Copilot reports neither, so its accounts keep their single bar.
- When a task, or MANTRI's own work on an order, fails while every signed-in account of the tool it ran on is at its limit, a card comes up at the top of the court. It names the task or the order, says when the tool's first account frees up, and offers to run that member on another tool that is signed in, has room, and may run it, from then on, and to **Look again** at the accounts. After a check that finds room, it says so; give the order again to carry on.
- The court stops moving when its window is hidden, when something is open in front of it, when you press **Hold the court still**, and when Reduce Motion is on in System Settings. Then cards and captions come and go without moving, and while it is the Mac that asks, a **Reduced motion** badge in the top bar says so; point at it, or Tab to it, for what it changes.
- **Find Past Work** (Shift-Cmd-F), there once the court has finished three tasks, looks through every order, report and task on record, in every working folder, whether it finished, failed, was stopped or is still at work. Each word typed has to be found, in any order. Capitals and the style of quote marks make no difference: a curly quote finds a straight one.
- It is always dark.
- The order box has the keyboard from the moment the window opens. What you type in it is kept, and is still there after the app quits or the window has to load again; so are the words left in a card's reply box, each for the task or order it was written to. Words for a task that has since ended stay with it until the order can be followed up, and then move into the follow-up box; words for an order since deleted are let go. An order given while the app is still looking for its tool waits in the box and goes as soon as the tool is ready; type in the box again and it waits for Return. The page size is kept as well.

The menu commands and shortcuts above work here; with two orders at work, Stop Order waits until you open one of them. It adds Option-Cmd-1 for Activity, Option-Cmd-2 for Orders, Shift-Cmd-C to copy the report on show, Option-Return or Shift-Return for a new line in the order box (Return too, with Command-Return chosen to give an order), and Escape to close what is in front. Cmd-K opens a search box that finds every command with its keys, every Settings page and every order; a command that cannot be used now is listed greyed, with the reason beside it.

Everything in it can be reached with the keyboard: Tab goes through the top bar, the figures, the lines above the order box, the order box and the two panels. Return on a figure shows its details, and the focus goes to their first button if they have one; Escape puts them away and the focus goes back to the figure. Closing a report, a Settings page or a question puts the focus back on the button that opened it. In Settings, the up and down arrows move along the list on the left, and the left and right arrows turn from page to page outside a text field or menu; Cmd-F goes to Find a setting, where the down arrow goes into what was found, Return opens the first, and Escape empties the field before it leaves Settings. What a pointer finds by resting on something, such as an order's whole text, when it was given to the second, or why the folder cannot change now, shows too when Tab reaches it, and VoiceOver reads it as part of that thing's name. Escape closes one thing at a time, the one in front first: such a fact, then a question, Settings, a figure's details, a corner panel the focus is in, and then the card. F6 moves the focus from one part of the window to the next, and Shift-F6 back: the top bar, the figures, the order box, an open card and its thread, the Activity and Orders panels, the allowance, your terminal, and in Settings its list and its page; coming back to a part brings the focus back to where it was in it. A question in front keeps the keyboard until it is answered. In the Orders panel, and on the Orders page under Settings, the up and down arrows go from row to row, Home and End to the first and last; the right arrow reaches a row's own buttons (a task's work, or Review) and the left arrow comes back, and on a group's head they open and fold the group. Page Up and Page Down scroll an open card while you write in its reply box.

**Settings > Keyboard** lists every command whose keys can change, with its keys now: press **Change…** and then the new keys, **Remove** to leave it with none, or **Restore** for the keys it came with. A key needs Cmd or Control with it, or is an F key. Keys macOS keeps (such as Cmd-Q and Cmd-C) and the window's own fixed keys (Cmd-1 to Cmd-4, Cmd-Return, the page size, Cmd-F, and the order box's Control-A, Control-E, Control-B, Control-F, Control-K and Control-Y) are refused, with the reason beside the command. Keys another command already has are named, and move only with **Use it here**, which leaves the other command with no key. **Reset all…** puts every key back as it came, after asking. The changes are kept with the window's other state, through a restart, and the menu bar, Find a command and the buttons that name their keys follow them. **Give an order with** chooses whether Return (the first choice) or Command-Return gives an order from the order box; the other makes a new line there, and the box's hint, the Give Order button's name and the page's list of keys follow the choice, which is kept through a restart. The page also lists the keys that stay as they are. The focus ring is never cut off by the edge of the window or of a list. Every state has a mark whose shape says it as well as its colour: a dot at work, a ring waiting, a diamond for what needs your word, a tick reported or finished, a cross failed, a square stopped, a triangle for a session gone quiet, and a dash at rest. VoiceOver reads a figure as its name, its role and what it is doing, and says aloud when a task starts or ends, an order ends, or a session goes quiet; it is not told when a figure only moves along its path or to a new seat.

**Settings > Appearance** chooses the letters the window is drawn in, in three places: the window itself (buttons, lists, names and settings), reading (reports, answers and what members write), and code (commands, paths, keys and your own terminal). Each can be the court's own letters or this Mac's own, and the window and reading can also be rounded or have serifs; code can also be Menlo. **Cards open** chooses how wide a card is when it opens: narrow, standard, wide, or filling the window. With **Keep cards large** on, once you make a card fill the window the next ones open that way too, until you make one smaller. Each choice shows at once and is kept through a restart. Light or dark is not chosen here: the window stays dark.

The same page has a key to the states: the colour and mark each one is shown with on the orders, the tasks, the cards and a figure's details. In the court's own drawing a figure at rest glows a dim blue.

<!-- state-key: Settings > Appearance draws this key from the same values; AppearanceTests checks that they agree. -->
| State | Colour | Mark | What it means |
|---|---|---|---|
| At work | Amber (`#f7a25e`) | dot | A member is working on a task, or an order is under way. |
| Waiting | Blue (`#7cd9ff`) | ring | Waiting its turn: in MANTRI's line, for earlier work, for a tool's allowance or a sign-in. |
| Needs you | Violet (`#c9a4ff`) | diamond | It needs your word: a question, a plan, or work held for your seal. |
| Done | Blue (`#7cd9ff`) | tick | Finished, or reported back to you. |
| Failed | Red (`#ff7f6e`) | cross | Ended with an error. |
| Gone quiet | Red (`#ff7f6e`) | triangle | A session has said nothing for a long while; look in on it. |
| Stopped | Grey (`#8d94ab`) | square | Stopped by you. |
| At rest | Grey (`#8d94ab`) | dash | Nothing in hand, or set aside for later. |

### Your own terminal

The window has a terminal pane under the court: **Open Your Terminal** in the top strip, or Control-\` (**View > Terminal**), shows it and hides it again.

- **It is yours, not the court's.** It runs your login shell (the one your user account names, as Terminal does), as you, in the working folder (your home folder when there is none), **outside every sandbox**: it can do whatever you can. Its first line says so. No member of the court can see it or type in it: the code that runs it (`LocalTerminal`) is used by the window alone, no court tool reaches it, and nothing typed or shown in it goes to a model or into the court's records.
- **What it is for.** Signing in (`claude auth login`, `codex login`, `gh auth login`), building and testing what SENAPATI cannot (`npm install`, `swift test`; see [Known limits](#known-limits-in-m2)), finishing work that was kept aside (`git cherry-pick`), and looking around the folder, without leaving the window.
- **Using it.** Hiding the pane leaves the shell running. **New Shell** in its strip ends the shell and starts another in the current working folder; after `exit`, Return starts a new one. Drag the pane's top edge to make it taller or shorter. Copy and paste are in the Edit menu, and a link a program prints opens in your browser. One shell at a time.
- **With VoiceOver.** While VoiceOver runs, the pane keeps a copy of its lines that VoiceOver can move through, and reads aloud what a command prints, up to twenty lines at a time; past that it says so, and the rest is in the lines. Turning VoiceOver on or off takes effect at once. With VoiceOver off it keeps no copy, which would only slow its output.
- **Nothing is left behind.** New Shell, the page loading again, and quitting the app each hang the shell up, as closing a Terminal window does: the shell and the programs in front of it are sent a hang-up, and if the shell is still running two seconds later it is killed. Quitting waits for that, up to three seconds. If the app itself is killed, macOS hangs the terminal up. Ordinary programs end on the hang-up. A program that ignores it (`nohup`, `disown`, or one that traps it) keeps running once the shell has gone, as it would after Terminal.
- **How it works.** The app opens a pseudo-terminal, starts the shell on it with `posix_spawn` as the leader of a new session, with only the terminal open and the signals at their defaults, and passes the bytes between it and the page as base64 through the same bridge the page uses for the court (`TerminalRoom`). The page draws it with [xterm.js](#how-it-is-put-together). The page waits on nothing, and when the page falls behind the shell is held rather than its output piling up.
- **Other systems.** Only the Mac has it now. Another frame (Windows, Linux) runs its own shell behind the same four page messages (`openTerminal`, `terminalInput`, `resizeTerminal`, `closeTerminal`) and four calls back into the page (`terminalStarted`, `terminalOutput`, `terminalEnded`, and `setScreenReader` for whether a screen reader runs); `terminal.js` and `TerminalRoom.swift` describe them, and the page is unchanged. Windows would use ConPTY, or a shell in WSL2 where the court runs. A phone has no local shell; reaching the Mac's from one would be a separate feature with its own security review.

## Test

### Unit tests

```sh
swift test
```

This runs the unit tests and skips the live acceptance tests. Each test removes the temporary folders it made (records, working folders, git repositories and task copies) when it ends, whether it passed, failed or was cancelled. To check that a run leaves nothing behind, run the tests through

```sh
Scripts/test-leaves-nothing.sh
```

which gives them a temporary folder of their own (`MANTRI_TEST_TEMP`) and fails if anything is left in it. It also runs at most twice as many tests at once as the Mac has processors, since many tests start real processes and wait on real time limits, which a machine running every test at once cannot keep. CI runs the tests this way.

The guided installer for Windows is a Rust crate of its own, tested against outputs recorded from Windows:

```sh
cargo test --manifest-path windows/installer/Cargo.toml
```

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

### Swift in SENAPATI's sandbox

A separate check, which uses no model allowance, builds a small Swift package in a stand-in for SENAPATI's sandbox under Claude Code. It shows that `swift build` fails there as it does in a task, and that it would pass only if the Mac's per-user temporary folder were writable (see [Swift packages in a task](#swift-packages-in-a-task)):

```sh
MANTRI_SWIFT_SANDBOX_CHECK=1 swift test --filter SwiftBuildInSandboxTests
```

### From a terminal

`mantri-court` is the same core with no window, useful for a quick check from a terminal. Only `order` carries work out, and it also takes up anything the app left unfinished. If that unfinished work belongs to a different working folder, the folder cannot change and the new order is refused. `merge` and `discard` answer work waiting on a Merge card, and like `order` refuse to start while the app is open. `check`, `backends`, `show` and `folder` only look: they start no session and leave every order as it is, though `check` may also let accounts resting at their limit be tried again (see [Choosing a tool per persona](#choosing-a-tool-per-persona)); an app that is already open does not see that, so use its own **Check Again**. `use`, `switching`, `model` and `account` change which tool each persona runs on, whether work may move to another tool when its own runs out, which model GitHub Copilot runs on, and which accounts there are; make those changes while the app is closed, since it reads them when it opens. They exit 1 when the court refuses the change, so a script can tell; `use` and `switching` show the saved choice even while `MANTRI_BACKEND` is set. Only one process at a time may carry out work on the same records: while the app is open, `order` refuses to start with a plain message (and a second copy of the app will not open its court), so close the other one first. `show` works alongside it.

`serve --stdio` is the court for a window that holds the process, such as the Windows window (`windows/frame`): JSON lines both ways over standard input and output, and no network port. The court's first line is `{"hello":{"contractVersion":N}}`, N being the court contract's version, or `{"refused":{"reason":"…"}}` when it cannot open (for example while the app is open on the same records); the client answers with the same hello. After that each line in is one `CourtCommand` and each line out one `CourtEvent`, the same JSON the Mac window's page is given, and any number of orders may be given. A line in may be up to `CourtGreeting.longestLine` bytes (about 148 MB, room for the largest order with its files); a longer one is skipped unread, with a note on standard error. Closing standard input, or SIGTERM, SIGINT or SIGHUP, ends every session the court started, as quitting the app does, and work still running is taken up at the next start. Like `order`, it carries out work and holds the records while it runs.

The web window's page reaches what holds it through `Web/transport.js`: the Mac app's bridge, or a Windows window's `mantriHost`. It also has a WebSocket way to `/court` for a page served over http or https to a browser or phone, but nothing offers `/court` yet. A server that does will have to serve the page with a content policy that lets it connect there, since the page's own policy lets it connect nowhere.

The Windows window is a Tauri app in Rust, in `windows/frame`. It shows the same page and starts the engine in MANTRI's own Linux system on the PC (`wsl.exe -d MANTRI --exec /opt/mantri/bin/mantri-court serve --stdio`), or a local `mantri-court` for development on a Mac or on Linux. `cargo test` in that folder runs its tests; its [README](windows/frame/README.md) says how to run it and how it is proved.

`swift run` makes a debug build, which never opens the app's own records: give it a folder of its own with `MANTRI_DATA_DIR`, or set `MANTRI_USE_APP_RECORDS=1` when you do mean the app's records, for example to `show` them.

```sh
export MANTRI_DATA_DIR=~/mantri-trial
swift run mantri-court check
swift run mantri-court order --workspace /path/to/folder "Have Acharya explain what is in this folder"
swift run mantri-court order --workspace /path/to/folder --attach ~/Desktop/screen.png "What is wrong on this screen?"
swift run mantri-court show
swift run mantri-court backends
swift run mantri-court use senapati codex
swift run mantri-court switching off
swift run mantri-court account add codex Work ~/.codex-work
swift run mantri-court use acharya copilot
swift run mantri-court model copilot default
swift run mantri-court serve --stdio
```

## Linux and WSL2 (engine only, preview)

MANTRI's engine and `mantri-court` also build on Linux, and the engine's tests pass there. WSL2 (Linux within Windows) runs an ordinary Linux, so they are meant to run inside it too, but **they have not been tried in WSL2 or on a real Windows computer at all**. There is no window yet: orders are typed in a terminal. A window in the browser is a later piece.

**What has been shown.** `mantri-court` builds on Linux, and the engine's tests pass there: on every change in CI, on Intel/AMD (`linux-engine`, Swift 6.4.4 on Ubuntu 24.04, as an ordinary user), and by hand on arm64. Those tests take orders, live activity, reports, accounts and the choice of Claude Code, Codex or GitHub Copilot per persona through the engine, against stand-ins for the three tools: no real `claude`, `codex` or `copilot` has yet carried out an order on Linux. Needs Ubuntu 22.04 or later (glibc 2.34 or later).

```sh
sudo apt-get install libsqlite3-dev git bubblewrap socat netcat-openbsd
swift build --product mantri-court
export MANTRI_DATA_DIR=~/mantri-trial
.build/debug/mantri-court check
.build/debug/mantri-court order --workspace ~/code/project "Have Acharya explain what is in this folder"
```

A release build (`swift build -c release`) keeps its records in `~/.local/share/MANTRI AI Army`. Keep your projects in the Linux home folder, not under `/mnt/c`.

The engine's tests run as on the Mac, with `python3` installed as well (the stand-in tools are Python scripts): `swift build && Scripts/test-leaves-nothing.sh`, as CI does, or plain `swift test` (which has passed by hand, but is not what CI runs). On Linux, under either, the suites that make scratch folders (most of them) run at most twice as many tests at once as there are processors, since Linux's Foundation fails when one process holds over a thousand open files.

**What protection it gives.** By design the same as on the Mac, and checked against the stand-ins only. MANTRI stops any session whose commands are not confined to the working folder. Claude Code confines them on Linux only when `bubblewrap` and `socat` are installed: without them it runs every command unconfined, so MANTRI stops every Claude session, and `mantri-court check` and the stopped order say what to install. On Ubuntu 24.04 and later, AppArmor can still block the sandbox; MANTRI then stops the session too, and points to [the fix](https://code.claude.com/docs/en/sandbox-troubleshooting.md#apparmor-restriction-stops-bubblewrap). Nothing is installed for you. Codex uses its own Linux sandbox and is checked as on the Mac. The Windows copies of `claude` and `codex` that WSL2 puts on the `PATH` are never used, and Windows' own folders are left out of the `PATH` sessions get, since a Windows program started from WSL2 runs outside the sandbox. **Windows programs, on WSL2.** In WSL2 a command can start a Windows program, such as `/mnt/c/Windows/System32/cmd.exe`, by its path, and that program runs outside the sandbox. So on WSL2 the engine proves each time it opens that no command can: it tries every `cmd.exe` on a Windows drive (wherever `[automount] root` puts the drives) by its path, through a link and as a copy on Linux's own disk, and `/etc/wsl.conf` must say `enabled = false` under `[interop]`. Until both hold, SENAPATI is refused with a plain message; MANTRI and ACHARYA, who run no commands, still work. `mantri-court probe` runs the same proof (`--json` for the installer) and `mantri-court check` reports it. MANTRI's own Linux system, which [the guided installer](#windows-the-guided-installer-wsl-route) sets up, has this switched off. In a WSL system of your own, switch interop off in its `wsl.conf` (which also stops its shell starting Windows programs), or use the installer.

**Closing the terminal.** Closing the terminal, Ctrl-C or `kill` in the middle of an order stops every session `mantri-court` started, with the commands they started, before it ends. Only `kill -9` leaves them running; the next `order` ends them. A session is recognised by its start tick and the boot's id, not by the clock, so a clock reset (WSL2 does this after Windows sleeps) does not hide it; one left from before a restart is never mistaken for another process.

**What does not exist yet.**

- No window, no notifications, no stop command: one order at a time, from the terminal.
- No [installed dependencies](#installed-dependencies-in-a-task) in a task's copy on ext4, the disk WSL2 uses: it cannot clone, so they are left out, by the same rule as on a Mac disk that cannot. Disks that can clone (Btrfs, XFS) should get them, but that copying is untested: the disks it has been tried and tested on cannot clone.
- Records from a Mac do not carry over: start fresh, and sign in to each tool again.
- GitHub Copilot on Linux has run only against the tests' stand-in, never a real `copilot`: its Linux sandbox and where it keeps its sign-in are unchecked. It reaches the court's tools through `/usr/bin/nc`; without it (`netcat-openbsd` on Ubuntu) `mantri-court check` says Copilot cannot be used, and what to install.
- **Untested: WSL2 and Windows.** Nothing here has been run in WSL2 or on a real Windows computer. What this section says of WSL2 (its clock reset after sleep, ext4, `/mnt/c`, starting Windows programs) is how WSL2 is documented to behave, not something tried. Nor has a real order run on a signed-in Linux account.

## Native Windows (engine only, unproven)

The engine and `mantri-court` also run on Windows itself, without WSL2, for a PC where virtualisation is not available. **It has not been run on a real Windows PC yet**: it was written on a Mac, which cannot compile for Windows. The `windows-engine` CI job builds it and runs its tests on Windows (Intel/AMD); until it has run on a PC, treat it as untested there.

```powershell
swift build --product mantri-court
$env:MANTRI_DATA_DIR = "$HOME\mantri-trial"
.build\debug\mantri-court check
.build\debug\mantri-court codex-sandbox setup
.build\debug\mantri-court order --workspace C:\code\project "Have Acharya explain what is in this folder"
```

It needs Git for Windows, and Claude Code's and Codex's own Windows programs (`claude.exe`, `codex.exe`). npm's `.cmd` stand-ins are never started: `cmd.exe` cuts a session's long command line short. A release build keeps its records in `%LOCALAPPDATA%\MANTRI AI Army`.

**What protection it gives.** Claude Code's Windows sandbox is new and not proven on this PC, so MANTRI does not rely on it. GitHub Copilot's own sandbox is not proven to hold there: it needs Windows 11 25H2 with KB5124010 (or 26H1 with KB5124006) or later, Copilot's own check can report it on when Windows has it turned off, an unsupported PC runs Copilot's commands without it, and on Windows its network rules hold only for programs that honour the proxy settings. MANTRI never lets either run a command unconfined. So on Windows:

- MANTRI and ACHARYA may run on Claude Code: they run no commands and change no files. Copilot cannot work on Windows yet at all: it reaches the court's tools through a small joining program (`nc` on the Mac and Linux) that MANTRI does not have on Windows, so Tools and Accounts shows it as not ready, with that reason.
- SENAPATI, who builds, runs on Codex, inside Codex's *elevated* Windows sandbox: its commands run as a separate local Windows account that Codex makes, with no network. `mantri-court codex-sandbox setup` sets it up once for each Codex account; Windows asks you to allow it, with administrator rights. Until it is set up, Codex is shown as not ready, and every Codex session also asks again before it starts. Codex's weaker *unelevated* sandbox is never used.
- With Codex not ready, SENAPATI's work is refused with the reason: set up Codex's sandbox, or use the Linux route (WSL2), where Claude Code's and Copilot's sandboxes work. SENAPATI never moves to Copilot on Windows.
- When a tool runs out, the switching order stays Claude Code, then Codex, then Copilot, skipping any tool a member may not use on this PC.
- Tools and Accounts says, for each tool, how it is protected on this computer: what the system enforces, what only the tool itself checks, and which members may use it. A sandbox MANTRI does not rely on is not shown.
- Claude Code is started with `failIfUnavailable`, so it ends at once rather than run without its sandbox, for every persona except MANTRI and ACHARYA on Windows: they have no shell, and MANTRI does not rely on Claude Code's sandbox there, so their sessions must not need it to start.

Every session runs in a Windows job object: stopping it, closing the console window, Ctrl-C, or the court ending in any way ends it with every command it started.

**Risks, until it has run on a real PC.**

- The Codex sandbox calls (`windowsSandbox/readiness`, `windowsSandbox/setupStart`) and the `[windows] sandbox = "elevated"` setting were read off Codex 0.166.0's own description of itself, not tried. If Codex reports its sandbox differently on Windows, SENAPATI is refused rather than run unconfined.
- Commands Codex runs as its sandbox account are started by Windows outside MANTRI's job object; Codex ends them itself when it stops.
- Codex keeps the sandbox's set-up record in each account's own Codex folder, so each Codex account asks for administrator rights once.
- The sign-in is shared with MANTRI's Codex folder by a hard link, not a symbolic link (symbolic links need Developer Mode; hard links do not). Both Codexes then read and write one file, so once one has written a refreshed token, the other uses that one and not the spent one, which would sign it out (two refreshes at the very same moment can still collide, as with the symbolic link on the Mac). Only when your Codex folder is on another drive than MANTRI's records, where no hard link can be made, is the sign-in copied in and copied back after a session that refreshed it; then your own Codex and MANTRI's can sign each other out if both refresh at once.
- The Windows rule for Copilot (plan and research only) is in place where tools are chosen, for when Copilot can reach the court's tools on Windows.
- A task's processes are listed on Windows, but not how much each uses (`ps` is not there), and a heavy task waits only for memory, not for busy processors: Windows keeps no load average.
- Context Mode is off on Windows. No [installed dependencies](#installed-dependencies-in-a-task) are copied into a task's folder: Windows' disks cannot clone them.
- Most of the test suite plays `claude` and `codex` with POSIX shell, Python and Perl stand-ins, so on Windows CI runs only the suites that do not need them, with `WindowsEngineTests` for the calls into Windows itself.

## Windows: the guided installer (WSL route)

`windows/installer` sets MANTRI up on a Windows PC for the "Full protection" route: MANTRI's engine in a small Linux system of its own, in WSL2. It checks what the PC has, shows a short plain list of steps, and installs only what is missing: WSL's Windows features (one administrator approval, then perhaps one restart, after which MANTRI opens again by itself), MANTRI's own Ubuntu 24.04 apart from any of yours, the Linux programs the sandbox needs, a `wsl.conf` that switches Windows programs off, the engine, Claude Code, Codex and GitHub Copilot, Node.js and Python for your projects, and the sign-ins. Then it proves the protection holds, and checks it again each time MANTRI opens.

It is a library for the Windows window (`windows/frame`, built separately) and a small command line, `mantri-installer`. It is built and tested on a Mac and in Linux, but not yet run on a Windows PC: [its README](windows/installer/README.md) says what only a real PC proves.

## How it is put together

```text
MantriApp      SwiftUI shell: builds the core, hands it to the window, nothing else
MantriAppUI    the window as a web page (Web/), and a hidden SwiftUI fallback. Depends only on CourtContract and LocalTerminal
   |  commands in / events out
CourtContract  the Codable shapes that cross the seam (versioned)
   |
MantriCore     Foundation + SQLite only, no UI imports
   |- Court        the personas, as text files (Court/Resources), and the court's tools
   |- Sessions     one protocol; the claude CLI, codex app-server and copilot --acp backends; the bridges that carry the court's tools
   |- Backends     which tool and account each session runs on; handoff briefs
   |- Supervisor   every running session, stall detection (SARATHI)
   |- Dispatch     reports, failed orders, questions and work to merge to notifications (DOOT)
   |- Store        SQLite: orders, tasks, activity, reports, conversations, the inbox
   `- Workspace    the working folder, and the git worktree of each task
   |
claude CLI / codex app-server / copilot --acp (your own installs and sign-ins)

LocalTerminal  your own shell on a pseudo-terminal, for the window's terminal pane. Foundation only;
               only MantriAppUI uses it, so nothing of the court's can reach it
```

The window cannot reach a model, a session or the database: the `MantriAppUI` target does not depend on `MantriCore`, so the compiler enforces it. A phone or Windows client later is another client of the same seam.

The window is a web page, so that one window can later serve every system. The page is the files in `Sources/MantriAppUI/Web`: plain HTML, CSS and JavaScript, with no build step and no libraries but one. The one exception is [xterm.js](https://github.com/xtermjs/xterm.js) 6.0.0 with its fit add-on 0.11.0 (MIT), which draws [your own terminal](#your-own-terminal): a terminal is too large a thing to write again, and one page for every system is the reason the window is a web page. Its files are in `Web/xterm`, unchanged from the published packages, with their licences and a note of their versions and checksums. Since the page can type into your terminal, it keeps its rule of running only its own files: nothing a report or a model writes is ever run as script there. `WebCourt` shows it in a web view and passes commands and events between the page and the court inside the app, as the JSON of `CourtCommand` and `CourtEvent`. No port is opened and no server runs, the page can load nothing but its own files, and a link in a report opens in your browser.

Personas are words, not code. To change what a persona is told or what it may do, edit `Sources/MantriCore/Court/Resources/court.json` and the prompt file beside it. A persona's `abilities` come from a fixed list (`read`, `search`, `edit`, `shell`, `web`), and each tool turns them into its own tools; its `tier` (`strong` or `fast`) picks the model, with an exact model per tool in `models` if wanted.

### How an order runs

1. Your order is saved, and put in the inbox for MANTRI.
2. MANTRI hears what is in the inbox in one turn: one headless `claude` process, continuing the folder's conversation. In that turn it can call `delegate`, which starts a task in a session of its own and returns at once with the task's id.
3. The turn ends. The tasks work on, side by side. Each one's activity is shown and saved as it happens.
4. A task may call `ask` or `propose` meanwhile. The call is answered when you answer the card, so the task's session waits; nothing else does.
5. When a task calls `report`, its result is saved to the inbox. For SENAPATI, the app first commits the work and merges it into your folder, or holds it on its branch in a folder that [asks before merging](#asking-before-merging). A task whose session ends without calling `report` has failed: MANTRI is told so, and nothing it wrote is committed or merged. SENAPATI's files stay in the task's worktree, on its branch. The exceptions are a session that ended with an error, which is tried again as below, and a task whose account reached its usage limit or was signed out, which may [start again on another account](#choosing-a-tool-per-persona).
6. MANTRI hears the result in a new turn, and may give out more work.
7. When a turn of MANTRI's ends with no task at work for the order and nothing left in the inbox for it, what MANTRI said in that turn is the report.

A turn of MANTRI's that ends with an error (the service busy, a limit reached, a dropped connection) is tried again up to three times, after a pause of a few seconds that grows each time, and MANTRI is shown as retrying. What the turn was hearing stays in the inbox until a try ends well, and the tasks at work go on meanwhile. Only when every try has failed does the order fail and its tasks stop.

A court member's session that ends with an error before its work is handed back is tried again in the same way, with the same pauses, up to three times in the whole task. The session is resumed, so the task goes on from where it stopped. It counts as at work meanwhile, and stopping it or its order, or quitting, does not wait for the pause. Once every try has failed the task is not failed: it is held for you under a [Held card](#what-m2-added-to-m1), and MANTRI hears of it only if you stop it. A member whose sessions on a tool end abruptly three times within three minutes, counting all its tasks there, has the task that crashed last held at once, without using the rest of its tries. Work that was handed back is never done again. A task whose account reached its usage limit is not tried again this way; see [Choosing a tool per persona](#choosing-a-tool-per-persona).

For MANTRI and court members alike, two errors are not tried again, since no pause would mend them:

- **The working folder is gone.** If it was moved or deleted, a new order is refused at once, what you typed stays in the order box, and the window asks for a folder again. An order already running ends at its next turn or try, saying the same.
- **The sign-in has ended.** See [Choosing a tool per persona](#choosing-a-tool-per-persona).

The court's tools are not a separate server program. They travel on the same input and output the app already has with each `claude` process (`CourtToolBridge`), so a tool call is answered by the core's own code and can never reach anything the core does not hand it.

### How each persona is kept inside its limits

Every session is one headless `claude` process (`ClaudeCLIBackend.arguments` has the full command line and the reason for each flag):

- MANTRI's session has none of the runtime's tools at all, only the court's `delegate`, `court_status` and `steer`. It cannot give work to anyone outside the court.
- ACHARYA and SENAPATI have the court's `report`, and `github`, which only asks: the app runs the GitHub action on your click, outside the session (see [GitHub, through the app](#github-through-the-app)).
- ACHARYA's tool list has no write, edit or command tool. It runs in your working folder.
- SENAPATI runs in its task's worktree, not in your folder. File edits are accepted only inside it; anything that would need a person's approval is refused, because a headless session has nobody to ask.
- Commands run in Claude Code's sandbox, with the way out of it switched off. A command that writes outside the session's folder fails.
- The sandbox refuses writes to `.git`, and the court leaves that as it is. All git work (making the worktree, committing, merging) is done by the app's own code, outside any model session, with repository hooks and commit signing switched off for those commands. It runs one command at a time, away from the core's own work, so other git work waits its turn; sessions at work, the stall check and quitting carry on. Quitting waits longer for git work under way than for sessions, so a landing can finish and be recorded. Stopping an order cuts git short while it prepares a task's worktree, including a first commit in your folder and the copies of dependencies, and takes a half-made worktree and its branch away; bringing a task's work in, once begun, is always finished.
- When a session starts, the core checks what it was actually given. If a persona was offered any tool beyond its own list, or the sandbox is off, the session is stopped. Where Claude Code's sandbox is not available, such as native Windows without its sandbox installed, Claude Code is told to refuse to start rather than run commands unconfined, and the session is stopped for the same reason; the failure keeps Claude Code's own words, which may say how to set its sandbox up. The same happens if a persona uses a tool it was not given.
- Your own Claude Code settings, MCP servers and skills are not loaded into the court. The one exception is Context Mode, if you have installed it, and only the part of it described below.

Known limits of that confinement: commands can still write to Claude Code's own temporary folder under `/tmp` (not the Mac's per-user one, which is why [Swift packages cannot be built in a task](#swift-packages-in-a-task)), and they can read most of the disk (credential folders such as `~/.ssh` are blocked).

Claude Code creates `.claude/.cc-writes`, an empty folder, in the folder a session runs in. The app removes it when the last session in that folder ends, along with `.claude` itself if the sessions created that too. It only ever removes empty folders the sessions added: a `.claude` folder you already had, or anything with content, is left alone.

### Context Mode

[Context Mode](https://github.com/mksglu/context-mode) is a separate program (Elastic License 2.0, free, runs on your Mac, no telemetry). The app does not include or install it. Install it yourself, either way:

```sh
claude plugin marketplace add mksglu/context-mode && claude plugin install context-mode@context-mode
# or
npm i -g context-mode
```

At launch the app looks for it (the Claude Code plugin folder first, then a global npm install) and for a `node` that is new enough. `swift run mantri-court check` says what it found. If there is none, sessions run as they did before.

What changes in a session of ACHARYA's or SENAPATI's when it is found:

- Every tool call still runs exactly as before, inside the same sandbox. When `Bash`, `Grep` or `WebFetch` returns more than about 4 KB, Context Mode stores the full output in its database and the session sees the part that best matches its task, with a note saying where the rest is.
- The session is offered one more tool, `ctx_search`, which searches that stored output. It only reads Context Mode's own database.
- `Read` is not shortened: a persona that asks for a file gets the file.
- MANTRI's sessions are unchanged. MANTRI has none of the runtime's tools, so it has no output to shorten.

Measured through the court itself with Context Mode 2.2.18 (one order, two tasks, each producing about 20 KB of output): SENAPATI's session peaked at 12,278 tokens of context instead of 21,098, and ACHARYA's at 6,252 instead of 14,527.

Context Mode saves context. It is not part of how a persona is confined, and the court does not rely on it for that. For the same reason the court uses only part of it:

- Context Mode's other tools (`ctx_execute`, `ctx_batch`, `ctx_index` and the rest) are not offered. They run code and fetch pages as you, outside the sandbox. A session that is offered one, or tries to use one, is stopped like any other session outside its limits.
- Its hook that refuses a tool call and points the session at those tools is not loaded. No tool call is refused or redirected because of Context Mode.
- Its session-resume notes are not loaded.

Things to know:

- Context Mode's own programs (the hook that shortens output, and the server behind `ctx_search`) are started by Claude Code and run as you, outside the sandbox, as Claude Code itself does. They are Context Mode's code, not something a persona writes.
- It keeps what it stores in `~/.context-mode`, one database per project: the long outputs, and the messages each task was given. Tasks in the same folder can search each other's stored output.
- The wiring was checked against Context Mode 2.2.18. Versions before 2.2 and from 3.0 on are not used.

### Room on this Mac, and long sessions

A task whose member runs commands (SENAPATI: builds, test runs) does not start while this Mac is short of room: under 2 GB of memory free, or a load over 1.5 for each processor over the last minute. It waits with no session, and its card says what the Mac is short of. The room is measured again every 15 seconds; once there is room the task that has waited longest starts, and the next one looks again 15 seconds later, so they do not all start into the same room. A new task waits behind those already waiting, and no heavy task starts within 15 seconds of another, because the load a start adds takes a while to show. **Start now** on its card starts it at once. ACHARYA's tasks, which only read, are not measured.

Long sessions are kept within their model's limits:

- Claude Code summarises a session's conversation once it is 80% of what the model can take, earlier than it would by itself, so one long command output still fits (`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`; one you set yourself is kept). Codex summarises at its own size. Each time, the task's proceedings say so.
- An answer from the court's own `github` tool longer than 20,000 characters is put in a file beside the records (`long-answers`), and the session is given its start and the file's path. The file goes when the task ends. The runtimes' own long tool output is theirs to handle: Claude Code keeps it in a file by itself, and Context Mode, where it is installed, does the rest (see [Context Mode](#context-mode)).
- A session whose conversation still fills up (Claude Code's "Prompt is too long", Codex's context window exceeded) goes on in a new session on the same account, from a summary of the court's records, in the same folder, with what the King said to it. A task does this up to three times. MANTRI's conversation in a folder does it once per turn.

GitHub Copilot does not say when it summarises or fills up, so none of this is shown for it.

### Choosing a tool per persona

Each persona can run on Claude Code, Codex or GitHub Copilot. **Tools and Accounts…** in the window, or `mantri-court backends` and `mantri-court use`, set a court-wide default and an override for any persona. A Codex session is one `codex app-server` process, given the persona's prompt and the court's tools when its conversation opens, steered with `turn/steer`, stopped with `turn/interrupt`, and continued later with `thread/resume`.

- Codex runs with an app-owned `CODEX_HOME` (in the records folder) whose `auth.json` links to your own Codex sign-in, so a refreshed sign-in is shared. Your Codex settings, project instructions, plugins, memories and skills are not loaded.
- A persona that only reads runs in Codex's `read-only` sandbox; SENAPATI runs in `workspace-write` with no network and no extra writable folders. Nothing is ever approved. The sandbox Codex reports when the conversation opens is checked, and a session outside its limits is stopped.
- A persona that changes files is never put on a tool with no sandbox. A tool that only declares one is allowed with a warning shown once.
- You can add more accounts per tool, each its own configuration folder that you sign in to once (`CLAUDE_CONFIG_DIR` for Claude Code, `CODEX_HOME` for Codex, `COPILOT_HOME` for GitHub Copilot). A new session goes to the account you chose for MANTRI or for the members on **Accounts**, while it is signed in and has room; otherwise to the signed-in account with the most room left, as the tool last reported it, and with no report, to the one used least recently. An account at its limit is rested until its window resets. A task stays on its account while that account can be used, so taking it up again continues its conversation. While every account of the tool is at its limit, a session that has a conversation stays on its last account if that account is still signed in, since moving would lose the conversation for no gain.
- When a task's account reaches its limit before the task hands its work back, the task starts again, once, on another signed-in account that has room, with a handoff brief. If there is none, or it reaches its limit too, the task goes to another tool if switching is on (below); otherwise it fails and MANTRI is told, as before.
- **Switching tools** is on unless you turn it off: **When a tool runs out** in **Tools and Accounts…**, or `mantri-court switching on|off`. When every account of a persona's tool is at its limit, or none is signed in, its work goes on on the next tool in the list, Claude Code, then Codex, then GitHub Copilot, that the persona may run on and that has a signed-in account with room: Claude Code's work goes to Codex, or to Copilot when Codex has nothing left either; Codex's goes to Claude Code, then Copilot; Copilot's to Claude Code, then Codex. A conversation cannot move between tools, so the work starts afresh there with a handoff brief. A task moves to another tool once, and MANTRI once in each order; work that has moved stays on that tool while its own tool still has nothing left, and goes back once it has. If that tool runs out too, or there is none, the work fails as it did before. The order's activity names each move ("Claude Code reached its limit; SENAPATI continues on Codex.") and its report ends with a court note saying so. Under the report, **Tools used** lists each member that worked on the order, the tool (and model, where known) each of its steps ran on, in order, and why the court switched, in both windows and in `mantri-court show`; orders from before this was recorded show none. Moving spends the other tool's allowance. The safety floor is unchanged: work that changes files only moves to a tool with a sandbox, SENAPATI on Codex runs in `workspace-write` as always, and a session whose sandbox is not confirmed is stopped. With switching on, a court whose own tool is signed out opens on the other tool instead of showing the sign-in steps. `MANTRI_BACKEND` keeps every persona on one tool, with no switching.
- When a session finds that nobody is signed in to its account any more (you signed out in the Terminal, or the sign-in ran out), the account is marked signed out and nothing is tried on it again. The turn or the task moves to another signed-in account of the tool, with a handoff brief, or with switching on to another tool if the tool has none. If there is nowhere to go it fails, saying how to sign in, and if it was MANTRI's tool the window shows the sign-in steps. After signing in, choose **Check Again**: orders that were waiting are then taken up.
- While every signed-in account of MANTRI's tool is at its limit, and switching cannot take the order to another tool, a new order is refused at once with a notice saying when the first account frees up; in the window, Give Order is closed and the text typed so far is kept. If the limit was lifted sooner (a new plan, another sign-in), **Check Again** in **Tools and Accounts…**, or `mantri-court check`, lets the next order try an account whose tool cannot say how much room it has. A Claude Code account being served on paid extra usage is not at its limit, but accounts with more of their allowance left are used first. An order already running whose turns are refused still fails after its retries, and its failure says the same.
- When a session cannot continue its conversation (the persona moved to another tool, its account can no longer be used, or the conversation is gone), it starts afresh with a handoff brief built from the court's records: the goal, the decisions made, where things stand, and what is left. Briefs are kept in the records.

### GitHub Copilot

A Copilot session is one `copilot --acp` process (the Agent Client Protocol: JSON-RPC over its input and output), run as a custom agent the app writes for the persona, given the message with `session/prompt`, steered with `_session/steering`, stopped with `session/cancel`, and continued later with `session/load`.

- Copilot runs in an app-owned `COPILOT_HOME` (in the records folder, `copilot-homes/`), one per account. Only who is signed in (`loggedInUsers` and `lastLoggedInUser` in `config.json`) is copied from your own Copilot folder each time a session starts; the sign-in itself stays in the macOS keychain, where Copilot keeps it. Your Copilot settings, hooks, tool servers, skills, agents and project instructions are not loaded, and `GH_TOKEN` and `GITHUB_TOKEN` are not passed on. No folder is ever marked trusted there, so a working folder's own tool servers (`.mcp.json`, `.github/mcp.json`) are never started: Copilot starts them only in a folder it trusts, and they would run outside its sandbox.
- **What confines it.** Copilot's own sandbox is on for every session (`--sandbox`, so a Mac that cannot run the sandbox fails every command instead of running it unconfined). It is not wrapped in the app's own sandbox. Commands run in Copilot's sandbox, which macOS enforces: they cannot write outside the working folder and the temporary folders, and they have no network. Copilot asks before each command; the app answers yes, so that a command the sandbox refuses fails on its own and the work goes on (a "no" would end the whole stretch of work).
- **File changes are kept to the folder only by Copilot's own check, not by the system.** Copilot's file-editing tool refuses a change outside the folder "on a best-effort basis", in Copilot's words, before it asks; the app also refuses a change outside the folder if Copilot does ask. This is weaker than Codex, whose sandbox macOS enforces for file changes too, and is the same kind of guard as Claude Code's. **Tools and Accounts…** says so for each tool.
- **This is the safest default, not a final choice:** how Copilot is to be confined is still an open decision.
- **Evidence.** Copilot's event stream says neither which tools the model was given nor whether the sandbox is on, so both are read from the session's own folder (`session-state/<id>/`): the tool list Copilot records when each stretch of work starts, and the sandbox policy it writes for commands. Nothing Copilot does reaches the court, and none of its requests is answered, until both have been read. A session whose policy lets commands reach the network or write outside the working folder, whose policy never appears, or that was given a tool the persona was not offered, is stopped. Copilot's extras the court does not offer (`skill`, `sql` and others) are left out with `--excluded-tools`.
- The court's tools reach the app through a small relay: Copilot starts the system's `nc`, joined to a socket only this user can reach, that the app answers on. The relay runs outside Copilot's sandbox (`sandboxMcpServers` is off), since a sandboxed one cannot reach the app, and only a program that knows the session's key may use it.
- **Version.** Copilot 1.0.125 or later is required: it takes new instructions in the middle of a task (1.0.120 does not). The version each session reports is checked, not only the one found at **Check Again**. Copilot updates itself; the app never passes `--no-auto-update`, which can run an old bundled copy instead of the newest one it downloaded.
- **Model.** Every Copilot session runs on `gpt-6-luna` unless you choose another under **Tools and Accounts…** (the Tools page in the new window), or with `mantri-court model copilot <model>`; `default` goes back to it. `gpt-6-luna` hands work back with the court's `report` tool reliably; some others (`mai-code-2-flash`) finish without calling it. A model the signed-in account does not offer is refused.
- Copilot reports nothing of how much of its allowance is left, so its accounts are used least-recently-used first, and one is rested when a session ends on its limit.

### Developer settings

The fallback window, an earlier window in SwiftUI with the court, the orders and the open order side by side, is hidden. If the page cannot open, the screen shown has a button for it; otherwise turn it on with `defaults write com.mantri.ai-army usesFallbackWindow -bool true`. While it is on, **View > Fallback Window** turns it off again. It shows the same court and the same records, and the work goes on while you change.

Environment variables read at launch, all optional:

| Variable | What it does | Default |
|---|---|---|
| `MANTRI_DATA_DIR` | Where the records and the task worktrees are kept. This folder, any folder inside it, or any folder that holds it cannot be the working folder. | `~/Library/Application Support/MANTRI AI Army`, which a debug build refuses |
| `MANTRI_USE_APP_RECORDS` | `1` lets a debug build (`swift run`, `swift test`, `Scripts/build-app.sh debug`) open the app's own records in `~/Library/Application Support/MANTRI AI Army`. Without it a debug build refuses them, so a test or a trial run cannot change them. A release build always opens them. | |
| `MANTRI_STALL_SECONDS` | How long a session may be silent before SARATHI flags it. | 120 |
| `MANTRI_TOOL_STALL_SECONDS` | How long a session may be silent while a command it started, such as a build or a test run, is still running. | 1800 |
| `MANTRI_CLAUDE_PATH` | Use this exact `claude`. | |
| `MANTRI_MODEL` | Run every persona on one model. | |
| `MANTRI_CONTEXT_MODE` | `off` to run without Context Mode. | |
| `MANTRI_CODEX_PATH` | Use this exact `codex`. | |
| `MANTRI_CODEX_MODEL` | Run every persona that is on Codex on one model. | |
| `MANTRI_COPILOT_PATH` | Use this exact `copilot`. | |
| `MANTRI_COPILOT_MODEL` | Run every persona that is on GitHub Copilot on one model, whatever was chosen in the window. | |
| `MANTRI_BACKEND` | Run every persona on one tool (`claude`, `codex` or `copilot`), whatever was chosen in the window, with no switching to another tool. | |
| `MANTRI_MAX_TASKS_PER_ORDER` | The most tasks one order may give out, counting those that have ended. Past it `delegate` is refused and MANTRI is told to report what was done; the King sees a notice once. | 30 |
| `MANTRI_GH_PATH` | Use this exact `gh` for the GitHub actions the King runs. | |
| `MANTRI_MAX_TASKS_AT_ONCE` | The most tasks, across all orders, that may be at work at the same moment. Past it `delegate` is refused (not queued) until results come back; the King sees a notice once per order. | 12 |
| `MANTRI_WAIT_FOR_ROOM` | `off` to start SENAPATI's tasks whatever the room on this Mac (see [Room on this Mac, and long sessions](#room-on-this-mac-and-long-sessions)). | |

## Not decided yet

The persona prompts, the wording in the window, the window's look, the hidden fallback window, the bundle identifier and ad hoc signing are working placeholders. Voice and wording, the royal-court visual design and distribution are open decisions and are not settled by this code.

One thing M2 does in the simplest way, which is also open:

- SENAPATI's parallel tasks have no names of their own. Each is shown as SENAPATI with its task's summary and id.

The hidden [fallback window](#developer-settings) is still in the app until it is decided that it can go. What it has that the app's window does not:

- The court, the list of orders and the open order on show side by side. In the app's window an open report covers the court and the order box.
- A light look, and the Mac's own controls and accent colour. The app's window is always dark.
- A court that stands still. In the app's window the figures move unless the court is held still or Reduce Motion is on.
- Text selection and copying in the Mac's own text views. In the app's window they are the web view's.

The hidden fallback window does not show Merge cards or the Hold for my seal setting; work waiting there is answered in the app's window or with `mantri-court`.

The window has not yet been tried with VoiceOver by a person; what it says, and where the keyboard goes, are checked by the tests and in a browser.

## Contributing and security

Contributions are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to build, test and send a pull request. To report a security problem, follow [SECURITY.md](SECURITY.md); please do not open a public issue for it. Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md). What is known about accessibility is in [ACCESSIBILITY.md](ACCESSIBILITY.md).

## Where it comes from

MANTRI AI Army is an independent Mac multi-agent orchestration app, inspired by ideas from multi-agent desktop apps.

## License

This project's own code is licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE). The license covers this project's own code only; material in this repository that comes from others stays under its own terms.

The window's fonts are parts of Instrument Sans, JetBrains Mono and Poppins, each under the SIL Open Font License 1.1. Their licences are beside them in `Sources/MantriAppUI/Web/fonts`.

The terminal pane uses xterm.js and its fit add-on, under the MIT License. Their licences are beside them in `Sources/MantriAppUI/Web/xterm`.

# Contributing to MANTRI AI Army

Thank you for wanting to help. MANTRI AI Army is early and changes quickly, so a short issue before a large change saves everyone time.

## Before you start

- For a bug, open an issue with the **Bug report** form. For an idea, use **Feature request**.
- For anything larger than a small fix, open an issue first and say what you plan to change, so the work does not clash with what is already under way.
- Security problems are not reported in issues. See [SECURITY.md](SECURITY.md).

## Build

The app runs on macOS today, and Windows work is in progress. To build it you need macOS 15 or later, Xcode 16 or later (Swift 6); only Apple silicon is built and tested. To try the app with real orders you also need [Claude Code](https://code.claude.com/docs) installed and signed in; Codex and GitHub Copilot are optional. See [Requirements](README.md#requirements).

Windows contributions are welcome. The Windows work (the window and guided installer in `windows/`, and the native engine) is in this repository and has not been run on a real Windows PC yet; testing and changes there are the way in.

```sh
swift build                    # build every target
Scripts/build-app.sh           # build "build/MANTRI AI Army.app" and sign it ad hoc
open "build/MANTRI AI Army.app"
```

A debug build (`swift build`, `swift run`, `swift test`) never opens the app's own records. Give a trial run a folder of its own with `MANTRI_DATA_DIR`; see [Developer settings](README.md#developer-settings).

## Test

```sh
swift test
```

This runs the unit tests and skips the live acceptance tests. CI runs the same tests through `Scripts/test-leaves-nothing.sh`, which also fails if a test leaves a temporary folder behind; run that too if your change makes temporary files.

The live acceptance tests (`MANTRI_LIVE_ACCEPTANCE=1 swift test --filter LiveAcceptanceTests`) drive real Claude Code sessions and spend real model allowance. You do not need to run them for a pull request; say in it whether you did.

## Pull requests

Anyone may contribute. This is how it works:

1. Fork the repository and make a branch in your fork.
2. Open a pull request against `main` and fill in the pull request template.
3. CI runs on your pull request after the owner approves it to run.
4. The owner reviews it and decides whether to merge or close it.

Contributions are accepted under the Apache License, Version 2.0 (see [License of contributions](#license-of-contributions)).

When you prepare the change:

- Keep a pull request to one change. Say what it changes, why, and how you checked it.
- Add or update tests for what you change. `swift test` must pass, and CI must be green.
- If your change alters what the app does, update [README.md](README.md) in the same pull request, so the README keeps describing `main`.
- Keep the layering that `Package.swift` enforces: the window (`MantriAppUI`) talks to the core only through `CourtContract`.
- Write commit messages that say what changed and why, in the style of `git log` (for example `fix(MantriCore): ...`).
- You do not need to add any particular trailer or sign-off line to your commits.

## Original work only

Everything you contribute must be your own original work, or work you have the right to contribute. Never copy code, text, interface designs, labels, icons, images or other assets from another product, even one that inspired a change. If you used another project's ideas, describe them in your own words and build them your own way. A contribution that copies from another product will not be accepted.

## License of contributions

This project is licensed under the [Apache License, Version 2.0](LICENSE). Unless you say otherwise, a contribution you submit is under the same license, as section 5 of the license describes.

## Conduct

Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md), and [GitHub's Community Guidelines](https://docs.github.com/site-policy/github-terms/github-community-guidelines) in issues, pull requests and discussions.

## Running CI locally

Run `Scripts/ci-local.sh` before opening a pull request. It runs the
`linux-contract` and `linux-engine` jobs of `.github/workflows/ci.yml` with
the `swift` on your PATH (Swift 6.4.4, plus `libsqlite3-dev`, `python3` and
`netcat`), as an ordinary user.

The macOS and Windows jobs cost more to run, so on a pull request they run
only when it carries the `full-macos-tests` label. They always run on pushes
to `main`.

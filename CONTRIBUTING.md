# Contributing to MANTRI AI Army

Thank you for wanting to help. MANTRI AI Army is early and changes quickly, so a short issue before a large change saves everyone time.

## Before you start

- For a bug, open an issue with the **Bug report** form. For an idea, use **Feature request**.
- For anything larger than a small fix, open an issue first and say what you plan to change, so the work does not clash with what is already under way.
- Security problems are not reported in issues. See [SECURITY.md](SECURITY.md).

## Build

You need macOS 15 or later and Xcode 16 or later (Swift 6). To try the app with real orders you also need [Claude Code](https://code.claude.com/docs) installed and signed in; Codex and GitHub Copilot are optional. See [Requirements](README.md#requirements).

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

- Branch from `main` and open the pull request against `main`.
- Keep a pull request to one change. Say what it changes, why, and how you checked it.
- Add or update tests for what you change. `swift test` must pass, and CI must be green.
- If your change alters what the app does, update [README.md](README.md) in the same pull request, so the README keeps describing `main`.
- Keep the layering that `Package.swift` enforces: the window (`MantriAppUI`) talks to the core only through `CourtContract`.
- Write commit messages that say what changed and why, in the style of `git log` (for example `fix(MantriCore): ...`).
- You do not need to add any particular trailer or sign-off line to your commits.

## Original work only

Everything you contribute must be your own original work, or work you have the right to contribute. Never copy code, text, interface designs, labels, icons, images or other assets from another product, even one that inspired a change. If you used another project's ideas, describe them in your own words and build them your own way. A contribution that copies from another product will not be accepted.

## License of contributions

No license has been chosen for this project yet (see [License](README.md#license)). Keep that in mind before you contribute: the terms your contribution will be published under are not settled.

## Conduct

Be respectful and constructive. Contributors are expected to follow [GitHub's Community Guidelines](https://docs.github.com/site-policy/github-terms/github-community-guidelines) in issues, pull requests and discussions.

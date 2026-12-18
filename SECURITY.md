# Security policy

MANTRI AI Army runs AI agents on your Mac with your own tool sign-ins, inside sandboxes, against folders you choose. A flaw in how it does that can matter, so please report one privately.

## Reporting a vulnerability

**Do not open a public issue, pull request or discussion for a security problem.**

Report it privately through GitHub: open the repository's **Security** tab and choose **Report a vulnerability**, or go straight to
<https://github.com/Denimworld12/mantri-ai-army/security/advisories/new>.

If that button is not offered, open an ordinary issue that says only that you have a security problem to report and asks for a private way to send it. Put no details of the problem in that issue.

Please include:

- what the problem is and what an attacker could do with it;
- the steps to reproduce it, as small as you can make them;
- the macOS version, and the app's commit (`git rev-parse HEAD`) or build;
- which tools were in use (Claude Code, Codex, GitHub Copilot) and their versions, if they matter.

You will get an answer in the advisory. Please give the maintainers reasonable time to fix the problem before you speak about it in public. No response time is promised.

## Never post secrets

Do not paste sign-in tokens, API keys, `auth.json` or `config.json` contents, keychain items, `.env` files, or private file paths into an issue, a pull request or a report. Leave them out, or replace them with a placeholder such as `<token>`. If you posted one by mistake, treat it as exposed: revoke or replace it as the tool's maker describes, then delete the post.

## In scope

- **The app and its command-line client** (`MantriApp`, `mantri-court`) on `main`, and the window's web page in `Sources/MantriAppUI/Web`.
- **Tool sign-ins and tokens.** How the app finds and uses your Claude Code, Codex and GitHub Copilot sign-ins and accounts, the app-owned configuration folders it makes for them, and anything that could let a token be read, copied, logged or sent where it should not go.
- **The sandbox and folder-trust model.** Anything that lets a persona act beyond its limits: ACHARYA changing files, SENAPATI writing outside its task's worktree or reaching the network, a session running without its sandbox, a persona using a tool it was not given, a working folder's own tool servers or settings being loaded, or the court's tools being reached by anything other than the session they belong to. The README section [How each persona is kept inside its limits](README.md#how-each-persona-is-kept-inside-its-limits) describes the intended behavior.
- **The app's own git work.** Committing and merging a task's work, the first commit in a plain folder, and the copies of installed dependencies, where they could expose a secret or change files you did not expect.
- **The records.** The app's SQLite records and data folder, where they could leak secrets or be used to change what the app does.

## Out of scope

- Problems in Claude Code, Codex, GitHub Copilot, Context Mode or macOS themselves. Report those to their makers. A way the app uses them unsafely is in scope.
- The limits the README already states, such as commands being able to read most of the disk and write to the system's temporary folder, unless you find a way past what it says.
- A model doing something unwise inside the limits it was given.
- Branches other than `main`, including preview branches.

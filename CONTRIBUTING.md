# Contributing

## Running CI locally

Run `Scripts/ci-local.sh` before opening a pull request. It runs the
`linux-contract` and `linux-engine` jobs of `.github/workflows/ci.yml` with
the `swift` on your PATH (Swift 6.4.4, plus `libsqlite3-dev`, `python3` and
`netcat`), as an ordinary user.

The macOS and Windows jobs cost more to run, so on a pull request they run
only when it carries the `full-macos-tests` label. They always run on pushes
to `main`.

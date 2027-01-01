#!/bin/bash
# Runs the Linux jobs of .github/workflows/ci.yml (linux-contract, then
# linux-engine) on this machine, with the `swift` on PATH.
#
# Needs Swift 6.4.4, libsqlite3-dev, python3 and netcat on Linux.
# Run it as an ordinary user, not root: some tests rely on a folder with
# no permissions being unreadable, which root can read anyway.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

if ! command -v swift >/dev/null 2>&1; then
  echo "ci-local: swift is not on PATH" >&2
  exit 1
fi
if [ "$(uname -s)" != Linux ]; then
  echo "ci-local: this runs the Linux CI jobs and needs Linux" >&2
  exit 1
fi
if [ "$(id -u)" -eq 0 ]; then
  echo "ci-local: run as an ordinary user, not root" >&2
  exit 1
fi

# CI runs in a plain Linux container, where the engine has no Windows
# programs to guard against. Under WSL2 its safety checks refuse to run
# tests there, so with bwrap the run sees an ordinary kernel name instead.
if [ -z "${CI_LOCAL_PLAIN:-}" ] && grep -qiE 'microsoft|wsl' /proc/sys/kernel/osrelease 2>/dev/null; then
  if command -v bwrap >/dev/null 2>&1; then
    plain="$(mktemp)"
    trap 'rm -f "$plain"' EXIT
    echo "6.6.0-generic" > "$plain"
    CI_LOCAL_PLAIN=1 bwrap --dev-bind / / --ro-bind "$plain" /proc/sys/kernel/osrelease "$0"
    exit $?
  fi
  echo "ci-local: WSL2 without bwrap: tests that guard against Windows programs will fail" >&2
fi

echo "== Toolchain"
swift --version

echo "== linux-contract: swift build --target CourtContract"
swift build --target CourtContract

echo "== linux-engine: swift build && Scripts/test-leaves-nothing.sh"
swift build && Scripts/test-leaves-nothing.sh

echo "ci-local: all Linux CI jobs passed"

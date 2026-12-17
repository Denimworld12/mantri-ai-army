#!/bin/sh
# Tests Scripts/ci-needs-macos.sh: makes a throwaway git repository, makes
# one change at a time on top of the same first commit, and checks that the
# script says the change needs the macOS suite, or not.
#
#   Scripts/test-ci-needs-macos.sh
#
# Exits 0 when every case gives the expected answer, 1 otherwise. Needs only
# git and a POSIX shell, so CI runs it on Linux before it trusts the script.
set -eu

root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
script="$root/Scripts/ci-needs-macos.sh"
repo="$(mktemp -d "${TMPDIR:-/tmp}/ci-needs-macos-test.XXXXXX")"
trap 'rm -rf "$repo"' EXIT

g() {
    git -C "$repo" -c user.name=test -c user.email=test@example.invalid \
        -c commit.gpgsign=false "$@"
}

# The first commit, which every case changes.
g init -q
mkdir -p "$repo/Sources/MantriCore" "$repo/Sources/CourtContract"
printf 'struct Engine {}\n' > "$repo/Sources/MantriCore/Engine.swift"
printf '#if os(macOS)\nimport AppKit\n#endif\n' > "$repo/Sources/MantriCore/MacOnly.swift"
printf 'enum Event { case started }\n' > "$repo/Sources/CourtContract/Event.swift"
printf 'Mantri\n' > "$repo/README.md"
g add -A
g commit -q -m base
base="$(g rev-parse HEAD)"

failures=0

# check <name> <expected true|false> <base commit>: runs the script on the
# change from that commit to HEAD and compares its last line.
check() {
    got="$( (cd "$repo" && "$script" "$3" HEAD 2>/dev/null) | tail -n 1)"
    if [ "$got" = "macos=$2" ]; then
        echo "ok: $1"
    else
        echo "FAIL: $1: expected macos=$2, got $got" >&2
        failures=$((failures + 1))
    fi
}

# start: a fresh change on top of the first commit.
start() {
    g checkout -q --detach "$base"
}

# commit: commits everything changed since start.
commit() {
    g add -A
    g commit -q -m change
}

start
printf 'struct Engine { var x = 1 }\n' > "$repo/Sources/MantriCore/Engine.swift"
commit
check "engine Swift with no platform code" false "$base"

start
printf 'Mantri, the court\n' > "$repo/README.md"
commit
check "an unrelated file" false "$base"

start
printf 'enum Event { case started, stopped }\n' > "$repo/Sources/CourtContract/Event.swift"
commit
check "CourtContract, which the Mac window uses" true "$base"

start
printf 'x\n' > "$repo/Sources/MantriCore/a\"b.txt"
commit
check "a path git has to quote" true "$base"

start
printf '#if os(macOS)\nimport AppKit\nlet x = 1\n#endif\n' > "$repo/Sources/MantriCore/MacOnly.swift"
commit
check "Swift with code for one platform only" true "$base"

start
g rm -q Sources/MantriCore/MacOnly.swift
commit
check "deleting Swift with code for one platform only" true "$base"

start
g rm -q Sources/MantriCore/Engine.swift
commit
check "deleting engine Swift with no platform code" false "$base"

start
mkdir -p "$repo/Sources/MantriApp"
printf 'struct App {}\n' > "$repo/Sources/MantriApp/App.swift"
commit
check "the Mac app" true "$base"

# One change per path rule, and per alternative within a rule.
for path in \
    Sources/MantriAppUI/Window.swift \
    Sources/MantriCore/Platform/Process.swift \
    Package.swift \
    Package.resolved \
    Scripts/build.sh \
    .github/workflows/ci.yml \
    Tests/MantriAppUITests/WindowTests.swift \
    Tests/AcceptanceTests/CourtTests.swift
do
    start
    mkdir -p "$repo/$(dirname -- "$path")"
    printf 'x\n' > "$repo/$path"
    commit
    check "$path" true "$base"
done

start
printf '#if os(Linux)\nimport Glibc\n#endif\n' > "$repo/Sources/MantriCore/LinuxOnly.swift"
commit
check "Swift with os(Linux) only" true "$base"

start
printf '#if canImport(Darwin)\nimport Darwin\n#endif\n' > "$repo/Sources/MantriCore/DarwinOnly.swift"
commit
check "Swift with canImport(...) only" true "$base"

start
printf 'Mantri again\n' > "$repo/README.md"
commit
check "a base commit that does not exist" true 0000000000000000000000000000000000000000

if [ "$failures" -ne 0 ]; then
    echo "$failures case(s) failed" >&2
    exit 1
fi
echo "every case passed"

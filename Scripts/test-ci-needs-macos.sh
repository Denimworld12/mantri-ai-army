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
mkdir -p "$repo/Sources/MantriCore" "$repo/.github/ISSUE_TEMPLATE"
printf 'struct Engine {}\n' > "$repo/Sources/MantriCore/Engine.swift"
printf 'Mantri\n' > "$repo/README.md"
printf 'name: Bug\n' > "$repo/.github/ISSUE_TEMPLATE/bug.yml"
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

# change <path>: a change that writes one file, creating its folder.
change() {
    start
    mkdir -p "$repo/$(dirname -- "$1")"
    printf 'x\n' > "$repo/$1"
    commit
}

# Changes on the documentation list.
for path in \
    README.md \
    "docs/a guide.md" \
    docs/images/window.png \
    CONTRIBUTING.md \
    LICENSE \
    NOTICE \
    .github/CODEOWNERS \
    .github/ISSUE_TEMPLATE/bug.yml \
    .github/pull_request_template.md \
    .github/PULL_REQUEST_TEMPLATE.md
do
    change "$path"
    check "$path" false "$base"
done

# Code, tests, build and CI, and anything not on the list, including paths
# nobody has seen before.
for path in \
    Sources/MantriCore/Engine.swift \
    Sources/MantriCore/Court/Resources/court.json \
    Sources/MantriCore/Court/Resources/mantri.md \
    Sources/MantriAppUI/Web/window.js \
    Tests/reference-phrases.txt \
    Tests/MantriCoreTests/Fixtures/notes.md \
    Tools/helper.swift \
    Package.swift \
    Package.resolved \
    Scripts/build-app.sh \
    .github/workflows/ci.yml \
    .github/actions/x/action.yml \
    .github/dependabot.yml \
    .gitattributes \
    .gitignore \
    .no-mistakes.yaml \
    Makefile \
    Resources/court.json \
    NewFolder/data.txt \
    LICENSE.txt
do
    change "$path"
    check "$path" true "$base"
done

start
g rm -q Sources/MantriCore/Engine.swift
commit
check "deleting a Swift source" true "$base"

change "notes/a\"b.md"
check "a path git has to quote" true "$base"

start
printf 'Mantri, the court\n' > "$repo/README.md"
mkdir -p "$repo/Sources/MantriApp"
printf 'struct App {}\n' > "$repo/Sources/MantriApp/App.swift"
commit
check "documentation and code together" true "$base"

change README.md
check "a base commit that does not exist" true 0000000000000000000000000000000000000000

if [ "$failures" -ne 0 ]; then
    echo "$failures case(s) failed" >&2
    exit 1
fi
echo "every case passed"

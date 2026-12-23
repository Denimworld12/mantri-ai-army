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
mkdir -p "$repo/Sources/MantriCore/Platform" "$repo/Sources/mantri-court" \
    "$repo/Tests/MantriCoreTests" "$repo/.github/ISSUE_TEMPLATE"
printf 'struct Engine {}\n' > "$repo/Sources/MantriCore/Engine.swift"
printf 'public struct Court {\n    public init() {}\n}\n' > "$repo/Sources/MantriCore/Court.swift"
printf '#if os(macOS)\nimport Darwin\n#endif\nstruct Clock {}\n' > "$repo/Sources/MantriCore/Clock.swift"
printf 'struct Host {}\n' > "$repo/Sources/MantriCore/Platform/Host.swift"
printf 'struct Serve {}\n' > "$repo/Sources/mantri-court/Serve.swift"
printf 'import Testing\n@Test func engine() {}\n' > "$repo/Tests/MantriCoreTests/EngineTests.swift"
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
        printf 'ok: %s\n' "$1"
    else
        printf 'FAIL: %s: expected macos=%s, got %s\n' "$1" "$2" "$got" >&2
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

# write <path> <text>: a change that writes one file with that text (a
# printf format), creating its folder.
write() {
    start
    mkdir -p "$repo/$(dirname -- "$1")"
    # shellcheck disable=SC2059 # the text is a printf format on purpose
    printf "$2" > "$repo/$1"
    commit
}

# delete <path>: a change that deletes one file.
delete() {
    start
    g rm -q -- "$1"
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

# Engine changes that the Linux run tests as fully as the Mac would.
for path in \
    Sources/MantriCore/Engine.swift \
    "Sources/MantriCore/Sessions/A New Backend.swift" \
    Sources/MantriCore/Court/Resources/court.json \
    Sources/MantriCore/Court/Resources/mantri.md \
    Sources/mantri-court/Serve.swift \
    Tests/MantriCoreTests/EngineTests.swift \
    Tests/MantriCoreTests/Fixtures/notes.md \
    Sources/CLinuxSystem/shim.h
do
    change "$path"
    check "$path" false "$base"
done

write Sources/MantriCore/Engine.swift 'struct Engine {\n    func start() {}\n}\n'
check "an engine change inside MantriCore" false "$base"

write Sources/MantriCore/Court.swift 'public struct Court {\n    /// Kept public so the window can open it.\n    /* Not public yet: */\n    public init() {}\n}\n'
check "the word public only in a comment" false "$base"

write Sources/MantriCore/Court.swift 'public struct Court {\n    public init() {}\n    func openWindow() {}\n    let package = 1\n}\n'
check "open and package as names, not access levels" false "$base"

write Sources/mantri-court/Serve.swift 'public struct Serve {}\n'
check "a public declaration in mantri-court" false "$base"

delete Sources/MantriCore/Engine.swift
check "deleting an engine file with no platform code" false "$base"

start
printf 'Mantri, the court\n' > "$repo/README.md"
printf 'struct Engine { let on = true }\n' > "$repo/Sources/MantriCore/Engine.swift"
printf 'import Testing\n@Test func engineIsOn() {}\n' > "$repo/Tests/MantriCoreTests/EngineTests.swift"
commit
check "documentation, engine and engine tests together" false "$base"

# Engine changes the Linux run cannot stand in for.
for text in \
    '#if os(macOS)\nstruct Engine {}\n#endif\n' \
    '#if os(Linux)\nstruct Engine {}\n#endif\n' \
    '#if canImport(Darwin)\nimport Darwin\n#endif\nstruct Engine {}\n' \
    '#if arch(arm64)\nstruct Engine {}\n#endif\n' \
    'struct Engine {\n    func f() { if #available(macOS 26, *) {} }\n}\n' \
    'struct Engine {\n    func f() { if #unavailable(macOS 26) {} }\n}\n' \
    '#if targetEnvironment(simulator)\nstruct Engine {}\n#endif\n'
do
    write Sources/MantriCore/Engine.swift "$text"
    check "engine code for one platform: $text" true "$base"
done

write Sources/MantriCore/Clock.swift '#if os(macOS)\nimport Darwin\n#endif\nstruct Clock { let tick = 1 }\n'
check "a plain change in a file with platform code" true "$base"

write Sources/mantri-court/Serve.swift '#if os(Linux)\nimport Glibc\n#endif\nstruct Serve {}\n'
check "platform code in mantri-court" true "$base"

write Tests/MantriCoreTests/EngineTests.swift 'import Testing\n#if os(macOS)\n@Test func engine() {}\n#endif\n'
check "platform code in an engine test" true "$base"

write Tests/MantriCoreTests/EngineTests.swift 'import Testing\n@Test(.enabled(if: cloneWorks)) func engine() {}\n'
check "an engine test turned on by a condition" true "$base"

write Tests/MantriCoreTests/EngineTests.swift 'import Testing\n@Test(.disabled(if: cloneWorks)) func engine() {}\n'
check "an engine test turned off by a condition" true "$base"

delete Sources/MantriCore/Clock.swift
check "deleting an engine file that had platform code" true "$base"

for text in \
    'struct Engine {}\npublic func startEngine() {}\n' \
    'struct Engine {\n    public private(set) var on = false\n}\n' \
    'struct Engine {}\nopen class Wheel {}\n' \
    'struct Engine {}\npackage func startEngine() {}\n'
do
    write Sources/MantriCore/Engine.swift "$text"
    check "MantriCore declares: $text" true "$base"
done

write Sources/MantriCore/Court.swift 'public struct Court {}\n'
check "MantriCore stops declaring something public" true "$base"

delete Sources/MantriCore/Court.swift
check "deleting a MantriCore file with public declarations" true "$base"

# Code, tests, build and CI, and anything not on either list, including
# paths nobody has seen before.
for path in \
    Sources/MantriCore/Platform/Host.swift \
    Sources/MantriCore/Platform/notes.txt \
    Sources/CourtContract/Contract.swift \
    Sources/MantriApp/MantriApp.swift \
    Sources/MantriAppUI/CourtPanel.swift \
    Sources/MantriAppUI/Web/window.js \
    Sources/LocalTerminal/PseudoTerminal.swift \
    Sources/NewModule/Thing.swift \
    Tests/MantriAppUITests/WindowTests.swift \
    Tests/LocalTerminalTests/ShellTests.swift \
    Tests/AcceptanceTests/LiveTests.swift \
    Tests/NewTests/ThingTests.swift \
    Tests/reference-phrases.txt \
    Sources/MantriAppUI/notes.md \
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

change "notes/a\"b.md"
check "a path git has to quote" true "$base"

change "Sources/MantriCore/a\"b.swift"
check "an engine path git has to quote" true "$base"

start
printf 'struct Engine { let on = true }\n' > "$repo/Sources/MantriCore/Engine.swift"
mkdir -p "$repo/Sources/MantriApp"
printf 'struct App {}\n' > "$repo/Sources/MantriApp/App.swift"
commit
check "engine and Mac app together" true "$base"

change README.md
check "a base commit that does not exist" true 0000000000000000000000000000000000000000

if [ "$failures" -ne 0 ]; then
    echo "$failures case(s) failed" >&2
    exit 1
fi
echo "every case passed"

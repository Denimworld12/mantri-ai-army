#!/bin/sh
# Says whether a change needs the full macOS suite, which costs about ten
# times as much on GitHub as Linux. The engine's tests run on Linux for every
# pull request anyway; this decides only the macOS job.
#
#   Scripts/ci-needs-macos.sh <base commit> <head commit>
#
# Prints one line per reason, then `macos=true` or `macos=false` as its last
# line, and exits 0. It answers true when anything changed that Linux does
# not build or does not see the Mac side of:
#
#   - the window and the app: Sources/MantriApp/, Sources/MantriAppUI/ and
#     their tests, Tests/MantriAppUITests/ and Tests/AcceptanceTests/
#   - MantriCore's platform layer: Sources/MantriCore/Platform/
#   - CourtContract: Sources/CourtContract/, the only module the Mac window
#     uses, so a change to it can break the window while Linux stays green
#   - any Swift file, changed or deleted, with code for one platform only
#     (`os(macOS)`, `os(Linux)` or `canImport(...)`)
#   - Package.swift or Package.resolved, which list different targets on
#     each platform
#   - Scripts/ and .github/, which build, test and run CI
#   - any path git has to quote (one with a `"`, a backslash, a tab or
#     another control character), since it cannot be read as a path
#
# When it cannot tell, for example when a commit is missing, it answers true.
set -u

if [ "$#" -ne 2 ]; then
    echo "usage: $0 <base commit> <head commit>" >&2
    exit 2
fi
base="$1"
head="$2"

answer() {
    echo "macos=$1"
    exit 0
}

if ! changed="$(git -c core.quotePath=false diff --name-only --no-renames "$base" "$head" --)"; then
    echo "cannot compare $base with $head"
    answer true
fi

# One path per line, taken as it is: no splitting at spaces, no globbing.
set -f
IFS='
'
needed=false
for path in $changed; do
    reason=""
    case "$path" in
        \"*) reason="path git had to quote; cannot read it" ;;
        Sources/MantriApp/* | Sources/MantriAppUI/*) reason="Mac app" ;;
        Tests/MantriAppUITests/* | Tests/AcceptanceTests/*) reason="Mac app tests" ;;
        Sources/MantriCore/Platform/*) reason="platform layer" ;;
        Sources/CourtContract/*) reason="contract the Mac window uses" ;;
        Package.swift | Package.resolved) reason="package manifest" ;;
        Scripts/* | .github/*) reason="build, test or CI" ;;
        *.swift)
            # The file as it is now, or as it was when the change deletes it.
            if git cat-file -e "$head:$path" 2>/dev/null; then
                source="$head:$path"
            else
                source="$base:$path"
            fi
            if ! text="$(git show "$source" 2>/dev/null)"; then
                reason="unreadable Swift file"
            elif printf '%s\n' "$text" | grep -Eq 'os\((macOS|Linux)\)|canImport\('; then
                reason="code for one platform only"
            fi
            ;;
    esac
    if [ -n "$reason" ]; then
        echo "$path: $reason"
        needed=true
    fi
done

answer "$needed"

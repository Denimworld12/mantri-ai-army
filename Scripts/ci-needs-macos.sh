#!/bin/sh
# Says whether a pull request needs the full macOS suite, which costs about
# ten times as much on GitHub as Linux. Until the engine also builds and runs
# its tests on Linux, the macOS job is the only test run, so this skips it
# only for a change that no build or test reads: documentation, issue and
# pull request templates and other files outside the code.
#
#   Scripts/ci-needs-macos.sh <base commit> <head commit>
#
# Prints one line per reason, then `macos=true` or `macos=false` as its last
# line, and exits 0. It answers true when the change touches any of:
#
#   - Sources/ or Tests/ (Swift, the window's Web/ assets, the engine's
#     resources and the tests' own data)
#   - any Swift file, wherever it is
#   - Package.swift or Package.resolved
#   - Scripts/, which builds and tests, and .github/workflows/, which is CI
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
        Sources/* | Tests/*) reason="code or tests" ;;
        Package.swift | Package.resolved) reason="package manifest" ;;
        *.swift) reason="Swift file" ;;
        Scripts/* | .github/workflows/*) reason="build, test or CI" ;;
    esac
    if [ -n "$reason" ]; then
        echo "$path: $reason"
        needed=true
    fi
done

answer "$needed"

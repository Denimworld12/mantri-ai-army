#!/bin/sh
# Says whether a pull request needs the full macOS suite, which costs about
# ten times as much on GitHub as Linux. Until the engine also builds and runs
# its tests on Linux, the macOS job is the only test run, so this skips it
# only when every changed path is on a short list of documentation and
# templates that no build or test reads. Anything else, including a path
# nobody has seen before, runs the suite.
#
#   Scripts/ci-needs-macos.sh <base commit> <head commit>
#
# Prints one line per path that needs the suite, then `macos=true` or
# `macos=false` as its last line, and exits 0. A path may skip only if it is:
#
#   - a Markdown file (`*.md`) outside Sources/ and Tests/
#   - anything under docs/
#   - LICENSE, NOTICE or .github/CODEOWNERS
#   - an issue template, under .github/ISSUE_TEMPLATE/
#
# A path git has to quote (one with a `"`, a backslash, a tab or another
# control character) runs the suite, since it cannot be read as a path. When
# it cannot tell, for example when a commit is missing, it answers true.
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
        *.md | docs/* | LICENSE | NOTICE | .github/CODEOWNERS | .github/ISSUE_TEMPLATE/*) ;;
        *) reason="not on the documentation list" ;;
    esac
    if [ -n "$reason" ]; then
        echo "$path: $reason"
        needed=true
    fi
done

answer "$needed"

#!/bin/sh
# Says whether a pull request needs the full macOS suite, which costs about
# ten times as much on GitHub as Linux. The engine (CourtContract, MantriCore
# and mantri-court) is built and tested on Linux for every pull request by
# CI's `linux-engine` job, so this skips the macOS suite only when every
# changed path is either documentation that no build or test reads, or
# engine code that the Linux run tests as fully as the Mac would. Anything
# else, including a path nobody has seen before, runs the suite.
#
#   Scripts/ci-needs-macos.sh <base commit> <head commit>
#
# Prints one line per path that needs the suite, then `macos=true` or
# `macos=false` as its last line, and exits 0. A path may skip only if it is:
#
#   Documentation and templates:
#   - a Markdown file (`*.md`) outside Sources/ and Tests/
#   - anything under docs/
#   - LICENSE, NOTICE or .github/CODEOWNERS
#   - an issue template, under .github/ISSUE_TEMPLATE/
#
#   The engine, which Linux builds and tests:
#   - anything under Sources/MantriCore/ (except its platform layer,
#     Sources/MantriCore/Platform/), Sources/mantri-court/,
#     Tests/MantriCoreTests/ or Sources/CLinuxSystem/ (which the Mac never
#     builds), as long as no Swift file among them, as it is now or as it was
#     before the change deleted it:
#     - has code for one platform only (`os(...)`, `canImport(...)`,
#       `arch(...)`, `targetEnvironment(...)`, `#available`, `#unavailable`),
#       since Linux never compiles the Mac side of it;
#     - has a test turned on or off by a condition (`.enabled(if:` or
#       `.disabled(if:`), which may hold only on the Mac;
#     - in Sources/MantriCore/, adds or removes a line declaring something
#       `public`, `open` or `package`: the Mac app and its acceptance tests
#       use MantriCore through those, and Linux builds neither.
#
# Everything else runs the suite: CourtContract (the Mac window uses it), the
# window, the app and their tests, the platform layer, Package files,
# Scripts/, the workflows and any other path. A path git has to quote (one
# with a `"`, a backslash, a tab or another control character) runs the
# suite, since it cannot be read as a path. When it cannot tell, for example
# when a commit is missing, it answers true.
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

# swift_reason <path> <in MantriCore: yes|no>: prints why an engine Swift
# file needs the Mac, or nothing when Linux tests it as fully.
swift_reason() {
    # The file as it is now, or as it was when the change deletes it.
    if git cat-file -e "$head:$1" 2>/dev/null; then
        source="$head:$1"
    else
        source="$base:$1"
    fi
    if ! text="$(git show "$source" 2>/dev/null)"; then
        echo "unreadable Swift file"
    elif printf '%s\n' "$text" |
        grep -Eq '(^|[^A-Za-z0-9_])(os|canImport|arch|targetEnvironment)[[:space:]]*\(|#(available|unavailable)'; then
        echo "code for one platform only"
    elif printf '%s\n' "$text" | grep -Eq '\.(enabled|disabled)\(if:'; then
        echo "a test turned on or off by a condition"
    elif [ "$2" = yes ]; then
        if ! diff="$(git diff --no-renames -U0 "$base" "$head" -- "$1")"; then
            echo "cannot compare this file"
        elif printf '%s\n' "$diff" |
            grep -E '^[-+]' | grep -Ev '^(\+\+\+|---) ' |
            grep -Ev '^[-+][[:space:]]*(//|/\*|\*)' |
            grep -Eq '(^|[^A-Za-z0-9_])(public[[:space:](]|(open|package)[[:space:]]+(class|func|var|let|init|subscript|struct|enum|actor|protocol|typealias|extension|static|final|override|dynamic|required|convenience))'; then
            echo "MantriCore's public interface, which the Mac app uses"
        fi
    fi
}

# One path per line, taken as it is: no splitting at spaces, no globbing.
set -f
IFS='
'
needed=false
for path in $changed; do
    reason=""
    case "$path" in
        \"*) reason="path git had to quote; cannot read it" ;;
        Sources/MantriCore/Platform/*) reason="the platform layer" ;;
        Sources/MantriCore/*.swift) reason="$(swift_reason "$path" yes)" ;;
        Sources/mantri-court/*.swift | Tests/MantriCoreTests/*.swift) reason="$(swift_reason "$path" no)" ;;
        Sources/MantriCore/* | Sources/mantri-court/* | Tests/MantriCoreTests/* | Sources/CLinuxSystem/*) ;;
        Sources/* | Tests/*) reason="code or tests the Linux run does not cover" ;;
        *.md | docs/* | LICENSE | NOTICE | .github/CODEOWNERS | .github/ISSUE_TEMPLATE/*) ;;
        *) reason="not on the documentation or engine list" ;;
    esac
    if [ -n "$reason" ]; then
        echo "$path: $reason"
        needed=true
    fi
done

answer "$needed"

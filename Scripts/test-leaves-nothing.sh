#!/bin/sh
# Runs the test suites and fails if they leave any temporary folder behind.
#
#   Scripts/test-leaves-nothing.sh [swift test arguments]
#
# The tests make their folders in MANTRI_TEST_TEMP when it is set (see
# Tests/MantriCoreTests/Scratch.swift). This gives them a new, empty one,
# counts what is in it before and after the run, and fails if the run left
# anything there, even when every test passed. It exits with the tests'
# own status otherwise.
#
# It also runs at most twice as many tests at once as the machine has
# processors. Left alone, Swift Testing starts every test at the same
# moment: over 350 of them on CI's three processors, many with real
# processes and real time limits, so tests failed by running out of time
# rather than by doing anything wrong. Set
# SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH to choose another number.
set -eu

root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
temporary="$(mktemp -d "${TMPDIR:-/tmp}/mantri-test-temp.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT

count() {
    find "$temporary" -mindepth 1 | wc -l | tr -d ' '
}

if [ -z "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-}" ]; then
    processors="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 2)"
    SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$((processors * 2))
fi
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH
echo "Running at most $SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH tests at once."

before="$(count)"
status=0
MANTRI_TEST_TEMP="$temporary" swift test --package-path "$root" "$@" || status=$?
after="$(count)"

echo "Temporary items before the run: $before, after it: $after."
if [ "$after" != "$before" ]; then
    echo "The tests left these behind:" >&2
    find "$temporary" -mindepth 1 -maxdepth 3 >&2
    exit 1
fi
exit "$status"

#!/bin/bash

# Shared helpers for the test files. Sourced by each test, not run directly.

PASSED=0
FAILED=0
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

pass() {
    echo "  [PASS] $1"
    PASSED=$((PASSED + 1))
}

fail() {
    echo "  [FAIL] $1"
    [ -n "${2:-}" ] && echo "         $2"
    FAILED=$((FAILED + 1))
}

assert_eq() {
    # assert_eq expected actual message
    local expected="$1" actual="$2" msg="$3"
    if [ "$expected" == "$actual" ]; then
        pass "$msg"
    else
        fail "$msg" "expected '$expected', got '$actual'"
    fi
}

assert_file() {
    # assert_file path message
    if [ -e "$1" ]; then
        pass "$2"
    else
        fail "$2" "missing: $1"
    fi
}

assert_no_file() {
    # assert_no_file path message
    if [ ! -e "$1" ]; then
        pass "$2"
    else
        fail "$2" "still exists: $1"
    fi
}

assert_contains() {
    # assert_contains file fixed_string message
    if [ -f "$1" ] && grep -qF -- "$2" "$1"; then
        pass "$3"
    else
        fail "$3" "'$2' not found in $1"
    fi
}

assert_not_contains() {
    # assert_not_contains file fixed_string message
    if [ ! -f "$1" ] || ! grep -qF -- "$2" "$1"; then
        pass "$3"
    else
        fail "$3" "'$2' was found in $1"
    fi
}

new_temp_root() {
    # Creates a temporary folder that is removed when the test file exits, even if a test fails.
    TMP_ROOT=$(mktemp -d)
    trap 'rm -rf "$TMP_ROOT"' EXIT
}

finish() {
    echo ""
    echo "Test Summary: $PASSED passed, $FAILED failed."
    [ "$FAILED" -eq 0 ]
}

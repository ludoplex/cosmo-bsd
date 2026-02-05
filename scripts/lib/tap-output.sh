#!/usr/bin/env bash
# =============================================================================
# tap-output.sh — TAP (Test Anything Protocol) output helpers
# =============================================================================
# Produces TAP v13 compatible output for CI consumption.
#
# Usage:
#   source scripts/lib/tap-output.sh
#   tap_plan 5
#   tap_ok "description"
#   tap_fail "description" "reason"
#   tap_skip "description" "reason"
#   tap_done
# =============================================================================

_TAP_TEST_NUM=0
_TAP_PLANNED=0
_TAP_PASSED=0
_TAP_FAILED=0
_TAP_SKIPPED=0
_TAP_OUTPUT_FILE=""

tap_init() {
    local output_file="${1:-}"
    _TAP_TEST_NUM=0
    _TAP_PLANNED=0
    _TAP_PASSED=0
    _TAP_FAILED=0
    _TAP_SKIPPED=0
    if [[ -n "$output_file" ]]; then
        _TAP_OUTPUT_FILE="$output_file"
        mkdir -p "$(dirname "$output_file")"
        : > "$output_file"
    fi
    echo "TAP version 13"
    _tap_log "TAP version 13"
}

tap_plan() {
    _TAP_PLANNED=$1
    local msg="1..$1"
    echo "$msg"
    _tap_log "$msg"
}

tap_ok() {
    local description="$1"
    _TAP_TEST_NUM=$((_TAP_TEST_NUM + 1))
    _TAP_PASSED=$((_TAP_PASSED + 1))
    local msg="ok $_TAP_TEST_NUM - $description"
    echo "$msg"
    _tap_log "$msg"
}

tap_fail() {
    local description="$1"
    local reason="${2:-}"
    _TAP_TEST_NUM=$((_TAP_TEST_NUM + 1))
    _TAP_FAILED=$((_TAP_FAILED + 1))
    local msg="not ok $_TAP_TEST_NUM - $description"
    echo "$msg"
    _tap_log "$msg"
    if [[ -n "$reason" ]]; then
        echo "  ---"
        echo "  reason: $reason"
        echo "  ..."
        _tap_log "  ---"
        _tap_log "  reason: $reason"
        _tap_log "  ..."
    fi
}

tap_skip() {
    local description="$1"
    local reason="${2:-}"
    _TAP_TEST_NUM=$((_TAP_TEST_NUM + 1))
    _TAP_SKIPPED=$((_TAP_SKIPPED + 1))
    local msg="ok $_TAP_TEST_NUM - $description # SKIP ${reason}"
    echo "$msg"
    _tap_log "$msg"
}

tap_diag() {
    local message="$1"
    echo "# $message"
    _tap_log "# $message"
}

tap_done() {
    echo ""
    tap_diag "Tests:   $_TAP_TEST_NUM"
    tap_diag "Passed:  $_TAP_PASSED"
    tap_diag "Failed:  $_TAP_FAILED"
    tap_diag "Skipped: $_TAP_SKIPPED"

    if [[ $_TAP_FAILED -gt 0 ]]; then
        tap_diag "RESULT: FAIL"
        return 1
    else
        tap_diag "RESULT: PASS"
        return 0
    fi
}

_tap_log() {
    if [[ -n "$_TAP_OUTPUT_FILE" ]]; then
        echo "$1" >> "$_TAP_OUTPUT_FILE"
    fi
}

# Run a test function and report pass/fail
# Usage: tap_test "description" test_function [args...]
tap_test() {
    local description="$1"
    shift
    if "$@" 2>/dev/null; then
        tap_ok "$description"
    else
        tap_fail "$description" "command failed: $*"
    fi
}

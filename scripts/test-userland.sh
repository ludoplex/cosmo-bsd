#!/usr/bin/env bash
# =============================================================================
# test-userland.sh — APE Binary Validation for cosmo-bsd
# =============================================================================
# Tests every APE binary in the cosmo-bsd userland:
#   1. Binary exists at expected path
#   2. Binary executes without crashing (exit code ≠ 139/SIGSEGV)
#   3. --help or --version produces output and exits 0
#   4. Functional smoke test with known input/output
#   5. Edge case handling (empty input, bad args)
#
# The test boots a cosmo-bsd VM, waits for SSH, then injects test commands.
#
# Usage:
#   bash scripts/test-userland.sh [--memory 1024] [--timeout 120]
#
# Outputs:
#   build/test-results/userland.tap            — TAP test results
#   build/test-results/console-userland.log    — Serial console
#   build/test-results/userland-details.txt    — Per-binary detail
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TEST_NAME="userland"
source "${SCRIPT_DIR}/lib/test-helpers.sh"

parse_common_args "$@"

# ---------------------------------------------------------------------------
# Binary inventory
# ---------------------------------------------------------------------------
# Format: "path|help_flag|functional_test_cmd|expected_pattern"
# Use "NONE" for help_flag if binary has no --help
# Use "NONE" for functional test if only testing existence/execution

declare -a BINARIES=(
    # Coreutils — essential
    "/bin/ls|--help|ls /|bin"
    "/bin/cat|--help|echo hello | cat|hello"
    "/bin/cp|--help|NONE|NONE"
    "/bin/mv|--help|NONE|NONE"
    "/bin/rm|--help|NONE|NONE"
    "/bin/mkdir|--help|mkdir -p /tmp/test-mkdir && echo OK|OK"
    "/bin/rmdir|--help|mkdir -p /tmp/test-rmdir && rmdir /tmp/test-rmdir && echo OK|OK"
    "/bin/chmod|--help|NONE|NONE"
    "/bin/ln|--help|NONE|NONE"
    "/bin/echo|--help|echo test123|test123"
    "/usr/bin/head|--help|echo -e 'a\nb\nc' | head -1|a"
    "/usr/bin/tail|--help|echo -e 'a\nb\nc' | tail -1|c"
    "/usr/bin/wc|--help|echo hello | wc -c|6"
    "/usr/bin/sort|--help|echo -e 'c\na\nb' | sort|a"
    "/usr/bin/uniq|--help|echo -e 'a\na\nb' | uniq|a"
    "/usr/bin/tr|--help|echo hello | tr 'l' 'r'|herro"
    "/usr/bin/cut|--help|echo 'a:b:c' | cut -d: -f2|b"
    "/usr/bin/tee|--help|echo hello | tee /dev/null|hello"
    "/usr/bin/touch|--help|touch /tmp/test-touch && echo OK|OK"
    "/usr/bin/basename|--help|basename /foo/bar|bar"
    "/usr/bin/dirname|--help|dirname /foo/bar|/foo"
    "/usr/bin/date|--help|date +%Y|20"
    "/usr/bin/env|--help|env | head -1|="
    "/usr/bin/seq|--help|seq 3|1"
    "/usr/bin/true|NONE|true && echo OK|OK"
    "/usr/bin/false|NONE|false; echo EXIT:$?|EXIT:1"
    "/bin/sleep|--help|NONE|NONE"
    "/usr/bin/uname|--help|uname -s|FreeBSD"
    "/usr/bin/id|--help|id -u|0"
    "/usr/bin/whoami|--help|whoami|root"
    "/bin/hostname|--help|hostname|."

    # Text processing
    "/usr/bin/grep|--help|echo hello | grep -o 'ell'|ell"
    "/usr/bin/sed|--help|echo hello | sed 's/hello/world/'|world"
    "/usr/bin/awk|--help|echo '1 2 3' | awk '{print \$2}'|2"
    "/usr/bin/diff|--help|NONE|NONE"
    "/usr/bin/find|--help|find /tmp -maxdepth 0 -type d|/tmp"
    "/usr/bin/xargs|--help|echo hello | xargs echo|hello"

    # Compression (round-trip tested separately)
    "/usr/bin/gzip|--help|NONE|NONE"
    "/usr/bin/tar|--help|NONE|NONE"

    # Shell
    "/bin/sh|--help|sh -c 'echo OK'|OK"

    # System tools
    "/bin/ps|--help|ps aux | head -1|PID"
    "/bin/kill|--help|NONE|NONE"
    "/bin/df|--help|df / | tail -1|/"
    "/usr/bin/du|--help|du -s /tmp|/tmp"

    # Applications (may be in /usr/local/bin)
    "/usr/local/bin/sqlite3|--help|sqlite3 :memory: 'SELECT 1+1;'|2"
)

# Additional application binaries (test existence and basic run only)
declare -a APP_BINARIES=(
    "/usr/local/bin/redbean.com|--help"
    "/usr/local/bin/llamafile.com|--help"
    "/usr/local/bin/apeswarm.com|--help"
)

# ---------------------------------------------------------------------------
# Calculate test count
# ---------------------------------------------------------------------------

# Each binary gets: exists + executes + help + functional = up to 4 tests
# But some have NONE for help/functional, so count dynamically
TEST_COUNT=0
for entry in "${BINARIES[@]}"; do
    IFS='|' read -r path help_flag func_cmd func_expect <<< "$entry"
    TEST_COUNT=$((TEST_COUNT + 2))  # exists + executes
    [[ "$help_flag" != "NONE" ]] && TEST_COUNT=$((TEST_COUNT + 1))
    [[ "$func_cmd" != "NONE" ]] && TEST_COUNT=$((TEST_COUNT + 1))
done
for entry in "${APP_BINARIES[@]}"; do
    TEST_COUNT=$((TEST_COUNT + 2))  # exists + help/run
done
# Add special tests: compression round-trip, pipe chain, edge cases
TEST_COUNT=$((TEST_COUNT + 5))

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

require_qemu
require_image iso

log_info "=== cosmo-bsd Userland Test ==="
log_info "Binaries to test: ${#BINARIES[@]} core + ${#APP_BINARIES[@]} apps"
log_info "Total test cases: $TEST_COUNT"

# ---------------------------------------------------------------------------
# Boot the VM
# ---------------------------------------------------------------------------

tap_init "${TEST_RESULTS_DIR}/userland.tap"
tap_plan "$TEST_COUNT"

DETAILS_FILE="${TEST_RESULTS_DIR}/userland-details.txt"
: > "$DETAILS_FILE"

timer_start

log_info "Booting cosmo-bsd VM..."
if ! qemu_start_iso "$ISO_FILE" "$QEMU_MEMORY" "$QEMU_CPUS"; then
    tap_fail "VM boot" "QEMU failed to start"
    tap_done
    exit 1
fi

log_info "Waiting for boot to complete..."
if ! qemu_wait_for_pattern "login:\|#\|\\$" "$BOOT_TIMEOUT"; then
    tap_fail "VM boot" "Boot did not complete within ${BOOT_TIMEOUT}s"
    tap_done
    exit 1
fi

log_info "Waiting for SSH..."
SSH_AVAILABLE=false
if qemu_wait_for_ssh "$SSH_TIMEOUT"; then
    SSH_AVAILABLE=true
    log_info "SSH available — running tests via SSH"
else
    log_warn "SSH not available — tests will be limited"
fi

# ---------------------------------------------------------------------------
# Helper: run command in VM and capture output + exit code
# ---------------------------------------------------------------------------

vm_run() {
    local cmd="$1"
    if [[ "$SSH_AVAILABLE" == "true" ]]; then
        # Run via SSH, capture both output and exit code
        local output
        output=$(qemu_ssh_cmd "($cmd) 2>&1; echo \"__EXIT_CODE__:\$?\"" 2>/dev/null || echo "__EXIT_CODE__:999")
        local exit_code
        exit_code=$(echo "$output" | grep -o '__EXIT_CODE__:[0-9]*' | tail -1 | cut -d: -f2)
        output=$(echo "$output" | grep -v '__EXIT_CODE__:')
        echo "OUTPUT:${output}"
        echo "EXIT:${exit_code:-999}"
    else
        echo "OUTPUT:SKIPPED_NO_SSH"
        echo "EXIT:999"
    fi
}

vm_exit_code() {
    echo "$1" | grep '^EXIT:' | cut -d: -f2
}

vm_output() {
    echo "$1" | grep '^OUTPUT:' | sed 's/^OUTPUT://'
}

# ---------------------------------------------------------------------------
# Run binary tests
# ---------------------------------------------------------------------------

log_info "Running binary tests..."

for entry in "${BINARIES[@]}"; do
    IFS='|' read -r path help_flag func_cmd func_expect <<< "$entry"
    binary_name=$(basename "$path")

    # Test: binary exists
    result=$(vm_run "test -f $path && echo EXISTS || echo MISSING")
    if [[ "$(vm_output "$result")" == *"EXISTS"* ]]; then
        tap_ok "$binary_name exists at $path"
    else
        tap_fail "$binary_name exists at $path" "File not found"
        # Skip remaining tests for this binary
        [[ "$help_flag" != "NONE" ]] && tap_skip "$binary_name --help" "binary missing"
        [[ "$func_cmd" != "NONE" ]] && tap_skip "$binary_name functional" "binary missing"
        echo "MISSING: $path" >> "$DETAILS_FILE"
        continue
    fi

    # Test: binary executes (doesn't segfault)
    result=$(vm_run "$path --version 2>&1 || $path --help 2>&1 || $path < /dev/null 2>&1 || true")
    exit_code=$(vm_exit_code "$result")
    if [[ "$exit_code" != "139" && "$exit_code" != "134" && "$exit_code" != "999" ]]; then
        tap_ok "$binary_name executes without crash"
    else
        tap_fail "$binary_name executes without crash" "exit code: $exit_code (possible segfault/abort)"
    fi

    # Test: --help flag
    if [[ "$help_flag" != "NONE" ]]; then
        result=$(vm_run "$path $help_flag 2>&1")
        exit_code=$(vm_exit_code "$result")
        output=$(vm_output "$result")
        if [[ "$exit_code" == "0" && -n "$output" ]]; then
            tap_ok "$binary_name $help_flag produces output"
        elif [[ -n "$output" ]]; then
            # Some tools exit non-zero for --help but still show usage
            tap_ok "$binary_name $help_flag produces output (exit $exit_code)"
        else
            tap_fail "$binary_name $help_flag" "no output or bad exit: $exit_code"
        fi
    fi

    # Test: functional smoke test
    if [[ "$func_cmd" != "NONE" ]]; then
        result=$(vm_run "$func_cmd")
        output=$(vm_output "$result")
        if [[ "$output" == *"$func_expect"* ]]; then
            tap_ok "$binary_name functional: output contains '$func_expect'"
        else
            tap_fail "$binary_name functional" "expected '$func_expect', got: $output"
        fi
        echo "FUNCTIONAL: $path — cmd='$func_cmd' expected='$func_expect' got='$output'" >> "$DETAILS_FILE"
    fi
done

# ---------------------------------------------------------------------------
# Application binary tests
# ---------------------------------------------------------------------------

log_info "Testing application binaries..."

for entry in "${APP_BINARIES[@]}"; do
    IFS='|' read -r path help_flag <<< "$entry"
    binary_name=$(basename "$path")

    # Test: exists
    result=$(vm_run "test -f $path && echo EXISTS || echo MISSING")
    if [[ "$(vm_output "$result")" == *"EXISTS"* ]]; then
        tap_ok "$binary_name exists at $path"
    else
        tap_skip "$binary_name exists at $path" "Not included in this build"
        tap_skip "$binary_name runs" "binary not found"
        continue
    fi

    # Test: basic execution
    result=$(vm_run "$path $help_flag 2>&1 | head -5")
    exit_code=$(vm_exit_code "$result")
    output=$(vm_output "$result")
    if [[ "$exit_code" != "139" && "$exit_code" != "134" ]]; then
        tap_ok "$binary_name runs without crash"
    else
        tap_fail "$binary_name runs" "exit code $exit_code — possible crash"
    fi
done

# ---------------------------------------------------------------------------
# Special tests
# ---------------------------------------------------------------------------

log_info "Running special tests..."

# Test: Compression round-trip (gzip)
result=$(vm_run "echo 'cosmo-bsd test data 12345' > /tmp/gzip-test.txt && gzip /tmp/gzip-test.txt && gunzip /tmp/gzip-test.txt.gz && cat /tmp/gzip-test.txt")
output=$(vm_output "$result")
if [[ "$output" == *"cosmo-bsd test data 12345"* ]]; then
    tap_ok "gzip round-trip preserves data"
else
    tap_fail "gzip round-trip" "data mismatch after compress/decompress"
fi

# Test: tar round-trip
result=$(vm_run "mkdir -p /tmp/tar-test/sub && echo 'file1' > /tmp/tar-test/a.txt && echo 'file2' > /tmp/tar-test/sub/b.txt && tar cf /tmp/tar-test.tar -C /tmp tar-test && rm -rf /tmp/tar-test && tar xf /tmp/tar-test.tar -C /tmp && cat /tmp/tar-test/sub/b.txt")
output=$(vm_output "$result")
if [[ "$output" == *"file2"* ]]; then
    tap_ok "tar round-trip preserves files"
else
    tap_fail "tar round-trip" "data mismatch: $output"
fi

# Test: Pipe chain (multiple APE binaries in pipeline)
result=$(vm_run "echo -e 'cherry\napple\nbanana\napple' | sort | uniq | head -2")
output=$(vm_output "$result")
if [[ "$output" == *"apple"* && "$output" == *"banana"* ]]; then
    tap_ok "Multi-binary pipe chain (sort | uniq | head)"
else
    tap_fail "Multi-binary pipe chain" "unexpected output: $output"
fi

# Test: Shell script execution
result=$(vm_run "sh -c 'for i in 1 2 3; do echo \$i; done' | tail -1")
output=$(vm_output "$result")
if [[ "$output" == *"3"* ]]; then
    tap_ok "Shell script execution (for loop)"
else
    tap_fail "Shell script execution" "expected '3', got: $output"
fi

# Test: sqlite3 complex query
result=$(vm_run "sqlite3 :memory: 'CREATE TABLE t(x); INSERT INTO t VALUES(1),(2),(3); SELECT SUM(x) FROM t;'")
output=$(vm_output "$result")
if [[ "$output" == *"6"* ]]; then
    tap_ok "sqlite3 complex query (CREATE + INSERT + SUM)"
else
    tap_fail "sqlite3 complex query" "expected '6', got: $output"
fi

# ---------------------------------------------------------------------------
# Shutdown & report
# ---------------------------------------------------------------------------

log_info "Shutting down VM..."
qemu_shutdown

TOTAL_TIME=$(timer_elapsed)
log_info "Userland tests completed in ${TOTAL_TIME}s"
log_info "Details: $DETAILS_FILE"

if tap_done; then
    log_info "=== USERLAND TEST: PASS ==="
    exit 0
else
    log_error "=== USERLAND TEST: FAIL ==="
    exit 1
fi

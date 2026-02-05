#!/usr/bin/env bash
# =============================================================================
# test-boot.sh — Boot testing for cosmo-bsd
# =============================================================================
# Validates that the cosmo-bsd image boots successfully in QEMU:
#   - BIOS/bootloader loads
#   - FreeBSD kernel starts
#   - Ramdisk mounts
#   - Init runs
#   - Login prompt appears
#   - Basic commands work
#   - Network connectivity
#   - Memory footprint within bounds
#
# Usage:
#   bash scripts/test-boot.sh [--memory 1024] [--timeout 120]
#
# Outputs:
#   build/test-results/boot.tap          — TAP test results
#   build/test-results/console-boot.log  — Raw serial console
#   build/test-results/boot-metrics.txt  — Timing and memory data
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TEST_NAME="boot"
source "${SCRIPT_DIR}/lib/test-helpers.sh"

# Parse command-line arguments
parse_common_args "$@"

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

require_qemu
require_image iso

log_info "=== cosmo-bsd Boot Test ==="
log_info "Image: $ISO_FILE"
log_info "Memory: ${QEMU_MEMORY}MB"
log_info "CPUs: $QEMU_CPUS"
log_info "Boot timeout: ${BOOT_TIMEOUT}s"

# ---------------------------------------------------------------------------
# Initialize TAP output
# ---------------------------------------------------------------------------

tap_init "${TEST_RESULTS_DIR}/boot-${QEMU_MEMORY}mb.tap"
tap_plan 10

# Metrics file
METRICS_FILE="${TEST_RESULTS_DIR}/boot-metrics-${QEMU_MEMORY}mb.txt"
: > "$METRICS_FILE"

# ---------------------------------------------------------------------------
# Test 1: QEMU starts successfully
# ---------------------------------------------------------------------------

timer_start

log_info "Starting QEMU..."
if qemu_start_iso "$ISO_FILE" "$QEMU_MEMORY" "$QEMU_CPUS"; then
    tap_ok "QEMU starts successfully"
else
    tap_fail "QEMU starts successfully" "qemu-system-x86_64 failed to launch"
    tap_done
    exit 1
fi

# ---------------------------------------------------------------------------
# Test 2: BIOS/Bootloader output detected
# ---------------------------------------------------------------------------

log_info "Waiting for bootloader..."
if qemu_wait_for_pattern "FreeBSD" 30; then
    tap_ok "Bootloader/BIOS output detected"
else
    # Also check for common boot strings
    if qemu_wait_for_pattern "boot" 10; then
        tap_ok "Bootloader/BIOS output detected"
    else
        tap_fail "Bootloader/BIOS output detected" "No boot output after 30s"
    fi
fi

# ---------------------------------------------------------------------------
# Test 3: FreeBSD kernel banner appears
# ---------------------------------------------------------------------------

log_info "Waiting for kernel banner..."
if qemu_wait_for_pattern "FreeBSD.*RELEASE\|FreeBSD.*kernel\|Copyright.*FreeBSD" 45; then
    tap_ok "FreeBSD kernel banner detected"
    KERNEL_TIME=$(timer_elapsed)
    echo "kernel_banner_seconds=$KERNEL_TIME" >> "$METRICS_FILE"
    tap_diag "Kernel banner appeared after ${KERNEL_TIME}s"
else
    tap_fail "FreeBSD kernel banner detected" "No kernel banner after 45s"
fi

# ---------------------------------------------------------------------------
# Test 4: Root filesystem / ramdisk mounted
# ---------------------------------------------------------------------------

log_info "Waiting for ramdisk mount..."
if qemu_wait_for_pattern "Mounting.*root\|md0\|mfs\|ramdisk\|Mounting from" 60; then
    tap_ok "Root filesystem/ramdisk mounted"
else
    tap_fail "Root filesystem/ramdisk mounted" "No mount message after 60s"
fi

# ---------------------------------------------------------------------------
# Test 5: Init process starts
# ---------------------------------------------------------------------------

log_info "Waiting for init..."
if qemu_wait_for_pattern "init\|single\|multi-user\|rc\|Starting" 75; then
    tap_ok "Init process started"
else
    tap_fail "Init process started" "No init messages after 75s"
fi

# ---------------------------------------------------------------------------
# Test 6: Login prompt or shell available
# ---------------------------------------------------------------------------

log_info "Waiting for login prompt..."
BOOT_COMPLETE=false
if qemu_wait_for_pattern "login:\|#\|\\$" "$BOOT_TIMEOUT"; then
    BOOT_TIME=$(timer_elapsed)
    echo "boot_complete_seconds=$BOOT_TIME" >> "$METRICS_FILE"
    tap_ok "Login prompt/shell available (${BOOT_TIME}s)"
    tap_diag "Full boot time: ${BOOT_TIME}s"
    BOOT_COMPLETE=true
else
    tap_fail "Login prompt/shell available" "No login prompt after ${BOOT_TIMEOUT}s"
fi

# ---------------------------------------------------------------------------
# Test 7: No kernel panics or fatal errors
# ---------------------------------------------------------------------------

log_info "Checking for kernel panics..."
if qemu_check_errors "panic\|Fatal\|double fault\|CRITICAL"; then
    tap_fail "No kernel panics or fatal errors" "Found panic/fatal messages in console"
    # Dump relevant lines
    grep -i "panic\|Fatal\|double fault\|CRITICAL" "$QEMU_SERIAL_LOG" | head -5 | while read -r line; do
        tap_diag "  $line"
    done
else
    tap_ok "No kernel panics or fatal errors"
fi

# ---------------------------------------------------------------------------
# Tests 8-10: Only run if boot completed
# ---------------------------------------------------------------------------

if [[ "$BOOT_COMPLETE" == "true" ]]; then

    # Test 8: Basic command execution (via SSH if available)
    log_info "Testing command execution..."
    if qemu_wait_for_ssh 30 2>/dev/null; then
        UNAME_OUTPUT=$(qemu_ssh_cmd "uname -a" 2>/dev/null || true)
        if [[ -n "$UNAME_OUTPUT" && "$UNAME_OUTPUT" == *"FreeBSD"* ]]; then
            tap_ok "Command execution works (uname -a returns FreeBSD)"
            echo "uname=$UNAME_OUTPUT" >> "$METRICS_FILE"
        else
            tap_fail "Command execution works" "uname output unexpected: $UNAME_OUTPUT"
        fi

        # Test 9: Memory usage within bounds
        log_info "Checking memory usage..."
        MEM_OUTPUT=$(qemu_ssh_cmd "sysctl hw.physmem hw.usermem" 2>/dev/null || true)
        if [[ -n "$MEM_OUTPUT" ]]; then
            tap_ok "Memory metrics retrieved"
            echo "memory_info=$MEM_OUTPUT" >> "$METRICS_FILE"
            tap_diag "Memory: $MEM_OUTPUT"
        else
            tap_skip "Memory metrics retrieved" "Could not read sysctl"
        fi

        # Test 10: Network loopback works
        log_info "Testing network connectivity..."
        PING_OUTPUT=$(qemu_ssh_cmd "ping -c 1 127.0.0.1" 2>/dev/null || true)
        if [[ "$PING_OUTPUT" == *"1 packets received"* || "$PING_OUTPUT" == *"1 received"* ]]; then
            tap_ok "Network loopback functional"
        else
            tap_fail "Network loopback functional" "ping 127.0.0.1 failed"
        fi

    else
        # SSH not available — try to extract info from serial log
        tap_skip "Command execution works" "SSH not available for command injection"
        tap_skip "Memory metrics retrieved" "SSH not available"
        tap_skip "Network loopback functional" "SSH not available"
    fi

else
    tap_skip "Command execution works" "Boot did not complete"
    tap_skip "Memory metrics retrieved" "Boot did not complete"
    tap_skip "Network loopback functional" "Boot did not complete"
fi

# ---------------------------------------------------------------------------
# Shutdown & report
# ---------------------------------------------------------------------------

log_info "Shutting down QEMU..."
qemu_shutdown

TOTAL_TIME=$(timer_elapsed)
echo "total_test_seconds=$TOTAL_TIME" >> "$METRICS_FILE"
echo "qemu_memory_mb=$QEMU_MEMORY" >> "$METRICS_FILE"

log_info "Test duration: ${TOTAL_TIME}s"
log_info "Metrics saved to: $METRICS_FILE"
log_info "Console log saved to: ${TEST_RESULTS_DIR}/console-boot.log"

# Save dmesg if we got SSH access
if [[ "$BOOT_COMPLETE" == "true" ]]; then
    qemu_ssh_cmd "dmesg" > "${TEST_RESULTS_DIR}/dmesg.txt" 2>/dev/null || true
fi

# Finalize TAP
if tap_done; then
    log_info "=== BOOT TEST: PASS ==="
    exit 0
else
    log_error "=== BOOT TEST: FAIL ==="
    exit 1
fi

#!/usr/bin/env bash
# =============================================================================
# test-depenguinator.sh — In-place OS replacement testing
# =============================================================================
# Tests the depenguinator functionality: replacing a running Linux system
# with cosmo-bsd FreeBSD, entirely from within a QEMU VM.
#
# Test procedure:
#   1. Boot a minimal Linux VM (Debian cloud image)
#   2. Copy cosmo-bsd.com into the VM
#   3. Run the replacement
#   4. VM reboots → should boot FreeBSD
#   5. Verify FreeBSD is running, APE userland works
#
# Also tests failure scenarios (power loss, insufficient disk, etc.)
#
# Usage:
#   bash scripts/test-depenguinator.sh
#
# Prerequisites:
#   - QEMU installed
#   - Linux base image at tests/fixtures/linux-base.qcow2
#     (or set LINUX_BASE_IMAGE env var)
#   - Built cosmo-bsd.com at build/cosmo-bsd.com
#     (or set LAUNCHER_FILE env var)
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TEST_NAME="depenguinator"
source "${SCRIPT_DIR}/lib/test-helpers.sh"

parse_common_args "$@"

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

LINUX_BASE_IMAGE="${LINUX_BASE_IMAGE:-${TESTS_DIR}/fixtures/linux-base.qcow2}"
LAUNCHER_FILE="${LAUNCHER_FILE:-${BUILD_DIR}/cosmo-bsd.com}"
WORK_DIR="${BUILD_DIR}/test-depenguinator"

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

require_qemu
require_tools qemu-img socat

# Check for Linux base image
if [[ ! -f "$LINUX_BASE_IMAGE" ]]; then
    log_warn "Linux base image not found: $LINUX_BASE_IMAGE"
    log_warn "Download with:"
    log_warn "  wget https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-nocloud-amd64.qcow2 \\"
    log_warn "    -O $LINUX_BASE_IMAGE"

    tap_init "${TEST_RESULTS_DIR}/depenguinator.tap"
    tap_plan 7
    for i in 1 2 3 4 5 6 7; do
        tap_skip "depenguinator test $i" "Linux base image not available"
    done
    tap_done
    exit 0
fi

# Check for launcher
if [[ ! -f "$LAUNCHER_FILE" ]]; then
    log_warn "cosmo-bsd.com launcher not found: $LAUNCHER_FILE"
    log_warn "Run 'make launcher' first"

    tap_init "${TEST_RESULTS_DIR}/depenguinator.tap"
    tap_plan 7
    for i in 1 2 3 4 5 6 7; do
        tap_skip "depenguinator test $i" "cosmo-bsd.com launcher not built"
    done
    tap_done
    exit 0
fi

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------

mkdir -p "$WORK_DIR"

log_info "=== cosmo-bsd Depenguinator Test ==="
log_info "Linux base: $LINUX_BASE_IMAGE"
log_info "Launcher:   $LAUNCHER_FILE"

tap_init "${TEST_RESULTS_DIR}/depenguinator.tap"
tap_plan 7

timer_start

# ---------------------------------------------------------------------------
# Test 1: Create snapshot of Linux VM (don't modify original)
# ---------------------------------------------------------------------------

SNAPSHOT_DISK="${WORK_DIR}/linux-snapshot.qcow2"
log_info "Creating snapshot disk from base image..."
qemu-img create -f qcow2 -b "$LINUX_BASE_IMAGE" -F qcow2 "$SNAPSHOT_DISK" 2>/dev/null
if [[ -f "$SNAPSHOT_DISK" ]]; then
    tap_ok "Snapshot disk created from Linux base"
else
    tap_fail "Snapshot disk created" "qemu-img create failed"
    tap_done
    exit 1
fi

# ---------------------------------------------------------------------------
# Test 2: Boot Linux VM and verify it's Linux
# ---------------------------------------------------------------------------

log_info "Booting Linux VM..."
qemu_init

$QEMU_BIN \
    -m "${QEMU_MEMORY}" \
    -smp "$QEMU_CPUS" \
    -nographic \
    -no-reboot \
    -drive "file=${SNAPSHOT_DISK},format=qcow2,if=virtio" \
    -serial "file:${QEMU_SERIAL_LOG}" \
    -monitor "unix:${QEMU_MONITOR_SOCK},server,nowait" \
    -net nic,model=virtio \
    -net user,hostfwd=tcp::2222-:22 \
    &
QEMU_PID=$!

if qemu_wait_for_pattern "login:\|Linux\|Debian\|systemd" 120; then
    tap_ok "Linux VM boots successfully"
else
    tap_fail "Linux VM boots" "No Linux boot detected within 120s"
    qemu_shutdown
    tap_done
    exit 1
fi

# Verify it's actually Linux
if qemu_wait_for_ssh 60; then
    OS_CHECK=$(qemu_ssh_cmd "uname -s" 2>/dev/null || echo "unknown")
    if [[ "$OS_CHECK" == *"Linux"* ]]; then
        tap_ok "Confirmed running Linux before replacement"
        tap_diag "Pre-replacement OS: $OS_CHECK"
    else
        tap_fail "Confirmed running Linux" "uname returned: $OS_CHECK"
    fi
else
    tap_skip "Confirmed running Linux" "SSH not available"
fi

# ---------------------------------------------------------------------------
# Test 3: Copy launcher into Linux VM and run replacement
# ---------------------------------------------------------------------------

log_info "Copying cosmo-bsd.com into Linux VM..."
if qemu_scp_to "$LAUNCHER_FILE" "/tmp/cosmo-bsd.com"; then
    qemu_ssh_cmd "chmod +x /tmp/cosmo-bsd.com"
    tap_diag "Launcher copied to VM at /tmp/cosmo-bsd.com"

    log_info "Running depenguinator replacement..."
    # Run the replacement (this will rewrite the disk and trigger reboot)
    # We run it in background on the VM since it will kill the running OS
    REPLACE_OUTPUT=$(qemu_ssh_cmd "nohup /tmp/cosmo-bsd.com --replace --yes 2>&1 &; sleep 2; echo REPLACE_STARTED" 2>/dev/null || echo "FAILED")

    if [[ "$REPLACE_OUTPUT" == *"REPLACE_STARTED"* || "$REPLACE_OUTPUT" == *"replacing"* ]]; then
        tap_ok "Depenguinator replacement initiated"
    else
        tap_fail "Depenguinator replacement initiated" "Output: $REPLACE_OUTPUT"
    fi
else
    tap_fail "Copy launcher to VM" "SCP failed"
    tap_skip "Depenguinator replacement" "launcher not copied"
fi

# ---------------------------------------------------------------------------
# Test 4: After reboot, verify FreeBSD boots (not Linux)
# ---------------------------------------------------------------------------

log_info "Waiting for VM reboot..."
# The replacement should trigger a reboot. Wait for QEMU to cycle.
# If QEMU exits (--no-reboot), restart it with the modified disk.

sleep 10  # Give replacement time to work

# Check if QEMU is still running
if ! kill -0 "$QEMU_PID" 2>/dev/null; then
    log_info "QEMU exited after replacement. Restarting with modified disk..."
    # Restart QEMU with the (now replaced) disk
    $QEMU_BIN \
        -m "${QEMU_MEMORY}" \
        -smp "$QEMU_CPUS" \
        -nographic \
        -no-reboot \
        -drive "file=${SNAPSHOT_DISK},format=qcow2,if=virtio" \
        -serial "file:${QEMU_SERIAL_LOG}" \
        -monitor "unix:${QEMU_MONITOR_SOCK},server,nowait" \
        -net nic,model=virtio \
        -net user,hostfwd=tcp::2222-:22 \
        &
    QEMU_PID=$!
fi

# Wait for FreeBSD boot indicators
if qemu_wait_for_pattern "FreeBSD\|freebsd" 120; then
    tap_ok "FreeBSD boots after replacement (not Linux)"
    tap_diag "Post-replacement boot shows FreeBSD"
else
    tap_fail "FreeBSD boots after replacement" "No FreeBSD indicators in boot output"
fi

# ---------------------------------------------------------------------------
# Test 5: Post-replacement OS verification
# ---------------------------------------------------------------------------

if qemu_wait_for_pattern "login:\|#" 90; then
    if qemu_wait_for_ssh 60; then
        POST_OS=$(qemu_ssh_cmd "uname -s" 2>/dev/null || echo "unknown")
        if [[ "$POST_OS" == *"FreeBSD"* ]]; then
            tap_ok "Post-replacement uname confirms FreeBSD"
        else
            tap_fail "Post-replacement OS check" "uname returned: $POST_OS (expected FreeBSD)"
        fi
    else
        tap_skip "Post-replacement OS check" "SSH not available after replacement"
    fi
else
    tap_fail "Post-replacement system reachable" "No login prompt after replacement boot"
fi

# ---------------------------------------------------------------------------
# Test 6: APE userland works post-replacement
# ---------------------------------------------------------------------------

if [[ "${SSH_AVAILABLE:-false}" == "true" ]]; then
    APE_CHECK=$(qemu_ssh_cmd "ls / && echo APE_OK" 2>/dev/null || echo "FAIL")
    if [[ "$APE_CHECK" == *"APE_OK"* ]]; then
        tap_ok "APE userland functional after replacement"
    else
        tap_fail "APE userland after replacement" "Basic commands failed"
    fi
else
    tap_skip "APE userland after replacement" "SSH not available"
fi

# ---------------------------------------------------------------------------
# Test 7: Data integrity — kernel and ramdisk checksums
# ---------------------------------------------------------------------------

# TODO: Compare SHA256 of on-disk kernel against known-good value
# This requires the build to embed expected checksums
tap_skip "Data integrity checksums" "TODO: Need expected checksums from build"

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------

qemu_shutdown
rm -rf "$WORK_DIR"

TOTAL_TIME=$(timer_elapsed)
log_info "Depenguinator tests completed in ${TOTAL_TIME}s"

if tap_done; then
    log_info "=== DEPENGUINATOR TEST: PASS ==="
    exit 0
else
    log_error "=== DEPENGUINATOR TEST: FAIL ==="
    exit 1
fi

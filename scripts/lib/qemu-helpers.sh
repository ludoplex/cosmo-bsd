#!/usr/bin/env bash
# =============================================================================
# qemu-helpers.sh — QEMU VM lifecycle management for testing
# =============================================================================
# Provides functions to start, manage, and interact with QEMU VMs
# via serial console for headless CI testing.
#
# Usage:
#   source scripts/lib/qemu-helpers.sh
#   qemu_start_iso "build/image/cosmo-bsd.iso" 1024 2
#   qemu_wait_for_pattern "login:" 120
#   qemu_send_command "root"
#   qemu_send_command "ls /"
#   output=$(qemu_capture_command "uname -a")
#   qemu_shutdown
# =============================================================================

QEMU_BIN="${QEMU_BIN:-qemu-system-x86_64}"
QEMU_PID=""
QEMU_SERIAL_LOG=""
QEMU_MONITOR_SOCK=""
QEMU_SERIAL_SOCK=""
_QEMU_TMPDIR=""

# ---------------------------------------------------------------------------
# Initialization & cleanup
# ---------------------------------------------------------------------------

qemu_init() {
    _QEMU_TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/cosmo-bsd-test.XXXXXX")
    QEMU_SERIAL_LOG="${_QEMU_TMPDIR}/serial.log"
    QEMU_MONITOR_SOCK="${_QEMU_TMPDIR}/monitor.sock"
    QEMU_SERIAL_SOCK="${_QEMU_TMPDIR}/serial.sock"
    : > "$QEMU_SERIAL_LOG"

    # Ensure cleanup on exit
    trap qemu_cleanup EXIT INT TERM
}

qemu_cleanup() {
    if [[ -n "$QEMU_PID" ]] && kill -0 "$QEMU_PID" 2>/dev/null; then
        echo "# Cleaning up QEMU (PID $QEMU_PID)..." >&2
        kill "$QEMU_PID" 2>/dev/null
        wait "$QEMU_PID" 2>/dev/null
    fi
    if [[ -n "$_QEMU_TMPDIR" && -d "$_QEMU_TMPDIR" ]]; then
        # Copy serial log to test results if output dir is set
        if [[ -n "${TEST_RESULTS_DIR:-}" ]]; then
            mkdir -p "$TEST_RESULTS_DIR"
            cp "$QEMU_SERIAL_LOG" "${TEST_RESULTS_DIR}/console-${TEST_NAME:-unknown}.log" 2>/dev/null
        fi
        rm -rf "$_QEMU_TMPDIR"
    fi
}

# ---------------------------------------------------------------------------
# Start QEMU
# ---------------------------------------------------------------------------

# Start QEMU with an ISO image
# Args: $1=iso_path $2=memory_mb $3=cpus $4=extra_args
qemu_start_iso() {
    local iso_path="$1"
    local memory="${2:-1024}"
    local cpus="${3:-2}"
    local extra_args="${4:-}"

    qemu_init

    if [[ ! -f "$iso_path" ]]; then
        echo "ERROR: ISO not found: $iso_path" >&2
        return 1
    fi

    $QEMU_BIN \
        -m "$memory" \
        -smp "$cpus" \
        -nographic \
        -no-reboot \
        -boot d \
        -cdrom "$iso_path" \
        -serial "file:${QEMU_SERIAL_LOG}" \
        -monitor "unix:${QEMU_MONITOR_SOCK},server,nowait" \
        -net nic,model=virtio \
        -net user,hostfwd=tcp::2222-:22,hostfwd=tcp::8080-:8080,hostfwd=tcp::8081-:8081 \
        $extra_args \
        &
    QEMU_PID=$!

    # Verify QEMU actually started
    sleep 1
    if ! kill -0 "$QEMU_PID" 2>/dev/null; then
        echo "ERROR: QEMU failed to start" >&2
        return 1
    fi

    echo "# QEMU started (PID $QEMU_PID, ${memory}MB RAM, ${cpus} CPUs)" >&2
    return 0
}

# Start QEMU with a raw disk image
# Args: $1=img_path $2=memory_mb $3=cpus $4=extra_args
qemu_start_raw() {
    local img_path="$1"
    local memory="${2:-1024}"
    local cpus="${3:-2}"
    local extra_args="${4:-}"

    qemu_init

    if [[ ! -f "$img_path" ]]; then
        echo "ERROR: Disk image not found: $img_path" >&2
        return 1
    fi

    $QEMU_BIN \
        -m "$memory" \
        -smp "$cpus" \
        -nographic \
        -no-reboot \
        -drive "file=${img_path},format=raw,if=virtio" \
        -serial "file:${QEMU_SERIAL_LOG}" \
        -monitor "unix:${QEMU_MONITOR_SOCK},server,nowait" \
        -net nic,model=virtio \
        -net user,hostfwd=tcp::2222-:22,hostfwd=tcp::8080-:8080,hostfwd=tcp::8081-:8081 \
        $extra_args \
        &
    QEMU_PID=$!

    sleep 1
    if ! kill -0 "$QEMU_PID" 2>/dev/null; then
        echo "ERROR: QEMU failed to start" >&2
        return 1
    fi

    echo "# QEMU started (PID $QEMU_PID, ${memory}MB RAM, ${cpus} CPUs)" >&2
    return 0
}

# ---------------------------------------------------------------------------
# Serial console interaction
# ---------------------------------------------------------------------------

# Wait for a pattern to appear in serial output
# Args: $1=pattern $2=timeout_seconds
# Returns: 0 if pattern found, 1 if timeout
qemu_wait_for_pattern() {
    local pattern="$1"
    local timeout="${2:-120}"
    local elapsed=0

    echo "# Waiting for pattern: '$pattern' (timeout: ${timeout}s)" >&2

    while [[ $elapsed -lt $timeout ]]; do
        if ! kill -0 "$QEMU_PID" 2>/dev/null; then
            echo "# ERROR: QEMU process died while waiting for '$pattern'" >&2
            return 1
        fi
        if grep -q "$pattern" "$QEMU_SERIAL_LOG" 2>/dev/null; then
            echo "# Pattern '$pattern' found after ${elapsed}s" >&2
            return 0
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done

    echo "# TIMEOUT: Pattern '$pattern' not found after ${timeout}s" >&2
    echo "# Last 20 lines of serial output:" >&2
    tail -20 "$QEMU_SERIAL_LOG" >&2
    return 1
}

# Send a command to the QEMU monitor
# Args: $1=command
qemu_monitor_cmd() {
    local cmd="$1"
    echo "$cmd" | socat - "UNIX-CONNECT:${QEMU_MONITOR_SOCK}" 2>/dev/null
}

# Send a key sequence to the VM via monitor (for typing at serial console)
# This is a fallback when expect-based interaction isn't available
# Args: $1=string to type
qemu_send_keys() {
    local str="$1"
    for (( i=0; i<${#str}; i++ )); do
        local char="${str:$i:1}"
        qemu_monitor_cmd "sendkey $char"
        sleep 0.05
    done
    qemu_monitor_cmd "sendkey ret"
}

# Graceful shutdown via QEMU monitor
qemu_shutdown() {
    echo "# Sending shutdown to QEMU..." >&2
    qemu_monitor_cmd "system_powerdown"
    # Wait up to 30s for graceful shutdown
    local timeout=30
    local elapsed=0
    while [[ $elapsed -lt $timeout ]] && kill -0 "$QEMU_PID" 2>/dev/null; do
        sleep 1
        elapsed=$((elapsed + 1))
    done
    # Force kill if still running
    if kill -0 "$QEMU_PID" 2>/dev/null; then
        echo "# Force killing QEMU..." >&2
        kill -9 "$QEMU_PID" 2>/dev/null
    fi
    wait "$QEMU_PID" 2>/dev/null
    QEMU_PID=""
}

# Force kill (for failure testing)
qemu_kill() {
    echo "# Force killing QEMU (PID $QEMU_PID)..." >&2
    kill -9 "$QEMU_PID" 2>/dev/null
    wait "$QEMU_PID" 2>/dev/null
    QEMU_PID=""
}

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

# Get the full serial console log
qemu_get_serial_log() {
    cat "$QEMU_SERIAL_LOG"
}

# Get boot time (seconds from start to pattern)
# Must be called after qemu_wait_for_pattern
qemu_get_boot_time() {
    # Parsed from serial log timestamps if available
    # Fallback: wall-clock time tracked in wait function
    echo "${_QEMU_BOOT_TIME:-unknown}"
}

# Check if a specific error pattern exists in serial output
# Args: $1=error_pattern
qemu_check_errors() {
    local pattern="$1"
    if grep -qi "$pattern" "$QEMU_SERIAL_LOG" 2>/dev/null; then
        return 0  # Error found
    fi
    return 1  # No error
}

# Count occurrences of a pattern in serial output
qemu_count_pattern() {
    local pattern="$1"
    grep -c "$pattern" "$QEMU_SERIAL_LOG" 2>/dev/null || echo "0"
}

# ---------------------------------------------------------------------------
# SSH interaction (when VM has SSH and port forwarding)
# ---------------------------------------------------------------------------

# Wait for SSH to become available
# Args: $1=timeout_seconds
qemu_wait_for_ssh() {
    local timeout="${1:-60}"
    local elapsed=0
    echo "# Waiting for SSH on localhost:2222 (timeout: ${timeout}s)" >&2

    while [[ $elapsed -lt $timeout ]]; do
        if ssh -o ConnectTimeout=2 -o StrictHostKeyChecking=no \
               -o UserKnownHostsFile=/dev/null \
               -p 2222 root@localhost echo "SSH_OK" 2>/dev/null | grep -q "SSH_OK"; then
            echo "# SSH available after ${elapsed}s" >&2
            return 0
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done

    echo "# TIMEOUT: SSH not available after ${timeout}s" >&2
    return 1
}

# Run a command over SSH and return output
# Args: $1=command
qemu_ssh_cmd() {
    local cmd="$1"
    ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -p 2222 root@localhost "$cmd" 2>/dev/null
}

# Copy a file into the VM via SCP
# Args: $1=local_path $2=remote_path
qemu_scp_to() {
    local local_path="$1"
    local remote_path="$2"
    scp -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -P 2222 "$local_path" "root@localhost:${remote_path}" 2>/dev/null
}

# Copy a file from the VM via SCP
# Args: $1=remote_path $2=local_path
qemu_scp_from() {
    local remote_path="$1"
    local local_path="$2"
    scp -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -P 2222 "root@localhost:${remote_path}" "$local_path" 2>/dev/null
}

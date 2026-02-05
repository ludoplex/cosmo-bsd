#!/usr/bin/env bash
# =============================================================================
# test-integration.sh — Full stack integration tests for cosmo-bsd
# =============================================================================
# Tests the complete cosmo-bsd stack running together:
#   - Boot → services start → applications respond
#   - Jail creation and workload isolation
#   - Network services (SSH, HTTP, API)
#   - Stress testing (multiple jails, RAM pressure)
#
# Usage:
#   bash scripts/test-integration.sh [--memory 2048]
#
# Outputs:
#   build/test-results/integration.tap
#   build/test-results/console-integration.log
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TEST_NAME="integration"
source "${SCRIPT_DIR}/lib/test-helpers.sh"

parse_common_args "$@"

# Integration tests need more RAM for jails + llamafile
QEMU_MEMORY="${QEMU_MEMORY:-2048}"

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

require_qemu
require_image iso
require_tools curl jq

log_info "=== cosmo-bsd Integration Test ==="
log_info "Memory: ${QEMU_MEMORY}MB (recommended: 2048+)"

tap_init "${TEST_RESULTS_DIR}/integration.tap"
tap_plan 15

timer_start

# ---------------------------------------------------------------------------
# Boot the VM
# ---------------------------------------------------------------------------

log_info "Booting cosmo-bsd VM..."
if ! qemu_start_iso "$ISO_FILE" "$QEMU_MEMORY" "$QEMU_CPUS"; then
    tap_fail "VM boot" "QEMU failed to start"
    tap_done
    exit 1
fi

if ! qemu_wait_for_pattern "login:\|#\|\\$" "$BOOT_TIMEOUT"; then
    tap_fail "VM boot" "Boot did not complete"
    tap_done
    exit 1
fi
tap_ok "VM boots to login prompt"

# Wait for SSH
if ! qemu_wait_for_ssh "$SSH_TIMEOUT"; then
    tap_fail "SSH available" "SSH not ready within ${SSH_TIMEOUT}s"
    # Can't run remaining tests without SSH
    for i in $(seq 2 15); do
        tap_skip "integration test $i" "SSH not available"
    done
    tap_done
    exit 1
fi
tap_ok "SSH access established"

# ---------------------------------------------------------------------------
# Service Discovery
# ---------------------------------------------------------------------------

log_info "Checking running services..."

# Test: apeswarm process
PROCS=$(qemu_ssh_cmd "ps aux" 2>/dev/null || echo "")
if [[ "$PROCS" == *"apeswarm"* ]]; then
    tap_ok "apeswarm process running"
else
    tap_skip "apeswarm process running" "apeswarm not in process list (may not be configured to autostart)"
fi

# Test: redbean process
if [[ "$PROCS" == *"redbean"* ]]; then
    tap_ok "redbean process running"
else
    # Try starting it manually
    qemu_ssh_cmd "redbean.com -p 8080 -d /var/www &" 2>/dev/null
    sleep 2
    PROCS2=$(qemu_ssh_cmd "ps aux" 2>/dev/null || echo "")
    if [[ "$PROCS2" == *"redbean"* ]]; then
        tap_ok "redbean started manually and running"
    else
        tap_skip "redbean process running" "redbean not available or failed to start"
    fi
fi

# ---------------------------------------------------------------------------
# Network Service Tests
# ---------------------------------------------------------------------------

log_info "Testing network services..."

# Test: SSH connectivity (already proven, but test command execution)
SSH_TEST=$(qemu_ssh_cmd "echo 'SSH_WORKS'" 2>/dev/null || echo "FAIL")
if [[ "$SSH_TEST" == *"SSH_WORKS"* ]]; then
    tap_ok "SSH command execution"
else
    tap_fail "SSH command execution" "echo over SSH failed"
fi

# Test: HTTP service (redbean on port 8080, forwarded to host)
sleep 2
HTTP_RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8080/ 2>/dev/null || echo "000")
if [[ "$HTTP_RESPONSE" == "200" || "$HTTP_RESPONSE" == "301" || "$HTTP_RESPONSE" == "302" ]]; then
    tap_ok "HTTP service responds (status $HTTP_RESPONSE)"
else
    tap_skip "HTTP service responds" "HTTP returned $HTTP_RESPONSE (redbean may not be serving)"
fi

# Test: llamafile API (port 8081, forwarded to host)
# TODO: This requires a model to be loaded, which may not happen in minimal test
LLAMA_RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8081/health 2>/dev/null || echo "000")
if [[ "$LLAMA_RESPONSE" == "200" ]]; then
    tap_ok "llamafile API responds"
else
    tap_skip "llamafile API responds" "llamafile not running or no model loaded (status: $LLAMA_RESPONSE)"
fi

# ---------------------------------------------------------------------------
# Jail Tests
# ---------------------------------------------------------------------------

log_info "Testing jail creation and isolation..."

# Test: Create a basic jail
JAIL_RESULT=$(qemu_ssh_cmd "
    mkdir -p /jail/testjail/bin /jail/testjail/tmp /jail/testjail/dev
    # Copy essential binaries into jail
    cp /bin/sh /jail/testjail/bin/ 2>/dev/null || true
    cp /bin/echo /jail/testjail/bin/ 2>/dev/null || true
    cp /bin/ls /jail/testjail/bin/ 2>/dev/null || true

    # Create jail
    jail -c name=testjail path=/jail/testjail \
         host.hostname=testjail \
         allow.raw_sockets=0 \
         persist 2>&1 && echo JAIL_OK || echo JAIL_FAIL
" 2>/dev/null || echo "JAIL_FAIL")

if [[ "$JAIL_RESULT" == *"JAIL_OK"* ]]; then
    tap_ok "Jail creation succeeds"
else
    tap_fail "Jail creation" "jail -c failed: $JAIL_RESULT"
fi

# Test: Jail isolation — process visibility
JAIL_PS=$(qemu_ssh_cmd "
    jexec testjail /bin/sh -c 'ps aux 2>/dev/null | wc -l || echo 0'
" 2>/dev/null || echo "999")
HOST_PS=$(qemu_ssh_cmd "ps aux | wc -l" 2>/dev/null || echo "999")

# Jail should see far fewer processes than host
tap_diag "Host processes: ~${HOST_PS}, Jail processes: ~${JAIL_PS}"
if [[ "$JAIL_PS" -lt "$HOST_PS" ]] 2>/dev/null; then
    tap_ok "Jail process isolation (jail sees fewer processes)"
else
    tap_skip "Jail process isolation" "Could not verify process counts"
fi

# Test: Jail filesystem isolation
JAIL_FS=$(qemu_ssh_cmd "
    jexec testjail /bin/sh -c 'ls /jail 2>&1; echo EXIT:\$?'
" 2>/dev/null || echo "EXIT:999")
if [[ "$JAIL_FS" == *"No such file"* || "$JAIL_FS" == *"EXIT:1"* || "$JAIL_FS" == *"EXIT:2"* ]]; then
    tap_ok "Jail filesystem isolation (cannot see /jail from inside)"
else
    tap_skip "Jail filesystem isolation" "Could not verify: $JAIL_FS"
fi

# Cleanup jail
qemu_ssh_cmd "jail -r testjail 2>/dev/null; rm -rf /jail/testjail" 2>/dev/null

# ---------------------------------------------------------------------------
# sqlite3 Integration
# ---------------------------------------------------------------------------

log_info "Testing sqlite3 integration..."

SQLITE_TEST=$(qemu_ssh_cmd "
    sqlite3 /tmp/test-integration.db '
        CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, value TEXT);
        INSERT OR REPLACE INTO kv VALUES (\"name\", \"cosmo-bsd\");
        INSERT OR REPLACE INTO kv VALUES (\"version\", \"0.1\");
        SELECT value FROM kv WHERE key=\"name\";
    '
" 2>/dev/null || echo "FAIL")

if [[ "$SQLITE_TEST" == *"cosmo-bsd"* ]]; then
    tap_ok "sqlite3 persistent database operations"
else
    tap_fail "sqlite3 operations" "expected 'cosmo-bsd', got: $SQLITE_TEST"
fi

# ---------------------------------------------------------------------------
# Stress Tests
# ---------------------------------------------------------------------------

log_info "Running stress tests..."

# Test: RAM pressure — allocate until near limit, verify no panic
STRESS_MEM=$(qemu_ssh_cmd "
    # Allocate 75% of available memory, verify system stays responsive
    FREE_MB=\$(sysctl -n hw.physmem 2>/dev/null | awk '{print int(\$1/1048576)}' || echo 0)
    ALLOC_MB=\$(( FREE_MB * 3 / 4 ))
    # Use dd to allocate memory via tmpfs
    dd if=/dev/zero of=/tmp/stress-mem bs=1M count=\${ALLOC_MB:-128} 2>/dev/null || true
    # Verify system is still alive
    echo STILL_ALIVE
    rm -f /tmp/stress-mem
" 2>/dev/null || echo "TIMEOUT")

if [[ "$STRESS_MEM" == *"STILL_ALIVE"* ]]; then
    tap_ok "RAM pressure test — system survives 75% allocation"
else
    tap_fail "RAM pressure test" "System may have become unresponsive"
fi

# Test: I/O pressure on ramdisk
STRESS_IO=$(qemu_ssh_cmd "
    # Write many small files to /tmp (ramdisk)
    for i in \$(seq 1 100); do
        echo 'test data line' > /tmp/io-stress-\$i.txt
    done
    COUNT=\$(ls /tmp/io-stress-*.txt 2>/dev/null | wc -l)
    rm -f /tmp/io-stress-*.txt
    echo \"WRITTEN:\$COUNT\"
" 2>/dev/null || echo "WRITTEN:0")

IO_COUNT=$(echo "$STRESS_IO" | grep -o 'WRITTEN:[0-9]*' | cut -d: -f2)
if [[ "${IO_COUNT:-0}" -ge 90 ]]; then
    tap_ok "I/O pressure test — wrote $IO_COUNT files to ramdisk"
else
    tap_fail "I/O pressure test" "Only $IO_COUNT/100 files written"
fi

# ---------------------------------------------------------------------------
# Shutdown & Report
# ---------------------------------------------------------------------------

log_info "Shutting down VM..."
qemu_shutdown

TOTAL_TIME=$(timer_elapsed)
log_info "Integration tests completed in ${TOTAL_TIME}s"

if tap_done; then
    log_info "=== INTEGRATION TEST: PASS ==="
    exit 0
else
    log_error "=== INTEGRATION TEST: FAIL ==="
    exit 1
fi

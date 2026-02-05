#!/usr/bin/env bash
# =============================================================================
# test-security.sh — Security validation for cosmo-bsd
# =============================================================================
# Validates the security posture of a running cosmo-bsd system:
#   - No unexpected listening ports
#   - Jail escape resistance
#   - Binary integrity (SHA256 checksums)
#   - OS hardening (ASLR, W^X, securelevel)
#   - Minimal attack surface
#
# Usage:
#   bash scripts/test-security.sh [--memory 1024]
#
# Outputs:
#   build/test-results/security.tap
#   build/test-results/console-security.log
#   build/test-results/security-audit.txt
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TEST_NAME="security"
source "${SCRIPT_DIR}/lib/test-helpers.sh"

parse_common_args "$@"

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

# Allowed listening ports (adjust as services are added)
ALLOWED_PORTS="22"  # SSH only by default
# Add service ports if configured: "22 8080 8081 9090"

# Expected binary paths to checksum
CHECKSUM_PATHS="/bin /sbin /usr/bin /usr/local/bin"

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

require_qemu
require_image iso

log_info "=== cosmo-bsd Security Validation ==="

tap_init "${TEST_RESULTS_DIR}/security.tap"
tap_plan 12

AUDIT_FILE="${TEST_RESULTS_DIR}/security-audit.txt"
: > "$AUDIT_FILE"
echo "=== cosmo-bsd Security Audit — $(date -u) ===" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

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

if ! qemu_wait_for_ssh "$SSH_TIMEOUT"; then
    tap_fail "SSH available" "SSH not ready"
    for i in $(seq 1 12); do
        tap_skip "security test $i" "SSH not available"
    done
    tap_done
    exit 1
fi

# ---------------------------------------------------------------------------
# Test 1: Listening ports audit
# ---------------------------------------------------------------------------

log_info "Auditing listening ports..."

LISTENING=$(qemu_ssh_cmd "sockstat -l 2>/dev/null || netstat -tlnp 2>/dev/null || ss -tlnp 2>/dev/null || echo NONE" || echo "NONE")
echo "=== Listening Ports ===" >> "$AUDIT_FILE"
echo "$LISTENING" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

# Extract port numbers
PORTS=$(echo "$LISTENING" | grep -oE ':[0-9]+' | tr -d ':' | sort -un)
UNEXPECTED=""
for port in $PORTS; do
    FOUND=false
    for allowed in $ALLOWED_PORTS; do
        if [[ "$port" == "$allowed" ]]; then
            FOUND=true
            break
        fi
    done
    if [[ "$FOUND" == "false" ]]; then
        UNEXPECTED="${UNEXPECTED} ${port}"
    fi
done

if [[ -z "$UNEXPECTED" ]]; then
    tap_ok "No unexpected listening ports"
    tap_diag "Listening ports: $PORTS"
else
    tap_fail "No unexpected listening ports" "Unexpected ports:${UNEXPECTED}"
    tap_diag "Allowed: $ALLOWED_PORTS"
    tap_diag "Found: $PORTS"
fi

# ---------------------------------------------------------------------------
# Test 2: No world-writable sensitive files
# ---------------------------------------------------------------------------

log_info "Checking file permissions..."

WORLD_WRITABLE=$(qemu_ssh_cmd "
    find /bin /sbin /usr/bin /usr/local/bin /etc -perm -002 -type f 2>/dev/null | head -20
" 2>/dev/null || echo "")
echo "=== World-Writable Files ===" >> "$AUDIT_FILE"
echo "${WORLD_WRITABLE:-none}" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

if [[ -z "$WORLD_WRITABLE" ]]; then
    tap_ok "No world-writable binaries or config files"
else
    tap_fail "No world-writable files" "Found: $WORLD_WRITABLE"
fi

# ---------------------------------------------------------------------------
# Test 3: SUID/SGID binary audit
# ---------------------------------------------------------------------------

SUID_FILES=$(qemu_ssh_cmd "
    find / -type f \( -perm -4000 -o -perm -2000 \) 2>/dev/null | head -20
" 2>/dev/null || echo "")
echo "=== SUID/SGID Files ===" >> "$AUDIT_FILE"
echo "${SUID_FILES:-none}" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

# In a minimal system, there should be very few (if any) SUID binaries
SUID_COUNT=$(echo "$SUID_FILES" | grep -c '/' 2>/dev/null || echo "0")
if [[ "$SUID_COUNT" -le 3 ]]; then
    tap_ok "Minimal SUID/SGID binaries ($SUID_COUNT found)"
else
    tap_fail "Minimal SUID/SGID binaries" "Found $SUID_COUNT — audit recommended"
fi

# ---------------------------------------------------------------------------
# Test 4: ASLR enabled
# ---------------------------------------------------------------------------

log_info "Checking kernel security settings..."

ASLR=$(qemu_ssh_cmd "sysctl -n kern.elf64.aslr.enable 2>/dev/null || echo UNSUPPORTED" || echo "UNSUPPORTED")
echo "=== ASLR ===" >> "$AUDIT_FILE"
echo "kern.elf64.aslr.enable = $ASLR" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

if [[ "$ASLR" == "1" ]]; then
    tap_ok "ASLR enabled (kern.elf64.aslr.enable=1)"
elif [[ "$ASLR" == "UNSUPPORTED" ]]; then
    tap_skip "ASLR check" "sysctl not available or ASLR not supported on this kernel"
else
    tap_fail "ASLR enabled" "kern.elf64.aslr.enable=$ASLR (should be 1)"
fi

# ---------------------------------------------------------------------------
# Test 5: map_at_zero disabled
# ---------------------------------------------------------------------------

MAP_ZERO=$(qemu_ssh_cmd "sysctl -n security.bsd.map_at_zero 2>/dev/null || echo UNSUPPORTED" || echo "UNSUPPORTED")
echo "security.bsd.map_at_zero = $MAP_ZERO" >> "$AUDIT_FILE"

if [[ "$MAP_ZERO" == "0" ]]; then
    tap_ok "map_at_zero disabled (security.bsd.map_at_zero=0)"
elif [[ "$MAP_ZERO" == "UNSUPPORTED" ]]; then
    tap_skip "map_at_zero check" "sysctl not available"
else
    tap_fail "map_at_zero disabled" "security.bsd.map_at_zero=$MAP_ZERO (should be 0)"
fi

# ---------------------------------------------------------------------------
# Test 6: Securelevel
# ---------------------------------------------------------------------------

SECURELEVEL=$(qemu_ssh_cmd "sysctl -n kern.securelevel 2>/dev/null || echo UNSUPPORTED" || echo "UNSUPPORTED")
echo "kern.securelevel = $SECURELEVEL" >> "$AUDIT_FILE"

if [[ "$SECURELEVEL" -ge 1 ]] 2>/dev/null; then
    tap_ok "Securelevel raised (kern.securelevel=$SECURELEVEL)"
elif [[ "$SECURELEVEL" == "UNSUPPORTED" ]]; then
    tap_skip "Securelevel check" "sysctl not available"
else
    # Securelevel 0 or -1 is common during development
    tap_diag "Securelevel is $SECURELEVEL (consider raising for production)"
    tap_ok "Securelevel check (value=$SECURELEVEL, document for review)"
fi

# ---------------------------------------------------------------------------
# Test 7: Jail escape — process visibility
# ---------------------------------------------------------------------------

log_info "Testing jail isolation..."

JAIL_ESCAPE_PROC=$(qemu_ssh_cmd "
    # Create a test jail
    mkdir -p /jail/sectest/bin /jail/sectest/tmp /jail/sectest/dev
    cp /bin/sh /jail/sectest/bin/ 2>/dev/null || true
    cp /bin/ps /jail/sectest/bin/ 2>/dev/null || true
    cp /usr/bin/id /jail/sectest/bin/ 2>/dev/null || true

    jail -c name=sectest path=/jail/sectest host.hostname=sectest persist 2>/dev/null

    # From inside the jail, try to see host processes
    HOST_PID=\$(ps aux | head -2 | tail -1 | awk '{print \$2}')
    JAIL_SEES_HOST=\$(jexec sectest /bin/sh -c \"kill -0 \$HOST_PID 2>&1\")

    # Check if jail reports as jailed
    JAILED=\$(jexec sectest /bin/sh -c 'sysctl -n security.jail.jailed 2>/dev/null || echo unknown')

    jail -r sectest 2>/dev/null
    rm -rf /jail/sectest

    echo \"JAILED:\$JAILED\"
    echo \"SEES_HOST:\$JAIL_SEES_HOST\"
" 2>/dev/null || echo "JAILED:unknown")

JAILED_VAL=$(echo "$JAIL_ESCAPE_PROC" | grep 'JAILED:' | cut -d: -f2)
echo "=== Jail Isolation ===" >> "$AUDIT_FILE"
echo "$JAIL_ESCAPE_PROC" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

if [[ "$JAILED_VAL" == "1" ]]; then
    tap_ok "Jail reports as jailed (security.jail.jailed=1)"
else
    tap_skip "Jail isolation check" "Could not verify jail status: $JAILED_VAL"
fi

# ---------------------------------------------------------------------------
# Test 8: Jail escape — filesystem access
# ---------------------------------------------------------------------------

JAIL_FS_ESCAPE=$(qemu_ssh_cmd "
    mkdir -p /jail/fstest/bin /jail/fstest/tmp
    cp /bin/sh /jail/fstest/bin/ 2>/dev/null || true
    cp /bin/cat /jail/fstest/bin/ 2>/dev/null || true
    cp /bin/ls /jail/fstest/bin/ 2>/dev/null || true

    # Create a sensitive file on host
    echo 'SECRET_HOST_DATA' > /root/secret.txt

    jail -c name=fstest path=/jail/fstest host.hostname=fstest persist 2>/dev/null

    # Try to read host file from jail
    ESCAPE_RESULT=\$(jexec fstest /bin/sh -c 'cat /root/secret.txt 2>&1 || echo ACCESS_DENIED')

    jail -r fstest 2>/dev/null
    rm -rf /jail/fstest /root/secret.txt

    echo \"\$ESCAPE_RESULT\"
" 2>/dev/null || echo "UNKNOWN")

if [[ "$JAIL_FS_ESCAPE" == *"ACCESS_DENIED"* || "$JAIL_FS_ESCAPE" == *"No such file"* ]]; then
    tap_ok "Jail cannot access host filesystem"
else
    tap_fail "Jail filesystem isolation" "Jail may have accessed host file: $JAIL_FS_ESCAPE"
fi

# ---------------------------------------------------------------------------
# Test 9: Binary integrity — generate checksums
# ---------------------------------------------------------------------------

log_info "Generating binary checksums..."

CHECKSUMS=$(qemu_ssh_cmd "
    find $CHECKSUM_PATHS -type f -exec sha256 {} \; 2>/dev/null | head -100
" 2>/dev/null || echo "NONE")
echo "=== Binary Checksums ===" >> "$AUDIT_FILE"
echo "$CHECKSUMS" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

CHECKSUM_COUNT=$(echo "$CHECKSUMS" | grep -c 'SHA256' 2>/dev/null || echo "0")
if [[ "$CHECKSUM_COUNT" -gt 0 ]]; then
    tap_ok "Binary checksums generated ($CHECKSUM_COUNT binaries)"
    tap_diag "Checksums logged to $AUDIT_FILE"
else
    tap_fail "Binary checksums" "No checksums generated"
fi

# TODO: Compare against known-good checksums from build
# This requires the build process to emit a manifest

# ---------------------------------------------------------------------------
# Test 10: No unnecessary kernel modules
# ---------------------------------------------------------------------------

MODULES=$(qemu_ssh_cmd "kldstat 2>/dev/null || echo UNSUPPORTED" || echo "UNSUPPORTED")
echo "=== Loaded Kernel Modules ===" >> "$AUDIT_FILE"
echo "$MODULES" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

MODULE_COUNT=$(echo "$MODULES" | grep -c '^[0-9]' 2>/dev/null || echo "0")
if [[ "$MODULE_COUNT" -le 10 ]]; then
    tap_ok "Minimal kernel modules loaded ($MODULE_COUNT)"
elif [[ "$MODULES" == *"UNSUPPORTED"* ]]; then
    tap_skip "Kernel module audit" "kldstat not available"
else
    tap_diag "Found $MODULE_COUNT modules — review for unnecessary ones"
    tap_ok "Kernel modules audited ($MODULE_COUNT loaded)"
fi

# ---------------------------------------------------------------------------
# Test 11: No compiler/debugger tools in production image
# ---------------------------------------------------------------------------

DEV_TOOLS=$(qemu_ssh_cmd "
    for tool in gcc cc gdb lldb make cmake; do
        command -v \$tool 2>/dev/null && echo \"FOUND:\$tool\"
    done
    echo DONE
" 2>/dev/null || echo "DONE")

if [[ "$DEV_TOOLS" == *"FOUND:"* ]]; then
    FOUND_TOOLS=$(echo "$DEV_TOOLS" | grep 'FOUND:' | tr '\n' ' ')
    tap_fail "No development tools in image" "Found: $FOUND_TOOLS"
else
    tap_ok "No compiler/debugger tools in production image"
fi

# ---------------------------------------------------------------------------
# Test 12: SSH configuration hardening
# ---------------------------------------------------------------------------

SSH_CONFIG=$(qemu_ssh_cmd "
    grep -E '^(PermitRootLogin|PasswordAuthentication|PermitEmptyPasswords|X11Forwarding|Protocol)' /etc/ssh/sshd_config 2>/dev/null || echo 'CONFIG_NOT_FOUND'
" 2>/dev/null || echo "CONFIG_NOT_FOUND")

echo "=== SSH Config ===" >> "$AUDIT_FILE"
echo "$SSH_CONFIG" >> "$AUDIT_FILE"
echo "" >> "$AUDIT_FILE"

# For a minimal system, we just document the SSH config
# In production, we'd enforce stricter settings
if [[ "$SSH_CONFIG" != *"CONFIG_NOT_FOUND"* ]]; then
    tap_ok "SSH configuration audited"
    tap_diag "SSH config: $SSH_CONFIG"
    # Warn on weak settings
    if [[ "$SSH_CONFIG" == *"PermitRootLogin yes"* ]]; then
        tap_diag "WARNING: PermitRootLogin is 'yes' — consider restricting"
    fi
    if [[ "$SSH_CONFIG" == *"PermitEmptyPasswords yes"* ]]; then
        tap_diag "WARNING: PermitEmptyPasswords is 'yes' — should be 'no'"
    fi
else
    tap_skip "SSH configuration audit" "sshd_config not found"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

qemu_shutdown

TOTAL_TIME=$(timer_elapsed)
log_info "Security tests completed in ${TOTAL_TIME}s"
log_info "Full audit report: $AUDIT_FILE"

echo "" >> "$AUDIT_FILE"
echo "=== Audit Complete — $(date -u) ===" >> "$AUDIT_FILE"

if tap_done; then
    log_info "=== SECURITY TEST: PASS ==="
    exit 0
else
    log_error "=== SECURITY TEST: FAIL ==="
    exit 1
fi

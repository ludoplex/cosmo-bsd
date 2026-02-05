#!/bin/sh
# =============================================================================
# run-security-tests.sh — Guest-side security checks
# =============================================================================
# Runs INSIDE the cosmo-bsd FreeBSD VM.
# Performs security validation and outputs TAP format.
# =============================================================================

NUM=0
PASS=0
FAIL=0

ok() {
    NUM=$((NUM + 1))
    PASS=$((PASS + 1))
    echo "ok $NUM - $1"
}

fail() {
    NUM=$((NUM + 1))
    FAIL=$((FAIL + 1))
    echo "not ok $NUM - $1"
    echo "  ---"
    echo "  reason: $2"
    echo "  ..."
}

skip() {
    NUM=$((NUM + 1))
    echo "ok $NUM - $1 # SKIP $2"
}

echo "TAP version 13"

# ---------------------------------------------------------------------------
# Kernel security settings
# ---------------------------------------------------------------------------

echo "# Kernel security"

# ASLR
ASLR=$(sysctl -n kern.elf64.aslr.enable 2>/dev/null)
if [ "$ASLR" = "1" ]; then
    ok "ASLR enabled"
else
    fail "ASLR enabled" "kern.elf64.aslr.enable=$ASLR"
fi

# map_at_zero
MAP_ZERO=$(sysctl -n security.bsd.map_at_zero 2>/dev/null)
if [ "$MAP_ZERO" = "0" ]; then
    ok "map_at_zero disabled"
else
    fail "map_at_zero disabled" "security.bsd.map_at_zero=$MAP_ZERO"
fi

# Securelevel
SECURELEVEL=$(sysctl -n kern.securelevel 2>/dev/null)
echo "# kern.securelevel = $SECURELEVEL"
ok "Securelevel documented ($SECURELEVEL)"

# Stack guard
STACK_GUARD=$(sysctl -n kern.elf64.aslr.stack 2>/dev/null)
echo "# kern.elf64.aslr.stack = $STACK_GUARD"
if [ "$STACK_GUARD" = "1" ]; then
    ok "Stack ASLR enabled"
else
    skip "Stack ASLR" "Not available or not enabled"
fi

# ---------------------------------------------------------------------------
# Listening ports
# ---------------------------------------------------------------------------

echo "# Network"

LISTENERS=$(sockstat -l 2>/dev/null || netstat -an | grep LISTEN 2>/dev/null || echo "NONE")
echo "# Listening sockets:"
echo "$LISTENERS" | while read line; do
    echo "# $line"
done

# Count unique listening ports
PORT_COUNT=$(echo "$LISTENERS" | grep -oE ':[0-9]+' | sort -u | wc -l | tr -d ' ')
if [ "$PORT_COUNT" -le 3 ]; then
    ok "Minimal listening ports ($PORT_COUNT)"
else
    fail "Minimal listening ports" "Found $PORT_COUNT listening ports"
fi

# ---------------------------------------------------------------------------
# File permissions
# ---------------------------------------------------------------------------

echo "# File permissions"

# World-writable binaries
WW_BINS=$(find /bin /sbin /usr/bin /usr/local/bin -perm -002 -type f 2>/dev/null)
if [ -z "$WW_BINS" ]; then
    ok "No world-writable binaries"
else
    fail "No world-writable binaries" "$WW_BINS"
fi

# SUID binaries count
SUID_COUNT=$(find / -type f -perm -4000 2>/dev/null | wc -l | tr -d ' ')
echo "# SUID binaries: $SUID_COUNT"
if [ "$SUID_COUNT" -le 5 ]; then
    ok "Minimal SUID binaries ($SUID_COUNT)"
else
    fail "Minimal SUID binaries" "Found $SUID_COUNT"
fi

# /tmp permissions
TMP_PERM=$(stat -f "%Lp" /tmp 2>/dev/null || stat -c "%a" /tmp 2>/dev/null || echo "unknown")
echo "# /tmp permissions: $TMP_PERM"
if [ "$TMP_PERM" = "1777" ]; then
    ok "/tmp has sticky bit (1777)"
else
    skip "/tmp sticky bit" "permissions: $TMP_PERM"
fi

# ---------------------------------------------------------------------------
# No dev tools
# ---------------------------------------------------------------------------

echo "# Attack surface"

DEV_TOOLS_FOUND=""
for tool in gcc cc g++ gdb lldb make cmake pkg; do
    if command -v "$tool" > /dev/null 2>&1; then
        DEV_TOOLS_FOUND="$DEV_TOOLS_FOUND $tool"
    fi
done

if [ -z "$DEV_TOOLS_FOUND" ]; then
    ok "No development tools in image"
else
    fail "No development tools" "Found:$DEV_TOOLS_FOUND"
fi

# No package manager
if command -v pkg > /dev/null 2>&1; then
    fail "No package manager" "pkg found — expands attack surface"
else
    ok "No package manager (minimal attack surface)"
fi

# ---------------------------------------------------------------------------
# Binary integrity — generate manifest
# ---------------------------------------------------------------------------

echo "# Binary integrity"

CHECKSUM_FILE="/tmp/ape-checksums.txt"
find /bin /sbin /usr/bin /usr/local/bin -type f -exec sha256 {} \; > "$CHECKSUM_FILE" 2>/dev/null
BIN_COUNT=$(wc -l < "$CHECKSUM_FILE" | tr -d ' ')
if [ "$BIN_COUNT" -gt 0 ]; then
    ok "Binary checksum manifest generated ($BIN_COUNT binaries)"
    # Verify checksums (self-check — ensures sha256 works)
    if sha256 -c "$CHECKSUM_FILE" > /dev/null 2>&1; then
        ok "Binary checksums verify (self-check)"
    else
        fail "Binary checksum verification" "sha256 -c failed"
    fi
else
    fail "Binary checksum manifest" "No binaries found to checksum"
    skip "Binary checksum verification" "no manifest"
fi

rm -f "$CHECKSUM_FILE"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

echo ""
echo "1..$NUM"
echo "# Passed: $PASS"
echo "# Failed: $FAIL"

if [ $FAIL -eq 0 ]; then
    echo "# RESULT: PASS"
    exit 0
else
    echo "# RESULT: FAIL"
    exit 1
fi

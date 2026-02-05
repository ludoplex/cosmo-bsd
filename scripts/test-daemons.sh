#!/bin/bash
# ============================================================================
# test-daemons.sh — Integration test suite for cosmo-bsd AI-tier daemons
# ============================================================================
# Runs socket bind, signal handling, and health check tests for all daemons.
# Designed to run both locally and in CI (FreeBSD VM or Linux host).
#
# Environment:
#   DAEMON_BUILD_DIR — Path to daemon binaries (default: build/daemons)
#   DAEMONS          — Space-separated list of daemon names
# ============================================================================

set -euo pipefail

DAEMON_BUILD_DIR="${DAEMON_BUILD_DIR:-build/daemons}"
DAEMONS="${DAEMONS:-llmd hookd skilld mcpd reasond agentd}"
PASS=0
FAIL=0
SKIP=0

# Temp directory for test sockets/configs
TEST_DIR=$(mktemp -d /tmp/daemon-test.XXXXXX)
trap "rm -rf $TEST_DIR" EXIT

log_pass() { echo "  ✓ $1"; PASS=$((PASS + 1)); }
log_fail() { echo "  ✗ $1"; FAIL=$((FAIL + 1)); }
log_skip() { echo "  ○ $1 (skipped)"; SKIP=$((SKIP + 1)); }

echo "============================================"
echo "  cosmo-bsd daemon test suite"
echo "============================================"
echo "  Build dir: $DAEMON_BUILD_DIR"
echo "  Test dir:  $TEST_DIR"
echo "  Daemons:   $DAEMONS"
echo ""

# --------------------------------------------------------------------------
# Test 1: All binaries exist and are executable
# --------------------------------------------------------------------------
echo "--- Test 1: Binary existence ---"
for daemon in $DAEMONS; do
    BIN="$DAEMON_BUILD_DIR/${daemon}.com"
    if [ -x "$BIN" ]; then
        log_pass "$daemon binary exists and is executable"
    else
        log_fail "$daemon binary missing or not executable: $BIN"
    fi
done
echo ""

# --------------------------------------------------------------------------
# Test 2: Version flag
# --------------------------------------------------------------------------
echo "--- Test 2: Version flag (-v) ---"
for daemon in $DAEMONS; do
    BIN="$DAEMON_BUILD_DIR/${daemon}.com"
    if [ ! -x "$BIN" ]; then
        log_skip "$daemon -v"
        continue
    fi

    VERSION=$("$BIN" -v 2>&1) || true
    if echo "$VERSION" | grep -q "0.1.0"; then
        log_pass "$daemon -v → $VERSION"
    else
        log_fail "$daemon -v → unexpected output: $VERSION"
    fi
done
echo ""

# --------------------------------------------------------------------------
# Test 3: Help flag (should exit 0)
# --------------------------------------------------------------------------
echo "--- Test 3: Help flag (-h) ---"
for daemon in $DAEMONS; do
    BIN="$DAEMON_BUILD_DIR/${daemon}.com"
    if [ ! -x "$BIN" ]; then
        log_skip "$daemon -h"
        continue
    fi

    if "$BIN" -h >/dev/null 2>&1; then
        log_pass "$daemon -h exits cleanly"
    else
        log_fail "$daemon -h returned non-zero"
    fi
done
echo ""

# --------------------------------------------------------------------------
# Test 4: Socket bind test (foreground mode)
# --------------------------------------------------------------------------
# Skip llmd since it tries to start llamafile
echo "--- Test 4: Socket bind (foreground, 2s timeout) ---"
for daemon in $DAEMONS; do
    BIN="$DAEMON_BUILD_DIR/${daemon}.com"
    if [ ! -x "$BIN" ]; then
        log_skip "$daemon socket bind"
        continue
    fi

    # Skip llmd — it requires llamafile
    if [ "$daemon" = "llmd" ]; then
        log_skip "$daemon socket bind (requires llamafile)"
        continue
    fi

    SOCK="$TEST_DIR/${daemon}.sock"

    # Create a minimal config pointing to our test socket
    CONF="$TEST_DIR/${daemon}.conf"
    echo "socket=$SOCK" > "$CONF"

    # Start daemon in foreground mode
    "$BIN" -f -c "$CONF" &
    PID=$!
    sleep 2

    if [ -S "$SOCK" ]; then
        log_pass "$daemon created socket: $SOCK"
    else
        log_fail "$daemon did not create socket"
    fi

    # Clean shutdown
    kill -TERM $PID 2>/dev/null || true
    wait $PID 2>/dev/null || true
    rm -f "$SOCK"
done
echo ""

# --------------------------------------------------------------------------
# Test 5: Signal handling (SIGHUP survival)
# --------------------------------------------------------------------------
echo "--- Test 5: SIGHUP survival ---"
for daemon in hookd skilld mcpd reasond agentd; do
    BIN="$DAEMON_BUILD_DIR/${daemon}.com"
    if [ ! -x "$BIN" ]; then
        log_skip "$daemon SIGHUP"
        continue
    fi

    SOCK="$TEST_DIR/${daemon}-sig.sock"
    CONF="$TEST_DIR/${daemon}-sig.conf"
    echo "socket=$SOCK" > "$CONF"

    "$BIN" -f -c "$CONF" &
    PID=$!
    sleep 1

    # Send SIGHUP — daemon should survive
    kill -HUP $PID 2>/dev/null || true
    sleep 1

    if kill -0 $PID 2>/dev/null; then
        log_pass "$daemon survived SIGHUP"
    else
        log_fail "$daemon died on SIGHUP"
    fi

    kill -TERM $PID 2>/dev/null || true
    wait $PID 2>/dev/null || true
    rm -f "$SOCK"
done
echo ""

# --------------------------------------------------------------------------
# Summary
# --------------------------------------------------------------------------
echo "============================================"
echo "  Results: $PASS passed, $FAIL failed, $SKIP skipped"
echo "============================================"

if [ $FAIL -gt 0 ]; then
    echo "FAILED"
    exit 1
else
    echo "PASSED"
    exit 0
fi

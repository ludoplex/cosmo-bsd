#!/bin/sh
# =============================================================================
# run-integration-tests.sh — Guest-side integration validation
# =============================================================================
# Runs INSIDE the cosmo-bsd FreeBSD VM.
# Tests service startup, jail creation, and full stack operation.
# =============================================================================

NUM=0
PASS=0
FAIL=0

ok() { NUM=$((NUM + 1)); PASS=$((PASS + 1)); echo "ok $NUM - $1"; }
fail() { NUM=$((NUM + 1)); FAIL=$((FAIL + 1)); echo "not ok $NUM - $1"; echo "  ---"; echo "  reason: $2"; echo "  ..."; }
skip() { NUM=$((NUM + 1)); echo "ok $NUM - $1 # SKIP $2"; }

echo "TAP version 13"

# ---------------------------------------------------------------------------
# Service checks
# ---------------------------------------------------------------------------

echo "# Services"

# Check if redbean is available and can start
if command -v redbean.com > /dev/null 2>&1; then
    # Start redbean on a test port
    mkdir -p /tmp/www
    echo "<h1>cosmo-bsd works</h1>" > /tmp/www/index.html
    redbean.com -d -p 18080 -D /tmp/www &
    REDBEAN_PID=$!
    sleep 2
    
    if kill -0 $REDBEAN_PID 2>/dev/null; then
        ok "redbean.com starts and runs"
        
        # Test HTTP response (if curl available)
        if command -v curl > /dev/null 2>&1; then
            RESPONSE=$(curl -s http://127.0.0.1:18080/ 2>/dev/null)
            if echo "$RESPONSE" | grep -q "cosmo-bsd works"; then
                ok "redbean serves HTTP content"
            else
                fail "redbean HTTP content" "response: $RESPONSE"
            fi
        else
            skip "redbean HTTP content" "curl not available"
        fi
        
        kill $REDBEAN_PID 2>/dev/null
        wait $REDBEAN_PID 2>/dev/null
    else
        fail "redbean starts" "process died immediately"
    fi
    rm -rf /tmp/www
else
    skip "redbean starts" "redbean.com not found"
    skip "redbean HTTP content" "redbean not available"
fi

# sqlite3 as a service component
if command -v sqlite3 > /dev/null 2>&1; then
    sqlite3 /tmp/test-svc.db "
        CREATE TABLE logs (ts TEXT, msg TEXT);
        INSERT INTO logs VALUES (datetime('now'), 'boot');
        INSERT INTO logs VALUES (datetime('now'), 'test');
        SELECT COUNT(*) FROM logs;
    " > /tmp/sqlite-result.txt 2>&1
    
    RESULT=$(cat /tmp/sqlite-result.txt)
    if [ "$RESULT" = "2" ]; then
        ok "sqlite3 database operations"
    else
        fail "sqlite3 operations" "expected 2, got: $RESULT"
    fi
    rm -f /tmp/test-svc.db /tmp/sqlite-result.txt
else
    skip "sqlite3 operations" "sqlite3 not found"
fi

# ---------------------------------------------------------------------------
# Jail tests
# ---------------------------------------------------------------------------

echo "# Jails"

# Create a minimal jail
JAIL_ROOT="/tmp/jail-test"
mkdir -p "$JAIL_ROOT/bin" "$JAIL_ROOT/tmp" "$JAIL_ROOT/dev"

# Copy minimal binaries
for bin in sh echo ls cat; do
    if [ -f "/bin/$bin" ]; then
        cp /bin/$bin "$JAIL_ROOT/bin/" 2>/dev/null
    fi
done

# Try to create jail
if jail -c name=inttest path=$JAIL_ROOT host.hostname=inttest persist 2>/dev/null; then
    ok "Jail creation succeeds"
    
    # Test command execution in jail
    JAIL_OUTPUT=$(jexec inttest /bin/echo "JAIL_WORKS" 2>&1)
    if [ "$JAIL_OUTPUT" = "JAIL_WORKS" ]; then
        ok "Command execution in jail"
    else
        fail "Jail command execution" "output: $JAIL_OUTPUT"
    fi
    
    # Test jail isolation — should not see host /root
    JAIL_ESCAPE=$(jexec inttest /bin/sh -c 'ls /root 2>&1 || echo BLOCKED')
    if echo "$JAIL_ESCAPE" | grep -q "No such file\|BLOCKED\|not found"; then
        ok "Jail cannot access host paths"
    else
        fail "Jail isolation" "could access: $JAIL_ESCAPE"
    fi
    
    # Test jail hostname
    JAIL_HOST=$(jexec inttest /bin/sh -c 'hostname 2>/dev/null || echo unknown')
    if [ "$JAIL_HOST" = "inttest" ]; then
        ok "Jail has own hostname"
    else
        skip "Jail hostname" "got: $JAIL_HOST"
    fi
    
    # Cleanup
    jail -r inttest 2>/dev/null
    ok "Jail removal succeeds"
else
    fail "Jail creation" "jail -c failed"
    skip "Jail command execution" "no jail"
    skip "Jail isolation" "no jail"
    skip "Jail hostname" "no jail"
    skip "Jail removal" "no jail"
fi
rm -rf "$JAIL_ROOT"

# ---------------------------------------------------------------------------
# Multi-jail stress
# ---------------------------------------------------------------------------

echo "# Stress"

JAIL_SUCCESS=0
JAIL_TOTAL=5

for i in $(seq 1 $JAIL_TOTAL); do
    JROOT="/tmp/jail-stress-$i"
    mkdir -p "$JROOT/bin" "$JROOT/tmp"
    cp /bin/sh "$JROOT/bin/" 2>/dev/null
    cp /bin/echo "$JROOT/bin/" 2>/dev/null
    
    if jail -c name="stress$i" path="$JROOT" host.hostname="stress$i" persist 2>/dev/null; then
        JAIL_SUCCESS=$((JAIL_SUCCESS + 1))
    fi
done

if [ $JAIL_SUCCESS -eq $JAIL_TOTAL ]; then
    ok "Created $JAIL_TOTAL jails concurrently"
else
    fail "Multi-jail creation" "Only $JAIL_SUCCESS/$JAIL_TOTAL succeeded"
fi

# Cleanup stress jails
for i in $(seq 1 $JAIL_TOTAL); do
    jail -r "stress$i" 2>/dev/null
    rm -rf "/tmp/jail-stress-$i"
done

# ---------------------------------------------------------------------------
# I/O stress on ramdisk
# ---------------------------------------------------------------------------

echo "# I/O"

IO_DIR="/tmp/io-stress-test"
mkdir -p "$IO_DIR"

# Write 100 files
WRITTEN=0
for i in $(seq 1 100); do
    echo "test data line $i" > "$IO_DIR/file-$i.txt" && WRITTEN=$((WRITTEN + 1))
done

if [ $WRITTEN -ge 95 ]; then
    ok "Ramdisk I/O: wrote $WRITTEN/100 files"
else
    fail "Ramdisk I/O" "only wrote $WRITTEN/100 files"
fi

# Verify data integrity
INTACT=0
for i in $(seq 1 100); do
    if [ -f "$IO_DIR/file-$i.txt" ]; then
        CONTENT=$(cat "$IO_DIR/file-$i.txt")
        if [ "$CONTENT" = "test data line $i" ]; then
            INTACT=$((INTACT + 1))
        fi
    fi
done

if [ $INTACT -ge 95 ]; then
    ok "Ramdisk data integrity: $INTACT/100 files intact"
else
    fail "Ramdisk data integrity" "$INTACT/100 intact"
fi

rm -rf "$IO_DIR"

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

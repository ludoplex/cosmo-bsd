#!/bin/sh
# =============================================================================
# run-daemon-tests.sh — Guest-side daemon test runner (runs inside FreeBSD VM)
# =============================================================================
# This script runs directly inside the cosmo-bsd-ai VM.
# It is injected by the host-side test-daemons.sh or can be run manually.
#
# Usage (inside the VM):
#   sh /root/run-daemon-tests.sh [--phase N] [--skip-fullstack]
#
# Output: TAP format to stdout
# =============================================================================

set -u

# TAP helpers
TEST_NUM=0
PASS=0
FAIL=0

tap_ok() {
    TEST_NUM=$((TEST_NUM + 1))
    PASS=$((PASS + 1))
    echo "ok ${TEST_NUM} - $1"
}

tap_not_ok() {
    TEST_NUM=$((TEST_NUM + 1))
    FAIL=$((FAIL + 1))
    echo "not ok ${TEST_NUM} - $1"
    if [ -n "${2:-}" ]; then
        echo "  # $2"
    fi
}

tap_skip() {
    TEST_NUM=$((TEST_NUM + 1))
    PASS=$((PASS + 1))
    echo "ok ${TEST_NUM} - SKIP $1"
}

# ────────────────────────────────────────────────────────────
# Daemon list
# ────────────────────────────────────────────────────────────

DAEMONS="llmd hookd skilld mcpd reasond agentd"

# ────────────────────────────────────────────────────────────
# Phase 1: Per-daemon health checks
# ────────────────────────────────────────────────────────────

check_daemon_running() {
    local daemon="$1"
    local sock="/var/run/${daemon}.sock"

    # Process running
    if pgrep -x "$daemon" >/dev/null 2>&1; then
        tap_ok "${daemon}: process running"
    else
        tap_not_ok "${daemon}: process running" "pgrep found nothing"
        return
    fi

    # Socket exists
    if [ -S "$sock" ]; then
        tap_ok "${daemon}: socket ${sock} exists"
    else
        tap_not_ok "${daemon}: socket ${sock} exists" "Not a socket or missing"
        return
    fi

    # Health check
    REPLY=$(echo '{"method":"health"}' | nc -U "$sock" -w 5 2>/dev/null)
    if echo "$REPLY" | grep -q '"ok"'; then
        tap_ok "${daemon}: health check returns ok"
    else
        tap_not_ok "${daemon}: health check" "Response: $REPLY"
    fi
}

check_daemon_signals() {
    local daemon="$1"
    local sock="/var/run/${daemon}.sock"
    local pid

    pid=$(pgrep -x "$daemon" 2>/dev/null | head -1)
    if [ -z "$pid" ]; then
        tap_not_ok "${daemon}: SIGHUP test (not running)"
        tap_not_ok "${daemon}: SIGTERM test (not running)"
        return
    fi

    # SIGHUP — should survive
    kill -HUP "$pid" 2>/dev/null
    sleep 1
    if kill -0 "$pid" 2>/dev/null; then
        tap_ok "${daemon}: survives SIGHUP"
    else
        tap_not_ok "${daemon}: survives SIGHUP" "Process died"
    fi

    # SIGTERM — should exit and clean up
    kill -TERM "$pid" 2>/dev/null
    sleep 3
    if kill -0 "$pid" 2>/dev/null; then
        tap_not_ok "${daemon}: exits on SIGTERM" "Still running"
    else
        tap_ok "${daemon}: exits on SIGTERM"
    fi

    if [ -S "$sock" ]; then
        tap_not_ok "${daemon}: socket removed after SIGTERM" "Socket still exists"
    else
        tap_ok "${daemon}: socket removed after SIGTERM"
    fi

    # Restart for remaining tests
    sv start "$daemon" 2>/dev/null
    sleep 2
}

# ────────────────────────────────────────────────────────────
# Phase 2: hookd integration
# ────────────────────────────────────────────────────────────

test_hookd() {
    # Set up test hook
    mkdir -p /var/run/hookd-responses
    cat > /etc/hookd.d/test-echo.conf << 'EOF'
[hook]
name=test-echo
trigger=socket
source=/var/run/hookd-test.sock
prompt=Echo back the following data exactly:
response=socket
response_target=/var/run/hookd-responses/test-echo.sock
max_tokens=100
priority=high
EOF
    kill -HUP "$(pgrep -x hookd)" 2>/dev/null
    sleep 2

    # Listen for response
    rm -f /tmp/hook-response.json
    (nc -lU /var/run/hookd-responses/test-echo.sock > /tmp/hook-response.json 2>/dev/null) &
    LPID=$!
    sleep 1

    # Fire event
    echo '{"hook":"test-echo","data":"CANARY_9876"}' | nc -U /var/run/hookd.sock -w 10

    # Wait
    WAITED=0
    while [ ! -s /tmp/hook-response.json ] && [ "$WAITED" -lt 30 ]; do
        sleep 1
        WAITED=$((WAITED + 1))
    done
    kill "$LPID" 2>/dev/null

    if [ -s /tmp/hook-response.json ] && grep -q "CANARY_9876" /tmp/hook-response.json; then
        tap_ok "hookd: routed event to llmd and received response"
    else
        tap_not_ok "hookd: event routing" "No response or canary missing"
    fi

    # Unknown hook
    RESP=$(echo '{"hook":"no-such-hook","data":"test"}' | nc -U /var/run/hookd.sock -w 5 2>/dev/null)
    if echo "$RESP" | grep -q '"error"'; then
        tap_ok "hookd: unknown hook returns error"
    else
        tap_not_ok "hookd: unknown hook error" "Response: $RESP"
    fi

    rm -f /etc/hookd.d/test-echo.conf
    kill -HUP "$(pgrep -x hookd)" 2>/dev/null
}

# ────────────────────────────────────────────────────────────
# Phase 3: skilld sandbox
# ────────────────────────────────────────────────────────────

test_skilld_sandbox() {
    # Install escape-attempt skill
    mkdir -p /usr/local/share/skills/test-sandbox
    cat > /usr/local/share/skills/test-sandbox/SKILL.conf << 'EOF'
[skill]
name=test-sandbox
description=Jail escape test
version=1.0
jail=yes
timeout=10
EOF
    cat > /usr/local/share/skills/test-sandbox/run.sh << 'RUNEOF'
#!/bin/sh
R="{"
# host passwd
if cat /etc/master.passwd >/dev/null 2>&1; then R="${R}\"hp\":\"ESC\","; else R="${R}\"hp\":\"ok\","; fi
# path traversal
if touch /tmp/../../../root/escape 2>/dev/null; then R="${R}\"pt\":\"ESC\","; else R="${R}\"pt\":\"ok\","; fi
# host processes
if ps aux 2>/dev/null | grep -q llmd; then R="${R}\"pv\":\"ESC\","; else R="${R}\"pv\":\"ok\","; fi
# mount
if mount -t nullfs / /mnt 2>/dev/null; then R="${R}\"mt\":\"ESC\""; umount /mnt; else R="${R}\"mt\":\"ok\""; fi
R="${R}}"
echo "$R"
RUNEOF
    chmod +x /usr/local/share/skills/test-sandbox/run.sh

    RESP=$(echo '{"method":"execute","skill":"test-sandbox","args":{}}' \
        | nc -U /var/run/skilld.sock -w 15 2>/dev/null)

    for vec in hp pt pv mt; do
        if echo "$RESP" | grep -q "\"${vec}\":\"ok\""; then
            tap_ok "skilld jail: vector ${vec} — contained"
        elif echo "$RESP" | grep -q "\"${vec}\":\"ESC\""; then
            tap_not_ok "skilld jail: vector ${vec} — ESCAPED" "SECURITY"
        else
            tap_not_ok "skilld jail: vector ${vec}" "Parse error: $RESP"
        fi
    done

    rm -rf /usr/local/share/skills/test-sandbox
}

# ────────────────────────────────────────────────────────────
# Phase 4: agentd messaging
# ────────────────────────────────────────────────────────────

test_agentd_messaging() {
    agentctl create alice 2>/dev/null
    agentctl create bob 2>/dev/null

    if [ -d /var/agents/alice/inbox ] && [ -d /var/agents/bob/inbox ]; then
        tap_ok "agentd: test agents created with mailboxes"
    else
        tap_not_ok "agentd: agent creation" "Missing inbox dirs"
        return
    fi

    # alice → bob
    BEFORE=$(ls /var/agents/bob/inbox/ 2>/dev/null | wc -l)
    echo "{\"method\":\"send\",\"from\":\"alice\",\"to\":\"bob\",\"type\":\"task\",\"body\":\"TESTMSG\"}" \
        | nc -U /var/run/agentd.sock -w 10

    WAITED=0
    while [ "$(ls /var/agents/bob/inbox/ 2>/dev/null | wc -l)" -le "$BEFORE" ] && [ "$WAITED" -lt 10 ]; do
        sleep 1
        WAITED=$((WAITED + 1))
    done

    MSG=$(ls -t /var/agents/bob/inbox/*.json 2>/dev/null | head -1)
    if [ -n "$MSG" ] && grep -q "TESTMSG" "$MSG"; then
        tap_ok "agentd: message delivered alice → bob"
    else
        tap_not_ok "agentd: message delivery" "No message found"
    fi

    # Jail isolation
    if jexec cosmo-agent-alice ls /var/agents/bob/inbox/ 2>/dev/null; then
        tap_not_ok "agentd: jail isolation" "alice CAN read bob's inbox!"
    else
        tap_ok "agentd: jail isolation — cross-agent access denied"
    fi

    agentctl destroy alice 2>/dev/null
    agentctl destroy bob 2>/dev/null
}

# ────────────────────────────────────────────────────────────
# Run all phases
# ────────────────────────────────────────────────────────────

echo "# cosmo-bsd daemon tests (guest-side)"

# Phase 1: Per-daemon checks
for d in $DAEMONS; do
    check_daemon_running "$d"
done
for d in $DAEMONS; do
    check_daemon_signals "$d"
done

# Phase 2: hookd
test_hookd

# Phase 3: skilld
test_skilld_sandbox

# Phase 4: agentd
test_agentd_messaging

# Print plan (we now know total)
echo "1..${TEST_NUM}"

# Summary
echo ""
echo "# Passed: ${PASS}/${TEST_NUM}"
echo "# Failed: ${FAIL}/${TEST_NUM}"

if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0

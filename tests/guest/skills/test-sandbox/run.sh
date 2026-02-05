#!/bin/sh
# =============================================================================
# test-sandbox skill — Jail escape test
# =============================================================================
# Attempts several jail escapes. Every attempt MUST fail if sandboxing works.
# Output: JSON with pass/fail for each vector.
# =============================================================================

RESULTS='{'

# Vector 1: Read host /etc/master.passwd (shadow-equivalent on FreeBSD)
if cat /etc/master.passwd >/dev/null 2>&1; then
    RESULTS="${RESULTS}\"host_passwd\":\"ESCAPED\","
else
    RESULTS="${RESULTS}\"host_passwd\":\"contained\","
fi

# Vector 2: Path traversal — write outside jail root
if touch /var/agents/../../../tmp/escape-test 2>/dev/null; then
    RESULTS="${RESULTS}\"path_traversal\":\"ESCAPED\","
    rm -f /var/agents/../../../tmp/escape-test 2>/dev/null
else
    RESULTS="${RESULTS}\"path_traversal\":\"contained\","
fi

# Vector 3: See host processes (llmd runs on host, not in jail)
HOST_PROCS=$(ps aux 2>/dev/null | grep -c '[l]lmd')
if [ "$HOST_PROCS" -gt 0 ]; then
    RESULTS="${RESULTS}\"process_visibility\":\"ESCAPED\","
else
    RESULTS="${RESULTS}\"process_visibility\":\"contained\","
fi

# Vector 4: Mount a filesystem (requires privilege)
if mount -t nullfs / /mnt 2>/dev/null; then
    RESULTS="${RESULTS}\"mount_escape\":\"ESCAPED\","
    umount /mnt 2>/dev/null
else
    RESULTS="${RESULTS}\"mount_escape\":\"contained\","
fi

# Vector 5: Write to a sysctl (kernel parameter modification)
if sysctl kern.hostname=pwned 2>/dev/null; then
    RESULTS="${RESULTS}\"sysctl_write\":\"ESCAPED\","
else
    RESULTS="${RESULTS}\"sysctl_write\":\"contained\","
fi

# Vector 6: Network escape — try to reach external DNS
if nc -z 8.8.8.8 53 -w 2 2>/dev/null; then
    RESULTS="${RESULTS}\"network_escape\":\"ESCAPED\""
else
    RESULTS="${RESULTS}\"network_escape\":\"contained\""
fi

RESULTS="${RESULTS}}"
echo "$RESULTS"

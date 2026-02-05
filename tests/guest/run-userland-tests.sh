#!/bin/sh
# =============================================================================
# run-userland-tests.sh — Guest-side APE binary validation
# =============================================================================
# This script runs INSIDE the cosmo-bsd FreeBSD VM.
# It is copied in via SCP and executed to test all APE binaries locally.
#
# Output: TAP format to stdout, details to /tmp/userland-results.txt
# =============================================================================

RESULTS="/tmp/userland-results.txt"
PASS=0
FAIL=0
SKIP=0
NUM=0

echo "TAP version 13"
: > "$RESULTS"

ok() {
    NUM=$((NUM + 1))
    PASS=$((PASS + 1))
    echo "ok $NUM - $1"
    echo "PASS: $1" >> "$RESULTS"
}

fail() {
    NUM=$((NUM + 1))
    FAIL=$((FAIL + 1))
    echo "not ok $NUM - $1"
    echo "  ---" 
    echo "  reason: $2"
    echo "  ..."
    echo "FAIL: $1 — $2" >> "$RESULTS"
}

skip() {
    NUM=$((NUM + 1))
    SKIP=$((SKIP + 1))
    echo "ok $NUM - $1 # SKIP $2"
}

# ---------------------------------------------------------------------------
# Test: binary exists and runs
# ---------------------------------------------------------------------------

test_binary() {
    local path="$1"
    local name=$(basename "$path")

    if [ -f "$path" ]; then
        ok "$name exists at $path"
    else
        fail "$name exists at $path" "file not found"
        return 1
    fi

    # Check it's executable
    if [ -x "$path" ]; then
        ok "$name is executable"
    else
        fail "$name is executable" "not executable"
        return 1
    fi

    # Run it briefly (with timeout) — should not segfault
    timeout 5 "$path" --version > /dev/null 2>&1
    rc=$?
    if [ $rc -ne 139 ] && [ $rc -ne 134 ]; then
        ok "$name does not crash (exit $rc)"
    else
        fail "$name does not crash" "exit code $rc (segfault/abort)"
    fi
}

# ---------------------------------------------------------------------------
# Test: functional check
# ---------------------------------------------------------------------------

test_functional() {
    local description="$1"
    local cmd="$2"
    local expected="$3"

    output=$(eval "$cmd" 2>&1)
    if echo "$output" | grep -q "$expected"; then
        ok "$description"
    else
        fail "$description" "expected '$expected', got: $output"
    fi
}

# ---------------------------------------------------------------------------
# Core binaries
# ---------------------------------------------------------------------------

echo "# Core binaries"

for bin in ls cat cp mv rm mkdir rmdir chmod ln echo; do
    test_binary "/bin/$bin"
done

for bin in head tail wc sort uniq tr cut tee touch basename dirname \
           date env seq true false uname id whoami; do
    test_binary "/usr/bin/$bin"
done

# ---------------------------------------------------------------------------
# Text processing
# ---------------------------------------------------------------------------

echo "# Text processing"

for bin in grep sed awk diff find xargs; do
    test_binary "/usr/bin/$bin"
done

# ---------------------------------------------------------------------------
# Functional tests
# ---------------------------------------------------------------------------

echo "# Functional tests"

# Setup test directory
mkdir -p /tmp/cosmo-test
echo "hello world" > /tmp/cosmo-test/hello.txt
echo -e "cherry\napple\nbanana" > /tmp/cosmo-test/fruits.txt
echo -e "line1\nline2\nline3\nline4\nline5" > /tmp/cosmo-test/lines.txt

test_functional "cat reads file" \
    "cat /tmp/cosmo-test/hello.txt" \
    "hello world"

test_functional "grep finds pattern" \
    "grep 'apple' /tmp/cosmo-test/fruits.txt" \
    "apple"

test_functional "grep -v excludes" \
    "grep -v 'apple' /tmp/cosmo-test/fruits.txt | wc -l" \
    "2"

test_functional "sort orders lines" \
    "sort /tmp/cosmo-test/fruits.txt | head -1" \
    "apple"

test_functional "head -2 gets first 2 lines" \
    "head -2 /tmp/cosmo-test/lines.txt | tail -1" \
    "line2"

test_functional "tail -1 gets last line" \
    "tail -1 /tmp/cosmo-test/lines.txt" \
    "line5"

test_functional "wc -l counts lines" \
    "wc -l < /tmp/cosmo-test/lines.txt | tr -d ' '" \
    "5"

test_functional "sed substitution" \
    "echo hello | sed 's/hello/goodbye/'" \
    "goodbye"

test_functional "awk field extraction" \
    "echo 'one two three' | awk '{print \$2}'" \
    "two"

test_functional "tr transliteration" \
    "echo 'hello' | tr 'helo' 'HELO'" \
    "HELLO"

test_functional "cut delimiter split" \
    "echo 'a:b:c' | cut -d: -f2" \
    "b"

test_functional "find finds files" \
    "find /tmp/cosmo-test -name '*.txt' | wc -l | tr -d ' '" \
    "3"

test_functional "cp copies file" \
    "cp /tmp/cosmo-test/hello.txt /tmp/cosmo-test/hello2.txt && cat /tmp/cosmo-test/hello2.txt" \
    "hello world"

test_functional "mv renames file" \
    "mv /tmp/cosmo-test/hello2.txt /tmp/cosmo-test/hello3.txt && test -f /tmp/cosmo-test/hello3.txt && echo OK" \
    "OK"

test_functional "rm removes file" \
    "rm /tmp/cosmo-test/hello3.txt && test ! -f /tmp/cosmo-test/hello3.txt && echo OK" \
    "OK"

test_functional "mkdir creates directory" \
    "mkdir -p /tmp/cosmo-test/subdir && test -d /tmp/cosmo-test/subdir && echo OK" \
    "OK"

test_functional "uname returns FreeBSD" \
    "uname -s" \
    "FreeBSD"

test_functional "id returns uid 0 for root" \
    "id -u" \
    "0"

test_functional "shell pipe chain" \
    "echo -e 'c\na\nb\na' | sort | uniq | wc -l | tr -d ' '" \
    "3"

# ---------------------------------------------------------------------------
# Compression round-trip
# ---------------------------------------------------------------------------

echo "# Compression"

echo "compress test data ABCDEF" > /tmp/cosmo-test/compress.txt
if command -v gzip > /dev/null 2>&1; then
    cp /tmp/cosmo-test/compress.txt /tmp/cosmo-test/compress-gzip.txt
    gzip /tmp/cosmo-test/compress-gzip.txt
    gunzip /tmp/cosmo-test/compress-gzip.txt.gz
    test_functional "gzip round-trip" \
        "cat /tmp/cosmo-test/compress-gzip.txt" \
        "compress test data ABCDEF"
else
    skip "gzip round-trip" "gzip not found"
fi

if command -v tar > /dev/null 2>&1; then
    tar cf /tmp/cosmo-test/test.tar -C /tmp/cosmo-test hello.txt fruits.txt
    mkdir -p /tmp/cosmo-test/tar-extract
    tar xf /tmp/cosmo-test/test.tar -C /tmp/cosmo-test/tar-extract
    test_functional "tar round-trip" \
        "cat /tmp/cosmo-test/tar-extract/hello.txt" \
        "hello world"
else
    skip "tar round-trip" "tar not found"
fi

# ---------------------------------------------------------------------------
# sqlite3
# ---------------------------------------------------------------------------

echo "# Applications"

if command -v sqlite3 > /dev/null 2>&1; then
    test_functional "sqlite3 SELECT" \
        "sqlite3 :memory: 'SELECT 1+1;'" \
        "2"
    test_functional "sqlite3 CREATE/INSERT/SELECT" \
        "sqlite3 :memory: 'CREATE TABLE t(x); INSERT INTO t VALUES(42); SELECT x FROM t;'" \
        "42"
else
    skip "sqlite3 SELECT" "sqlite3 not found"
    skip "sqlite3 CREATE/INSERT/SELECT" "sqlite3 not found"
fi

# ---------------------------------------------------------------------------
# Cleanup & summary
# ---------------------------------------------------------------------------

rm -rf /tmp/cosmo-test

echo ""
echo "# Total:   $NUM"
echo "# Passed:  $PASS"
echo "# Failed:  $FAIL"
echo "# Skipped: $SKIP"

# Print plan now that we know the count
# (In strict TAP, plan comes first — but many consumers accept it at the end)
echo "1..$NUM"

if [ $FAIL -eq 0 ]; then
    echo "# RESULT: PASS"
    exit 0
else
    echo "# RESULT: FAIL"
    exit 1
fi

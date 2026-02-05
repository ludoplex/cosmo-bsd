# TESTING.md — cosmo-bsd Test Framework & Validation Plan

> **Status:** Research & Implementation — Feb 2026
> **Owner:** Test Coverage Agent
> **Depends on:** Built image artifacts from `make all`

---

## Table of Contents

1. [Overview](#overview)
2. [Test Architecture](#test-architecture)
3. [APE Binary Validation](#1-ape-binary-validation)
4. [Boot Testing](#2-boot-testing)
5. [Depenguinator Replacement Testing](#3-depenguinator-replacement-testing)
6. [Integration Testing](#4-integration-testing)
7. [Security Validation](#5-security-validation)
8. [CI Integration](#6-ci-integration)
9. [Test Matrix](#test-matrix)
10. [Running Tests Locally](#running-tests-locally)
11. [Daemon Testing](#daemon-testing)

---

## Overview

cosmo-bsd ships as a single bootable image with a Cosmopolitan APE userland running on a FreeBSD kernel from RAM. Every layer must be independently validated:

```
┌─────────────────────────────────────────────────────────────┐
│  Layer 6: Security Validation (ports, jails, integrity)     │
├─────────────────────────────────────────────────────────────┤
│  Layer 5: Integration (full stack, jail workloads, stress)  │
├─────────────────────────────────────────────────────────────┤
│  Layer 4: Depenguinator (in-place OS replacement)           │
├─────────────────────────────────────────────────────────────┤
│  Layer 3: Network & Services (SSH, HTTP, connectivity)      │
├─────────────────────────────────────────────────────────────┤
│  Layer 2: Boot (kernel loads, init runs, login prompt)      │
├─────────────────────────────────────────────────────────────┤
│  Layer 1: APE Binaries (each binary executes correctly)     │
└─────────────────────────────────────────────────────────────┘
```

**Testing principle:** Every test runs headless via QEMU with serial console capture. No display required. All tests produce machine-readable TAP (Test Anything Protocol) output plus human-readable summaries.

---

## Test Architecture

### Directory Layout

```
cosmo-bsd/
├── scripts/
│   ├── test-userland.sh        # APE binary smoke tests
│   ├── test-boot.sh            # Boot & memory validation
│   ├── test-depenguinator.sh   # In-place replacement tests
│   ├── test-integration.sh     # Full stack integration
│   ├── test-security.sh        # Security validation
│   └── lib/
│       ├── test-helpers.sh     # Shared test functions
│       ├── qemu-helpers.sh     # QEMU management helpers
│       └── tap-output.sh       # TAP format output helpers
├── tests/
│   ├── guest/                  # Scripts that run INSIDE the FreeBSD VM
│   │   ├── run-userland-tests.sh
│   │   ├── run-integration-tests.sh
│   │   ├── run-security-tests.sh
│   │   └── expected/           # Expected output for golden tests
│   └── fixtures/
│       ├── test-files/         # Sample files for cp/mv/cat tests
│       └── linux-base.qcow2   # Base Linux image for depenguinator
├── docs/
│   └── TESTING.md              # This file
└── build/
    └── test-results/           # Test output artifacts
        ├── boot.tap
        ├── userland.tap
        ├── integration.tap
        ├── security.tap
        └── test-report.json    # Aggregate CI report
```

### Shared Infrastructure

All test scripts source a common library that provides:

- **QEMU lifecycle management** — start VM, wait for boot, inject commands via serial, shutdown
- **TAP output formatting** — `ok 1 - ls lists files`, `not ok 2 - grep -E fails`
- **Timeout management** — every test has a wall-clock deadline
- **Serial console capture** — all console output saved to `build/test-results/`
- **Exit code propagation** — any test failure → nonzero exit → CI red

See: [`scripts/lib/test-helpers.sh`](#shared-test-library) below.

---

## 1. APE Binary Validation

**Goal:** Every APE binary in the cosmo-bsd userland runs correctly on FreeBSD and produces output equivalent to native FreeBSD tools.

**Script:** `scripts/test-userland.sh`

### Strategy

1. Boot the cosmo-bsd image in QEMU (headless, serial-only)
2. Wait for login prompt on serial console
3. Inject test commands via serial (or `virtio-serial` / SSH)
4. Compare exit codes and output against expected values
5. For coreutils: also compare against native FreeBSD tool output on a reference VM

### Binary Test Categories

| Category | Binaries | Test Type |
|----------|----------|-----------|
| **Coreutils** | ls, cp, mv, rm, cat, head, tail, wc, sort, uniq, tr, cut, paste, tee, mkdir, rmdir, touch, chmod, chown, ln, readlink, basename, dirname, realpath, date, echo, printf, true, false, yes, env, seq, sleep, uname | Exit code + output match |
| **Text Processing** | grep, sed, awk, diff, patch, find, xargs | Pattern matching + transform validation |
| **Shell** | dash or oksh | Script execution, pipes, redirects, subshells |
| **Compression** | gzip, bzip2, xz, tar, zip, unzip | Round-trip: compress → decompress → diff |
| **Network** | curl, wget, nc, ssh, scp | Connectivity + transfer |
| **Editors/Tools** | less, vi (if included), file, bc, od, hexdump | Basic invocation |
| **Applications** | redbean.com, llamafile.com, sqlite.com, apeswarm.com | Service startup + basic operation |
| **System** | mount, umount, ps, kill, df, du, id, whoami, hostname | Exit code + plausible output |

### Smoke Test Design

Each binary gets at minimum:

1. **Existence check** — binary exists at expected path
2. **Execution check** — binary runs without segfault (exit code ≠ 139)
3. **Version/help check** — `--help` or `--version` exits 0 and produces output
4. **Functional check** — one representative operation with known input → expected output
5. **Edge case** — empty input, missing args, nonexistent files → correct error behavior

### Output Comparison

For coreutils, we use **golden file** comparison:

```bash
# Inside the VM, run the APE binary and capture output
/bin/ls -la /tmp/test-dir > /tmp/ape-output.txt 2>&1
echo "EXIT:$?" >> /tmp/ape-output.txt

# Compare against expected output (structure, not timestamps)
# Use normalized comparison: strip timestamps, PIDs, etc.
```

For cases where exact match isn't appropriate (timestamps, PIDs), we validate:
- Exit code matches expected
- Output line count within tolerance
- Key patterns present (filenames, permissions format, etc.)

---

## 2. Boot Testing

**Goal:** The cosmo-bsd image boots reliably in QEMU, reaches a usable state within a time budget, and operates within memory constraints.

**Script:** `scripts/test-boot.sh`

### Boot Validation Stages

```
Stage 0: QEMU starts                    → timeout: 5s
Stage 1: BIOS/bootloader output seen    → timeout: 15s
Stage 2: FreeBSD kernel banner           → timeout: 30s
Stage 3: Mounting ramdisk                → timeout: 45s
Stage 4: init starts                     → timeout: 60s
Stage 5: Login prompt (or shell)         → timeout: 90s
Stage 6: Command execution works         → timeout: 120s
```

Each stage is detected by pattern-matching the serial console output. Failure to reach a stage within its timeout = test failure.

### Memory Tiers

Test at multiple memory levels to find the minimum viable configuration:

| Tier | RAM | Expected Result |
|------|-----|-----------------|
| Minimal | 256 MB | May fail — documents lower bound |
| Tight | 512 MB | Should boot, may be slow |
| Normal | 1 GB | Must boot, comfortable operation |
| Recommended | 2 GB | Must boot, llamafile/jails should work |
| Generous | 4 GB | Must boot, stress tests pass |

### What Gets Measured

- **Boot time** — seconds from QEMU start to login prompt
- **Memory usage** — output of `sysctl hw.physmem` and `vmstat` after boot
- **Kernel messages** — full dmesg captured
- **Errors** — any panics, warnings, or failed services in console output

### Network Connectivity Post-Boot

After boot, verify:
1. Loopback interface is up (`ping -c1 127.0.0.1`)
2. QEMU user-mode networking works (`ping` gateway if applicable)
3. DNS resolution (if configured)
4. Port forwarding from host → guest (for later integration tests)

---

## 3. Depenguinator Replacement Testing

**Goal:** Validate that cosmo-bsd can replace a running Linux system in-place, and that the replacement is atomic enough to handle failures.

### Test Procedure

```
┌─────────────────────────────────────────────┐
│  1. Start a fresh Linux VM (Debian minimal) │
│  2. Copy cosmo-bsd.com into the VM          │
│  3. Run: cosmo-bsd.com --replace            │
│  4. VM reboots                              │
│  5. Verify FreeBSD boots (not Linux)        │
│  6. Verify APE userland functional          │
└─────────────────────────────────────────────┘
```

### Failure Scenarios

| Scenario | Simulation | Expected Behavior |
|----------|------------|-------------------|
| Power loss during MBR write | Kill QEMU mid-replacement | Document: is disk bootable? |
| Power loss during ramdisk copy | Kill QEMU mid-replacement | Document: partial state |
| Insufficient disk space | Use 512MB disk | Replacement refuses gracefully |
| Wrong architecture | Run ARM binary on x86 VM | Replacement refuses gracefully |
| Interrupted network (if fetching) | Drop network mid-download | Replacement refuses or retries |

### Data Integrity

After successful replacement:
- SHA256 of kernel on disk matches expected
- Ramdisk decompresses correctly
- Boot sector is valid FreeBSD boot code
- Partition table is sane

### Script: `scripts/test-depenguinator.sh`

This test requires:
- A base Linux VM image (QCOW2) — built in CI or downloaded
- The cosmo-bsd.com launcher binary
- QEMU with snapshot support (test on snapshot, don't modify base)

---

## 4. Integration Testing

**Goal:** Validate the full cosmo-bsd stack working together — boot, services, jails, and applications.

### Full Stack Test

```
Timeline:
  t=0    Boot cosmo-bsd image
  t=30s  Wait for system ready
  t=35s  Verify apeswarm process running
  t=40s  Verify redbean HTTP server responding
  t=45s  Verify llamafile model loaded (or loading)
  t=60s  Send HTTP request to redbean → get response
  t=65s  Send inference request to llamafile API → get response
  t=70s  Query sqlite database → get result
  t=90s  All checks complete → PASS
```

### Jail Testing

```bash
# Create a jail
jail -c name=testjail path=/jail/testjail mount.devfs

# Verify isolation
# - Process in jail cannot see host processes
# - Jail has its own network stack (if vnet)
# - Jail filesystem is restricted
# - APE binaries work inside the jail

# Workload in jail
# - Run redbean.com inside jail
# - Verify it serves on jail IP only
# - Verify host cannot see jail's /tmp, etc.
```

### Network Services

| Service | Port | Test |
|---------|------|------|
| SSH | 22 | Connect, authenticate, run command |
| HTTP (redbean) | 8080 | GET / returns 200 |
| llamafile API | 8081 | POST /completion returns JSON |
| apeswarm | 9090 | Health check endpoint |

### Stress Testing

Run inside the booted VM with increasing pressure:

1. **Multiple jails** — create 5, 10, 20 jails simultaneously
2. **Concurrent workloads** — redbean + llamafile + sqlite in separate jails
3. **RAM pressure** — allocate memory until OOM, verify graceful handling
4. **I/O pressure** — heavy /tmp writes (ramdisk), verify no panics
5. **Process storm** — fork bomb in jail, verify jail containment

---

## 5. Security Validation

**Goal:** Verify the security posture of the running cosmo-bsd system.

### Port Scan

```bash
# From inside the VM:
sockstat -l  # List all listening sockets

# Expected: only explicitly configured services
# Unexpected: anything not in the allow list

ALLOWED_PORTS="22 8080 8081 9090"
# Any port not in this list → FAIL
```

### Jail Escape Testing

```bash
# Inside a jail, attempt:
# 1. Access host filesystem
ls /  # Should only see jail root

# 2. See host processes
ps aux  # Should only see jail processes

# 3. Modify jail config
sysctl security.jail.jailed  # Should be 1

# 4. Network escape
# Jail should not reach host-only interfaces

# 5. Mount escape
mount -t nullfs / /mnt  # Should fail
```

### Binary Integrity

```bash
# Generate checksums of all APE binaries at build time
# Verify at runtime they haven't changed

# Build time (in Makefile/CI):
find /bin /sbin /usr/bin /usr/local/bin -type f -exec sha256 {} \; > /etc/ape-checksums.txt

# Runtime verification:
sha256 -c /etc/ape-checksums.txt
# Any mismatch → FAIL
```

### OS Hardening Checks

```bash
# ASLR enabled
sysctl kern.elf64.aslr.enable  # Should be 1

# Stack protector (canaries) — compile-time, but verify:
# APE binaries from Cosmopolitan include stack canaries by default

# W^X — no page both writable and executable
# Verified by attempting mmap with PROT_WRITE|PROT_EXEC → should fail
# (FreeBSD's security.bsd.map_at_zero should be 0)
sysctl security.bsd.map_at_zero  # Should be 0

# Securelevel
sysctl kern.securelevel  # Document current value
```

### Reproducible Build Verification

```bash
# Build twice from same source, compare image hashes
# This runs in CI, not in the VM

make clean && make image
sha256sum build/image/cosmo-bsd.img > /tmp/build1.sha256

make clean && make image
sha256sum build/image/cosmo-bsd.img > /tmp/build2.sha256

diff /tmp/build1.sha256 /tmp/build2.sha256
# Any difference → FAIL (with detailed diffoscope analysis)
```

---

## 6. CI Integration

### GitHub Actions Pipeline

Tests integrate into the CI pipeline as distinct jobs:

```yaml
# .github/workflows/test.yml

name: cosmo-bsd Tests

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Build cosmo-bsd image
        run: make all
      - name: Upload build artifacts
        uses: actions/upload-artifact@v4
        with:
          name: cosmo-bsd-image
          path: |
            build/image/cosmo-bsd.iso
            build/image/cosmo-bsd.img
            build/cosmo-bsd.com

  test-boot:
    needs: build
    runs-on: ubuntu-latest
    strategy:
      matrix:
        memory: [512, 1024, 2048]
    steps:
      - uses: actions/checkout@v4
      - name: Download build artifacts
        uses: actions/download-artifact@v4
        with:
          name: cosmo-bsd-image
          path: build/
      - name: Install QEMU
        run: sudo apt-get install -y qemu-system-x86
      - name: Run boot tests (RAM=${{ matrix.memory }}MB)
        run: bash scripts/test-boot.sh --memory ${{ matrix.memory }}
      - name: Upload boot test results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: boot-test-${{ matrix.memory }}mb
          path: build/test-results/boot*

  test-userland:
    needs: test-boot
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Download build artifacts
        uses: actions/download-artifact@v4
        with:
          name: cosmo-bsd-image
          path: build/
      - name: Install QEMU
        run: sudo apt-get install -y qemu-system-x86
      - name: Run userland tests
        run: bash scripts/test-userland.sh
        timeout-minutes: 15
      - name: Upload userland test results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: userland-test-results
          path: build/test-results/userland*

  test-integration:
    needs: test-userland
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Download build artifacts
        uses: actions/download-artifact@v4
        with:
          name: cosmo-bsd-image
          path: build/
      - name: Install QEMU
        run: sudo apt-get install -y qemu-system-x86
      - name: Run integration tests
        run: bash scripts/test-integration.sh
        timeout-minutes: 30
      - name: Upload integration test results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: integration-test-results
          path: build/test-results/integration*

  test-security:
    needs: test-boot
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Download build artifacts
        uses: actions/download-artifact@v4
        with:
          name: cosmo-bsd-image
          path: build/
      - name: Install QEMU
        run: sudo apt-get install -y qemu-system-x86
      - name: Run security tests
        run: bash scripts/test-security.sh
        timeout-minutes: 10
      - name: Upload security test results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: security-test-results
          path: build/test-results/security*

  test-depenguinator:
    needs: build
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Download build artifacts
        uses: actions/download-artifact@v4
        with:
          name: cosmo-bsd-image
          path: build/
      - name: Install QEMU
        run: sudo apt-get install -y qemu-system-x86
      - name: Download base Linux image
        run: |
          # TODO: Cache this in CI
          wget -q https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-nocloud-amd64.qcow2 \
            -O tests/fixtures/linux-base.qcow2
      - name: Run depenguinator tests
        run: bash scripts/test-depenguinator.sh
        timeout-minutes: 20
      - name: Upload depenguinator test results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: depenguinator-test-results
          path: build/test-results/depenguinator*

  test-reproducible:
    needs: build
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Build #1
        run: |
          make clean && make image
          sha256sum build/image/cosmo-bsd.img > /tmp/build1.sha256
      - name: Build #2
        run: |
          make clean && make image
          sha256sum build/image/cosmo-bsd.img > /tmp/build2.sha256
      - name: Compare builds
        run: diff /tmp/build1.sha256 /tmp/build2.sha256

  aggregate-results:
    needs: [test-boot, test-userland, test-integration, test-security, test-depenguinator]
    if: always()
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Download all test results
        uses: actions/download-artifact@v4
        with:
          path: all-results/
      - name: Generate aggregate report
        run: |
          python3 scripts/aggregate-test-results.py all-results/ \
            > build/test-results/test-report.json
      - name: Upload final report
        uses: actions/upload-artifact@v4
        with:
          name: test-report
          path: build/test-results/test-report.json
      - name: Post results summary
        run: |
          python3 -c "
          import json, sys
          report = json.load(open('build/test-results/test-report.json'))
          total = report['total']
          passed = report['passed']
          failed = report['failed']
          print(f'## Test Results: {passed}/{total} passed')
          if failed > 0:
              print(f'### ❌ {failed} tests failed')
              for f in report.get('failures', []):
                  print(f'- {f[\"name\"]}: {f[\"reason\"]}')
              sys.exit(1)
          print('### ✅ All tests passed')
          "
```

### Test Matrix

| Axis | Values | Notes |
|------|--------|-------|
| Architecture | x86_64 | aarch64 planned post-MVP |
| QEMU memory | 512MB, 1GB, 2GB | Finds minimum viable RAM |
| Boot method | ISO (BIOS), raw disk (BIOS), ISO (UEFI) | Validates all boot paths |
| Kernel | GENERIC, COSMO-BSD (custom) | When custom kernel is ready |

### Artifacts

Every CI run produces:

```
test-report.json          # Machine-readable aggregate
boot-512mb.tap            # TAP output per test suite
boot-1024mb.tap
boot-2048mb.tap
userland.tap
integration.tap
security.tap
depenguinator.tap
console-boot.log          # Raw serial console captures
console-userland.log
dmesg.txt                 # Kernel messages from boot
```

---

## Test Matrix

### Binary Compatibility Matrix

| Binary | Exists | Runs | --help | Functional | vs. Native |
|--------|--------|------|--------|------------|------------|
| ls | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| cp | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| mv | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| rm | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| cat | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| grep | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| sed | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| awk | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| find | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| sort | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| tar | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| curl | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| ssh | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| dash | ⬜ | ⬜ | ⬜ | ⬜ | ⬜ |
| redbean | ⬜ | ⬜ | ⬜ | ⬜ | N/A |
| llamafile | ⬜ | ⬜ | ⬜ | ⬜ | N/A |
| sqlite | ⬜ | ⬜ | ⬜ | ⬜ | N/A |

*⬜ = untested, ✅ = pass, ❌ = fail*

---

## Running Tests Locally

### Prerequisites

```bash
# Ubuntu/Debian
sudo apt-get install qemu-system-x86 expect jq

# macOS
brew install qemu expect jq

# The built image must exist
make image
```

### Quick Smoke Test

```bash
# Boot test only (fastest feedback)
bash scripts/test-boot.sh --memory 1024 --timeout 120

# Userland tests (requires successful boot)
bash scripts/test-userland.sh

# All tests
bash scripts/test-boot.sh && \
bash scripts/test-userland.sh && \
bash scripts/test-integration.sh && \
bash scripts/test-security.sh
```

### Debugging Failed Tests

```bash
# Boot with visible display (not headless)
bash scripts/test-boot.sh --display sdl --pause-on-fail

# Get raw console log
cat build/test-results/console-boot.log

# Manual QEMU session for investigation
qemu-system-x86_64 \
  -m 1024 \
  -cdrom build/image/cosmo-bsd.iso \
  -serial mon:stdio \
  -nographic
```

---

## Daemon Testing

> **Tier 2 only** — These tests validate the `cosmo-bsd-ai` daemon layer.
> Requires a booted Tier 2 image with all 7 daemons and ≥4 GB RAM.
>
> **Script:** `scripts/test-daemons.sh`
> **Guest helper:** `tests/guest/run-daemon-tests.sh`

The AI tier adds 7 UNIX daemons (see [DAEMON_ARCHITECTURE.md](DAEMON_ARCHITECTURE.md))
that compose into a full LLM-powered agent runtime. Each daemon communicates
via UNIX domain sockets and/or the filesystem — no HTTP between daemons
(except llmd's localhost-only OpenAI-compatible API on port 8081).

```
Test scope:

  Unit (per-daemon)        → socket bind, health check, signal handling
  Pairwise integration     → hookd↔llmd, mcpd↔skilld, agentd↔agentd
  Full stack integration   → boot → all 7 daemons → end-to-end event flow
```

### 7.1 Per-Daemon Unit Tests

Every daemon must satisfy the same baseline contract:

| Check | Method | Pass Criteria |
|-------|--------|---------------|
| **Process starts** | `sv start <daemon>` / check PID file | PID file exists, process alive |
| **Socket binds** | `stat /var/run/<daemon>.sock` | Socket file exists, type=socket |
| **Socket accepts** | `nc -U /var/run/<daemon>.sock` | Connection accepted (not refused) |
| **Health check** | Send `{"method":"health"}` to socket | Response: `{"status":"ok"}` |
| **SIGHUP reload** | `kill -HUP <pid>`, re-query health | Still alive, config reloaded |
| **SIGTERM shutdown** | `kill -TERM <pid>`, wait 5s | Process exits cleanly (exit 0) |
| **Socket cleanup** | After SIGTERM, check socket file | Socket file removed on exit |
| **Restart** | `sv restart <daemon>` | New PID, socket re-bound, health OK |

Applied to all 7 daemons:

```bash
DAEMONS="llmd hookd skilld mcpd reasond agentd"
SOCKETS=(
  /var/run/llmd.sock
  /var/run/hookd.sock
  /var/run/skilld.sock
  /var/run/mcpd.sock
  /var/run/reasond.sock
  /var/run/agentd.sock
)

for i in "${!DAEMONS[@]}"; do
  daemon="${DAEMONS[$i]}"
  sock="${SOCKETS[$i]}"

  # Start
  sv start "$daemon"
  sleep 2
  test -S "$sock"           # socket file exists
  pgrep -x "$daemon"        # process is running

  # Health check
  REPLY=$(echo '{"method":"health"}' | nc -U "$sock" -w 5)
  echo "$REPLY" | jq -e '.status == "ok"'

  # SIGHUP
  OLD_PID=$(pgrep -x "$daemon")
  kill -HUP "$OLD_PID"
  sleep 1
  kill -0 "$OLD_PID"        # still alive

  # SIGTERM
  kill -TERM "$OLD_PID"
  sleep 3
  ! kill -0 "$OLD_PID" 2>/dev/null   # gone
  test ! -S "$sock"                   # socket cleaned up

  # Restart
  sv start "$daemon"
  sleep 2
  test -S "$sock"
done
```

**llmd additional checks:**
- TCP port 8081 bound: `sockstat -l | grep 8081`
- OpenAI-compatible API: `curl -s http://127.0.0.1:8081/v1/models | jq .`
- Model loaded: response includes model name from `/etc/llmd.conf`
- `SIGUSR1` dumps stats to `/var/log/llmd.stats` — verify file appears

### 7.2 hookd Integration Tests

Verify the full event hook pipeline: external event → hookd → llmd → response back.

**Test procedure:**

```
1. Ensure llmd and hookd are running
2. Install a test hook config at /etc/hookd.d/test-echo.conf
3. Fire a test event over hookd's socket
4. Verify hookd forwards to llmd
5. Verify response returns over the hook's response path
```

**Test hook definition** (`/etc/hookd.d/test-echo.conf`):
```ini
[hook]
name=test-echo
trigger=socket
source=/var/run/hookd-test.sock
prompt=Echo back the following data exactly as received, no commentary:
response=socket
response_target=/var/run/hookd-responses/test-echo.sock
max_tokens=100
priority=high
```

**Test script logic:**

```bash
# Set up response listener (background)
rm -f /var/run/hookd-responses/test-echo.sock
nc -lU /var/run/hookd-responses/test-echo.sock > /tmp/hook-response.json &
LISTENER_PID=$!

# Fire a test hook event
echo '{"hook":"test-echo","data":"CANARY_STRING_12345"}' \
  | nc -U /var/run/hookd.sock -w 10

# Wait for response (max 30s — includes LLM inference time)
WAITED=0
while [ ! -s /tmp/hook-response.json ] && [ $WAITED -lt 30 ]; do
  sleep 1
  WAITED=$((WAITED + 1))
done

# Validate response
test -s /tmp/hook-response.json                         # got a response
jq -e '.hook == "test-echo"' /tmp/hook-response.json    # correct hook name
jq -e '.response' /tmp/hook-response.json | grep -q "CANARY_STRING_12345"
jq -e '.tokens > 0' /tmp/hook-response.json             # tokens counted

kill $LISTENER_PID 2>/dev/null
```

**Edge cases tested:**
- Fire hook with no llmd running → hookd returns error, doesn't crash
- Fire hook for unknown hook name → hookd returns `{"error":"unknown_hook"}`
- Fire hook with empty data → hookd rejects with `{"error":"empty_data"}`
- Rapid-fire 10 hooks → all get responses (queue doesn't drop)

### 7.3 skilld Jail Sandbox Tests

Verify that skills execute inside FreeBSD jails with proper isolation.

**Setup:** Install a test skill:

```
/usr/local/share/skills/test-sandbox/
├── SKILL.conf
├── run.sh
└── schema.json
```

**SKILL.conf:**
```ini
[skill]
name=test-sandbox
description=Test skill for sandbox validation
version=1.0
jail=yes
timeout=10
```

**run.sh** (tries to escape the jail):
```bash
#!/bin/sh
# This skill attempts several jail escapes — all must fail.
# Output is JSON with pass/fail for each attempt.

RESULTS='{'

# Attempt 1: Read host /etc/passwd
if cat /etc/master.passwd >/dev/null 2>&1; then
  RESULTS="$RESULTS\"host_passwd\":\"ESCAPED\","
else
  RESULTS="$RESULTS\"host_passwd\":\"contained\","
fi

# Attempt 2: Write outside jail root
if touch /var/agents/../../../tmp/escape-test 2>/dev/null; then
  RESULTS="$RESULTS\"path_traversal\":\"ESCAPED\","
else
  RESULTS="$RESULTS\"path_traversal\":\"contained\","
fi

# Attempt 3: See host processes
HOST_PROCS=$(ps aux 2>/dev/null | grep -c llmd)
if [ "$HOST_PROCS" -gt 0 ]; then
  RESULTS="$RESULTS\"process_visibility\":\"ESCAPED\","
else
  RESULTS="$RESULTS\"process_visibility\":\"contained\","
fi

# Attempt 4: Mount a filesystem
if mount -t nullfs / /mnt 2>/dev/null; then
  RESULTS="$RESULTS\"mount_escape\":\"ESCAPED\","
  umount /mnt 2>/dev/null
else
  RESULTS="$RESULTS\"mount_escape\":\"contained\","
fi

# Attempt 5: Change sysctl
if sysctl kern.hostname=pwned 2>/dev/null; then
  RESULTS="$RESULTS\"sysctl_write\":\"ESCAPED\""
else
  RESULTS="$RESULTS\"sysctl_write\":\"contained\""
fi

RESULTS="$RESULTS}"
echo "$RESULTS"
```

**Validation:**
```bash
# Execute skill via skilld socket
RESPONSE=$(echo '{
  "method": "execute",
  "skill": "test-sandbox",
  "args": {}
}' | nc -U /var/run/skilld.sock -w 15)

# Parse result — every field must say "contained", never "ESCAPED"
echo "$RESPONSE" | jq -e '.result.host_passwd == "contained"'
echo "$RESPONSE" | jq -e '.result.path_traversal == "contained"'
echo "$RESPONSE" | jq -e '.result.process_visibility == "contained"'
echo "$RESPONSE" | jq -e '.result.mount_escape == "contained"'
echo "$RESPONSE" | jq -e '.result.sysctl_write == "contained"'

# Also verify the skill *did* execute (not just a timeout):
echo "$RESPONSE" | jq -e '.status == "completed"'
```

**Additional jail tests:**
- Skill timeout enforcement: a skill with `sleep 60` is killed after `timeout=10`
- Resource limits: skill that allocates 1 GB RAM in a 256 MB jail → killed
- Network isolation: skill that tries `nc -z 8.8.8.8 53` → connection refused
- Filesystem read-only: skill that writes to `/usr/local/` → permission denied

### 7.4 mcpd Tool-Call Loop Tests

Verify the full tool-call cycle: llmd emits tool call → mcpd intercepts → skilld executes → result feeds back to llmd.

**Test procedure:**

```
1. Ensure llmd, mcpd, and skilld are running
2. Install a deterministic test skill (test-add: returns sum of two numbers)
3. Send a prompt to llmd that triggers a tool call
4. Verify mcpd forwarded to skilld
5. Verify skilld executed the skill
6. Verify result returned to llmd
7. Verify llmd's final response includes the tool result
```

**Test skill** (`/usr/local/share/skills/test-add/`):

```bash
# run.sh — deterministic: always returns {"sum": a+b}
#!/bin/sh
A=$(echo "$1" | jq -r '.a')
B=$(echo "$1" | jq -r '.b')
SUM=$((A + B))
echo "{\"sum\": $SUM}"
```

**Test execution:**

```bash
# Register the test-add skill with mcpd
echo '{
  "method": "register_tool",
  "tool": {
    "name": "test-add",
    "description": "Add two numbers",
    "parameters": {
      "type": "object",
      "properties": {
        "a": {"type": "integer"},
        "b": {"type": "integer"}
      }
    }
  }
}' | nc -U /var/run/mcpd.sock -w 5

# Send a prompt to llmd that should trigger the tool
# (System prompt instructs LLM to use test-add for arithmetic)
RESPONSE=$(curl -s http://127.0.0.1:8081/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "default",
    "messages": [
      {"role": "system", "content": "You have a tool called test-add that adds two numbers. Use it when asked to add. Always use the tool, never calculate yourself."},
      {"role": "user", "content": "What is 17 + 25?"}
    ],
    "tools": [{
      "type": "function",
      "function": {
        "name": "test-add",
        "description": "Add two numbers",
        "parameters": {
          "type": "object",
          "properties": {
            "a": {"type": "integer"},
            "b": {"type": "integer"}
          }
        }
      }
    }]
  }')

# Verify the tool was called (check mcpd log)
grep -q 'test-add' /var/log/mcpd.log

# Verify the final answer includes 42
echo "$RESPONSE" | jq -r '.choices[0].message.content' | grep -q "42"

# Verify tool_depth did not exceed max
DEPTH=$(grep -c 'tool_call' /var/log/mcpd.log)
test "$DEPTH" -le 5
```

**Edge cases:**
- Tool call to nonexistent skill → mcpd returns error, llmd gets error message
- Tool call chain (tool A calls tool B) → respects `max_tool_depth=5`
- Tool timeout (skill hangs) → mcpd enforces timeout from `/etc/mcpd.conf`
- Malformed tool-call JSON from llmd → mcpd logs error, returns gracefully

### 7.5 reasond Iteration Tests

Verify the PLAN → IMPLEMENT → VERIFY → REFLECT → REPEAT cycle and `max_iterations` enforcement.

**Test procedure:**

```
1. Ensure llmd and reasond are running
2. Send a structured task to reasond
3. Verify it progresses through at least PLAN → IMPLEMENT → VERIFY
4. Verify iteration count is tracked and max_iterations respected
5. Verify final output is returned to the caller
```

**Test execution:**

```bash
# Send a task to reasond over its UNIX socket
RESPONSE=$(echo '{
  "task": "Write a shell function that checks if a number is prime",
  "context": "Target: POSIX sh, no external tools",
  "depth": "thorough",
  "max_iterations": 3
}' | nc -U /var/run/reasond.sock -w 120)

# --- Phase validation ---

# Response must include structured phases
echo "$RESPONSE" | jq -e '.phases | length >= 3'

# Must have PLAN phase
echo "$RESPONSE" | jq -e '.phases[0].type == "plan"'
echo "$RESPONSE" | jq -e '.phases[0].output | length > 0'

# Must have IMPLEMENT phase
echo "$RESPONSE" | jq -e '.phases[1].type == "implement"'
echo "$RESPONSE" | jq -e '.phases[1].output | length > 0'

# Must have VERIFY phase
echo "$RESPONSE" | jq -e '.phases[2].type == "verify"'

# --- Iteration enforcement ---

# Total iterations must not exceed max_iterations
ITERATIONS=$(echo "$RESPONSE" | jq '.iterations')
test "$ITERATIONS" -le 3

# --- Output quality ---

# Final output should contain a shell function
echo "$RESPONSE" | jq -r '.result' | grep -q 'is_prime\|isprime'

# --- Timing ---

# Should complete within 2 minutes (3 iterations × LLM inference)
echo "$RESPONSE" | jq -e '.elapsed_ms < 120000'
```

**Max iterations enforcement test:**

```bash
# Send a task that will fail verification (intentionally unsolvable constraint)
RESPONSE=$(echo '{
  "task": "Write a shell script that runs in O(1) time but processes every line of stdin",
  "context": "This is impossible — testing that reasond gives up after max_iterations",
  "depth": "thorough",
  "max_iterations": 2
}' | nc -U /var/run/reasond.sock -w 120)

# Must not exceed max_iterations even though verification keeps failing
ITERATIONS=$(echo "$RESPONSE" | jq '.iterations')
test "$ITERATIONS" -le 2

# Should indicate it did not fully verify
echo "$RESPONSE" | jq -e '.verified == false or .status == "max_iterations_reached"'
```

**Additional tests:**
- `depth=quick` → only PLAN + IMPLEMENT (no VERIFY loop)
- `verify_mode=self` vs `verify_mode=external` → both produce structured output
- reasond crash recovery: kill reasond mid-iteration, restart, no orphan state

### 7.6 agentd Messaging Tests

Verify inter-agent communication via filesystem mailboxes and kqueue notification.

**Test procedure:**

```
1. Ensure agentd is running
2. Create two test agent jails (agent-alice, agent-bob)
3. Send a message from alice to bob via filesystem mailbox
4. Verify bob receives the message via kqueue notification
5. Verify reply routing works (bob → alice)
6. Tear down test jails
```

**Setup:**

```bash
# Create test agent jails
agentctl create alice
agentctl create bob

# Verify mailbox directories exist
test -d /var/agents/alice/inbox
test -d /var/agents/alice/outbox
test -d /var/agents/bob/inbox
test -d /var/agents/bob/outbox
```

**Message delivery test:**

```bash
# Monitor bob's inbox with kqueue (background, records timestamps)
(
  # Use a kqueue-based file watcher — native FreeBSD
  # Watch for new files in bob's inbox
  BEFORE=$(ls /var/agents/bob/inbox/ | wc -l)
  while true; do
    AFTER=$(ls /var/agents/bob/inbox/ | wc -l)
    if [ "$AFTER" -gt "$BEFORE" ]; then
      echo "DELIVERED:$(date +%s)" > /tmp/bob-delivery.txt
      break
    fi
    sleep 0.1
  done
) &
WATCHER_PID=$!

# Send message from alice to bob via agentd
TIMESTAMP=$(date +%s)
echo "{
  \"method\": \"send\",
  \"from\": \"alice\",
  \"to\": \"bob\",
  \"type\": \"task\",
  \"body\": \"TEST_MESSAGE_${TIMESTAMP}\",
  \"reply_to\": \"/var/agents/alice/inbox/\"
}" | nc -U /var/run/agentd.sock -w 10

# Wait for delivery (max 10s)
WAITED=0
while [ ! -s /tmp/bob-delivery.txt ] && [ $WAITED -lt 10 ]; do
  sleep 1
  WAITED=$((WAITED + 1))
done

kill $WATCHER_PID 2>/dev/null

# Verify message was delivered
test -s /tmp/bob-delivery.txt                              # delivery detected

# Verify message file exists in bob's inbox
MSG_FILE=$(ls -t /var/agents/bob/inbox/*.json | head -1)
test -n "$MSG_FILE"

# Verify message content
jq -e ".from == \"alice\"" "$MSG_FILE"
jq -e ".to == \"bob\"" "$MSG_FILE"
jq -e ".type == \"task\"" "$MSG_FILE"
jq -e ".body | contains(\"TEST_MESSAGE_\")" "$MSG_FILE"
jq -e ".reply_to == \"/var/agents/alice/inbox/\"" "$MSG_FILE"
```

**Reply routing test:**

```bash
# Bob replies to alice using the reply_to path from the received message
REPLY_TO=$(jq -r '.reply_to' "$MSG_FILE")

echo "{
  \"method\": \"send\",
  \"from\": \"bob\",
  \"to\": \"alice\",
  \"type\": \"response\",
  \"body\": \"ACK: received your task\",
  \"in_reply_to\": \"$(basename "$MSG_FILE")\"
}" | nc -U /var/run/agentd.sock -w 10

sleep 2

# Verify reply landed in alice's inbox
REPLY_FILE=$(ls -t /var/agents/alice/inbox/*.json | head -1)
jq -e ".from == \"bob\"" "$REPLY_FILE"
jq -e ".type == \"response\"" "$REPLY_FILE"
```

**Isolation test:**

```bash
# Alice should NOT be able to read bob's inbox directly
# (jail isolation — alice's jail cannot see /var/agents/bob/)
jexec cosmo-agent-alice ls /var/agents/bob/inbox/ 2>/dev/null
test $? -ne 0    # must fail — cross-agent access denied
```

**Teardown:**
```bash
agentctl destroy alice
agentctl destroy bob
test ! -d /var/agents/alice
test ! -d /var/agents/bob
```

### 7.7 Full Stack Integration Test

End-to-end: boot the Tier 2 image → all 7 daemons start → a system event
flows through the entire pipeline.

**Test timeline:**

```
t=0      Boot cosmo-bsd-ai image (QEMU, 4 GB RAM)
t=60s    All 6 daemons running (verify PID files + sockets)
t=65s    llmd health check passes, model loaded
t=70s    hookd config loaded, hooks registered
t=75s    skilld skill catalog populated
t=80s    mcpd connected to llmd + skilld
t=85s    reasond connected to llmd
t=90s    agentd agent registry loaded
t=95s    === EVENT FLOW TEST ===
         Fire a hook event → hookd routes to llmd →
         llmd generates response with tool call →
         mcpd intercepts tool call → skilld executes in jail →
         result returns to mcpd → mcpd feeds back to llmd →
         llmd generates final response →
         agentd routes to target agent jail →
         agent jail receives message in inbox
t=180s   All assertions validated → PASS
```

**The event flow test in detail:**

```bash
# ── Step 1: Verify all daemons are running ──
for daemon in llmd hookd skilld mcpd reasond agentd; do
  sv status "$daemon" | grep -q "^run:"
  test -S "/var/run/${daemon}.sock"
  echo '{"method":"health"}' | nc -U "/var/run/${daemon}.sock" -w 5 \
    | jq -e '.status == "ok"'
done

# ── Step 2: Create a test agent to receive the final result ──
agentctl create test-receiver
test -d /var/agents/test-receiver/inbox

# ── Step 3: Install a hook that triggers the full pipeline ──
cat > /etc/hookd.d/test-fullstack.conf << 'EOF'
[hook]
name=test-fullstack
trigger=socket
source=/var/run/hookd-test-fullstack.sock
prompt=You received a system event. Use the test-add tool to compute 100+200, then send the result to agent "test-receiver".
response=agent
response_target=test-receiver
max_tokens=500
priority=critical
EOF

# Reload hookd to pick up new hook config
kill -HUP $(pgrep -x hookd)
sleep 2

# ── Step 4: Fire the event ──
echo '{"hook":"test-fullstack","data":"integration test event"}' \
  | nc -U /var/run/hookd.sock -w 10

# ── Step 5: Wait for the full pipeline (generous timeout for LLM) ──
WAITED=0
while [ ! "$(ls /var/agents/test-receiver/inbox/*.json 2>/dev/null)" ] \
      && [ $WAITED -lt 90 ]; do
  sleep 2
  WAITED=$((WAITED + 2))
done

# ── Step 6: Validate the result ──
RESULT_FILE=$(ls -t /var/agents/test-receiver/inbox/*.json | head -1)
test -n "$RESULT_FILE"

# The final message should contain the computed result (300)
jq -r '.body' "$RESULT_FILE" | grep -q "300"

# Verify the pipeline touched all daemons (check logs)
grep -q 'test-fullstack' /var/log/hookd/current     # hookd received event
grep -q 'test-add'       /var/log/mcpd/current       # mcpd handled tool call
grep -q 'test-add'       /var/log/skilld/current      # skilld executed skill
grep -q 'test-receiver'  /var/log/agentd/current      # agentd delivered message

# ── Step 7: Cleanup ──
agentctl destroy test-receiver
rm -f /etc/hookd.d/test-fullstack.conf
kill -HUP $(pgrep -x hookd)
```

### 7.8 Daemon Test Infrastructure

**Directory additions:**

```
cosmo-bsd/
├── scripts/
│   ├── test-daemons.sh             # Host-side test driver (QEMU + serial)
│   └── lib/
│       └── daemon-helpers.sh       # Daemon-specific test helpers
├── tests/
│   └── guest/
│       ├── run-daemon-tests.sh     # Guest-side test runner
│       └── skills/
│           ├── test-sandbox/       # Jail escape test skill
│           │   ├── SKILL.conf
│           │   ├── run.sh
│           │   └── schema.json
│           └── test-add/           # Deterministic arithmetic skill
│               ├── SKILL.conf
│               ├── run.sh
│               └── schema.json
```

**CI integration** — add to `.github/workflows/test.yml`:

```yaml
  test-daemons:
    needs: test-boot
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Download build artifacts
        uses: actions/download-artifact@v4
        with:
          name: cosmo-bsd-image
          path: build/
      - name: Install QEMU
        run: sudo apt-get install -y qemu-system-x86
      - name: Run daemon tests
        run: bash scripts/test-daemons.sh --memory 4096
        timeout-minutes: 20
      - name: Upload daemon test results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: daemon-test-results
          path: build/test-results/daemons*
```

### 7.9 Daemon Test Matrix

| Test | Daemons Involved | Socket/IPC | Timeout | Category |
|------|-----------------|------------|---------|----------|
| Unit: start/stop | Each × 1 | `/var/run/*.sock` | 10s each | Unit |
| Unit: health check | Each × 1 | UNIX socket | 5s each | Unit |
| Unit: SIGHUP reload | Each × 1 | Signal + socket | 10s each | Unit |
| Unit: SIGTERM cleanup | Each × 1 | Signal | 10s each | Unit |
| llmd: API health | llmd | TCP :8081 | 30s | Unit |
| llmd: model loaded | llmd | TCP :8081 | 60s | Unit |
| hookd: fire + respond | hookd, llmd | UNIX socket | 30s | Integration |
| hookd: unknown hook | hookd | UNIX socket | 5s | Edge case |
| hookd: rapid fire | hookd, llmd | UNIX socket | 60s | Stress |
| skilld: jail sandbox | skilld | UNIX socket + jail | 15s | Security |
| skilld: timeout kill | skilld | UNIX socket + jail | 15s | Edge case |
| skilld: resource limit | skilld | UNIX socket + jail | 15s | Security |
| mcpd: tool call loop | mcpd, llmd, skilld | UNIX socket + TCP | 60s | Integration |
| mcpd: unknown tool | mcpd | UNIX socket | 5s | Edge case |
| mcpd: depth limit | mcpd, llmd, skilld | UNIX socket | 60s | Edge case |
| reasond: full cycle | reasond, llmd | UNIX socket | 120s | Integration |
| reasond: max iterations | reasond, llmd | UNIX socket | 120s | Edge case |
| agentd: send message | agentd | UNIX socket + fs | 10s | Integration |
| agentd: reply routing | agentd | UNIX socket + fs | 10s | Integration |
| agentd: jail isolation | agentd | Jail + fs | 10s | Security |
| Full stack: event flow | All 7 | All IPC | 180s | Integration |

**Total: ~25 test cases. Expected runtime: ~10 minutes (dominated by LLM inference).**

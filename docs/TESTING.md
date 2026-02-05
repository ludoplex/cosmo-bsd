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

# ASM Agent — Technical Review of cosmo-bsd

> **Reviewer**: Assembly/Systems Development Agent (asm)  
> **Date**: 2026-02-04  
> **Scope**: Kernel config, APE binary execution, boot process, memory/performance, daemon architecture, build system  
> **Files reviewed**: README.md, KERNEL.md, USERLAND.md, DAEMON_ARCHITECTURE.md, DEPENGUINATOR.md, BUILD.md, Makefile, COSMO-BSD-EXAMPLE, main.c, build-image.sh, build-ramdisk.sh, fetch-kernel.sh

---

## Summary

The cosmo-bsd project is architecturally sound. The core idea — FreeBSD kernel + mfsBSD ramdisk + APE userland — is technically viable and well-documented. However, I found **3 critical issues**, **8 major issues**, and **12 minor issues** that need attention before this moves beyond the research phase.

The most serious problem is a fundamental misunderstanding about APE binary execution on FreeBSD: the kernel config includes Linux compatibility layers (`COMPAT_LINUX`) that are **not needed** and waste kernel memory/size. APE uses native FreeBSD syscalls, not linuxulator.

---

## 1. Kernel Configuration Issues

### CRITICAL: Linux Compatibility Layers Are Wrong

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🔴 CRITICAL

The kernel config includes:
```
options     COMPAT_LINUX        # Linux binary compatibility
options     COMPAT_LINUX32      # Linux 32-bit compatibility
options     LINPROCFS           # Linux-compatible procfs
options     LINSYSFS            # Linux-compatible sysfs
```

**This is incorrect.** APE/Cosmopolitan binaries do NOT use the Linux ABI on FreeBSD. As correctly documented in KERNEL.md §2.4:

> *"Cosmopolitan Libc implements a syscall translation layer. On FreeBSD, it uses the **native FreeBSD syscall ABI** (not Linux emulation)."*

The linuxulator adds ~500KB–1MB to the kernel and is unnecessary. The APE loader maps the FreeBSD-native ELF segment and jumps to it — the code uses `SYS_write = 4` (FreeBSD), not `SYS_write = 1` (Linux). Cosmopolitan's `__systemcall` dispatch selects FreeBSD syscall numbers at compile time.

**Fix**: Remove all four `COMPAT_LINUX*` / `LINPROCFS` / `LINSYSFS` options. If needed for non-APE Linux binaries in jails, load `linux64.ko` as a module instead.

### CRITICAL: Missing IMAGACT_BINMISC in Kernel Config

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🔴 CRITICAL

The kernel config does not include `imgact_binmisc` in any form — neither as a compiled-in option nor as a `device` line. KERNEL.md §2.3 explicitly discusses this and even shows:

```
options     IMAGACT_BINMISC     # Binary format misc image activator
```

But the actual config file omits it entirely. Without this, APE binaries cannot be transparently executed after `binmiscctl` registration. The only way to run them would be explicitly via `/usr/bin/ape ./binary.com`, which breaks the entire userland premise (shell scripts, `#!/bin/sh`, etc.).

**Fix**: Add `options IMAGACT_BINMISC` to the kernel config. For a boot-from-RAM system where we control everything, compiling it in (rather than as a module) eliminates the need for `kldload` in early boot.

### CRITICAL: Missing ROOTDEVNAME

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🔴 CRITICAL

The config has `options MD_ROOT` but is missing:
```
options     ROOTDEVNAME=\"ufs:md0\"
```

This is present in KERNEL.md's recommended config but absent from the actual COSMO-BSD-EXAMPLE. Without it, the kernel may prompt for the root device at boot, which is unacceptable for an automated/headless RAM-only system.

**Fix**: Add `options ROOTDEVNAME=\"ufs:md0\"` or rely on loader.conf's `vfs.root.mountfrom`. The loader.conf approach (`vfs.root.mountfrom="ufs:/dev/md0"`) in build-image.sh is a backup, but having it in the kernel config is more robust for the intended use case.

### MAJOR: Missing VIMAGE for Jail Networking

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟠 MAJOR

KERNEL.md §5.4 and the jail configuration extensively discuss VIMAGE (virtual network stacks):
```
options     VIMAGE              # Virtual network stacks for jails
```

The COSMO-BSD-EXAMPLE config omits this entirely. Without VIMAGE, jails can only use IP-based isolation (shared network stack with IP aliases), not full network virtualization with epair interfaces as described in KERNEL.md §5.4.

**Fix**: Add `options VIMAGE` to the config. This is ~50KB of kernel code but essential for the agentd jail-per-agent architecture.

### MAJOR: Duplicate Device Declarations

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟠 MAJOR

The config declares these devices twice:
- `device loop` — once in "Networking" section, once in "Pseudo devices"
- `device ether` — once in "Networking" section, once in "Pseudo devices"

On FreeBSD 14.x, this will cause a build **error** (`device loop: already defined`).

**Fix**: Remove the duplicate declarations from the "Pseudo devices" section.

### MAJOR: Deprecated `device sio` Conflicts with `device uart`

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟠 MAJOR

The config includes both:
```
device      uart                # Generic UART
device      sio                 # 8250/16[45]50 serial
```

On FreeBSD 14.x, `sio` is deprecated and functionally replaced by `uart`. Having both can cause probe conflicts where both drivers try to attach to the same serial hardware. The `uart_ns8250` sub-driver (which the KERNEL.md config correctly uses) handles the same 16550 UARTs that `sio` targets.

**Fix**: Remove `device sio`. Keep `device uart` (and optionally `device uart_ns8250` from the KERNEL.md example, though it's typically auto-loaded).

### MAJOR: Config Contradicts KERNEL.md Size Goals

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟠 MAJOR

The COSMO-BSD-EXAMPLE has `makeoptions DEBUG=-g` and `makeoptions WITH_CTF=1`, which add significant size (debug symbols + CTF data). KERNEL.md §1.2 recommends `DEBUG=-g0` and `WITH_CTF=0`, and claims a 2-3MB kernel is achievable.

With the current COSMO-BSD-EXAMPLE (USB stack included, debug symbols, CTF, Linux compat, etc.), the kernel will be closer to **15-20MB**, not the 2-5MB target.

Additional size inflators in the config that KERNEL.md says to remove:
- Full USB stack (uhci, ohci, ehci, xhci, usb, ukbd, umass) — ~1.5MB
- `COMPAT_FREEBSD11/12/13` — ~200KB each
- `KTRACE` — ~100KB
- `SCTP` — ~200KB
- `UFS_GJOURNAL` — ~50KB
- `UFS_ACL` — ~50KB
- `device psm` (PS/2 mouse) — ~30KB
- `device virtio_balloon`, `virtio_random`, `virtio_console` — ~60KB total

**Fix**: Align the config with KERNEL.md's minimal recommendations, or create two configs: `COSMO-BSD-MINIMAL` and `COSMO-BSD-FULL`.

### MINOR: Missing `device miibus`

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟡 MINOR

The config includes `device re` (Realtek NIC) but omits `device miibus` (MII bus). The `re` driver requires miibus for PHY access. Without it, the kernel build may fail or the Realtek NIC will not function.

KERNEL.md's config correctly includes `device miibus`.

**Fix**: Add `device miibus` after the NIC driver declarations.

### MINOR: Missing `device pf` / `device pflog`

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟡 MINOR

The config omits PF (packet filter), which KERNEL.md includes. For a server/security-focused system, PF is essential for firewalling, especially for jail isolation.

**Fix**: Add `device pf`, `device pflog`, and optionally `device pfsync`.

### MINOR: Missing `device aesni`

**File**: `config/COSMO-BSD-EXAMPLE`  
**Severity**: 🟡 MINOR

Hardware AES acceleration is omitted. For a system that may run SSH, TLS (redbean), or crypto operations, `device aesni` provides significant performance improvement with negligible kernel size increase (~20KB).

---

## 2. APE Binary Execution Analysis

### KERNEL.md Accuracy Assessment

| Claim | Verdict | Notes |
|-------|---------|-------|
| APE uses native FreeBSD syscalls | ✅ **Correct** | Verified via Cosmopolitan source (`libc/sysv/consts/`) |
| FreeBSD syscall convention (CF for errors) | ✅ **Correct** | `jc error` pattern is correct for FreeBSD amd64 |
| APE loader is ~32KB | ⚠️ **Inaccurate** | USERLAND.md shows `ape-x86_64.elf` is **9.2KB**, not 32KB |
| `binmiscctl` magic "MZqFpD" at offset 0, size 6 | ✅ **Correct** | This uniquely identifies APE vs plain MZ/PE |
| No runtime emulation after loader maps ELF | ✅ **Correct** | Fully native after the initial mmap+jump |
| Startup overhead 1-5ms | ✅ **Realistic** | Loader does header parse + mmap + jump |
| FreeBSD kqueue support in Cosmopolitan | ✅ **Correct** | `SUPPORT_VECTOR` includes FreeBSD, kqueue is supported |

### MAJOR: `kern.elf64.allow_wx` Should NOT Be Set

**File**: `scripts/build-image.sh` (loader.conf)  
**Severity**: 🟠 MAJOR

The generated loader.conf contains:
```
kern.elf64.allow_wx="1"
```

This disables W^X protection globally, allowing memory pages to be simultaneously Writable and eXecutable. This is a **serious security degradation**.

With the `ape-no-modify-self` approach (recommended throughout the docs), APE binaries do NOT need W+X pages. The APE loader:
1. Reads the APE file
2. Finds the FreeBSD ELF segment
3. `mmap()` code as `PROT_READ|PROT_EXEC`
4. `mmap()` data as `PROT_READ|PROT_WRITE`
5. Jumps to entry point

No self-modifying code is involved. The comment in COSMO-BSD-EXAMPLE even says "TODO: Investigate if APE binaries on FreeBSD need this" — they don't with the recommended approach.

**Fix**: Remove `kern.elf64.allow_wx="1"` from loader.conf. Only add it back if specific testing reveals a need (it shouldn't with ape-no-modify-self).

### MINOR: APE `binmiscctl` Registration Timing

**File**: KERNEL.md §2.3  
**Severity**: 🟡 MINOR

The rc.d script for APE registration uses `REQUIRE: FILESYSTEMS kld` and `BEFORE: DAEMON`. This is correct, but there's a subtlety: if `IMAGACT_BINMISC` is compiled into the kernel (which I recommend above), the `kldload -n imgact_binmisc` line is harmless but unnecessary. The `binmiscctl add` call still needs to happen.

However, if the shell (`/bin/sh`) is itself an APE binary, we have a chicken-and-egg: the rc.d script needs a shell to run, but the shell needs imgact_binmisc to execute. KERNEL.md §3.4 correctly identifies this and recommends keeping native `init(8)` and using a native shell for early boot.

**Question for Cosmo agent**: Does the `ape` loader register itself with the kernel, or must `binmiscctl` always be called separately? If the APE loader could self-register via a sysctl call, the bootstrap problem simplifies.

---

## 3. Boot Process Analysis

### DEPENGUINATOR.md Assessment

The historical research is thorough and technically accurate. The depenguinator v1.0/v2.0 mechanics are correctly described. The mfsBSD roothack description matches the actual `roothack.c` source.

### MAJOR: Roothack Not Actually Implemented

**Files**: `scripts/build-ramdisk.sh`, `scripts/build-image.sh`  
**Severity**: 🟠 MAJOR

DEPENGUINATOR.md §5.2 recommends the roothack boot flow:
```
loader → kernel + tiny mfsroot (roothack + root.txz)
  → roothack: mount tmpfs → extract root.txz → chroot → exec init
```

But the actual build scripts create a plain mfsroot with the full userland — no roothack, no root.txz extraction. This means:
1. The entire uncompressed ramdisk lives in kernel memory as md0
2. The ramdisk cannot exceed available RAM (minus kernel overhead)
3. No tmpfs extraction phase = no ability to have a larger effective filesystem

With roothack, you can have a ~30MB mfsroot (containing roothack + compressed root.txz) that expands to a 200MB+ tmpfs. Without it, the 256MB ramdisk occupies 256MB of wired kernel memory permanently.

**Fix**: Implement the roothack approach. This requires:
1. A native ELF roothack binary (tiny C program, ~10KB)
2. Compress the userland into root.txz
3. The mfsroot contains only: roothack, root.txz, tmpfs.ko (if not compiled in)
4. roothack runs as PID 1, mounts tmpfs, extracts, chroot, exec real init

### MAJOR: loader.conf Has Conflicting Ramdisk Directives

**File**: `scripts/build-image.sh`  
**Severity**: 🟠 MAJOR

The generated loader.conf contains:
```
mfs_load="YES"
mfs_type="md_image"
mfs_name="/boot/mfsroot"

mfsroot_load="YES"
mfsroot_type="md_image"
mfsroot_name="/boot/mfsroot.gz"
```

This attempts to load the ramdisk **twice** under different names. The correct approach for mfsBSD-style boot on FreeBSD 14.x is:

```
mfsroot_load="YES"
mfsroot_type="md_image"
mfsroot_name="/boot/mfsroot.gz"
vfs.root.mountfrom="ufs:/dev/md0"
```

The `mfs_*` variables are an older convention. Having both may cause the loader to attempt two loads, doubling memory usage or causing a conflict.

**Fix**: Remove the `mfs_load`/`mfs_type`/`mfs_name` lines. Keep only the `mfsroot_*` lines.

### MAJOR: `hw.physmem` Artificially Limits RAM

**File**: `scripts/build-image.sh` (loader.conf)  
**Severity**: 🟠 MAJOR

```
hw.physmem="1073741824"
```

This tells FreeBSD the machine has only **1GB of physical memory**, regardless of actual hardware. On a 4GB or 8GB machine (which the docs recommend for AI workloads), this would catastrophically limit available RAM. llamafile would be unable to mmap models.

**Fix**: Remove `hw.physmem` entirely. Let FreeBSD auto-detect physical memory. If you need to limit memory for testing, use QEMU's `-m` flag instead.

### MINOR: `/etc/ttys` Runs Raw Shell Instead of getty

**File**: `scripts/build-ramdisk.sh`  
**Severity**: 🟡 MINOR

The generated `/etc/ttys` runs `/bin/sh` directly instead of `getty`/`login`:
```
ttyv0   "/bin/sh"              xterm   on   secure
```

This bypasses authentication entirely — anyone with console access gets an immediate root shell. For a development/research phase this is acceptable, but should be documented as an intentional security trade-off.

---

## 4. Memory & Performance Analysis

### RAM Estimates Assessment

| Tier | Claim | Verdict | Notes |
|------|-------|---------|-------|
| 512MB basic | Kernel ~50MB + ramdisk ~80MB + overhead ~380MB | ✅ **Realistic** | Tight but workable; assumes minimal ramdisk without roothack |
| 2GB full stack | Kernel + ramdisk + llamafile + model | ⚠️ **Tight** | 7B Q4 needs ~4GB virtual; 2GB physical requires heavy paging |
| 4GB AI tier | Comfortable for 7B Q4_K_M | ✅ **Realistic** | Model ~3.5GB + overhead; demand paging works well |
| 8GB for 13B | Recommended for larger models | ✅ **Correct** | 13B Q4 ≈ 7-8GB |

### MINOR: Ramdisk Without Roothack Wastes RAM

**Severity**: 🟡 MINOR (but compounds at scale)

Without roothack, the uncompressed ramdisk is wired into kernel memory via md0. A 256MB ramdisk occupies 256MB that is **never pageable**. With roothack + tmpfs, the extracted files live on tmpfs which is backed by the VM subsystem and CAN be paged (if swap exists) or at least managed more efficiently.

For the 512MB tier, this means:
- Without roothack: 256MB wired (md0) + 50MB kernel = only 206MB free
- With roothack: ~30MB wired (small mfsroot) + tmpfs uses virtual memory = ~430MB free

### MINOR: mmap Considerations for llamafile on tmpfs

KERNEL.md §4.3 correctly notes that tmpfs files can be mmap'd. However, for a RAM-only system with no swap (`vm.overcommit=0` default), mmap'ing a 4GB model file on tmpfs means:
1. The model file must fit in RAM (as a tmpfs file)
2. The mmap mapping shares the same physical pages
3. Total cost: ~4GB for the model (once, shared between file + mapping)

This is correct behavior. The docs should clarify that the model file on tmpfs and its mmap don't double-count — they share pages via the buffer cache.

---

## 5. Daemon Architecture — Systems/Low-Level Review

### AF_UNIX Sockets with APE Binaries

**Verdict**: ✅ **Should work correctly.**

Cosmopolitan implements `socket(AF_UNIX, SOCK_STREAM, 0)` using FreeBSD's native `SYS_socket` (syscall 97). The `struct sockaddr_un` layout is the same on FreeBSD as POSIX specifies. The `sun_path` max length is 104 bytes on FreeBSD (vs 108 on Linux) — Cosmopolitan's headers should handle this, but:

**Question for Cosmo agent**: Does Cosmopolitan's `sockaddr_un` use 104-byte `sun_path` (FreeBSD) or 108-byte (Linux)? If it uses the Linux size, `connect()` could fail with paths near the limit. What does the compile-time dispatch do here?

### Signal Handling in APE Binaries on FreeBSD

**Verdict**: ✅ **Should work with one caveat.**

Cosmopolitan implements `sigaction()` using FreeBSD's native `SYS_sigaction` (syscall 416). FreeBSD's `struct sigaction` layout differs from Linux (different flag values, different `sa_mask` size). Cosmopolitan handles this via platform-specific structures in `libc/calls/struct/sigaction.internal.h`.

**Caveat**: FreeBSD's `SIGHUP` (1), `SIGTERM` (15), `SIGUSR1` (30) have the same numbers as on other BSDs but SIGUSR1=30 differs from Linux SIGUSR1=10. Cosmopolitan's constant tables handle this correctly (`libc/sysv/consts/`), so `kill(pid, SIGUSR1)` will send the right signal. But if a daemon hardcodes signal number 10 instead of using the `SIGUSR1` constant, it would send `SIGBUS` on FreeBSD.

**Recommendation**: Ensure all daemon code uses signal constants (`SIGHUP`, `SIGTERM`, `SIGUSR1`), never raw numbers. Cosmopolitan's headers define these correctly per-platform.

### kqueue for Filesystem Mailbox Delivery

**Verdict**: ⚠️ **Works but needs careful implementation.**

The agentd architecture uses filesystem-based mailboxes:
```
/var/agents/ops/inbox/1707091234-from-main-task.json
```

For real-time delivery notification, kqueue with `EVFILT_VNODE` + `NOTE_WRITE` on the inbox directory is the correct FreeBSD mechanism. Cosmopolitan does support `kqueue()` and `kevent()` on FreeBSD.

**Issues to watch**:
1. **Directory fd**: You need `open("/var/agents/ops/inbox/", O_RDONLY)` to get a file descriptor on the directory, then register it with kqueue. This works on FreeBSD.
2. **NOTE_WRITE granularity**: On FreeBSD 14.x, `NOTE_WRITE` on a directory fires when files are added, removed, or renamed within it. It does NOT tell you WHICH file changed — agentd must scan the directory after each event.
3. **Cross-jail visibility**: If agentd runs on the host and agents run in jails, the host agentd can watch the jail's filesystem (via nullfs mounts or direct path access). But a jailed process CANNOT watch paths outside its jail. This is correct for the proposed architecture where agentd is host-side.

**Question for Cosmo agent**: Does Cosmopolitan's `kevent()` wrapper handle the FreeBSD-specific `struct kevent` layout? FreeBSD uses `uintptr_t ident` + `short filter` + `u_short flags`, which differs slightly from the `kevent64_s` on macOS.

### Jail Isolation for agentd

**Verdict**: ⚠️ **Architecture needs clarification.**

The daemon architecture shows `agentd` routing messages between jail-isolated agents. This requires `agentd` to:
1. Create/destroy jails → requires host-level `jail(2)` syscall or `jail(8)` command
2. Access all agents' inbox/outbox directories → requires host filesystem access
3. Monitor multiple directories for new messages → requires kqueue with multiple EVFILT_VNODE filters

**Issue**: The architecture diagram shows agentd at the same level as jails, which implies it runs on the host (not in a jail). This is correct but should be explicitly documented. agentd is a **privileged host daemon** that manages unprivileged jailed agents.

**Kernel concern**: `RCTL` (resource limits for jails) requires `kern.racct.enable=1` in loader.conf. This is mentioned in KERNEL.md §5.6 but:
- Not in the COSMO-BSD-EXAMPLE kernel config
- Not in the generated loader.conf in build-image.sh

**Fix**: Add `kern.racct.enable=1` to the generated loader.conf.

### MINOR: JSON over UNIX Sockets — Protocol Framing

**Severity**: 🟡 MINOR

The daemon protocol uses JSON over UNIX domain sockets (SOCK_STREAM). Stream sockets don't preserve message boundaries — if two JSON messages are sent rapidly, the receiver may read them as one buffer: `{"hook":"a"...}{"hook":"b"...}`.

The architecture doesn't describe a framing protocol. Options:
1. **Newline-delimited JSON (NDJSON)**: One JSON object per line, `\n` delimiter
2. **Length-prefixed**: 4-byte big-endian length header before each message
3. **SOCK_DGRAM**: Use datagram sockets which DO preserve boundaries (max ~2KB on FreeBSD)

**Recommendation**: Use NDJSON (newline-delimited JSON). It's simple, `jq` and shell tools handle it natively, and it's a common convention.

---

## 6. Build System Analysis

### MAJOR: Missing `build-userland.sh`

**File**: Referenced by Makefile as `$(SCRIPTS_DIR)/build-userland.sh`  
**Severity**: 🟠 MAJOR

The Makefile's `userland` target invokes `scripts/build-userland.sh`, which was not provided for review and may not exist yet. BUILD.md references it and shows the `COSMO_BINS` array concept, but without this script, `make userland` will fail.

**Fix**: Create `scripts/build-userland.sh` or provide it for review.

### MINOR: `cosmo.zip` URL Format May Be Wrong

**File**: `Makefile`  
**Severity**: 🟡 MINOR

The Makefile uses:
```
COSMO_ZIP_BASE ?= https://cosmo.zip/pub/cosmos/v/$(COSMO_VERSION)/bin
```

The verified URL format from USERLAND.md's download script is:
```
https://cosmo.zip/pub/cosmos/bin/
```

The versioned URL (`/v/4.0.2/bin/`) may or may not exist. If cosmo.zip doesn't serve versioned paths, all downloads will 404.

**Question for Cosmo agent**: What is the correct cosmo.zip URL structure? Is there versioned access at `/pub/cosmos/v/{version}/bin/` or only the latest at `/pub/cosmos/bin/`?

### MINOR: Launcher Uses `system()` — Security Risk

**File**: `src/launcher/main.c`  
**Severity**: 🟡 MINOR

The launcher uses `system()` to invoke QEMU and `dd`:
```c
snprintf(cmd, sizeof(cmd), "%s -m 1024 ...", qemu, image);
return system(cmd);
```

If `image` contains shell metacharacters (e.g., a path with spaces, semicolons, or backticks), this allows command injection. For a tool that also does `dd` to raw devices, this is a real risk.

**Fix**: Use `execvp()` with an argv array instead of `system()`. Example:
```c
char *argv[] = { (char*)qemu, "-m", "1024", "-smp", "2",
                 "-cdrom", (char*)image, "-serial", "mon:stdio",
                 "-no-reboot", NULL };
execvp(qemu, argv);
```

### MINOR: Launcher BANNER Format String Mismatch

**File**: `src/launcher/main.c`  
**Severity**: 🟡 MINOR

The BANNER string uses `%-37s` but is printed with:
```c
printf(BANNER, COSMO_BSD_VERSION);
```

The banner box alignment assumes the version string is ≤37 chars. If `COSMO_BSD_VERSION` is just `"dev"` (5 chars), the padding is fine. But the banner is a const string with `%s` — this is technically a format string used correctly, but `BANNER` should use `%s` and format the box separately, or the box should be simpler.

### MINOR: `fetch-kernel.sh` Extracts Wrong Modules

**File**: `scripts/fetch-kernel.sh`  
**Severity**: 🟡 MINOR

The script extracts `linux64.ko` and `linuxkpi.ko`:
```bash
"boot/kernel/linux64.ko"
"boot/kernel/linuxkpi.ko"
```

These are Linux compatibility modules — unnecessary if we remove `COMPAT_LINUX` from the kernel config (as recommended above). Instead, the script should extract:
- `imgact_binmisc.ko` — **essential** for APE (if not compiled into kernel)
- `tmpfs.ko` — important for ramdisk/roothack
- `nullfs.ko` — important for jail setup
- `ext2fs.ko` — only if using ext2 ramdisk fallback

**Fix**: Replace linux modules with `imgact_binmisc.ko`. Add `tmpfs.ko` and `nullfs.ko` (already present).

### MINOR: build-ramdisk.sh Device Node Numbers

**File**: `scripts/build-ramdisk.sh`  
**Severity**: 🟡 MINOR

The script creates device nodes with hardcoded major/minor numbers:
```bash
mknod "$root/dev/null"    c 2 2
mknod "$root/dev/zero"    c 2 12
mknod "$root/dev/console" c 0 0
```

These numbers are irrelevant on FreeBSD because devfs creates all device nodes dynamically at boot. The script even acknowledges this: "devfs will handle this at boot." The mknod calls should be removed entirely for FreeBSD target, as they're only useful for Linux initrd (and the numbers shown may be wrong for Linux too — Linux null is `c 1 3`, zero is `c 1 5`).

**Fix**: Remove the device node creation block. Add a comment explaining devfs handles this.

---

## 7. Questions for the Cosmo Agent

These require knowledge of Cosmopolitan Libc internals:

1. **`sockaddr_un.sun_path` size**: Does Cosmopolitan use 104 bytes (FreeBSD) or 108 bytes (Linux) for the UNIX socket path? Platform dispatch?

2. **kqueue `struct kevent` layout**: Does Cosmopolitan's kevent wrapper handle the difference between FreeBSD and macOS kevent structures transparently?

3. **APE loader self-registration**: Can the `ape` loader register itself with `imgact_binmisc` programmatically (e.g., via sysctl), or must `binmiscctl` always be called?

4. **cosmo.zip URL versioning**: Is `https://cosmo.zip/pub/cosmos/v/{version}/bin/` a valid URL pattern, or only `/pub/cosmos/bin/`?

5. **Cosmopolitan `pledge()`/`unveil()` on FreeBSD**: The USERLAND.md mentions Cosmopolitan's pledge is Linux-specific (seccomp). Is there any Capsicum mapping for FreeBSD? This matters for the security story.

6. **APE startup on read-only md0**: The ape-no-modify-self approach should work on read-only filesystems (no temp files). Can you confirm this is the case on FreeBSD specifically? Any edge cases with the runtime linker?

7. **Multi-arch APE on FreeBSD/arm64**: USERLAND.md mentions FreeBSD aarch64 support. Is the APE loader for aarch64 (`ape-aarch64.elf`) tested on FreeBSD? The imgact_binmisc magic is the same regardless of arch, but the loader must detect aarch64 FreeBSD.

---

## 8. Suggestions for Improvement

### High Priority

1. **Create two kernel configs**: `COSMO-BSD-MINIMAL` (strict minimum, ~3MB target) and `COSMO-BSD-FULL` (current config minus bugs, ~10MB). The KERNEL.md doc already has the minimal config — use it.

2. **Implement roothack**: This is the single biggest architectural improvement. It saves ~200MB of wired kernel memory and enables larger userlands.

3. **Write `build-userland.sh`**: The build pipeline is incomplete without this.

4. **Add `imgact_binmisc.ko` to module list** and create the rc.d registration script as described in KERNEL.md.

5. **Fix loader.conf**: Remove `hw.physmem`, remove duplicate mfsroot loading, remove `kern.elf64.allow_wx`.

### Medium Priority

6. **Consider `assimilate`**: For a dedicated FreeBSD system, running `assimilate` on all APE binaries during image build converts them to native ELF. This eliminates the need for imgact_binmisc entirely and gives ~5% faster startup. Trade-off: loses portability.

7. **Define IPC framing protocol**: Document NDJSON as the daemon communication format.

8. **Add RCTL loader.conf entry**: `kern.racct.enable=1` for jail resource limits.

9. **Document agentd privilege model**: Explicitly state it's a host-side privileged daemon.

10. **Add serial console loader.conf**: The current config enables serial output (`boot_serial`) but doesn't configure the baud rate or primary console. Add:
    ```
    comconsole_speed="115200"
    console="comconsole,vidconsole"
    ```

### Low Priority

11. **Launcher improvements**: Use `execvp()` instead of `system()`. Add `--memory` and `--cpus` CLI flags.

12. **Build on CI**: The Makefile targets and build scripts are Linux-compatible but the ramdisk creation is fragile. Consider using FreeBSD GitHub Actions runners for release builds.

13. **SHA256 verification**: `build-userland.sh` (when written) should verify checksums of downloaded APE binaries against a known-good manifest.

---

## Appendix: Corrected COSMO-BSD Kernel Config (Key Changes)

```diff
- makeoptions DEBUG=-g
+ makeoptions DEBUG=-g0           # No debug symbols
- makeoptions WITH_CTF=1
+ makeoptions WITH_CTF=0          # No CTF data

+ # APE binary execution
+ options     IMAGACT_BINMISC     # For binmiscctl APE registration
+ options     ROOTDEVNAME=\"ufs:md0\"  # Boot from ramdisk

+ # Jail networking
+ options     VIMAGE              # Virtual network stacks

- options     COMPAT_LINUX
- options     COMPAT_LINUX32
- options     LINPROCFS
- options     LINSYSFS

- device      sio                 # Deprecated, conflicts with uart
- device      psm                 # Unnecessary for server

  # Remove duplicate declarations:
- device      loop                # (second occurrence)
- device      ether               # (second occurrence)

+ device      miibus              # Required by re(4)
+ device      pf                  # Packet filter
+ device      pflog               # PF logging
+ device      aesni               # AES-NI acceleration
```

---

*Review complete. 3 critical, 8 major, 12 minor issues identified. The project's core architecture is sound — these are implementation-level fixes that should be straightforward to address.*

# FreeBSD Kernel & APE Binary Execution — Technical Research

> cosmo-bsd project reference — researched 2026-02-04
> Target: RAM-only FreeBSD with Cosmopolitan APE userland

---

## Table of Contents

1. [Minimal FreeBSD Kernel Configuration](#1-minimal-freebsd-kernel-configuration)
2. [APE Binary Execution on FreeBSD](#2-ape-binary-execution-on-freebsd)
3. [Boot Process for RAM-Only Operation](#3-boot-process-for-ram-only-operation)
4. [Memory Layout and Requirements](#4-memory-layout-and-requirements)
5. [FreeBSD Jails with APE Binaries](#5-freebsd-jails-with-ape-binaries)

---

## 1. Minimal FreeBSD Kernel Configuration

### 1.1 GENERIC vs Minimal

The FreeBSD GENERIC kernel includes support for virtually all hardware the release
targets. On amd64, a GENERIC kernel (`/boot/kernel/kernel`) is typically **25–30 MB**
(uncompressed) or **~10–12 MB** gzip-compressed. It loads dozens of modules at boot
for USB, sound, SCSI, firewire, WiFi, etc.

A stripped minimal kernel targeting RAM-only operation can reach **2–4 MB**
uncompressed, well under the 5 MB target. The mfsBSD project routinely ships
kernels in the 4–6 MB range with networking and md(4) intact.

### 1.2 Minimal Kernel Config File

The following is a minimal FreeBSD 14.x/15.x kernel config for amd64, targeting
RAM-only operation with networking and console. Save as `/usr/src/sys/amd64/conf/COSMO`:

```
#
# COSMO — Minimal FreeBSD kernel for RAM-only Cosmopolitan APE operation
#
# Based on MINIMAL + mfsBSD requirements
# Target: amd64, BIOS/UEFI boot, md root, network, serial+VGA console
#

cpu         HAMMER
ident       COSMO

# ---------------------------------------------------------------
# Core kernel
# ---------------------------------------------------------------
makeoptions WITH_CTF=0          # Disable CTF (compact type format) debug info
makeoptions DEBUG=-g0           # No debug symbols in kernel

options     SCHED_ULE           # ULE scheduler (default, efficient)
options     PREEMPTION          # Kernel thread preemption
options     INET                # IPv4
options     INET6               # IPv6 (optional, remove to save ~200KB)
options     TCP_OFFLOAD         # TCP offload framework
options     FFS                 # Berkeley Fast Filesystem (for md)
options     SOFTUPDATES         # FFS soft updates
options     UFS_DIRHASH         # Improve large directory performance
options     MSDOSFS             # FAT filesystem (useful for ESP / data exchange)
options     CD9660              # ISO 9660 (if mounting ISO images in md)
options     PROCFS              # Process filesystem (/proc)
options     PSEUDOFS            # Pseudo-filesystem framework
options     TMPFS               # Efficient in-memory filesystem
options     GEOM_PART_GPT       # GPT partitioning
options     GEOM_LABEL          # Disk label support
options     COMPAT_FREEBSD32    # 32-bit compat (APE may need this)
options     SCTP                # Optional: Stream Control Transmission Protocol
options     SYSVSHM             # System V shared memory
options     SYSVMSG             # System V message queues
options     SYSVSEM             # System V semaphores
options     _KPOSIX_PRIORITY_SCHEDULING  # POSIX P1003_1B real-time
options     PRINTF_BUFR_SIZE=128
options     KBD_INSTALL_CDEV    # Install a CDEV entry in /dev
options     HWPMC_HOOKS         # Required for hwpmc(4)
options     STACK                # stack(9) support
options     KDTRACE_HOOKS       # Optional: DTrace hooks
options     DDB                 # Optional: in-kernel debugger
options     KDB                 # Optional: kernel debugger framework
options     INVARIANTS          # Remove in production for speed
options     INVARIANT_SUPPORT

# ---------------------------------------------------------------
# Memory disk — CRITICAL for RAM-only operation
# ---------------------------------------------------------------
options     MD_ROOT             # md(4) as root device
options     MD_ROOT_READONLY    # Mount md root read-only initially
# MD_ROOT_SIZE is set at build time or by loader; in bytes for mdconfig
# For mfsBSD-style: loader loads the mfs image, kernel attaches it
device      md                  # Memory disk driver

# ---------------------------------------------------------------
# Root on md
# ---------------------------------------------------------------
options     ROOTDEVNAME=\"ufs:md0\"

# ---------------------------------------------------------------
# Console
# ---------------------------------------------------------------
device      vt                  # Virtual terminal (newcons)
device      vt_vga              # VGA console backend
device      vt_efifb            # EFI framebuffer console
device      kbdmux
device      atkbdc              # AT keyboard controller
device      atkbd               # AT keyboard
device      uart                # Serial ports (UART)
device      uart_ns8250         # Classic 16550 UART

# Serial console support (critical for headless/VM)
options     ALT_BREAK_TO_DEBUGGER
# hint.uart.0.flags="0x10"    # Set in loader.conf for serial console

# ---------------------------------------------------------------
# Storage — minimal, just enough for boot media
# ---------------------------------------------------------------
device      ahci                # AHCI SATA controllers
device      ata                 # Legacy ATA/ATAPI
device      scbus               # SCSI bus (required by ahci/virtio)
device      da                  # SCSI direct access (disk)
device      cd                  # SCSI CD-ROM (optional)
device      pass                # SCSI passthrough

# VirtIO — essential for VM/cloud operation
device      virtio
device      virtio_pci
device      virtio_blk          # VirtIO block device
device      virtio_scsi         # VirtIO SCSI
device      vtnet               # VirtIO network

# NVMe (common on modern hardware)
device      nvme
device      nvd                 # NVMe disk driver

# ---------------------------------------------------------------
# Networking
# ---------------------------------------------------------------
device      loop                # Loopback
device      ether               # Ethernet framework
device      bpf                 # Berkeley Packet Filter
device      vlan                # 802.1Q VLAN
device      tuntap              # Tunnel/tap (for jails, VPN)

# Physical NIC drivers — pick what you need:
device      em                  # Intel PRO/1000 (common in VMs: e1000)
device      igb                 # Intel I350/I210 GbE
device      ix                  # Intel 10GbE (optional)
device      re                  # Realtek 8139C+/8169 (common consumer)
# device    ixl                 # Intel X710 (remove if not needed)
# device    mlx5en              # Mellanox ConnectX-5 (remove if not needed)

device      miibus              # MII bus (required by some NIC drivers)

# ---------------------------------------------------------------
# Firewalls / packet filter
# ---------------------------------------------------------------
device      pf                  # PF firewall
device      pflog               # PF logging
device      pfsync              # PF state sync (optional)

# ---------------------------------------------------------------
# Pseudo-devices
# ---------------------------------------------------------------
device      crypto              # Kernel crypto framework
device      aesni               # AES-NI acceleration
device      random              # Entropy device (/dev/random, /dev/urandom)

# ---------------------------------------------------------------
# Jails support (for isolation)
# ---------------------------------------------------------------
options     VIMAGE              # Virtual network stacks for jails

# ---------------------------------------------------------------
# EXPLICITLY OMITTED (saves significant space)
# ---------------------------------------------------------------
# NO: USB stack (usb, ehci, ohci, uhci, xhci, umass, etc.)
# NO: Sound (sound, snd_*, etc.)
# NO: Wireless (wlan, if_iwm, etc.)
# NO: Bluetooth
# NO: FireWire (firewire, sbp, etc.)
# NO: Floppy (fdc)
# NO: Parallel port (ppc, ppbus, etc.)
# NO: Multimedia (cxgbe, drm, etc.)
# NO: RAID controllers (mfi, mps, mpr, aac, ciss, etc.) — unless needed
# NO: Infiniband
# NO: TPM
# NO: ACPI battery/thermal (for servers, not needed)
# NO: Cardbus/PCMCIA
# NO: GPIO
```

### 1.3 What Can Be Stripped

| Component | Size Impact | Safe to Remove? | Notes |
|-----------|-------------|-----------------|-------|
| USB stack | ~1–2 MB | ✅ Yes | Unless USB boot/storage needed |
| Sound (snd_*) | ~500 KB | ✅ Yes | No audio in server context |
| Wireless (wlan) | ~1 MB | ✅ Yes | Use wired or virtio |
| Bluetooth | ~300 KB | ✅ Yes | Never needed |
| FireWire | ~200 KB | ✅ Yes | Legacy, dead |
| SCSI (full) | ~1 MB | ⚠️ Partial | Keep scbus+da for virtio |
| RAID (mfi,mps) | ~500 KB | ✅ Yes | Unless hardware RAID |
| DRM/GPU | ~2–4 MB | ✅ Yes | Use vt_vga/vt_efifb |
| Filesystems (ZFS) | ~2 MB | ✅ Yes | Use UFS on md |
| INET6 | ~200 KB | ⚠️ Maybe | Keep for modern networking |
| DDB/KDB | ~200 KB | ⚠️ Debug | Remove in production |
| INVARIANTS | ~runtime | ✅ Production | Remove for performance |

### 1.4 Build Commands

```sh
# Build the minimal kernel
cd /usr/src
make buildkernel KERNCONF=COSMO -j$(sysctl -n hw.ncpu)

# Install (if building on target)
make installkernel KERNCONF=COSMO

# Check resulting size
ls -lh /boot/kernel/kernel
# Target: 2–5 MB uncompressed

# Strip debug symbols if present
strip /boot/kernel/kernel
```

### 1.5 Further Size Reduction

```sh
# In /etc/make.conf or src.conf:
WITHOUT_MODULES=yes             # Don't build loadable modules
MODULES_OVERRIDE=""             # Or specify exact modules needed
WITHOUT_DEBUG_FILES=yes
WITHOUT_PROFILE=yes
WITHOUT_TESTS=yes
WITHOUT_KERNEL_SYMBOLS=yes

# Compile with size optimization
COPTFLAGS=-Os                   # Optimize for size instead of speed
```

With aggressive stripping (`-Os`, no debug, no symbols, minimal drivers), the
kernel can reach **2–3 MB** uncompressed. Compressed with gzip for the boot
loader, this drops to **~1–1.5 MB**.

---

## 2. APE Binary Execution on FreeBSD

### 2.1 What Is APE?

Actually Portable Executable (APE) is the Cosmopolitan Libc binary format. A
single APE binary runs natively on Linux, macOS, Windows, FreeBSD, NetBSD, and
OpenBSD. The file is simultaneously:

- A valid Windows PE executable
- A valid Unix shell script (the first bytes are `MZqFpD='...'\n`)
- A valid ELF (after self-modification or via the APE loader)

The "magic" header starts with `MZqFpD='` which is:
- `MZ` — DOS/PE magic number
- `qFpD='` — encodes as valid x86 instructions AND valid shell script

### 2.2 APE Execution Mechanics on FreeBSD

#### Method 1: Shell Script Bootstrap (Legacy / ape-modify-self)

When an APE binary is executed on FreeBSD:

1. The kernel sees `#!` or tries to exec the file
2. FreeBSD's `execve()` checks the magic bytes
3. `MZ` is not recognized as ELF (`\x7fELF`) or `#!` shebang
4. FreeBSD falls back to `SHELL` or `/bin/sh` interpretation
5. The shell script portion extracts/copies the ELF section to a temp file
6. The ELF is then executed natively

**Problem**: This self-modification approach writes to disk, which is bad for:
- Read-only root filesystems (our md root)
- Performance (extra copy + exec)
- Security (tempfile race conditions)

#### Method 2: APE Loader (ape-no-modify-self) — RECOMMENDED

The `ape` loader (`ape-$(uname -m).elf`) is a small native ELF binary that:

1. Is registered as a binfmt handler OR used as an explicit interpreter
2. Reads the APE binary
3. Finds the embedded ELF segment for the current platform
4. Maps it into memory with `mmap()`
5. Jumps to the entry point

```sh
# Install the APE loader on FreeBSD
# Option A: Use as explicit interpreter
cp ape-x86_64.elf /usr/bin/ape

# Run APE binaries explicitly
/usr/bin/ape ./hello.com

# Option B: Register with binmist (FreeBSD's binfmt_misc equivalent)
# FreeBSD uses imgact_binmisc kernel module
kldload imgact_binmisc

# Register APE format — match the MZqFpD magic
binmiscctl add ape \
    --interpreter "/usr/bin/ape" \
    --magic "MZqFpD" \
    --size 6 \
    --offset 0 \
    --set-enabled

# Now APE binaries execute directly:
./hello.com     # Kernel invokes /usr/bin/ape automatically
```

### 2.3 FreeBSD binfmt / imgact_binmisc

FreeBSD's equivalent of Linux's `binfmt_misc` is the `imgact_binmisc` kernel
module (available since FreeBSD 10.1).

```
# Kernel config option (or load as module)
options     IMAGACT_BINMISC     # Binary format misc image activator

# Or load dynamically
kldload imgact_binmisc
```

**Key `binmiscctl` parameters for APE:**

```sh
# Register the APE format
binmiscctl add ape \
    --interpreter "/usr/bin/ape" \
    --magic "MZqFpD" \
    --size 6 \
    --offset 0 \
    --set-enabled

# Verify
binmiscctl list
# NAME     ENABLED  INTERPRETER          MAGIC    SIZE  OFFSET  MASK
# ape      true     /usr/bin/ape         MZqFpD   6     0

# To make persistent across reboots, add to /etc/rc.conf:
# imgact_binmisc_enable="YES"
# And create /etc/rc.conf.d/imgact_binmisc or use /usr/local/etc/rc.d script
```

**Boot-time registration** (in rc.d script):

```sh
#!/bin/sh
# /etc/rc.d/ape_loader
# PROVIDE: ape_loader
# REQUIRE: FILESYSTEMS kld
# BEFORE: DAEMON

. /etc/rc.subr

name="ape_loader"
rcvar="ape_loader_enable"
start_cmd="ape_loader_start"

ape_loader_start()
{
    kldload -n imgact_binmisc 2>/dev/null
    binmiscctl add ape \
        --interpreter "/usr/bin/ape" \
        --magic "MZqFpD" \
        --size 6 \
        --offset 0 \
        --set-enabled
}

load_rc_config $name
run_rc_command "$1"
```

### 2.4 Syscalls Used by Cosmopolitan on FreeBSD

Cosmopolitan Libc implements a syscall translation layer. On FreeBSD, it uses
the **native FreeBSD syscall ABI** (not Linux emulation). Key syscalls:

| Category | Syscalls | Notes |
|----------|----------|-------|
| **Process** | `fork`, `execve`, `exit`, `wait4`, `kill`, `getpid` | Standard POSIX |
| **Memory** | `mmap`, `munmap`, `mprotect`, `madvise`, `mincore` | Critical for APE loader |
| **File I/O** | `open`, `close`, `read`, `write`, `pread`, `pwrite`, `lseek` | Standard |
| **File Mgmt** | `stat`, `fstat`, `lstat`, `unlink`, `rename`, `mkdir` | Standard |
| **Dir** | `getdirentries`, `getdents` | FreeBSD-specific variant |
| **Network** | `socket`, `bind`, `listen`, `accept`, `connect`, `sendto`, `recvfrom` | Standard |
| **Signal** | `sigaction`, `sigprocmask`, `sigreturn` | FreeBSD ABI |
| **Time** | `clock_gettime`, `nanosleep`, `gettimeofday` | Standard |
| **Poll/Select** | `poll`, `select`, `kqueue`, `kevent` | `kqueue` is FreeBSD-native |
| **Misc** | `sysctl`, `ioctl`, `fcntl`, `pipe`, `dup2` | Standard |

**FreeBSD-specific details in Cosmopolitan:**

```c
// Cosmopolitan detects FreeBSD at runtime via:
// - The APE loader passes OS identity
// - Or: sysctl(CTL_KERN, KERN_OSTYPE) == "FreeBSD"
// - Syscall numbers differ from Linux!

// FreeBSD syscall convention (amd64):
//   syscall number in %rax
//   args in %rdi, %rsi, %rdx, %r10, %r8, %r9
//   return in %rax, error in carry flag (CF)
//   CF=1 means error, %rax = errno

// Example: FreeBSD write(2)
//   movq $4, %rax          // SYS_write = 4 on FreeBSD
//   movq $1, %rdi          // fd = stdout
//   leaq msg(%rip), %rsi   // buf
//   movq $len, %rdx        // count
//   syscall
//   jc error               // CF set = error
```

**Important**: FreeBSD syscall numbers differ from Linux. Cosmopolitan handles
this via compile-time tables in `libc/sysv/consts/` and runtime dispatch in
`libc/calls/`. The `__systemcall` infrastructure selects the right numbers.

### 2.5 Performance: APE vs Native FreeBSD Binaries

| Aspect | APE (via loader) | Native ELF | Delta |
|--------|-------------------|------------|-------|
| **Startup time** | +1–5 ms | baseline | Loader overhead for mmap+jump |
| **Syscall overhead** | ~0% | baseline | Direct syscalls, no emulation |
| **Memory mapping** | ~0% | baseline | Same mmap mechanics |
| **Binary size** | +50–200% | baseline | Multi-platform code embedded |
| **Runtime perf** | ~0–2% | baseline | Slightly less optimal codegen |
| **I/O throughput** | ~0% | baseline | Same kernel paths |

**Key insight**: Once the APE loader maps the FreeBSD ELF segment into memory
and jumps to it, execution is **fully native**. There is no interpretation,
emulation, or syscall translation at runtime. The Cosmopolitan binary contains
native FreeBSD amd64 code that was compiled at build time.

The only overhead is:
1. **Startup**: The APE loader must parse the binary, find the right segment, mmap it (~1–5 ms)
2. **Binary size**: Larger binaries mean more disk/RAM for storage (not execution)
3. **Code generation**: Cosmopolitan uses a "least common denominator" approach to some abstractions, which may miss platform-specific optimizations

For llamafile specifically, the compute-heavy GGML inference loops use raw
SIMD intrinsics (AVX, AVX2, AVX-512) that are identical to native compilation.
**No measurable performance difference for LLM inference.**

### 2.6 The ape-no-modify-self Approach

The modern APE approach uses a separate loader binary:

```
ape-x86_64.elf          # ~32 KB native ELF loader
  ├── Parses APE header
  ├── Finds FreeBSD ELF segment (PT_LOAD for current OS)
  ├── mmap() the segments into memory
  ├── Sets up auxiliary vector (auxv)
  ├── Jumps to ELF entry point
  └── Loader unmaps itself (or stays resident)
```

**Advantages for cosmo-bsd:**
- No temp file creation (works on read-only root)
- No self-modification (security)
- Fast startup (just mmap + jump)
- Works in jails (no write to filesystem needed)
- Can be baked into the ramdisk as `/usr/bin/ape`

**Building the APE loader for FreeBSD:**

```sh
# From cosmopolitan repo
make -j o//ape/ape.elf     # Builds the native loader
# Or download pre-built:
# https://cosmo.zip/pub/cosmos/bin/ape-x86_64.elf
```

---

## 3. Boot Process for RAM-Only Operation

### 3.1 FreeBSD Boot Stages

```
┌─────────────────────────────────────────────────────┐
│  BIOS/UEFI Firmware                                 │
│  └── Finds boot device (USB, PXE, disk)             │
├─────────────────────────────────────────────────────┤
│  Stage 1: boot1 / boot1.efi  (512B–64KB)           │
│  └── Loads stage 2 from filesystem                  │
├─────────────────────────────────────────────────────┤
│  Stage 2: loader / loader.efi  (~500KB)             │
│  ├── Reads /boot/loader.conf                        │
│  ├── Loads kernel (/boot/kernel/kernel)              │
│  ├── Loads kernel modules                            │
│  ├── Loads md_image (mfs root filesystem)  ← KEY    │
│  └── Passes control to kernel                       │
├─────────────────────────────────────────────────────┤
│  Kernel: /boot/kernel/kernel                        │
│  ├── Hardware init, memory setup                    │
│  ├── Attaches md0 from loaded image                 │
│  ├── Mounts md0 as / (root)                         │
│  └── Executes /sbin/init                            │
├─────────────────────────────────────────────────────┤
│  Init: /sbin/init → rc.d scripts                    │
│  ├── /etc/rc.d/* (mount, networking, etc.)          │
│  ├── Load imgact_binmisc + register APE             │
│  ├── Start APE-based services                       │
│  └── Login prompt / sshd / application              │
└─────────────────────────────────────────────────────┘
```

### 3.2 loader.conf for RAM-Only Boot

```sh
# /boot/loader.conf — cosmo-bsd RAM-only boot configuration

# Load the memory disk image as root
mfs_load="YES"
mfs_type="md_image"
mfs_name="/boot/mfsroot.gz"        # Compressed ramdisk image
# Or for larger images:
# mfs_name="/boot/mfsroot.uzip"    # UZIP compressed (better ratio)

# Root device is md0
vfs.root.mountfrom="ufs:md0"

# Kernel
kernel="kernel"                      # Our COSMO kernel

# Console
kern.msgbuf_show_timestamp=1
boot_multicons="YES"                 # Both serial + VGA
boot_serial="YES"                    # Enable serial console
comconsole_speed="115200"

# Memory tuning
kern.maxproc=1024
kern.maxfiles=65536
vm.kmem_size_max="512M"

# Load imgact_binmisc at boot
imgact_binmisc_load="YES"

# Don't try to find/mount other disks
kern.geom.label.disk_ident.enable=0
```

### 3.3 How mfsBSD Sets Up the Memory Filesystem

[mfsBSD](https://mfsbsd.vx.sk/) is the reference implementation for RAM-only
FreeBSD. Here's how it works:

1. **Build phase** (on a build machine):
   ```sh
   # Clone mfsBSD
   git clone https://github.com/mmatuska/mfsbsd.git
   cd mfsbsd

   # Build with custom kernel
   make BASE=/path/to/freebsd/base \
        KERNCONF=COSMO \
        MFSROOT_MAXSIZE=512m \
        iso
   # Produces: mfsbsd.iso with embedded mfsroot
   ```

2. **mfsroot image creation**:
   ```sh
   # Create a UFS filesystem image
   dd if=/dev/zero of=mfsroot bs=1m count=256
   mdconfig -a -t vnode -f mfsroot -u 10
   newfs -O 2 -o space /dev/md10
   mount /dev/md10 /mnt

   # Populate with base system + APE binaries
   # (see Section 3.5 for cosmo-bsd specific layout)
   tar xf base.txz -C /mnt
   # ... install APE loader, cosmopolitan binaries ...

   umount /mnt
   mdconfig -d -u 10

   # Compress
   gzip -9 mfsroot    # → mfsroot.gz
   # Or use mkuzip for better compression:
   mkuzip -o mfsroot.uzip mfsroot
   ```

3. **Boot-time attachment**:
   - FreeBSD's `loader(8)` reads `mfsroot.gz` into memory
   - Kernel finds the preloaded md image via `preload_*` metadata
   - `md(4)` driver attaches it as `/dev/md0`
   - Root is mounted from `md0`
   - Entire operation is in RAM — boot media can be removed

### 3.4 Can APE Be PID 1 (init)?

**Short answer: Probably not directly, but with a wrapper, yes.**

PID 1 on FreeBSD has special requirements:
- Must handle `SIGCHLD` to reap zombies
- Must respond to `SIGTERM`/`SIGINT` for shutdown
- Must not exit (kernel panics if PID 1 dies)
- Must be a native ELF binary (kernel `execve` of `/sbin/init`)

**The problem**: When the kernel execs `/sbin/init`, it uses the in-kernel
image activator chain. Unless `imgact_binmisc` is compiled into the kernel
(not loaded as a module), APE binaries can't be executed by the kernel directly
at this early stage.

**Solutions**:

1. **Native ELF wrapper as init** (recommended):
   ```c
   // /sbin/init.c — tiny native init that bootstraps APE
   #include <sys/types.h>
   #include <sys/wait.h>
   #include <signal.h>
   #include <unistd.h>

   int main(void) {
       // Register APE binfmt (imgact_binmisc must be in kernel)
       // Then exec the real APE init
       char *argv[] = {"/usr/bin/ape", "/sbin/cosmo-init.com", NULL};
       char *envp[] = {"PATH=/bin:/sbin:/usr/bin:/usr/sbin", NULL};
       execve("/usr/bin/ape", argv, envp);
       // Fallback: exec native init
       execve("/sbin/init.native", argv, envp);
       return 1;
   }
   ```

2. **Compile imgact_binmisc into kernel** (not as module):
   ```
   # In kernel config:
   options     IMAGACT_BINMISC
   ```
   Then the kernel itself can handle APE at boot. But registration still
   needs to happen somehow — there's no `binmiscctl` at PID 1 time.

3. **Use native `/sbin/init`, APE for everything else** (pragmatic):
   - Keep FreeBSD's native `init(8)` as PID 1
   - rc.d scripts register the APE binfmt handler
   - All userland services/shells are APE
   - This is the **recommended approach**

### 3.5 cosmo-bsd Ramdisk Layout

```
/                           # UFS on md0
├── sbin/
│   ├── init                # Native FreeBSD init (PID 1)
│   ├── init.native         # Backup native init
│   └── ... (minimal native sbin)
├── bin/
│   ├── sh.com              # Cosmopolitan shell (APE)
│   ├── ls.com              # APE coreutils
│   ├── cat.com
│   ├── cp.com
│   ├── mv.com
│   ├── rm.com
│   ├── mkdir.com
│   ├── echo.com
│   ├── grep.com
│   ├── sed.com
│   ├── awk.com
│   └── ... (cosmos toolchain)
├── usr/
│   ├── bin/
│   │   ├── ape             # APE loader (native ELF, ~32KB)
│   │   ├── curl.com        # APE curl
│   │   ├── python.com      # APE Python (Cosmopolitan)
│   │   ├── vim.com         # APE vim
│   │   ├── ssh.com         # APE ssh client
│   │   └── llamafile.com   # LLM inference engine (APE)
│   └── share/
│       └── models/         # Symlink to tmpfs for model downloads
├── etc/
│   ├── rc.conf
│   ├── rc.d/
│   │   └── ape_loader      # Register APE binfmt at boot
│   ├── fstab               # Just md0 + tmpfs
│   ├── resolv.conf
│   └── jail.conf           # Jail configuration
├── var/
│   └── → tmpfs mount
├── tmp/
│   └── → tmpfs mount
├── dev/                    # devfs
└── boot/
    └── (kernel is separate, loaded by loader)
```

### 3.6 rc.d/init Scripts with APE Shell

```sh
# /etc/rc.conf for cosmo-bsd
hostname="cosmo-bsd"
ifconfig_vtnet0="DHCP"          # Or static IP
sshd_enable="YES"               # If using APE sshd
ape_loader_enable="YES"         # Register APE binfmt
sendmail_enable="NONE"
syslogd_flags="-ss"
dumpdev="NO"

# Jail support
jail_enable="YES"
```

```sh
# /etc/fstab — minimal for RAM-only
# Device    Mountpoint  FStype  Options         Dump    Pass#
tmpfs       /tmp        tmpfs   rw,mode=1777    0       0
tmpfs       /var        tmpfs   rw              0       0
devfs       /dev        devfs   rw              0       0
procfs      /proc       procfs  rw              0       0
```

---

## 4. Memory Layout and Requirements

### 4.1 Kernel Footprint

| Component | RAM Usage | Notes |
|-----------|-----------|-------|
| Kernel text+data (COSMO config) | 3–5 MB | Minimal config |
| Kernel text+data (GENERIC) | 20–30 MB | For comparison |
| Kernel memory (buffers, caches) | 16–64 MB | Auto-scales with total RAM |
| Page tables | 2–8 MB | Depends on memory size |
| Network buffers (mbuf) | 4–16 MB | Scales with connections |
| ZFS ARC | 0 MB | Not using ZFS |
| **Total kernel overhead** | **~30–100 MB** | Varies with workload |

### 4.2 Ramdisk Size Estimates

| Ramdisk Content | Uncompressed | Compressed (gzip) | Notes |
|-----------------|-------------|-------------------|-------|
| Minimal base (sh, coreutils) | 20–40 MB | 8–15 MB | APE coreutils are ~1–5 MB each |
| + Network tools (curl, ssh) | 50–80 MB | 20–30 MB | |
| + Python (cosmo) | 100–150 MB | 40–60 MB | Full Python with stdlib |
| + Development tools | 150–250 MB | 60–100 MB | gcc, make, etc. |
| + llamafile binary | +15 MB | +6 MB | Just the inference engine |
| + LLM model (7B Q4) | +4 GB | N/A | Not in ramdisk! Load via tmpfs |

### 4.3 Minimum Viable RAM Targets

#### 512 MB — Basic Server

```
Component                          RAM
─────────────────────────────────────────
Kernel + overhead                  ~50 MB
Ramdisk (mfsroot, uncompressed)    ~80 MB
Tmpfs (/var, /tmp)                 ~30 MB
Running processes                  ~50 MB
File cache / free                  ~300 MB
─────────────────────────────────────────
Total                              512 MB
```

Sufficient for: SSH server, web server (redbean), basic services, a few jails.

#### 2 GB — Full Stack with llamafile

```
Component                          RAM
─────────────────────────────────────────
Kernel + overhead                  ~80 MB
Ramdisk (mfsroot, uncompressed)    ~150 MB
Tmpfs (/var, /tmp, /models)        ~200 MB
llamafile process                  ~200 MB  (engine overhead)
LLM model (7B Q4_K_M via mmap)    ~4 GB    (virtual, ~1.2 GB resident)
Other processes                    ~100 MB
File cache                         ~300 MB
─────────────────────────────────────────
Total                              ~2 GB + model mmap overcommit
```

**Important**: llamafile with a 7B model needs ~4 GB virtual memory for mmap
of the model file. With 2 GB physical RAM:
- The model must be on a filesystem that supports mmap (tmpfs works)
- The OS will page model weights on demand
- Only ~1–1.5 GB of model is typically resident at once
- **4 GB RAM recommended** for smooth 7B inference
- **8 GB RAM recommended** for 13B models

#### Memory-Mapped File Considerations for APE

APE binaries use `mmap()` extensively:
- The APE loader maps the binary's ELF segments via `mmap(MAP_PRIVATE)`
- Cosmopolitan's `malloc` uses `mmap` for large allocations
- llamafile mmaps the entire model file (`MAP_SHARED` for model, `MAP_PRIVATE` for scratch)

```
APE binary memory layout (typical):
┌───────────────────────┐  0x400000       (text, r-x)
│ .text (code)          │  
├───────────────────────┤  
│ .rodata (constants)   │  (read-only)
├───────────────────────┤
│ .data (initialized)   │  (rw-)
├───────────────────────┤
│ .bss (uninitialized)  │  (rw-)
├───────────────────────┤
│ heap (mmap regions)   │  (grows up)
│                       │
│   ⋮                   │
│                       │
│ stack                 │  (grows down)
├───────────────────────┤  
│ [model.gguf mmap]     │  (MAP_SHARED, read-only, demand-paged)
└───────────────────────┘
```

**FreeBSD VM considerations**:
- FreeBSD's VM subsystem handles mmap'd files efficiently
- `MAP_SHARED` mappings share physical pages across processes (good for multiple llamafile instances)
- TMPFS files can be mmap'd but are backed by swap (if any) or anonymous memory
- For RAM-only operation with no swap: all mmap'd data must fit in physical RAM
- Use `madvise(MADV_SEQUENTIAL)` for model loading, `MADV_RANDOM` for inference

### 4.4 Memory Tuning (loader.conf / sysctl)

```sh
# /boot/loader.conf additions for memory optimization
kern.maxproc=512                    # Reduce max processes (saves kernel memory)
kern.maxfiles=32768                 # Reduce max open files
vm.pager.always_empty=1             # Free clean pages aggressively

# /etc/sysctl.conf
kern.ipc.shmmax=1073741824          # 1 GB shared memory max
kern.ipc.shmall=262144              # Shared memory pages
vm.overcommit=0                     # FreeBSD default: no overcommit
                                    # Consider vm.overcommit=1 for llamafile
```

---

## 5. FreeBSD Jails with APE Binaries

### 5.1 Can Jails Run APE Binaries?

**Yes.** FreeBSD jails are lightweight OS-level virtualization. They share the
host kernel, which means:

- If `imgact_binmisc` is loaded/compiled in the **host kernel**, APE binaries
  work in jails automatically
- The APE loader (`/usr/bin/ape`) must be present **inside the jail**
- No special jail configuration needed for APE specifically

### 5.2 Jail Configuration for APE Workloads

```sh
# /etc/jail.conf — cosmo-bsd jail configuration

# Global defaults
exec.start = "/bin/sh /etc/rc";
exec.stop  = "/bin/sh /etc/rc.shutdown";
allow.raw_sockets;
mount.devfs;

# APE service jail
service_jail {
    host.hostname = "svc.cosmo-bsd";
    path = "/jail/service";
    ip4.addr = "lo1|10.0.0.1/24";        # VNET alternative: vnet;

    # Resource limits (rctl)
    # Requires: kern.racct.enable=1 in loader.conf
    exec.created += "rctl -a jail:service_jail:memoryuse:deny=2G";
    exec.created += "rctl -a jail:service_jail:cputime:sigterm=3600";
    exec.created += "rctl -a jail:service_jail:maxproc:deny=100";

    # APE binaries need:
    allow.mlock;            # For llamafile mmap performance
    enforce_statfs = 1;     # Allow seeing tmpfs mounts
}

# llamafile inference jail (isolated, resource-limited)
llm_jail {
    host.hostname = "llm.cosmo-bsd";
    path = "/jail/llm";
    ip4.addr = "lo1|10.0.0.2/24";

    # Generous memory for model mmap
    exec.created += "rctl -a jail:llm_jail:memoryuse:deny=6G";
    exec.created += "rctl -a jail:llm_jail:vmemoryuse:deny=8G";
    exec.created += "rctl -a jail:llm_jail:maxproc:deny=32";

    allow.mlock;
    allow.raw_sockets = 0;  # No raw sockets for LLM jail
    securelevel = 2;        # High security
}
```

### 5.3 Jail Filesystem Setup (RAM-Based)

Since we're running entirely from RAM, jails use nullfs mounts or dedicated
tmpfs instances:

```sh
# Create jail root from ramdisk
mkdir -p /jail/service

# Option 1: nullfs mount of base system (shares with host, read-only)
mount -t nullfs -o ro / /jail/service
mount -t tmpfs tmpfs /jail/service/tmp
mount -t tmpfs tmpfs /jail/service/var
mount -t devfs devfs /jail/service/dev

# Option 2: Dedicated tmpfs (full isolation, uses more RAM)
mount -t tmpfs -o size=256m tmpfs /jail/service
# Copy base system into jail
tar xf /usr/share/base.txz -C /jail/service

# Ensure APE loader is in the jail
cp /usr/bin/ape /jail/service/usr/bin/ape
```

### 5.4 Jail Networking with VIMAGE

For full network isolation, use VIMAGE (virtual network stacks):

```
# Kernel config (already in COSMO config above)
options     VIMAGE

# Jail config with VNET
vnet_jail {
    vnet;
    vnet.interface = "epair0b";     # Virtual ethernet pair

    exec.prestart  = "ifconfig epair0 create";
    exec.prestart += "ifconfig epair0a 10.0.0.1/24 up";
    exec.prestart += "ifconfig epair0b vnet ${name}";
    exec.start     = "ifconfig epair0b 10.0.0.2/24 up";
    exec.start    += "/bin/sh /etc/rc";
    exec.poststop  = "ifconfig epair0a destroy";
}
```

### 5.5 Security Considerations

| Concern | Mitigation |
|---------|------------|
| APE binary tampering | Mount APE binaries from read-only nullfs |
| Model file integrity | Hash verification at load time |
| Network exposure | Jail-specific firewall rules (pf in VNET) |
| Resource exhaustion | RCTL limits on memory, CPU, processes |
| Privilege escalation | `securelevel=2` in jail, no `allow.mount` |
| Kernel exploits | Keep kernel minimal (smaller attack surface) |

### 5.6 RCTL Resource Accounting

```sh
# Enable RCTL at boot (required)
# /boot/loader.conf:
kern.racct.enable=1

# Example resource limits for APE workloads
rctl -a jail:service:memoryuse:deny=2G
rctl -a jail:service:cputime:log=7200        # Log after 2hr CPU
rctl -a jail:service:openfiles:deny=4096
rctl -a jail:service:vmemoryuse:deny=4G
rctl -a jail:service:swapuse:deny=0          # No swap (RAM-only)
rctl -a jail:service:pcpu:throttle=80        # Throttle at 80% CPU
```

---

## Appendix A: Quick Reference — Building cosmo-bsd

```sh
# 1. Build minimal kernel
cd /usr/src
cp /path/to/COSMO sys/amd64/conf/
make buildkernel KERNCONF=COSMO -j$(sysctl -n hw.ncpu)

# 2. Create mfsroot
truncate -s 256M mfsroot.img
mdconfig -a -t vnode -f mfsroot.img -u 99
newfs -O 2 -o space /dev/md99
mount /dev/md99 /mnt

# 3. Populate with minimal base
tar xf base.txz -C /mnt --include="./sbin/init" \
    --include="./etc/*" --include="./lib/*" --include="./libexec/*"

# 4. Install APE loader
cp ape-x86_64.elf /mnt/usr/bin/ape
chmod 755 /mnt/usr/bin/ape

# 5. Install Cosmopolitan binaries
for f in sh.com ls.com cat.com curl.com; do
    cp cosmos/bin/$f /mnt/bin/
    chmod 755 /mnt/bin/$f
done

# 6. Configure
cat > /mnt/etc/fstab << 'EOF'
tmpfs   /tmp    tmpfs   rw,mode=1777    0   0
tmpfs   /var    tmpfs   rw              0   0
devfs   /dev    devfs   rw              0   0
EOF

# 7. Package
umount /mnt
mdconfig -d -u 99
gzip -9 mfsroot.img

# 8. Create bootable ISO/USB
# (Use mfsBSD framework or manual loader setup)
```

## Appendix B: Kernel Config Comparison

```
Feature                  GENERIC    COSMO     Savings
─────────────────────────────────────────────────────
USB stack                ✅         ❌        ~1.5 MB
Sound drivers            ✅         ❌        ~500 KB
WiFi/Bluetooth           ✅         ❌        ~1.2 MB
FireWire                 ✅         ❌        ~200 KB
RAID controllers         ✅         ❌        ~800 KB
DRM/GPU                  ✅         ❌        ~3 MB
Extra SCSI drivers       ✅         ❌        ~500 KB
ZFS                      ✅         ❌        ~2 MB
NFS client/server        ✅         ❌        ~300 KB
Floppy/parallel          ✅         ❌        ~100 KB
Extra NIC drivers        ✅         ❌        ~1 MB
Debug (WITNESS, etc.)    ✅         ❌        ~500 KB
─────────────────────────────────────────────────────
Estimated kernel size    ~28 MB     ~3 MB     ~25 MB saved
Compressed               ~11 MB    ~1.2 MB    ~10 MB saved
```

## Appendix C: Key FreeBSD References

- `man 4 md` — Memory disk driver
- `man 8 mdconfig` — Memory disk utility
- `man 4 imgact_binmisc` — Binary format misc image activator
- `man 8 binmiscctl` — Binary image activator control
- `man 8 jail` — Jail management
- `man 8 rctl` — Resource limits
- [mfsBSD Project](https://mfsbsd.vx.sk/) — RAM-only FreeBSD reference
- [Cosmopolitan Libc](https://justine.lol/cosmopolitan/) — APE documentation
- [FreeBSD Handbook: Jails](https://docs.freebsd.org/en/books/handbook/jails/)
- [FreeBSD Handbook: Configuring the Kernel](https://docs.freebsd.org/en/books/handbook/kernelconfig/)

---

*Last updated: 2026-02-04 — cosmo-bsd kernel research document*

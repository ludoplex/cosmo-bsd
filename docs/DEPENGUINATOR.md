# Depenguinator & Related Systems: Technical Research

> Research compiled for the cosmo-bsd project, February 2026.  
> Covering: Depenguinator mechanics, mfsBSD build system, KISS Linux packaging, and modern in-place OS replacement.

---

## Table of Contents

1. [Depenguinator Mechanics](#1-depenguinator-mechanics)
2. [mfsBSD Build System](#2-mfsbsd-build-system)
3. [KISS Linux Package System](#3-kiss-linux-package-system)
4. [Modern In-Place OS Replacement](#4-modern-in-place-os-replacement)
5. [Synthesis: Implications for cosmo-bsd](#5-synthesis-implications-for-cosmo-bsd)

---

## 1. Depenguinator Mechanics

### 1.1 Overview

The **Depenguinator** was created by **Colin Percival** (cperciva@FreeBSD.org) in December 2003 to remotely replace a running Linux system with FreeBSD without physical access. The name was inspired by the "Antichickenator" from Baldur's Gate.

- **Version 1.0** (December 2003): Original release, i386 only
- **Version 2.0** (January 2008): Updated for FreeBSD 7.0, uses GRUB chainloading via swap partition
- **Source code**: `depenguin-2.0.tar.gz` (SHA256: `aa5d98dd3998545600f5af1d406196832ef8bea59cb022bc3a5efb303ac57cf7`)

**Citations:**
- Original announcement: http://docs.freebsd.org/cgi/mid.cgi?5.0.2.1.1.20031228030024.02d59dd8
- Slashdot: http://bsd.slashdot.org/article.pl?sid=03/12/30/132225
- Project page: https://www.daemonology.net/depenguinator/
- v2.0 blog post: https://www.daemonology.net/blog/2008-01-29-depenguinator-2.0.html

### 1.2 How It Worked (Version 1.0)

The original depenguinator (v1.0) worked by:

1. **Build phase** (on the running Linux):
   - Downloads a FreeBSD ISO image
   - Uses `makefs` (borrowed from NetBSD, compiled on Linux) to construct a FreeBSD boot disk image
   - The image contains: FreeBSD kernel, a minimal root filesystem loaded entirely into a memory disk (md device), network configuration, SSH keys
   - The resulting `disk.img` is ~40MB

2. **Loading FreeBSD while Linux is running**:
   - The image was written directly to the beginning of the hard drive using `dd if=disk.img of=/dev/sda` (or equivalent)
   - This overwrote the first 40MB of the disk — the user had to ensure this space wasn't actively used
   - The disk image contained a valid FreeBSD boot sector and UFS filesystem

3. **Pivot from Linux to FreeBSD**:
   - After writing the image, the user simply rebooted (`reboot`)
   - The BIOS would find the FreeBSD boot sector and boot FreeBSD
   - There was no live kernel pivot — it was a cold reboot into the new OS

4. **Disk safety**:
   - The entire FreeBSD environment ran from a memory disk (md ramdisk)
   - Once booted, the hard drive was completely free — repartition, install vinum, create ZFS pools
   - The disk overwrite was the risky part

### 1.3 How It Worked (Version 2.0)

Version 2.0 made critical improvements:

1. **Swap partition approach** (no more dangerous first-40MB overwrite):
   - Image written to the **swap partition** after `swapoff -a`
   - Much safer because swap space is not mounted as a filesystem

2. **GRUB chainloading**:
   ```
   title FreeBSD
   root (hd0,1)
   makeactive
   chainloader +1
   ```

3. **Sequence**:
   ```bash
   sh -e makeimage.sh disc1.iso 7.0-RC1 ~/.ssh/authorized_keys
   swapoff -a
   dd if=disk.img of=/dev/sda2    # swap partition
   # Edit GRUB config
   shutdown -r now
   # SSH back in — FreeBSD running from ramdisk
   ```

### 1.4 Key Technical Insight

The depenguinator does **not** do a live kernel replacement. It:
1. Builds a self-contained FreeBSD ramdisk image while Linux is running
2. Writes it to unused disk space (swap partition)
3. Configures the bootloader to chainload it
4. Reboots — BIOS/bootloader does the actual OS switch
5. FreeBSD boots entirely into RAM, freeing the disk for proper installation

---

## 2. mfsBSD Build System

### 2.1 Overview

**mfsBSD** (Memory File System BSD) was created by **Martin Matuska** (mm@FreeBSD.org), directly inspired by the depenguinator.

- **Repository**: https://github.com/mmatuska/mfsbsd
- **Version**: 2.4 (as of 2019 copyright)
- **Project homepage**: http://mfsbsd.vx.sk

### 2.2 How It Constructs the RAM Disk Image

Build pipeline:
```
extract → build → install → prune → cdboot → packages → config →
genkeys → customfiles → customscripts → boot → efiboot →
compress-usr → mfsroot → fbsddist → [image|iso|tar|gce]
```

Key stages:
1. **extract**: Extracts `base.txz` and `kernel.txz`
2. **prune**: Removes compilers, debuggers, static libs, docs, games
3. **config**: Installs rc scripts, SSH keys, network config
4. **compress-usr**: With roothack, compresses entire `rw/` into `root.txz`
5. **mfsroot**: Creates final memory filesystem with `makefs`

### 2.3 The Boot Process — Roothack Mode (recommended)

The roothack (by Ed Schouten) replaces `/sbin/init`:

```c
// Simplified roothack.c logic:
int main(int argc, char *argv[]) {
    if (getpid() != 1) return 1;
    kldload("tmpfs");
    nmount("tmpfs", "/rw");
    extract("/root.txz");       // Full system via libarchive
    nmount("devfs", "/rw/dev");
    chroot("/rw");
    chdir("/");
    execv(argv[0], argv);       // Execute real /sbin/init
}
```

**Boot sequence:**
```
BIOS/UEFI → FreeBSD loader
  → Loads kernel + tiny mfsroot (roothack + root.txz + tmpfs.ko)
  → roothack: mount tmpfs → extract root.txz → chroot → exec init
  → Normal FreeBSD boot continues inside tmpfs
```

### 2.4 Customization Points

1. `customfiles/` — files copied into root filesystem
2. `customscripts/` — scripts run during build
3. `packages/` — drop `.txz` packages
4. `tools/packages` — list packages for `pkg` install
5. `conf/` — override config files
6. `ROOTHACK_FILE` — provide custom init binary

### 2.5 Key Build Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `BASE` | `/cdrom/usr/freebsd-dist` | FreeBSD distribution path |
| `KERNCONF` | `GENERIC` | Kernel configuration |
| `ROOTPW` | (unset) | Root password |
| `MFSROOT_MAXSIZE` | `200m` | Max mfsroot size |
| `ROOTHACK` | on | Use roothack init |

---

## 3. KISS Linux Package System

### 3.1 Package Format

Each package is a directory:
```
package-name/
├── build          # Build script
├── version        # "version release"
├── sources        # URLs and local files
├── depends        # Dependencies
├── checksums      # SHA256 checksums
├── pre-remove     # Optional
└── post-install   # Optional
```

### 3.2 Build Script
```sh
#!/bin/sh -e
./configure --prefix=/usr
make
make DESTDIR="$1" install
```

### 3.3 Dependency Resolution

Recursive depth-first traversal. Deepest deps first. Circular detection (max 5 patterns).

### 3.4 APE Binary Compatibility

**Verdict: Feasible with adaptations.**

Required changes:
- Override `CC=cosmocc`, `CXX=cosmoc++`
- Disable `ldd`/`readelf` runtime dep detection
- Disable ELF stripping (APE format is different)
- Runtime deps mostly disappear (static linking)

```sh
# APE package build file
#!/bin/sh -e
export CC=cosmocc
export CXX=cosmoc++
./configure --prefix=/usr
make
make DESTDIR="$1" install
```

---

## 4. Modern In-Place OS Replacement

### 4.1 kexec-Based Approaches

```bash
kexec -l /boot/vmlinux --append="root=/dev/sda1" --initrd=/boot/initrd
kexec -e    # Live kernel replacement
```

Notable: **takeover.sh** (Marcan/Hector Martin) — pivot_root + kexec for full in-place replacement.

### 4.2 depenguin.me — Modern Depenguinator

**Actively maintained** (v0.0.21, December 2025). Uses QEMU virtualization:

1. Boot into Linux rescue environment
2. Run `depenguin.me/run.sh` — launches QEMU with mfsBSD ISO
3. Physical disks passed through to VM
4. Install FreeBSD to physical disks from inside QEMU
5. Reboot — FreeBSD is installed

- **Website**: https://depenguin.me
- **GitHub**: https://github.com/depenguin-me/depenguin-run

### 4.3 Cosmopolitan OS Status

- `cosmo.zip/pub/cosmos/bin/` — pre-built APE versions of common utilities (make, dash, vim, git, python, redis, curl)
- APE can theoretically boot from BIOS (real-mode code included)
- **No known full OS project exists yet** — cosmo-bsd would be first

---

## 5. Synthesis: Implications for cosmo-bsd

### 5.1 Key Takeaways

1. **Ramdisk-boot pattern is proven** — depenguinator + mfsBSD demonstrate it works
2. **mfsBSD's roothack is elegant** — tiny mfsroot → extract into tmpfs → chroot
3. **KISS packaging is adaptable** — override CC, disable stripping, adjust dep model
4. **QEMU passthrough is modern approach** — depenguin.me shows the way
5. **APE binaries can be the userland** — cosmos collection exists, just needs assembly

### 5.2 Recommended Architecture

```
cosmo-bsd boot flow:
  BIOS/UEFI → FreeBSD loader
    → Loads kernel + minimal mfsroot
    → roothack-style init:
        1. Mount tmpfs
        2. Extract cosmo-userland.txz (APE binaries)
        3. Register APE binfmt via imgact_binmisc
        4. chroot into tmpfs
        5. exec /sbin/init
    → System running with APE userland on FreeBSD kernel
```

### 5.3 Open Questions

- FreeBSD `imgact_binmisc` for APE binary recognition (see KERNEL.md)
- Minimum APE toolset for bootable system
- Performance implications of APE vs native on FreeBSD

---

## Citations

| Source | URL |
|--------|-----|
| Depenguinator homepage | https://www.daemonology.net/depenguinator/ |
| Depenguinator 2.0 blog | https://www.daemonology.net/blog/2008-01-29-depenguinator-2.0.html |
| mfsBSD GitHub | https://github.com/mmatuska/mfsbsd |
| mfsBSD roothack.c | https://github.com/mmatuska/mfsbsd/blob/master/tools/roothack/roothack.c |
| KISS package system | https://kisslinux.github.io/package-system |
| KISS source code | https://github.com/kisslinux/kiss/blob/master/kiss |
| depenguin.me | https://depenguin.me |
| depenguin-run | https://github.com/depenguin-me/depenguin-run |
| takeover.sh | https://github.com/marcan/takeover.sh |
| kexec(8) | https://man7.org/linux/man-pages/man8/kexec.8.html |
| Cosmopolitan Libc | https://github.com/jart/cosmopolitan |
| APE format | https://justine.lol/ape.html |

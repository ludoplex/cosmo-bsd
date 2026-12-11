# Building cosmo-bsd

This document describes how to build the cosmo-bsd image from source.

## Overview

cosmo-bsd combines a FreeBSD kernel with a userland composed entirely of
[Actually Portable Executables](https://justine.lol/ape.html) built with
[Cosmopolitan Libc](https://github.com/jart/cosmopolitan). The result is a
bootable FreeBSD system where every userland binary is a universal executable
that can also run on Linux, macOS, and Windows.

## Prerequisites

### Required Tools

| Tool | Purpose | Install |
|------|---------|---------|
| `bash` | Build scripts | Pre-installed on most systems |
| `make` | Build orchestration | `apt install make` / `pkg install gmake` |
| `curl` | Downloading binaries | `apt install curl` / `pkg install curl` |
| `gzip` | Ramdisk compression | Pre-installed on most systems |
| `dd` | Disk image creation | Pre-installed on most systems |
| `sha256sum` | Checksum generation | Pre-installed (Linux) / `shasum -a 256` (macOS) |

### Optional Tools (for full image creation)

| Tool | Purpose | Install |
|------|---------|---------|
| `xorriso` / `mkisofs` | ISO creation | `apt install xorriso` |
| `mtools` | EFI boot image | `apt install mtools` |
| `genext2fs` | Ramdisk without root | `apt install genext2fs` |
| `qemu-system-x86_64` | Boot testing | `apt install qemu-system-x86` |
| `cosmocc` | Building APE binaries | See below |

### Installing cosmocc

```bash
# Download cosmocc
curl -fsSL https://cosmo.zip/pub/cosmocc/cosmocc-5.0.0.zip -o cosmocc.zip
unzip cosmocc.zip -d /opt/cosmocc
export PATH="/opt/cosmocc/bin:$PATH"

# Verify
cosmocc --version
```

### Platform-Specific Notes

#### Building on Linux (recommended for CI)
- Most build steps work on Linux
- Ramdisk creation uses `genext2fs` or `cpio` fallback (ext2/cpio instead of UFS)
- For a proper UFS ramdisk, build on FreeBSD or use `makefs` if available

#### Building on FreeBSD (recommended for releases)
- Full native support for ramdisk creation (mdconfig + newfs)
- Proper UFS filesystem in ramdisk
- All boot files available from the local system
- Use `gmake` instead of `make` (GNU Make required)

#### Building on macOS
- Userland download works fine
- Image creation requires FreeBSD tools (use Docker or a VM)

## Quick Start

### Build Everything

```bash
# Clone the repository
git clone https://github.com/user/cosmo-bsd.git
cd cosmo-bsd

# Build (downloads ~100MB of APE binaries + ~200MB FreeBSD kernel)
make all

# Or step by step:
make userland   # Download APE binaries from cosmo.zip
make kernel     # Download FreeBSD kernel
make ramdisk    # Create ramdisk image
make image      # Assemble bootable ISO + raw disk
```

### Test with QEMU

```bash
# Boot the ISO
make test

# Or manually:
qemu-system-x86_64 \
    -m 1024 \
    -cdrom build/image/cosmo-bsd.iso \
    -serial mon:stdio

# Test raw disk image
make test-raw

# Test UEFI boot (requires OVMF)
make test-uefi
```

### Build Artifacts

After a successful build, you'll find:

```
build/
├── userland/          # APE binary hierarchy
│   ├── bin/           # Essential commands (sh, ls, cat, ...)
│   ├── sbin/          # System commands
│   ├── usr/
│   │   ├── bin/       # Standard utilities (vim, grep, git, ...)
│   │   └── local/bin/ # Extra tools (jq, tmux, htop, ...)
│   └── etc/           # System config
├── kernel/
│   ├── kernel         # Stripped FreeBSD kernel
│   └── modules/       # Essential kernel modules
├── ramdisk/
│   └── mfsroot.gz     # Compressed ramdisk image
├── image/
│   ├── cosmo-bsd.iso  # Bootable ISO
│   ├── cosmo-bsd.img  # Raw disk image
│   └── SHA256SUMS     # Checksums
└── cosmo-bsd.com      # APE launcher (TODO)
```

## Configuration

### Makefile Variables

Override any of these on the command line:

```bash
# FreeBSD version
make all FREEBSD_VERSION=14.2

# Cosmopolitan version
make all COSMO_VERSION=5.0.0

# Ramdisk size (increase if adding many binaries)
make all RAMDISK_SIZE_MB=512

# Custom kernel config
make kernel KERNEL_CONF=config/COSMO-BSD

# Verbose output
make all V=1

# QEMU settings
make test QEMU_MEM=2048 QEMU_CPUS=4
```

### All Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `FREEBSD_VERSION` | `14.2` | FreeBSD release version |
| `FREEBSD_ARCH` | `amd64` | Target architecture |
| `COSMO_VERSION` | `5.0.0` | Cosmopolitan compiler version |
| `COSMOS_BIN_VERSION` | `4.0.2` | Version of the prebuilt programs (5.0.0 ships none) |
| `COSMOCC` | `cosmocc` | Path to cosmocc compiler |
| `RAMDISK_SIZE_MB` | `256` | Ramdisk image size in MB |
| `QEMU_MEM` | `1024` | QEMU memory in MB |
| `QEMU_CPUS` | `2` | QEMU CPU count |
| `QEMU_DISPLAY` | `sdl` | QEMU display backend |
| `BUILD_DIR` | `build` | Build output directory |
| `OVERLAY_DIR` | `overlay` | Extra files to include |
| `V` | `0` | Verbosity (0=quiet, 1=verbose) |

## Customizing the Userland

### Adding Binaries

1. **From cosmo.zip**: Add entries to the `COSMO_BINS` array in
   `scripts/build-userland.sh`:

   ```bash
   ["usr/local/bin/newcmd"]="newcmd"  # cosmo.zip binary name
   ```

2. **Custom builds with cosmocc**: Place source in `src/` and add a build rule:

   ```bash
   # Example: Build a custom tool
   cosmocc -O2 -o build/userland/usr/local/bin/mytool src/mytool.c
   ```

3. **Using the overlay**: Drop any files into `overlay/` and they'll be copied
   into the image:

   ```
   overlay/
   ├── etc/
   │   └── myconfig.conf
   └── usr/local/bin/
       └── myscript.sh
   ```

### Removing Binaries

Edit the `COSMO_BINS` array in `scripts/build-userland.sh` to remove entries
you don't need. This reduces image size.

### Minimal Userland

For a minimal system, you only need:

```bash
declare -A COSMO_BINS=(
    ["bin/sh"]="dash"
    ["bin/cat"]="cat"
    ["bin/ls"]="ls"
    ["bin/cp"]="cp"
    ["bin/mv"]="mv"
    ["bin/rm"]="rm"
    ["bin/mkdir"]="mkdir"
    ["bin/echo"]="echo"
    ["usr/bin/grep"]="grep"
    ["usr/bin/sed"]="sed"
    ["usr/bin/awk"]="gawk"
)
```

## Custom Kernel

For a smaller or customized kernel, create a kernel config:

```bash
# Start from GENERIC
cp config/COSMO-BSD-EXAMPLE config/COSMO-BSD

# Edit to your needs
vim config/COSMO-BSD

# Build with custom kernel (requires FreeBSD source tree)
make kernel KERNEL_CONF=config/COSMO-BSD
```

See `config/COSMO-BSD-EXAMPLE` for a minimal kernel configuration
tailored for cosmo-bsd.

## CI/CD

The project uses GitHub Actions for continuous integration:

- **Every push to `main`/`develop`**: Builds userland + kernel, creates image
- **Pull requests**: Build verification only
- **Tags (`v*`)**: Full build on FreeBSD VM + GitHub Release

### Running CI Locally

```bash
# Install act (GitHub Actions local runner)
# https://github.com/nektos/act

act -j build-userland
act -j fetch-kernel
act -j build-image
```

## Troubleshooting

### "No ISO creation tool found"

Install `xorriso`:
```bash
sudo apt install xorriso   # Debian/Ubuntu
sudo pkg install xorriso   # FreeBSD
```

### "Cannot create bootable raw image"

The raw disk image requires either:
- FreeBSD system with `mdconfig`
- Linux root access with `losetup`
- `makefs` from FreeBSD (cross-compiled)

For CI, the ISO is the primary artifact.

### APE binaries fail to download

Check that cosmo.zip is accessible and the binary names are correct:
```bash
# Test a download
curl -fsSL "https://cosmo.zip/pub/cosmos/v/4.0.2/bin/bash" -o /tmp/test-bash
chmod +x /tmp/test-bash
/tmp/test-bash --version
```

### QEMU boot hangs

- Ensure you have enough memory: `make test QEMU_MEM=2048`
- Check serial output: `make test QEMU_DISPLAY=none`
- Verify the ISO is valid: `file build/image/cosmo-bsd.iso`

### Ramdisk too small

If you're adding many binaries, increase the ramdisk size:
```bash
make all RAMDISK_SIZE_MB=512  # or 1024 for lots of binaries
```

## Architecture

```
┌─────────────────────────────────────────────────┐
│                  cosmo-bsd.iso                  │
│                                                 │
│  ┌───────────────────────────────────────────┐  │
│  │  FreeBSD bootloader (loader.efi / loader) │  │
│  └──────────────────┬────────────────────────┘  │
│                     │ loads                      │
│  ┌──────────────────▼────────────────────────┐  │
│  │  FreeBSD kernel (stripped, ~20MB)         │  │
│  └──────────────────┬────────────────────────┘  │
│                     │ mounts                     │
│  ┌──────────────────▼────────────────────────┐  │
│  │  mfsroot.gz (ramdisk, UFS filesystem)     │  │
│  │                                           │  │
│  │  /bin/sh ────────── APE (dash)            │  │
│  │  /bin/ls ────────── APE (ls)              │  │
│  │  /usr/bin/vim ───── APE (vim)             │  │
│  │  /usr/bin/git ───── APE (git)             │  │
│  │  /usr/bin/python3 ─ APE (python)          │  │
│  │  /usr/local/bin/ ── APE (jq, tmux, ...)   │  │
│  │  /etc/ ──────────── System config         │  │
│  └───────────────────────────────────────────┘  │
└─────────────────────────────────────────────────┘
```

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test with `make all && make test`
5. Submit a pull request

## License

See [LICENSE](../LICENSE) in the project root.

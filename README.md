# cosmo-bsd

**A Cosmopolitan KISS BSD — the portable datacenter in a single binary.**

Inspired by [depenguinator](http://www.daemonology.net/depenguinator/) and [mfsBSD](https://github.com/mmatuska/mfsbsd), cosmo-bsd is a minimal FreeBSD distribution where the entire userland consists of [Cosmopolitan](https://github.com/jart/cosmopolitan) APE (Actually Portable Executable) binaries running from RAM.

## Vision

One file. Any hardware. Full datacenter.

```
cosmo-bsd.com --boot /dev/sda    # Write bootable image to USB
cosmo-bsd.com --replace          # Depenguinator-style in-place takeover
cosmo-bsd.com --vm               # Launch as VM (bhyve/QEMU)
```

## Architecture

```
┌─────────────────────────────────────────┐
│           cosmo-bsd.com (APE)           │  ← Single portable launcher
├─────────────────────────────────────────┤
│         FreeBSD Kernel (stripped)        │  ← Minimal: RAM disk, jails, network
├─────────────────────────────────────────┤
│            mfsBSD RAM Disk              │  ← Everything in memory
│  ┌─────────────────────────────────────┐│
│  │ /bin/        → APE coreutils        ││
│  │ /sbin/       → APE system tools     ││
│  │ /usr/bin/    → APE userland         ││
│  │ /usr/local/  → APE applications:    ││
│  │   apeswarm.com   (SaaS platform)    ││
│  │   llamafile.com  (AI inference)     ││
│  │   redbean.com    (web server)       ││
│  │   sqlite.com     (database)         ││
│  │   cosmo-python   (Python 3.x)       ││
│  └─────────────────────────────────────┘│
│  FreeBSD Jails → workload isolation     │
│  ZFS (optional) → persistence if needed │
└─────────────────────────────────────────┘
```

## Why

- **Air-gap native**: No internet needed. Ever.
- **One file to audit**: Single binary, reproducible build.
- **Runs from RAM**: Pull the plug, it's gone. Nothing on disk.
- **No supply chain**: You compiled it. That's the chain.
- **FIPS-capable**: FreeBSD has certified crypto modules.
- **GovCon ready**: Walk into a SCIF with a USB stick. Boot. Done.

## Lineage

```
depenguinator (Colin Percival, ~2003)
  └── mfsBSD (Martin Matuška, 2008+)
       └── cosmo-bsd (MHI/DSAIC, 2026)
           ├── Cosmopolitan userland (jart)
           ├── KISS philosophy (Dylan Araps)
           └── APE binary ecosystem
```

## Project Structure

```
cosmo-bsd/
├── README.md
├── Makefile                    # Master build orchestrator
├── docs/
│   ├── ARCHITECTURE.md         # System design
│   ├── USERLAND.md             # APE binary inventory
│   ├── KERNEL.md               # FreeBSD kernel config
│   ├── BUILD.md                # Build instructions
│   └── DEPENGUINATOR.md        # In-place replacement mechanics
├── src/
│   ├── launcher/               # cosmo-bsd.com APE launcher
│   ├── kernel/                 # FreeBSD kernel configs
│   ├── ramdisk/                # mfsBSD ramdisk construction
│   └── depenguinator/          # In-place OS replacement
├── userland/
│   ├── coreutils/              # APE coreutils builds
│   ├── shell/                  # APE shell (dash/oksh)
│   ├── network/                # APE networking tools
│   └── applications/           # apeswarm, llamafile, etc.
├── build/                      # Build artifacts
└── scripts/
    ├── build-userland.sh       # Build all APE binaries
    ├── build-kernel.sh         # Build stripped FreeBSD kernel
    ├── build-image.sh          # Assemble final mfsBSD image
    └── test-vm.sh              # Boot test in QEMU
```

## Status

🚧 **Research & Architecture Phase** — Feb 2026

## Testing

No hosted CI runs for this repository. Run these from a clean clone before you push.

```sh
make all V=1 && make checksums
bash scripts/test-boot.sh --memory 1024 --timeout 180 --verbose
bash scripts/test-userland.sh --verbose
bash scripts/test-security.sh --verbose
bash scripts/test-integration.sh --memory 2048 --verbose
make daemons COSMOCC=/opt/cosmocc/bin/cosmocc V=1                  # cosmocc 5.0.0
make tier1 FREEBSD_VERSION=14.2 RAMDISK_SIZE_MB=256 V=1
make tier2 FREEBSD_VERSION=14.2 COSMOCC=/opt/cosmocc/bin/cosmocc RAMDISK_SIZE_MB=512 V=1
```

The test scripts need `qemu-system-x86`, `socat` and `jq`. `scripts/test-depenguinator.sh` also needs a Debian cloud image at
`tests/fixtures/linux-base.qcow2`. Details: [docs/TESTING.md](docs/TESTING.md).

The removed release steps stay in git history: `git log -p -- .github/workflows`.

## License

BSD-2-Clause (matching FreeBSD)

## Credits

- [Cosmopolitan Libc](https://github.com/jart/cosmopolitan) — Justine Tunney
- [mfsBSD](https://github.com/mmatuska/mfsbsd) — Martin Matuška
- [depenguinator](http://www.daemonology.net/depenguinator/) — Colin Percival
- [KISS Linux](https://kisslinux.org/) — Dylan Araps

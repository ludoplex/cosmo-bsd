# UNIVERSAL_PORTS.md — Cosmopolitan Integration with FreeBSD Ports

**Status**: Architecture Draft  
**Date**: 2026-02-04  
**Author**: cosmo-bsd project  
**Scope**: Design for `USES=cosmopolitan` in the FreeBSD ports framework

---

## Executive Summary

This document designs the integration of Cosmopolitan Libc's APE (Actually Portable Executable) binary format into the FreeBSD ports framework. The goal: any suitable port can optionally build as a universal APE binary instead of a native FreeBSD ELF binary, turning the FreeBSD ports tree into the world's largest cross-platform software distribution pipeline.

The approach has three pillars:

1. **`devel/cosmocc`** — A FreeBSD port that installs the Cosmopolitan toolchain
2. **`USES=cosmopolitan`** — A ports framework module that rewires the build for APE output
3. **`cosmo-pkg`** — A package repository format for distributing APE binaries

**Realistic assessment**: Of FreeBSD's ~34,000 ports, roughly **3,000–5,000** (9–15%) could plausibly build as APE binaries today. This is still an enormous catalog of universal software.

---

## Table of Contents

1. [FreeBSD Ports Framework Internals](#1-freebsd-ports-framework-internals)
2. [Cosmopolitan as a Ports Framework](#2-cosmopolitan-as-a-ports-framework)
3. [cosmocc as a FreeBSD Port](#3-cosmocc-as-a-freebsd-port)
4. [Compatibility Analysis](#4-compatibility-analysis)
5. [Package Repository Design](#5-package-repository-design)
6. [Upstream Challenges](#6-upstream-challenges)
7. [Implementation Roadmap](#7-implementation-roadmap)

---

## 1. FreeBSD Ports Framework Internals

### 1.1 How `USES=` Works

The `USES` knob is FreeBSD ports' plugin system. It was introduced around FreeBSD 10 to replace the sprawling ad-hoc `USE_*` variables with a standardized, composable framework.

When a port declares:

```makefile
USES=   cmake python ssl
```

The ports framework loads the corresponding `.mk` files from `${PORTSDIR}/Mk/Uses/`:

```
/usr/ports/Mk/Uses/cmake.mk
/usr/ports/Mk/Uses/python.mk
/usr/ports/Mk/Uses/ssl.mk
```

The loading happens in `/usr/ports/Mk/bsd.port.mk` (the master port Makefile), specifically in the `_USES_POST` section. The sequence is:

1. `bsd.port.mk` is included by every port's `Makefile`
2. It iterates over `USES`, extracting the base name and any arguments (e.g., `python:3.11`)
3. For each entry, it includes `Mk/Uses/${_use}.mk`
4. Each `.mk` file can hook into any build phase by appending to phase-specific variables

### 1.2 Anatomy of a USES Module

Every USES module follows this pattern:

```makefile
# Mk/Uses/example.mk
#
# Handle USES=example[:arg1,arg2]
#
# MAINTAINER: user@FreeBSD.org

.if !defined(_INCLUDE_USES_EXAMPLE_MK)
_INCLUDE_USES_EXAMPLE_MK= yes

# Parse arguments from USES=example:arg1,arg2
_EXAMPLE_ARGS=  ${example_ARGS}

# Add build dependencies
BUILD_DEPENDS+= some-tool:devel/some-tool

# Set compiler/linker flags
CFLAGS+=        -DEXAMPLE_FLAG
LDFLAGS+=       -lexample

# Hook into build phases
# (append to *_DEPENDS, *_ENV, *_ARGS, or override targets)

.endif # !defined(_INCLUDE_USES_EXAMPLE_MK)
```

Key variables a USES module can set:

| Variable | Purpose |
|----------|---------|
| `BUILD_DEPENDS` | Tools needed at build time |
| `RUN_DEPENDS` | Tools needed at runtime |
| `LIB_DEPENDS` | Shared library dependencies |
| `CC`, `CXX`, `CPP` | Compiler overrides |
| `CFLAGS`, `CXXFLAGS` | Compiler flags |
| `LDFLAGS` | Linker flags |
| `CONFIGURE_ARGS` | Arguments to `./configure` |
| `CMAKE_ARGS` | Arguments to `cmake` |
| `MAKE_ENV` | Environment for `make` |
| `BINARY_ALIAS` | Symlink tool names (e.g., `python3=python3.11`) |
| `PLIST_SUB` | Substitutions in the packing list |
| `BROKEN`, `IGNORE` | Mark port as unbuildable |

### 1.3 Where Framework Files Live

```
/usr/ports/
├── Mk/
│   ├── bsd.port.mk            # Master port Makefile
│   ├── bsd.port.pre.mk        # Pre-processing
│   ├── bsd.port.post.mk       # Post-processing
│   ├── Uses/
│   │   ├── cmake.mk           # USES=cmake
│   │   ├── python.mk          # USES=python
│   │   ├── ssl.mk             # USES=ssl
│   │   ├── cargo.mk           # USES=cargo (Rust)
│   │   ├── go.mk              # USES=go
│   │   ├── meson.mk           # USES=meson
│   │   ├── pkgconfig.mk       # USES=pkgconfig
│   │   ├── localbase.mk       # USES=localbase
│   │   └── ...                 # ~120 modules total
│   ├── Scripts/                # Helper scripts
│   └── Templates/              # Port templates
├── Tools/
│   └── scripts/                # Portlint, etc.
└── [category]/[portname]/
    ├── Makefile
    ├── distinfo
    ├── pkg-descr
    ├── pkg-plist
    └── files/
        └── patch-*
```

### 1.4 Compiler/Linker Toolchain Configuration

FreeBSD ports configure the toolchain through a layered system:

```makefile
# Base system compiler (default)
CC=     cc              # /usr/bin/cc (clang on modern FreeBSD)
CXX=    c++
CPP=    cpp

# Can be overridden per-port
CC=     ${LOCALBASE}/bin/gcc13
CXX=    ${LOCALBASE}/bin/g++13

# Or via USES
USES=   compiler:c++17-lang     # Selects a compiler supporting C++17
USES=   gcc:13                  # Forces GCC 13

# Environment variables in the build
MAKE_ENV+=  CC="${CC}" CXX="${CXX}"
CONFIGURE_ENV+= CC="${CC}" CXX="${CXX}"
CMAKE_ARGS+=    -DCMAKE_C_COMPILER="${CC}"
```

The `compiler.mk` USES module is particularly relevant — it handles selecting compilers based on feature requirements. Our `cosmopolitan.mk` will need to cooperate with or override it.

### 1.5 How Poudriere Does Bulk Builds

[Poudriere](https://github.com/freebsd/poudriere) is FreeBSD's bulk package builder:

1. Creates clean jails for each FreeBSD version/arch
2. For each port, creates an isolated build environment
3. Resolves the dependency graph
4. Builds ports in parallel (respecting dependencies)
5. Packages results into `.pkg` files
6. Signs and publishes to a repository

Key files:
- `/usr/local/etc/poudriere.conf` — Global config
- `/usr/local/etc/poudriere.d/` — Per-jail, per-ports-tree config
- Jail sets can have custom `make.conf` overlays

For Cosmopolitan builds, we would create a dedicated poudriere **set**:

```sh
# Create a poudriere set for Cosmopolitan builds
poudriere jail -c -j 14amd64 -v 14.2-RELEASE -a amd64
poudriere ports -c -p default

# Custom make.conf for the cosmo set
cat > /usr/local/etc/poudriere.d/14amd64-cosmo-make.conf << 'EOF'
DEFAULT_VERSIONS+= cosmopolitan=yes
# Global USES injection — every port gets USES+=cosmopolitan
# (This doesn't actually work this way; see Section 2 for the real approach)
EOF
```

**The real approach for bulk builds**: We'd create a curated list of known-compatible ports and build only those:

```sh
# Build only known-compatible ports
poudriere bulk -j 14amd64 -p default -z cosmo -f /usr/local/etc/poudriere.d/cosmo-portlist
```

---

## 2. Cosmopolitan as a Ports Framework

### 2.1 Design Goals for `USES=cosmopolitan`

The framework must:

1. **Replace the compiler toolchain** with `cosmocc` / `cosmoc++`
2. **Force static linking** — Cosmopolitan produces static binaries only
3. **Change output format** to APE (`.com` suffix optional but informative)
4. **Disable shared library building** — no `.so` files
5. **Gracefully handle incompatible ports** — `BROKEN` with clear message
6. **Support arguments** for fine-tuning: `USES=cosmopolitan:ape,noshared`
7. **Coexist** with other USES modules (cmake, autotools, etc.)

### 2.2 Draft `Mk/Uses/cosmopolitan.mk`

```makefile
# $FreeBSD$
#
# Mk/Uses/cosmopolitan.mk - Build ports as Cosmopolitan APE binaries
#
# USES=cosmopolitan[:ARGS]
#
# Arguments:
#   ape       - Build as APE (Actually Portable Executable) format (default)
#   elf       - Build as static Cosmopolitan ELF (no APE header)
#   nofat     - Don't build fat binary (single arch, smaller)
#   mode=MODE - Cosmopolitan mode: tiny, opt, rel, dbg (default: opt)
#
# This module:
#   - Sets CC/CXX/CPP/AR to the Cosmopolitan toolchain
#   - Forces static linking
#   - Disables shared library building
#   - Sets appropriate CFLAGS/LDFLAGS for Cosmopolitan
#   - Appends .com suffix to installed binaries (optional)
#   - Marks ports with known incompatibilities as BROKEN
#
# Ports can set these before including bsd.port.mk:
#   COSMO_BROKEN=       reason   # Port is known-incompatible with Cosmopolitan
#   COSMO_UNSAFE=       yes      # Port uses platform-specific APIs; build may fail
#   COSMO_EXTRA_FLAGS=  ...      # Additional cosmocc flags
#
# MAINTAINER: cosmo-bsd@FreeBSD.org
#

.if !defined(_INCLUDE_USES_COSMOPOLITAN_MK)
_INCLUDE_USES_COSMOPOLITAN_MK= yes

# -----------------------------------------------------------------------
# Dependency on the Cosmopolitan toolchain
# -----------------------------------------------------------------------
BUILD_DEPENDS+= cosmocc:devel/cosmocc

# -----------------------------------------------------------------------
# Parse arguments
# -----------------------------------------------------------------------
_COSMO_ARGS=    ${cosmopolitan_ARGS}

# Default mode
_COSMO_MODE=    opt
.if ${_COSMO_ARGS:Mmode=*}
_COSMO_MODE=    ${_COSMO_ARGS:Mmode=*:C/mode=//}
.endif

# APE format (default) vs ELF
_COSMO_FORMAT=  ape
.if ${_COSMO_ARGS:Melf}
_COSMO_FORMAT=  elf
.endif

# Fat binary (default yes)
_COSMO_FAT=     yes
.if ${_COSMO_ARGS:Mnofat}
_COSMO_FAT=     no
.endif

# -----------------------------------------------------------------------
# Check for known-broken ports
# -----------------------------------------------------------------------
.if defined(COSMO_BROKEN)
BROKEN=         Cosmopolitan: ${COSMO_BROKEN}
.endif

# Categories that are fundamentally incompatible
_COSMO_BROKEN_CATEGORIES= x11 x11-clocks x11-drivers x11-fm x11-fonts \
    x11-servers x11-themes x11-toolkits x11-wm wayland \
    linux-* emulators/wine* sysutils/lkl

.for _cat in ${_COSMO_BROKEN_CATEGORIES}
.  if ${CATEGORIES:M${_cat}}
BROKEN=         Cosmopolitan: category ${_cat} requires platform-specific APIs
.  endif
.endfor

# -----------------------------------------------------------------------
# Compiler toolchain override
# -----------------------------------------------------------------------
COSMOCC_PREFIX?=        ${LOCALBASE}/cosmocc/bin

CC=             ${COSMOCC_PREFIX}/cosmocc
CXX=            ${COSMOCC_PREFIX}/cosmoc++
CPP=            ${COSMOCC_PREFIX}/cosmocc -E
AR=             ${COSMOCC_PREFIX}/cosmoar
RANLIB=         ${COSMOCC_PREFIX}/cosmoar s
# cosmocc handles linking internally
LD=             ${COSMOCC_PREFIX}/cosmocc
NM=             ${COSMOCC_PREFIX}/x86_64-unknown-cosmo-nm
STRIP=          ${COSMOCC_PREFIX}/x86_64-unknown-cosmo-strip
OBJDUMP=        ${COSMOCC_PREFIX}/x86_64-unknown-cosmo-objdump
OBJCOPY=        ${COSMOCC_PREFIX}/x86_64-unknown-cosmo-objcopy

# -----------------------------------------------------------------------
# Compiler flags
# -----------------------------------------------------------------------
# cosmocc implies -static; explicit flag for build systems that check
CFLAGS+=        -static
CXXFLAGS+=      -static
LDFLAGS+=       -static

# Cosmopolitan mode flags
.if ${_COSMO_MODE} == "tiny"
CFLAGS+=        -Os -DNDEBUG
CXXFLAGS+=      -Os -DNDEBUG
.elif ${_COSMO_MODE} == "opt"
CFLAGS+=        -O2
CXXFLAGS+=      -O2
.elif ${_COSMO_MODE} == "rel"
CFLAGS+=        -O2 -DNDEBUG
CXXFLAGS+=      -O2 -DNDEBUG
.elif ${_COSMO_MODE} == "dbg"
CFLAGS+=        -g -O0
CXXFLAGS+=      -g -O0
.endif

# Force Cosmopolitan to expose POSIX APIs
CFLAGS+=        -D_COSMO_SOURCE
CXXFLAGS+=      -D_COSMO_SOURCE

# User-supplied extra flags
.if defined(COSMO_EXTRA_FLAGS)
CFLAGS+=        ${COSMO_EXTRA_FLAGS}
CXXFLAGS+=      ${COSMO_EXTRA_FLAGS}
.endif

# -----------------------------------------------------------------------
# Disable shared libraries entirely
# -----------------------------------------------------------------------

# For libtool-based builds
CONFIGURE_ARGS+=        --disable-shared --enable-static
# Prevent libtool from doing anything clever
CONFIGURE_ENV+=         lt_cv_deplibs_check_method=pass_all

# For cmake-based builds
CMAKE_ARGS+=    -DBUILD_SHARED_LIBS=OFF \
                -DCMAKE_FIND_LIBRARY_SUFFIXES=".a" \
                -DCMAKE_EXE_LINKER_FLAGS="-static"

# For meson-based builds
MESON_ARGS+=    -Ddefault_library=static

# Override LIB_DEPENDS — under Cosmopolitan, everything is static.
# Convert LIB_DEPENDS to BUILD_DEPENDS where possible.
# This is approximate; some ports will need manual adjustment.
# TODO: Implement _COSMO_CONVERT_LIBDEPENDS

# -----------------------------------------------------------------------
# Environment overrides for build systems
# -----------------------------------------------------------------------
MAKE_ENV+=      CC="${CC}" CXX="${CXX}" CPP="${CPP}" \
                AR="${AR}" RANLIB="${RANLIB}" LD="${LD}" \
                NM="${NM}" STRIP="${STRIP}" \
                OBJDUMP="${OBJDUMP}" OBJCOPY="${OBJCOPY}"

CONFIGURE_ENV+= CC="${CC}" CXX="${CXX}" CPP="${CPP}" \
                AR="${AR}" RANLIB="${RANLIB}" LD="${LD}" \
                NM="${NM}" STRIP="${STRIP}" \
                OBJDUMP="${OBJDUMP}" OBJCOPY="${OBJCOPY}"

# Many configure scripts check for library functions via linking.
# Cosmopolitan's libc has most POSIX functions but configure may
# get confused by the cross-compilation nature. Force cross-compile mode.
CONFIGURE_ARGS+=        --host=x86_64-unknown-cosmo

# -----------------------------------------------------------------------
# APE binary handling
# -----------------------------------------------------------------------
.if ${_COSMO_FORMAT} == "ape"
# APE binaries work as-is on Linux/FreeBSD/Windows/macOS.
# The .com suffix is optional but descriptive.
# We set a plist substitution so ports can use %%COSMO_SUFFIX%%
PLIST_SUB+=     COSMO_SUFFIX=".com" COSMO_FORMAT="ape"
.else
PLIST_SUB+=     COSMO_SUFFIX="" COSMO_FORMAT="elf"
.endif

# -----------------------------------------------------------------------
# Post-build: verify output is actually APE/Cosmopolitan
# -----------------------------------------------------------------------
_COSMO_POST_BUILD=      ${ECHO_CMD} "==> Verifying Cosmopolitan binary format..."

.if ${_COSMO_FORMAT} == "ape"
_COSMO_VERIFY= @for f in ${STAGEDIR}${PREFIX}/bin/*; do \
    if [ -f "$$f" ] && [ -x "$$f" ]; then \
        if head -c 2 "$$f" | grep -q 'MZ'; then \
            ${ECHO_CMD} "  APE verified: $$f"; \
        else \
            ${ECHO_CMD} "  WARNING: $$f does not appear to be APE format"; \
        fi; \
    fi; \
done
.endif

# Hook the verification into post-build
post-build: _cosmo-verify-format
_cosmo-verify-format:
	${_COSMO_VERIFY}

# -----------------------------------------------------------------------
# Package metadata
# -----------------------------------------------------------------------
# Mark packages built with Cosmopolitan
PKGNAMESUFFIX?=
PKGNAMESUFFIX:= ${PKGNAMESUFFIX}-cosmo

# Add annotation to the package
PKG_NOTES+=     cosmopolitan
PKG_NOTE_cosmopolitan= "Built with Cosmopolitan Libc as an Actually Portable Executable"

# -----------------------------------------------------------------------
# FLAVOR support (allow both native and cosmo builds)
# -----------------------------------------------------------------------
# Ports can define:
#   FLAVORS= default cosmo
# And then conditionally:
#   .if ${FLAVOR:U} == cosmo
#   USES+= cosmopolitan
#   .endif
# This allows a single port to produce both native and APE packages.

.endif # !defined(_INCLUDE_USES_COSMOPOLITAN_MK)
```

### 2.3 Usage Examples

**Simple port using `USES=cosmopolitan`:**

```makefile
# /usr/ports/editors/cosmo-vis/Makefile
PORTNAME=       vis
DISTVERSION=    0.9
CATEGORIES=     editors
MASTER_SITES=   https://github.com/martanne/vis/releases/download/v${DISTVERSION}/

MAINTAINER=     cosmo-bsd@FreeBSD.org
COMMENT=        Vi-like editor with sam/structural regex (APE binary)

LICENSE=        ISC

USES=           cosmopolitan:ape,mode=opt

# vis uses configure (non-autotools), needs tweaks
HAS_CONFIGURE=  yes
CONFIGURE_ARGS+=        --prefix=${PREFIX}

# Cosmopolitan-specific: vis uses ncurses
# In native builds this would be LIB_DEPENDS.
# For Cosmopolitan, we rely on cosmocc's built-in terminal support
# or build ncurses statically into the Cosmopolitan sysroot.
BUILD_DEPENDS+= ${COSMOCC_PREFIX}/include/ncurses.h:devel/cosmocc

PLIST_FILES=    bin/vis bin/vis-menu bin/vis-open bin/vis-clipboard

.include <bsd.port.mk>
```

**Port with FLAVOR support (both native and APE):**

```makefile
# /usr/ports/shells/oksh/Makefile
PORTNAME=       oksh
DISTVERSION=    7.5
CATEGORIES=     shells
MASTER_SITES=   https://github.com/ibara/oksh/releases/download/oksh-${DISTVERSION}/

MAINTAINER=     cosmo-bsd@FreeBSD.org
COMMENT=        Portable OpenBSD Korn Shell

LICENSE=        PD ISC
LICENSE_COMB=   multi

FLAVORS=        default cosmo
FLAVOR?=        ${FLAVORS:[1]}

.if ${FLAVOR} == cosmo
USES+=          cosmopolitan
PKGNAMESUFFIX=  -cosmo
COMMENT+=       (Actually Portable Executable)
.endif

GNU_CONFIGURE=  yes

PLIST_FILES=    bin/oksh man/man1/oksh.1.gz

.include <bsd.port.mk>
```

### 2.4 Handling Platform-Specific APIs

Ports that need APIs not in Cosmopolitan need special handling:

```makefile
# Approach 1: Mark as broken with clear reason
COSMO_BROKEN=   requires kqueue(2) which Cosmopolitan maps to epoll on Linux

# Approach 2: Conditional features
.if ${USES:Mcosmopolitan}
CONFIGURE_ARGS+=        --disable-kqueue --enable-poll
.endif

# Approach 3: Cosmopolitan compatibility shim (port patches)
# files/patch-cosmo-compat.c provides kqueue→epoll wrapper
EXTRA_PATCHES+= ${PATCHDIR}/patch-cosmo-compat
```

The key platform-specific API gaps in Cosmopolitan (as of 2026):

| API | Status in Cosmopolitan | Workaround |
|-----|----------------------|------------|
| `kqueue(2)` | Emulated via epoll on Linux | Works but partial |
| `pledge(2)` | Supported (Cosmopolitan-native) | ✓ |
| `unveil(2)` | Supported (Cosmopolitan-native) | ✓ |
| `capsicum(4)` | Not supported | Disable or stub |
| `dlopen(3)` | Not supported (static only) | Must disable plugins |
| `fork(2)` | Supported | ✓ |
| `pthreads` | Supported | ✓ |
| `mmap(2)` | Supported | ✓ |
| `sendfile(2)` | Linux variant only | Use `read`/`write` |
| `AF_UNIX` | Supported | ✓ |
| `epoll` | Supported (native on Linux, emulated elsewhere) | ✓ |
| `inotify` | Linux only; limited | Use polling |
| X11/Wayland | Not supported | N/A |
| `/proc` filesystem | Linux `/proc` layout | Limited portability |

---

## 3. cosmocc as a FreeBSD Port

### 3.1 Port Design: `devel/cosmocc`

```makefile
# /usr/ports/devel/cosmocc/Makefile
PORTNAME=       cosmocc
DISTVERSION=    4.0.2
CATEGORIES=     devel
MASTER_SITES=   https://cosmo.zip/pub/cosmocc/
DISTNAME=       cosmocc-${DISTVERSION}
EXTRACT_SUFX=   .zip

MAINTAINER=     cosmo-bsd@FreeBSD.org
COMMENT=        Cosmopolitan Libc C/C++ compiler toolchain
WWW=            https://github.com/jart/cosmopolitan

LICENSE=        ISC
LICENSE_FILE=   ${WRKSRC}/LICENSE

# cosmocc is distributed as a pre-built toolchain (GCC-based cross-compiler).
# It ships its own binutils, GCC, and the Cosmopolitan Libc sysroot.
# No compilation is needed — just extract and install.
NO_BUILD=       yes

# cosmocc relies on the APE loader being available on the host.
# On FreeBSD, this means either:
#   1. The binfmt_misc/APE loader is installed, OR
#   2. cosmocc binaries are assimilated to native ELF
RUN_DEPENDS+=   ape-loader>0:sysutils/ape-loader

# cosmocc internally uses bash scripts
RUN_DEPENDS+=   bash:shells/bash

# The toolchain is ~500MB extracted
DIST_SUBDIR=    cosmocc

# Don't strip — these are cross-compilation tools
STRIP=          # empty

do-install:
	@${MKDIR} ${STAGEDIR}${PREFIX}/cosmocc
	(cd ${WRKSRC} && ${COPYTREE_BIN} bin ${STAGEDIR}${PREFIX}/cosmocc/)
	(cd ${WRKSRC} && ${COPYTREE_SHARE} include ${STAGEDIR}${PREFIX}/cosmocc/)
	(cd ${WRKSRC} && ${COPYTREE_SHARE} lib ${STAGEDIR}${PREFIX}/cosmocc/)
	(cd ${WRKSRC} && ${COPYTREE_SHARE} libexec ${STAGEDIR}${PREFIX}/cosmocc/)
	# Create convenience symlinks
	${LN} -sf ../cosmocc/bin/cosmocc ${STAGEDIR}${PREFIX}/bin/cosmocc
	${LN} -sf ../cosmocc/bin/cosmoc++ ${STAGEDIR}${PREFIX}/bin/cosmoc++
	${LN} -sf ../cosmocc/bin/cosmoar ${STAGEDIR}${PREFIX}/bin/cosmoar

.include <bsd.port.mk>
```

### 3.2 APE Loader Port: `sysutils/ape-loader`

cosmocc binaries are themselves APE executables. To run them on FreeBSD, we need the APE loader:

```makefile
# /usr/ports/sysutils/ape-loader/Makefile
PORTNAME=       ape-loader
DISTVERSION=    1.0.0
CATEGORIES=     sysutils
MASTER_SITES=   https://cosmo.zip/pub/cosmos/bin/

MAINTAINER=     cosmo-bsd@FreeBSD.org
COMMENT=        APE (Actually Portable Executable) loader for FreeBSD
WWW=            https://justine.lol/ape.html

LICENSE=        ISC

# The APE loader registers with the kernel to handle APE binaries
# via FreeBSD's binmisc(8) facility.

USES=           kmod

# Minimal C program — builds natively, not with cosmocc
USE_RC_SUBR=    ape_loader

post-install:
	# Install the loader binary
	${INSTALL_PROGRAM} ${WRKSRC}/ape ${STAGEDIR}${PREFIX}/libexec/ape
	# Install rc.d script to register binfmt on boot
	@${MKDIR} ${STAGEDIR}${PREFIX}/etc/rc.d

# The rc.d script:
# #!/bin/sh
# # PROVIDE: ape_loader
# # REQUIRE: FILESYSTEMS
# binmiscctl add ape \
#   --interpreter "/usr/local/libexec/ape" \
#   --magic "MZqFpD" --size 6 \
#   --offset 0 --set-enabled

.include <bsd.port.mk>
```

**Alternative approach** — Assimilate cosmocc to native ELF:

Instead of using the APE loader, we can convert the cosmocc tools themselves to native ELF at install time:

```sh
# In devel/cosmocc post-install:
# Convert APE binaries to native FreeBSD ELF
for f in ${STAGEDIR}${PREFIX}/cosmocc/bin/*; do
    if file "$f" | grep -q "DOS/MBR boot sector"; then
        # APE binary — assimilate to ELF
        sh -c "'$f' --assimilate" 2>/dev/null || true
    fi
done
```

This removes the APE loader dependency and is simpler for a build-only tool.

### 3.3 Version Tracking

Cosmopolitan releases follow the format `X.Y.Z` from the [jart/cosmopolitan](https://github.com/jart/cosmopolitan) repo. The cosmocc toolchain distribution is separately versioned but tracks closely.

```makefile
# Version tracking strategy:
# - Watch https://github.com/jart/cosmopolitan/releases
# - Watch https://cosmo.zip/pub/cosmocc/ for new toolchain builds
# - The port maintainer (or a bot) updates DISTVERSION + distinfo
#
# GH_TAGNAME can be used for git-based builds:
# USE_GITHUB=   yes
# GH_ACCOUNT=   jart
# GH_PROJECT=   cosmopolitan
# GH_TAGNAME=   ${DISTVERSION}
# But the pre-built toolchain is strongly preferred.
```

### 3.4 Dependencies and Build Requirements

**What cosmocc needs on FreeBSD:**

| Dependency | Why | Port |
|-----------|-----|------|
| bash | cosmocc wrapper scripts are bash | `shells/bash` |
| APE loader OR assimilation | Run APE-format tools | `sysutils/ape-loader` |
| ~2GB disk space | Toolchain + sysroot | N/A |
| x86_64 host | cosmocc tools are x86_64 APE | N/A (amd64 only) |

**What cosmocc does NOT need:**

- No GCC/Clang from the host (it ships its own)
- No system headers (it ships Cosmopolitan headers)
- No system libraries (fully self-contained)
- No GNU make (cosmocc itself doesn't use make; ports use BSD make)

**aarch64 consideration**: As of 2026, cosmocc produces fat binaries targeting both x86_64 and aarch64, but the cosmocc host toolchain itself requires an x86_64 host (or x86_64 emulation via Rosetta/QEMU). An aarch64-native cosmocc is an upstream gap.

---

## 4. Compatibility Analysis

### 4.1 Compatibility Tiers

**Tier 1 — Should Just Work** (~2,000 ports)

These are C/C++ programs with standard POSIX dependencies, no GUI, no dynamic loading:

| Category | Examples | Approx. Count |
|----------|----------|---------------|
| `shells/` | oksh, dash, bash, fish | 15–20 |
| `editors/` | vim (no GUI), nano, joe, vis | 15–20 |
| `textproc/` | jq, ripgrep, sed, awk, groff | 40–60 |
| `sysutils/` | tmux, screen, htop, tree, pv | 50–80 |
| `net/` | curl, wget, socat, nmap (CLI) | 30–50 |
| `archivers/` | gzip, bzip2, xz, zstd, zip | 20–30 |
| `security/` | gnupg, age, minisign | 10–20 |
| `databases/` | sqlite3 | 5–10 |
| `devel/` | git (CLI), ctags, cscope | 20–40 |
| `lang/` | lua, tcc, nasm | 10–15 |
| `www/` | Static generators, CLI tools | 20–30 |
| `dns/` | dig equivalents, ldns-utils | 5–10 |
| `ftp/` | lftp, ncftp | 5–10 |
| `math/` | bc, calc | 5–10 |
| `misc/` | fortune, figlet, cowsay | 10–20 |

**Tier 2 — Needs Patches or Config Tweaks** (~2,000–3,000 ports)

These can work but need disabling of certain features:

| Category | Issue | Fix |
|----------|-------|-----|
| `www/nginx` | Dynamic modules, kqueue | `--without-http_dav_module --with-poll_module` |
| `databases/redis` | Uses `fork()` heavily, platform ifdefs | Patches for Cosmo compat |
| `net/openssh` | PAM, kqueue, privilege separation | Disable PAM, use poll |
| `www/lighttpd` | Plugin/`.so` loading | `--disable-shared` |
| `lang/python3` | Dynamic extension loading (`dlopen`) | Freeze modules, static build |
| `lang/perl5` | XS extensions need `dlopen` | Static-link core modules |
| `devel/git` | Spawns many subprocesses | Works but performance test needed |
| `mail/` | TLS library choices | Force bundled or static mbedtls |
| `ftp/proftpd` | PAM, platform-specific auth | Disable PAM |
| `dns/unbound` | libevent, threads | Static libevent |

**Tier 3 — Fundamentally Incompatible** (~25,000+ ports)

| Category | Reason |
|----------|--------|
| `x11-*` (all X11 categories) | Requires X11/display server |
| `wayland-*` | Requires Wayland compositor |
| `*-kde*`, `*-gnome*` | Desktop environment dependencies |
| `linux-*` | Linux binary compatibility layer |
| `emulators/wine` | Windows binary translation |
| `sysutils/lkl` | Linux kernel libraries |
| Kernel modules | Platform-specific by definition |
| `java/` (most) | JVM requires `dlopen`, mmap shenanigans |
| `lang/go` (runtime) | Go has its own runtime/syscall layer |
| `lang/rust` (compiler) | LLVM backend, enormous, platform-specific |
| Ports producing only libraries (`.so`) | No consumer in Cosmo world |
| `devel/electron` | Chromium-based, enormous GUI dependency |
| `audio/*` (most) | ALSA/OSS/PulseAudio APIs |
| `multimedia/*` (most) | FFmpeg with hardware accel, etc. |
| `graphics/*` (most) | OpenGL, Vulkan, GPU drivers |
| `science/*` (many) | CUDA, MPI, specialized hardware |

### 4.2 Realistic Estimate

```
Total FreeBSD ports:                    ~34,000
  ├── Tier 1 (Just Works):              ~2,000  (6%)
  ├── Tier 2 (Needs Patches):           ~2,500  (7%)
  ├── Tier 3 (Incompatible):           ~29,500  (87%)
  │
  └── Realistic APE-buildable:          ~3,000-5,000 (9-15%)
      (Tier 1 + subset of Tier 2)
```

This 3,000–5,000 figure is still enormous — it would represent the largest catalog of universal cross-platform binaries ever assembled.

### 4.3 High-Value Targets

These are the ports that would deliver the most value as APE binaries:

```
# "Golden 50" — the ports most worth building as APE
shells/bash         shells/oksh         shells/dash
editors/vim-lite    editors/nano        editors/vis
sysutils/tmux       sysutils/screen     sysutils/htop
textproc/jq         textproc/ripgrep    textproc/the_silver_searcher
archivers/zstd      archivers/xz        archivers/p7zip
net/curl            net/wget            net/socat
net/rsync           net/nmap            net/iperf3
security/gnupg      security/age        security/minisign
databases/sqlite3   databases/redis     dns/ldns-utils
devel/git-lite      devel/ctags         devel/ncurses
lang/lua54          lang/tcc            lang/nasm
www/nginx           ftp/lftp            math/bc
sysutils/pv         sysutils/tree       sysutils/lsof
misc/figlet         misc/fortune-mod    textproc/groff
net/mtr             net/tcpdump         sysutils/dtrace
devel/cmake         devel/bmake         devel/gmake
```

---

## 5. Package Repository Design

### 5.1 The cosmo-pkg Concept

Traditional package managers install files into a filesystem. APE binaries don't need that — they're self-contained. This changes the distribution model fundamentally:

```
Traditional (pkg):                  APE (cosmo-pkg):
  Download .pkg                       Download .com binary
  Extract to filesystem               chmod +x
  Register in database                (optional) Register in catalog
  Manage dependencies                 No dependencies
  Upgrade = replace files             Upgrade = replace one file
  Remove = delete files + cleanup     Remove = delete one file
```

### 5.2 Repository Layout

```
https://cosmo-pkg.example.org/
├── v/2026.02/                           # Release version
│   ├── CATALOG.json                     # Machine-readable index
│   ├── CATALOG.json.sig                 # Detached signature
│   ├── SHA256SUMS                       # Checksums
│   ├── SHA256SUMS.sig                   # Signed checksums
│   ├── bin/
│   │   ├── bash.com                     # APE binaries
│   │   ├── curl.com
│   │   ├── git.com
│   │   ├── htop.com
│   │   ├── jq.com
│   │   ├── lua.com
│   │   ├── nano.com
│   │   ├── nginx.com
│   │   ├── oksh.com
│   │   ├── redis-server.com
│   │   ├── ripgrep.com
│   │   ├── rsync.com
│   │   ├── sqlite3.com
│   │   ├── tmux.com
│   │   ├── vim.com
│   │   └── ...
│   └── meta/
│       ├── bash.json                    # Per-binary metadata
│       ├── curl.json
│       └── ...
├── latest -> v/2026.02/                 # Symlink to latest
└── keys/
    └── cosmo-pkg.pub                    # Public signing key
```

### 5.3 Catalog Format

```json
{
  "version": "2026.02",
  "generated": "2026-02-04T00:00:00Z",
  "builder": "poudriere-cosmo",
  "packages": {
    "bash": {
      "version": "5.2.37",
      "port": "shells/bash",
      "size": 1847296,
      "sha256": "abc123...",
      "format": "ape",
      "arch": ["x86_64", "aarch64"],
      "description": "GNU Bourne-Again Shell",
      "license": "GPL3",
      "url": "bin/bash.com",
      "cosmopolitan_version": "4.0.2",
      "build_date": "2026-02-04T12:00:00Z"
    },
    "curl": {
      "version": "8.12.0",
      "port": "net/curl",
      "size": 2456789,
      "sha256": "def456...",
      "format": "ape",
      "arch": ["x86_64", "aarch64"],
      "description": "Command line data transfer tool",
      "license": "MIT",
      "url": "bin/curl.com",
      "cosmopolitan_version": "4.0.2",
      "build_date": "2026-02-04T12:05:00Z",
      "notes": "Built with mbedTLS (no OpenSSL)"
    }
  }
}
```

### 5.4 Client Tool: `cosmo-pkg`

A minimal package manager for APE binaries — itself an APE binary:

```sh
#!/bin/sh
# cosmo-pkg — minimal APE binary package manager
# This could be a proper C program built with cosmocc

REPO_URL="${COSMO_PKG_REPO:-https://cosmo-pkg.example.org/latest}"
INSTALL_DIR="${COSMO_PKG_DIR:-$HOME/.local/bin}"
CATALOG_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/cosmo-pkg/CATALOG.json"

case "$1" in
    search)
        curl -s "$REPO_URL/CATALOG.json" | jq -r \
            ".packages | to_entries[] | select(.key | test(\"$2\")) | \"\(.key)-\(.value.version) \(.value.description)\""
        ;;
    install)
        shift
        for pkg in "$@"; do
            url=$(curl -s "$REPO_URL/CATALOG.json" | jq -r ".packages.\"$pkg\".url")
            if [ "$url" = "null" ]; then
                echo "Package not found: $pkg"
                continue
            fi
            echo "Installing $pkg..."
            curl -Lo "$INSTALL_DIR/$pkg" "$REPO_URL/$url"
            chmod +x "$INSTALL_DIR/$pkg"
            echo "Installed: $INSTALL_DIR/$pkg"
        done
        ;;
    update)
        mkdir -p "$(dirname "$CATALOG_CACHE")"
        curl -Lo "$CATALOG_CACHE" "$REPO_URL/CATALOG.json"
        echo "Catalog updated."
        ;;
    list)
        ls -la "$INSTALL_DIR"/*.com 2>/dev/null || echo "No packages installed"
        ;;
    remove)
        rm -f "$INSTALL_DIR/$2" "$INSTALL_DIR/$2.com"
        echo "Removed: $2"
        ;;
    *)
        echo "Usage: cosmo-pkg {search|install|update|list|remove} [args...]"
        ;;
esac
```

### 5.5 Signing and Verification

```sh
# Build server signs with:
minisign -Sm CATALOG.json -s cosmo-pkg.key
minisign -Sm SHA256SUMS -s cosmo-pkg.key

# Client verifies with:
minisign -Vm CATALOG.json -p cosmo-pkg.pub
sha256sum -c SHA256SUMS     # Verify individual binaries
```

Using [minisign](https://jedisct1.github.io/minisign/) because:
- It's simple (single-purpose)
- It's itself available as a Cosmopolitan binary
- No GPG keyring complexity
- Ed25519 signatures

### 5.6 Coexistence with pkg(8)

The APE repository can coexist with FreeBSD's native `pkg(8)` in several ways:

**Option A: Separate namespace (recommended)**

APE binaries install to `/usr/local/cosmo/bin/` instead of `/usr/local/bin/`. Users add it to PATH:

```sh
# In ~/.profile
export PATH="/usr/local/cosmo/bin:$PATH"
```

**Option B: pkg(8) wrapper packages**

Create native `.pkg` packages that contain just the APE binary. This lets `pkg install bash-cosmo` work normally:

```makefile
# The -cosmo flavor produces a native .pkg that contains the APE binary
# pkg info shows it, pkg delete removes it, just like any other package
PKGNAMESUFFIX=  -cosmo
PLIST_FILES=    bin/bash.com
# The binary IS the payload — no libraries, no headers, no dependencies
```

**Option C: Custom pkg repository**

pkg(8) supports multiple repositories. A `cosmo` repository could use the standard pkg format but contain only APE-built packages:

```sh
# /usr/local/etc/pkg/repos/cosmo.conf
cosmo: {
    url: "https://cosmo-pkg.example.org/freebsd/${ABI}",
    enabled: yes,
    priority: 5
}
```

**Recommendation**: Start with Option A (separate namespace) for simplicity, then add Option B (pkg wrapper) for discoverability. Option C is the most integrated but requires maintaining a full pkg repository.

---

## 6. Upstream Challenges

### 6.1 Cosmopolitan Is Linux-Convention-First

Cosmopolitan Libc was developed primarily for Linux. While it supports FreeBSD as a **target** (APE binaries run on FreeBSD), the **development** and **build** toolchain assumes a Linux host.

Specific issues:

| Issue | Impact | Severity |
|-------|--------|----------|
| cosmocc host binaries are GNU/Linux x86_64 ELF wrapped in APE | Must install APE loader on FreeBSD to run them | Medium |
| Build system uses GNU make | FreeBSD's default `make` is `bmake` | Low (use `gmake`) |
| Shell scripts assume bash/GNU coreutils | Some scripts use `readlink -f`, `sed -i`, etc. | Low |
| Test suite assumes Linux `/proc` | Tests may fail on FreeBSD | Low |
| GitHub CI tests Linux only | FreeBSD regressions go undetected | Medium |
| Header paths assume Linux FHS | `/usr/include` layout vs FreeBSD's | Low (cosmocc is self-contained) |

### 6.2 BSD-Specific Patches/PRs Needed

**Priority 1 — Required for basic functionality:**

1. **FreeBSD host support for cosmocc**: Ensure cosmocc's wrapper scripts work on FreeBSD when run through the APE loader. Current issues:
   - `realpath` vs `readlink -f` differences
   - `mktemp` flag differences
   - `/dev/shm` vs FreeBSD tmpfs location

2. **FreeBSD binfmt_misc for APE**: The APE loader registration on FreeBSD uses `binmiscctl(8)` rather than Linux's `binfmt_misc`. Upstream documentation should cover this.

3. **kqueue(2) emulation completeness**: Cosmopolitan's kqueue→epoll bridge is incomplete. Key missing pieces:
   - `EVFILT_VNODE` (file change notification)
   - `EVFILT_PROC` (process tracking)
   - `NOTE_RENAME`, `NOTE_WRITE` for `EVFILT_VNODE`

**Priority 2 — Needed for broader port compatibility:**

4. **FreeBSD-specific syscall wrappers**: Cosmopolitan should handle these FreeBSD-isms:
   - `cap_enter(2)` / Capsicum (or graceful `ENOSYS`)
   - `jail(2)` family (or graceful `ENOSYS`)
   - `procctl(2)` for process control
   - `rfork(2)` if any port uses it

5. **`/dev` filesystem differences**: FreeBSD's `/dev` has different entries than Linux. Cosmopolitan's file virtualization layer should handle:
   - `/dev/fd/N` (FreeBSD uses `/dev/fd/`, Linux uses `/proc/self/fd/`)
   - `/dev/random` vs `/dev/urandom` semantics

6. **ELF auxiliary vector**: FreeBSD passes different auxv entries than Linux. Cosmopolitan's startup code needs to handle both.

**Priority 3 — Nice to have:**

7. **FreeBSD CI in upstream**: Add FreeBSD to Cosmopolitan's GitHub Actions matrix.

8. **cosmocc self-hosting on FreeBSD**: Building the Cosmopolitan toolchain itself on FreeBSD (currently requires Linux).

9. **aarch64 host support**: cosmocc running on aarch64 hosts (FreeBSD on ARM).

### 6.3 Can cosmocc Be Built on FreeBSD Natively?

**Short answer**: Not yet (as of early 2026).

**Long answer**: The Cosmopolitan build system (`Makefile` in jart/cosmopolitan) requires:

- GNU make (available on FreeBSD as `gmake`)
- GCC or Clang that can target x86_64-elf (FreeBSD's Clang works)
- bash (available on FreeBSD)
- Various GNU coreutils (`sed`, `awk`, `find` — GNU versions)

The actual blocker is that Cosmopolitan's build system makes Linux-specific assumptions:
- Uses Linux system calls during the build process itself
- Some build-time tools are themselves Cosmopolitan programs (bootstrapping problem)
- The `libc/` implementation is deeply tied to Linux syscall conventions

**Practical approach**: Use the pre-built cosmocc toolchain (distributed as APE binaries that run on FreeBSD via the APE loader) rather than trying to build it from source on FreeBSD.

### 6.4 BSD make vs GNU make

This is a **non-issue** for the ports framework itself but matters for Cosmopolitan's own build:

- FreeBSD ports use **BSD make** (`bmake`). The ports framework is entirely BSD make.
- Individual ports can require GNU make: `USES=gmake`
- cosmocc doesn't use make at all — it's a compiler wrapper
- Ports that use `USES=cosmopolitan` still build with whatever make system the port uses

The only place this matters is if someone wants to build Cosmopolitan libc itself from source on FreeBSD — that requires `gmake`. But since we distribute cosmocc as a pre-built toolchain, this is moot for port builds.

---

## 7. Implementation Roadmap

### Phase 0: Foundation (Weeks 1–2)

```
[x] Architecture document (this file)
[ ] Create devel/cosmocc port (pre-built toolchain)
[ ] Create sysutils/ape-loader port
[ ] Test: can cosmocc run on FreeBSD 14.2-RELEASE?
[ ] Build one trivial C program with cosmocc on FreeBSD
```

### Phase 1: Proof of Concept (Weeks 3–6)

```
[ ] Write Mk/Uses/cosmopolitan.mk (v0.1)
[ ] Build 5 "Golden" ports as APE:
    - shells/oksh (simple, POSIX shell)
    - textproc/jq (JSON tool, minimal deps)
    - archivers/zstd (compression, well-structured build)
    - editors/nano (ncurses TUI)
    - databases/sqlite3 (widely used, single file)
[ ] Verify APE binaries run on FreeBSD, Linux, Windows, macOS
[ ] Document failures and Cosmopolitan gaps encountered
```

### Phase 2: Framework Hardening (Weeks 7–12)

```
[ ] Mk/Uses/cosmopolitan.mk v1.0
    - Handle autotools, cmake, meson, plain Makefile
    - LIB_DEPENDS → static library resolution
    - Proper PLIST handling
    - FLAVOR support (native + cosmo)
[ ] Build 50 "Golden" ports
[ ] Set up poudriere bulk build with cosmo set
[ ] Create cosmo-pkg repository structure
[ ] Package signing infrastructure
```

### Phase 3: Scale (Months 3–6)

```
[ ] Poudriere CI/CD pipeline for APE builds
[ ] Automated compatibility testing (build, run basic tests)
[ ] Public cosmo-pkg repository
[ ] cosmo-pkg client tool (itself an APE binary)
[ ] Upstream patches to jart/cosmopolitan for FreeBSD gaps
[ ] Build 500+ ports
[ ] Documentation for port maintainers
```

### Phase 4: Integration (Months 6–12)

```
[ ] Propose USES=cosmopolitan for FreeBSD ports tree inclusion
[ ] FreeBSD Porter's Handbook documentation
[ ] Integration with cosmo-bsd image builder
[ ] Community outreach — port maintainer adoption
[ ] 1000+ ports building as APE
[ ] cosmo-pkg in production use
```

---

## Appendices

### A. Reference: Existing USES Modules (Selected)

For reference, here's how some existing USES modules handle similar challenges:

**`USES=compiler`** — Selects compilers by feature:
```makefile
USES=   compiler:c++17-lang     # Any compiler with C++17
USES=   compiler:gcc-c++11-lib  # GCC specifically, C++11 with libstdc++
```
Our `USES=cosmopolitan` completely replaces the compiler, so it must be processed *after* `compiler.mk` or override its decisions.

**`USES=ssl`** — Handles TLS library selection:
```makefile
USES=   ssl
# Ports can then use ${OPENSSLLIB}, ${OPENSSLINC}, ${OPENSSLBASE}
```
For Cosmopolitan, we'd need a `USES=cosmopolitan:ssl` sub-option that provides mbedTLS or a statically-linked TLS library compatible with the Cosmopolitan sysroot.

**`USES=cargo`** — Builds Rust programs:
```makefile
USES=   cargo
CARGO_CRATES=   ...
```
Cargo handles its own toolchain. Similarly, `USES=cosmopolitan` manages its own toolchain (cosmocc) independent of the system compiler.

### B. Full `cosmopolitan.mk` Integration Points

```
bsd.port.mk load order:
  1. Port's Makefile (sets PORTNAME, USES, etc.)
  2. bsd.port.options.mk (OPTIONS handling)
  3. bsd.port.pre.mk
     └── Loads each USES module:
         └── Mk/Uses/cosmopolitan.mk  ← HERE
             - Sets CC/CXX/AR/etc.
             - Adds BUILD_DEPENDS on devel/cosmocc
             - Modifies CONFIGURE_ARGS
             - Sets CFLAGS/LDFLAGS
  4. Port's Makefile targets (do-build, etc.)
  5. bsd.port.post.mk
     └── Our post-build APE verification runs here
```

### C. Testing Matrix

Every APE binary produced should be tested on:

| Platform | Method | Notes |
|----------|--------|-------|
| FreeBSD 14.2 amd64 | Native or bhyve | Primary build host |
| Linux x86_64 | VM or container | Most common target |
| Linux aarch64 | QEMU or real ARM | If fat binary |
| macOS x86_64 | VM (limited) | Rosetta concerns |
| macOS aarch64 | Real hardware | Via APE loader |
| Windows x86_64 | VM | .com extension = native run |
| Windows aarch64 | VM | x86 emulation layer |
| OpenBSD | VM | Cosmopolitan supports OpenBSD |
| NetBSD | VM | Cosmopolitan supports NetBSD |

### D. Known Limitations and Open Questions

1. **cosmocc binary size**: APE binaries include the Cosmopolitan runtime (~100KB–1MB overhead). A "hello world" is ~100KB vs 8KB native. For real programs this overhead is proportionally negligible.

2. **No dynamic linking, ever**: This means no plugin architectures, no `dlopen()`, no shared library deduplication. Every binary is fully self-contained. This is a feature for deployment but a constraint for ports that assume dynamic linking.

3. **C++ exception handling**: Cosmopolitan's C++ support is maturing but still has edge cases with exception handling and RTTI across translation units. Test thoroughly.

4. **Signal handling differences**: Cosmopolitan normalizes signal behavior across platforms, which means BSD-specific signal semantics may differ.

5. **Filesystem path limits**: Cosmopolitan uses Windows-compatible path limits in some code paths (260 chars). Most Unix software won't hit this but it's a latent issue.

6. **No setuid/setgid**: APE binaries cannot be setuid/setgid. Ports that require privilege escalation (e.g., `sudo`, `ping` with raw sockets) cannot work as APE.

7. **Build time**: cosmocc builds are slower than native because it's doing more work (producing fat binaries, linking Cosmopolitan runtime). Expect 2–5x slowdown for compilation.

8. **Debugging**: GDB/LLDB support for APE binaries is limited. The `--assimilate` flag can convert to native ELF for debugging.

---

## Summary

Integrating Cosmopolitan into FreeBSD ports is architecturally straightforward — the USES framework is designed exactly for this kind of toolchain override. The real work is:

1. **Packaging cosmocc** for FreeBSD (~1 week)
2. **Writing cosmopolitan.mk** and testing with real ports (~2 weeks)
3. **Patching individual ports** for Cosmopolitan compatibility (~ongoing)
4. **Building the repository infrastructure** (~2 weeks)
5. **Upstream engagement** with jart/cosmopolitan for BSD support (~ongoing)

The result is unprecedented: a curated, signed repository of **thousands** of universal binaries, built from the auditable FreeBSD ports tree, running identically on Linux, macOS, Windows, FreeBSD, OpenBSD, and NetBSD.

FreeBSD ports already represents one of the best-curated software collections in open source. Adding Cosmopolitan output makes it universally useful beyond the FreeBSD ecosystem — and gives cosmo-bsd its userland build pipeline.
